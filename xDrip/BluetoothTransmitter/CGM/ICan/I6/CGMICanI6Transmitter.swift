// Protocol facts from JugglucoNG (https://github.com/Naitskaut/JugglucoNG, docs/ican-cgm-protocol.md and drivers/icanhealth), GPL-3.0. Independent Swift implementation.

import Foundation
import CoreBluetooth
import os
import UIKit

/// read-only diagnostics for the peripheral detail screen and the trace file
struct ICanI6Diagnostics: Equatable {
    /// Device Information model number (2A24)
    var model: String?
    /// sensor ID derived from the Device Information serial number (2A25)
    var serial: String?
    /// Device Information software revision (2A28)
    var softwareVersion: String?
    /// true once device information identified an i6. False while device information was not read yet
    var isSupportedModel: Bool = false
    /// key family used to decrypt measurement packets
    var keyFamily: ICanI6KeyFamily?
    /// where the key family selector came from: "serial", "software", "default"
    var keyFamilySource: String?
    /// key family selected from device information (or the default before device information was read)
    var selectedKeyFamily: ICanI6KeyFamily?
    /// true while decoding uses another family than the selected one (a live packet proved the other family)
    var usingFallbackFamily: Bool {
        guard let keyFamily, let selectedKeyFamily else { return false }
        return keyFamily != selectedKeyFamily
    }
    /// sensor start derived from the session anchor
    var sessionStart: Date?
    /// sequence number of the latest decoded live packet
    var lastSeq: Int?
    /// raw glucose field of the latest decoded live packet
    var lastRawField: Int?
    /// latest challenge received on 2AAC
    var lastChallengeDate: Date?
    /// latest decoded measurement packet (live or history)
    var lastPacketDate: Date?
    /// decoded / received of the last measurement packets (2AA7)
    fileprivate(set) var decodeOK: Int = 0
    fileprivate(set) var decodeTotal: Int = 0
    var statusMessage: String = ""

    /// decoded / received of the last 20 measurement packets
    var decodeSuccessRecent: (ok: Int, total: Int) { (decodeOK, decodeTotal) }
}

/// pure back-off decision for re-retrieving the peripheral that the official iCan app holds.
///
/// Every granted attempt reserves the next slot, so callers that fire in quick succession
/// (didDisconnect, connect timeout, the UI) can never produce a tight retrieve/connect loop.
/// Only a decoded measurement packet resets the back-off.
struct ICanI6ReconnectPolicy {

    let delays: [TimeInterval]

    private(set) var attempt = 0

    private(set) var nextAllowedAttempt = Date.distantPast

    init(delays: [TimeInterval] = ConstantsICanI6.reconnectDelays) {
        self.delays = delays.isEmpty ? [15] : delays
    }

    /// - returns: nil if an attempt is not allowed yet, otherwise the delay after which the next attempt is allowed
    mutating func requestAttempt(now: Date) -> TimeInterval? {
        guard now >= nextAllowedAttempt else { return nil }
        let delay = delays[min(attempt, delays.count - 1)]
        attempt += 1
        nextAllowedAttempt = now.addingTimeInterval(delay)
        return delay
    }

    mutating func reset() {
        attempt = 0
        nextAllowedAttempt = .distantPast
        pendingConnectOutstanding = false
        pendingConnectSuppressedUntil = .distantPast
    }

    /// what to do after a retrieveConnected attempt found nothing
    enum Recovery: Equatable {
        /// leave exactly one OS-level pending connect for the known peripheral, without stall timeout
        case pendingConnect
        /// a pending connect is already outstanding, do nothing
        case waitForPendingConnect
        /// no known peripheral (or pending connects suppressed): retry retrieveConnected after the back-off delay
        case retryWithBackoff
    }

    private(set) var pendingConnectOutstanding = false

    /// how long pending connects stay suppressed after a link created by xDrip's pending connect ended without data
    static let pendingConnectSuppression: TimeInterval = 10 * 60

    private(set) var pendingConnectSuppressedUntil = Date.distantPast

    mutating func afterFailedAttempt(hasKnownPeripheral: Bool, now: Date = Date()) -> Recovery {
        guard hasKnownPeripheral else { return .retryWithBackoff }
        if pendingConnectOutstanding { return .waitForPendingConnect }
        if now < pendingConnectSuppressedUntil { return .retryWithBackoff }
        pendingConnectOutstanding = true
        return .pendingConnect
    }

    /// clears a stale pending-connect flag (flag true but the peripheral is not connecting). Returns true if cleared
    mutating func reconcilePendingConnect(peripheralIsConnecting: Bool) -> Bool {
        guard pendingConnectOutstanding, !peripheralIsConnecting else { return false }
        pendingConnectOutstanding = false
        return true
    }

    /// to be called when the pending connect completes, fails, or could not be issued
    mutating func pendingConnectEnded() {
        pendingConnectOutstanding = false
    }

    /// to be called when a link created by xDrip's pending connect ends. Without data the official app was most likely absent
    mutating func pendingConnectLinkEnded(receivedPacket: Bool, now: Date) {
        guard !receivedPacket else { return }
        pendingConnectSuppressedUntil = now.addingTimeInterval(Self.pendingConnectSuppression)
    }

}

/// pure watchdog decision: resubscribe after 600 s, release after 1200 s without a decoded measurement packet
enum ICanI6Watchdog {

    enum Action: Equatable {
        case none
        /// setNotifyValue(false) then setNotifyValue(true) on 2AA7, 2AAC and 2A52
        case resubscribe
        /// release xDrip's own connection request and go back to back-off retrieval
        case release
    }

    static func action(secondsWithoutPacket: TimeInterval, alreadyResubscribed: Bool) -> Action {
        if secondsWithoutPacket >= ConstantsICanI6.releaseAfterSeconds {
            return .release
        }
        if secondsWithoutPacket >= ConstantsICanI6.resubscribeAfterSeconds && !alreadyResubscribed {
            return .resubscribe
        }
        return .none
    }

}

private final class ICanI6BackgroundTask {
    private let lock = NSLock()
    private var identifier = UIBackgroundTaskIdentifier.invalid

    func begin() {
        let newIdentifier = UIApplication.shared.beginBackgroundTask(
            withName: "iCan i6 retrieve",
            expirationHandler: { [weak self] in self?.end() }
        )
        lock.lock()
        identifier = newIdentifier
        lock.unlock()
    }

    func end() {
        lock.lock()
        let identifierToEnd = identifier
        identifier = .invalid
        lock.unlock()
        guard identifierToEnd != .invalid else { return }
        UIApplication.shared.endBackgroundTask(identifierToEnd)
    }
}

/// receives device information that is stored on the ICanI6 Core Data object
protocol CGMICanI6TransmitterDelegate: AnyObject {
    /// software revision (2A28), called on the main thread when it changes
    func received(firmware: String, from cGMICanI6Transmitter: CGMICanI6Transmitter)
}

/// Passive co-listener for the iCan i6 CGM.
///
/// The official iCan app owns the BLE session with the sensor and answers its challenge. xDrip retrieves
/// the peripheral that is already connected to the system, subscribes to 2AA7 (notify), 2AAC and 2A52
/// (indicate), captures the challenge of each connection from 2AAC and decrypts the measurement packets.
/// xDrip never writes anything to the sensor: all write paths of the base class are overridden and
/// blocked. Only CCCD subscriptions and reads are performed. A real scan is never started.
@objcMembers
class CGMICanI6Transmitter: BluetoothTransmitter, CGMTransmitter {

    private enum DefaultsKey {
        /// JSON encoded ICanI6SessionState
        static let sessionState = "icanI6.sessionState"
    }

    /// used as BLE name when the peripheral does not advertise one, so that it can be added
    static let fallbackName = "iCan i6"

    /// number of measurement packets in diagnostics.decodeSuccessRecent
    static let decodeWindowSize = 20

    /// status byte of a normal live packet
    private static let normalLiveStatus: UInt8 = 0x80

    /// number of lines kept in recentLogLines
    private static let recentLogLineLimit = 200

    // MARK: - status messages (user visible, localised in Texts_BluetoothPeripheralView)

    static let officialAppNotConnectedMessage = Texts_BluetoothPeripheralView.icanI6StatusOfficialAppNotConnected

    static let connectingMessage = Texts_BluetoothPeripheralView.icanI6StatusConnecting

    static let connectedWaitingMessage = Texts_BluetoothPeripheralView.icanI6StatusConnectedWaiting

    static let receivingMessage = Texts_BluetoothPeripheralView.icanI6StatusReceiving

    /// packets are decoded but device information was not read yet, nothing is stored
    static let waitingForDeviceInfoMessage = Texts_BluetoothPeripheralView.icanI6StatusWaitingForDeviceInfo

    /// packets are decoded but the model is not an i6, nothing is stored
    static func unsupportedModelMessage(model: String?) -> String {
        String(format: Texts_BluetoothPeripheralView.icanI6StatusUnsupportedModel, model ?? "-")
    }

    static let resubscribedMessage = Texts_BluetoothPeripheralView.icanI6StatusResubscribed

    static let releasedMessage = Texts_BluetoothPeripheralView.icanI6StatusReleased

    // MARK: - UUIDs

    private let cgmServiceCBUUID = CBUUID(string: ConstantsICanI6.cgmServiceUUID)

    private let measurementCBUUID = CBUUID(string: ConstantsICanI6.measurementUUID)

    private let opsCBUUID = CBUUID(string: ConstantsICanI6.specificOpsUUID)

    private let racpCBUUID = CBUUID(string: ConstantsICanI6.racpUUID)

    private let statusCBUUID = CBUUID(string: ConstantsICanI6.statusUUID)

    private let sessionStartCBUUID = CBUUID(string: ConstantsICanI6.sessionStartUUID)

    private let modelCBUUID = CBUUID(string: ConstantsICanI6.modelUUID)

    private let serialCBUUID = CBUUID(string: ConstantsICanI6.serialUUID)

    private let softwareCBUUID = CBUUID(string: ConstantsICanI6.softwareUUID)

    // MARK: - properties

    /// delay after which an issued pending connect is verified (the base issues it asynchronously)
    private let pendingConnectVerificationDelay: TimeInterval = 1

    /// interval of the watchdog tick while connected
    private let watchdogTickInterval: TimeInterval = 60

    private(set) weak var cgmTransmitterDelegate: CGMTransmitterDelegate?

    /// stores the software revision on the Core Data object, set by BluetoothPeripheralManager
    weak var cGMICanI6TransmitterDelegate: CGMICanI6TransmitterDelegate?

    private let log = OSLog(subsystem: ConstantsLog.subSystem, category: ConstantsLog.categoryCGMICanI6)

    /// protects all mutable state below. Never held while calling into the base class, because
    /// several base methods synchronously enter the Core Bluetooth queue.
    private let stateLock = NSLock()

    private var diagnosticsStorage = ICanI6Diagnostics()

    /// challenge (c0..c3) of the current connection, nil until 2AAC delivered one and after a disconnect
    private var challenge: Data?

    /// family used for decryption; changed by device information or by a successful fallback
    private var activeFamily: ICanI6KeyFamily = ICanI6Protocol.keyFamily(serial: nil, softwareVersion: nil).family

    /// false until device information was read once: the model is not known yet
    private var deviceInfoRead = false

    /// last decode results of measurement packets, oldest first
    private var decodeWindow = [Bool]()

    private var logLines = [String]()

    /// per connection summary for the ICAN-CYCLE line
    private enum LiveOutcome: String {
        case none, ok, rejected
    }

    private var cycleChallenge = false

    private var cycleLive = LiveOutcome.none

    private var cycleHistoryRecords = 0

    /// status byte of the latest decoded live packet, ICAN-STATUS-UNUSUAL is written once per change
    private var lastLiveStatus: UInt8?

    /// device information characteristics whose read is outstanding on the current connection
    private var pendingDeviceInfoReads = Set<CBUUID>()

    private var deviceInfoValues = [CBUUID: Data]()

    private var reconnectPolicy = ICanI6ReconnectPolicy()

    private var retryPending = false

    /// invalidates a scheduled retry
    private var retryGeneration = 0

    private var retryBackgroundTask: ICanI6BackgroundTask?

    private var retrieveAttempts = 0

    private var blockedWrites = 0

    private var isReleased = false

    private var lastCentralState: CBManagerState?

    /// central from the latest Core Bluetooth callback
    private weak var lastCentral: CBCentralManager?

    private weak var restoredPeripheral: CBPeripheral?

    /// 2AA7, 2AAC and 2A52 once discovered
    private var subscribedCharacteristics = [CBCharacteristic]()

    private var watchdogGeneration = 0

    /// last decoded measurement packet, or the moment of connection if none yet
    private var watchdogReferenceDate = Date()

    private var resubscribedSinceReference = false

    /// origin of the next / current link, for the LINK-OWNER trace and the pending connect suppression
    private enum LinkOrigin {
        case unknown
        /// retrieveConnected found the peripheral already connected to the system (the official app holds it)
        case official
        /// xDrip's own pending connect
        case xdrip
    }

    private var nextLinkOrigin = LinkOrigin.unknown

    private var currentLinkOrigin = LinkOrigin.unknown

    private var packetOnCurrentLink = false

    // MARK: - test / diagnostics accessors

    private(set) var diagnostics: ICanI6Diagnostics {
        get { withStateLock { diagnosticsStorage } }
        set { withStateLock { diagnosticsStorage = newValue } }
    }

    /// number of retrieveConnected attempts that were actually performed
    var retrieveConnectedAttemptCount: Int {
        withStateLock { retrieveAttempts }
    }

    /// number of write attempts that were blocked
    var blockedWriteCount: Int {
        withStateLock { blockedWrites }
    }

    /// the latest iCan trace lines of this instance, oldest first
    var recentLogLines: [String] {
        withStateLock { logLines }
    }

    // MARK: - Initialization

    init(address: String?, name: String?, bluetoothTransmitterDelegate: BluetoothTransmitterDelegate, cGMTransmitterDelegate: CGMTransmitterDelegate) {

        var newAddressAndName: BluetoothTransmitter.DeviceAddressAndName = .notYetConnected(expectedName: nil)
        if let address = address {
            newAddressAndName = .alreadyConnectedBefore(address: address, name: name)
        }

        self.cgmTransmitterDelegate = cGMTransmitterDelegate

        // 2AAC is registered as write characteristic only because the base needs one: every write path is blocked below
        super.init(
            addressAndName: newAddressAndName,
            CBUUID_Advertisement: nil,
            servicesCBUUIDs: [CBUUID(string: ConstantsICanI6.cgmServiceUUID), CBUUID(string: ConstantsICanI6.deviceInfoServiceUUID)],
            CBUUID_ReceiveCharacteristic: ConstantsICanI6.measurementUUID,
            CBUUID_WriteCharacteristic: ConstantsICanI6.specificOpsUUID,
            bluetoothTransmitterDelegate: bluetoothTransmitterDelegate
        )

        updateDiagnostics {
            $0.statusMessage = Self.officialAppNotConnectedMessage
            $0.keyFamily = activeFamily
            $0.selectedKeyFamily = activeFamily
            $0.keyFamilySource = "default"
        }
    }

    // MARK: - write blocking (the sensor is never written to)

    override func writeDataToPeripheral(data: Data, type: CBCharacteristicWriteType) -> Bool {
        blockWrite(data: data, characteristic: nil)
    }

    override func writeDataToPeripheral(data: Data, characteristicToWriteTo: CBCharacteristic, type: CBCharacteristicWriteType) -> Bool {
        blockWrite(data: data, characteristic: characteristicToWriteTo)
    }

    override func writeDataToPeripheral(data: Data, characteristicToWriteTo: CBCharacteristic, type: CBCharacteristicWriteType, logPayload: Bool) -> Bool {
        blockWrite(data: data, characteristic: characteristicToWriteTo)
    }

    private func blockWrite(data: Data, characteristic: CBCharacteristic?) -> Bool {
        withStateLock { blockedWrites += 1 }
        traceICan("BLOCKED WRITE to \(characteristic?.uuid.uuidString ?? "write characteristic"), \(data.count) bytes, hex = \(Self.hex(data))", type: .error)
        return false
    }

    // MARK: - connection (passive: retrieveConnected only, never a real scan)

    /// an i6 without BLE name would otherwise never be added (the manager requires a name)
    override func fallbackDeviceName() -> String? {
        Self.fallbackName
    }

    /// does not scan. Tries to retrieve the peripheral that the official app holds, with back-off
    override func startScanning() -> BluetoothTransmitter.startScanningResult {
        switch getConnectionStatus() {
        case .connected:
            return .alreadyConnected
        case .connecting:
            return .connecting
        default:
            return attemptRetrieveConnected(trigger: "startScanning")
        }
    }

    /// base reconnects immediately with central.connect, here it goes through the back-off
    override func reconnectAfterDisconnect(_ central: CBCentralManager) {
        withStateLock { lastCentral = central }
        _ = attemptRetrieveConnected(trigger: "didDisconnect")
    }

    /// external connect requests (manager at launch, detail screen) go through the same path
    override func connect() {
        runOnCentralQueue { [weak self] in
            guard let self else { return }
            switch self.getConnectionStatus() {
            case .connected, .connecting:
                return
            default:
                _ = self.attemptRetrieveConnected(trigger: "connect")
            }
        }
    }

    /// the stall timeout never cancels the outstanding pending connect
    override func shouldTimeoutStalledConnectionSetup() -> Bool {
        !withStateLock { reconnectPolicy.pendingConnectOutstanding }
    }

    override func centralManagerDidUpdateState(_ central: CBCentralManager) {
        withStateLock {
            lastCentralState = central.state
            lastCentral = central
            // iOS drops pending connects when Bluetooth is not powered on
            if central.state != .poweredOn { reconnectPolicy.pendingConnectEnded() }
        }

        traceICan("in centralManagerDidUpdateState, new state is \(central.state.toString())")

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.bluetoothTransmitterDelegate?.deviceDidUpdateBluetoothState(state: central.state, bluetoothTransmitter: self)
        }

        guard central.state == .poweredOn else { return }

        if getConnectionStatus() == .connected, let restored = withStateLock({ restoredPeripheral }) {
            // restoration can report a connected peripheral before Bluetooth is powered on: redo setup now
            traceICan("restored peripheral is connected, restarting service discovery")
            restored.delegate = self
            centralManager(central, didConnect: restored)
            return
        }

        if getConnectionStatus() == .connecting || getConnectionStatus() == .connected {
            return
        }

        _ = attemptRetrieveConnected(trigger: "poweredOn")
    }

    override func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        super.centralManager(central, willRestoreState: dict)

        guard let restored = (dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral])?.first,
              deviceAddress == nil || restored.identifier.uuidString == deviceAddress else { return }
        withStateLock {
            restoredPeripheral = restored
            lastCentral = central
        }
    }

    /// base retries central.connect immediately, which could loop. Use the back-off instead
    override func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        cancelConnectionTimer()
        withStateLock {
            lastCentral = central
            reconnectPolicy.pendingConnectEnded()
        }
        traceICan("in didFailToConnect, error = \(error?.localizedDescription ?? "none")", type: .error)
        _ = attemptRetrieveConnected(trigger: "didFailToConnect")
    }

    override func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        let origin: LinkOrigin = withStateLock {
            lastCentral = central
            currentLinkOrigin = nextLinkOrigin
            nextLinkOrigin = .unknown
            packetOnCurrentLink = false
            // clear before super, so the base arms the setup timeout for this connection
            reconnectPolicy.pendingConnectEnded()
            restoredPeripheral = peripheral
            subscribedCharacteristics = []
            // a challenge never carries over to another connection
            challenge = nil
            pendingDeviceInfoReads = []
            deviceInfoValues = [:]
            diagnosticsStorage.statusMessage = Self.connectedWaitingMessage
            return currentLinkOrigin
        }
        traceICan("connected to peripheral name = \(peripheral.name ?? "<unnamed>"), id = \(peripheral.identifier.uuidString)")
        traceICan("LINK-OWNER \(Self.describe(origin))")

        super.centralManager(central, didConnect: peripheral)

        startWatchdog()
    }

    override func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        let suppressed: Bool = withStateLock {
            watchdogGeneration += 1
            subscribedCharacteristics = []
            restoredPeripheral = peripheral
            lastCentral = central
            reconnectPolicy.pendingConnectEnded()
            let suppress = currentLinkOrigin == .xdrip && !packetOnCurrentLink
            if currentLinkOrigin == .xdrip {
                reconnectPolicy.pendingConnectLinkEnded(receivedPacket: packetOnCurrentLink, now: Date())
            }
            currentLinkOrigin = .unknown
            packetOnCurrentLink = false
            return suppress
        }
        traceICan("disconnected, error = \(error?.localizedDescription ?? "none")")
        if suppressed {
            traceICan("link created by xDrip's pending connect ended without data (official app absent?), no pending connect for \(Int(ICanI6ReconnectPolicy.pendingConnectSuppression)) s, retrieveConnected back-off continues")
        }

        handleDisconnect()

        // base calls reconnectAfterDisconnect or startScanning, both are overridden and go through the back-off
        super.centralManager(central, didDisconnectPeripheral: peripheral, error: error)
    }

    /// performs a retrieveConnected attempt if the back-off allows it, otherwise makes sure a retry is scheduled
    private func attemptRetrieveConnected(trigger: String) -> BluetoothTransmitter.startScanningResult {

        let now = Date()

        reconcileStalePendingConnect()

        let (delay, centralState, released): (TimeInterval?, CBManagerState?, Bool) = withStateLock {
            guard !isReleased else { return (nil, lastCentralState, true) }
            let delay = reconnectPolicy.requestAttempt(now: now)
            if delay != nil {
                retrieveAttempts += 1
            }
            return (delay, lastCentralState, false)
        }

        if released { return .other(reason: "released") }

        guard delay != nil else {
            trace("retrieveConnected suppressed by back-off, trigger = %{public}@", log: log, category: ConstantsLog.categoryCGMICanI6, type: .debug, trigger)
            scheduleRetryIfNeeded()
            return result(for: centralState)
        }

        var found = false
        if centralState == .poweredOn {
            logConnectedServicePeripherals()
            // set before the connect is issued: didConnect can arrive before retrieveConnectedPeripheral returns
            let previousOrigin: LinkOrigin = withStateLock {
                let previous = nextLinkOrigin
                nextLinkOrigin = .official
                return previous
            }
            // after the first connection only the stored peripheral is accepted
            found = retrieveConnectedPeripheral(withServiceUUIDs: [cgmServiceCBUUID], allowFallback: deviceAddress == nil)
            if !found {
                withStateLock { if nextLinkOrigin == .official { nextLinkOrigin = previousOrigin } }
            }
        }

        traceICan("retrieveConnected attempt \(retrieveConnectedAttemptCount), trigger = \(trigger), central state = \(centralState?.toString() ?? "not yet known"), found = \(found)")

        if found {
            updateDiagnostics { $0.statusMessage = Self.connectingMessage }
            return .connecting
        }

        updateDiagnostics { $0.statusMessage = Self.officialAppNotConnectedMessage }

        let hasKnownPeripheral = centralState == .poweredOn && systemKnowsStoredPeripheral()
        reconcileStalePendingConnect()
        let recovery: ICanI6ReconnectPolicy.Recovery = withStateLock {
            reconnectPolicy.afterFailedAttempt(hasKnownPeripheral: hasKnownPeripheral, now: now)
        }

        switch recovery {
        case .pendingConnect:
            if issuePendingConnect() {
                return .connecting
            }
            withStateLock { reconnectPolicy.pendingConnectEnded() }
            scheduleRetryIfNeeded()
        case .waitForPendingConnect:
            trace("pending connect already outstanding, trigger = %{public}@", log: log, category: ConstantsLog.categoryCGMICanI6, type: .debug, trigger)
            return .connecting
        case .retryWithBackoff:
            scheduleRetryIfNeeded()
        }
        return result(for: centralState)
    }

    /// triage: every system-connected 181F peripheral (more than one sensor nearby, or none), logging only
    private func logConnectedServicePeripherals() {
        guard let central = withStateLock({ lastCentral }), central.state == .poweredOn else {
            traceICan("181F connected peripherals: central not known")
            return
        }
        let peripherals = central.retrieveConnectedPeripherals(withServices: [cgmServiceCBUUID])
        let list = peripherals.map { "\($0.name ?? "<unnamed>")/\($0.identifier.uuidString)" }.joined(separator: ", ")
        traceICan("181F connected peripherals: count = \(peripherals.count), [\(list)], stored = \(deviceAddress ?? "-")")
    }

    /// true if a peripheral was stored and the system still knows its identifier
    private func systemKnowsStoredPeripheral() -> Bool {
        guard let deviceAddress, let identifier = UUID(uuidString: deviceAddress),
              let central = withStateLock({ lastCentral }), central.state == .poweredOn else { return false }
        return !central.retrievePeripherals(withIdentifiers: [identifier]).isEmpty
    }

    /// leaves exactly one OS-level connect request for the stored peripheral, without stall timeout.
    /// No write and no scan: iOS completes it when the official app re-establishes the shared link.
    /// It is kept even when the official app disconnects, so that xDrip is subscribed before the next challenge
    private func issuePendingConnect() -> Bool {
        switch getConnectionStatus() {
        case .connecting, .connected:
            return true
        case .disconnecting:
            return false
        default:
            traceICan("PENDING CONNECT for stored peripheral \(deviceAddress ?? "-"), no timeout")
            withStateLock { nextLinkOrigin = .xdrip }
            // base connect runs asynchronously on the Core Bluetooth queue, verify afterwards that it was really issued
            super.connect()
            runOnCentralQueue(after: pendingConnectVerificationDelay) { [weak self] in
                self?.verifyPendingConnectIssued()
            }
            return true
        }
    }

    /// if the base could not issue the connect (identifier unknown, no central), clear the flag and fall back to the back-off
    private func verifyPendingConnectIssued() {
        guard withStateLock({ !isReleased && reconnectPolicy.pendingConnectOutstanding }) else { return }
        if reconcileStalePendingConnect() {
            traceICan("PENDING CONNECT was not issued, falling back to back-off retrieveConnected", type: .error)
            scheduleRetryIfNeeded()
        }
    }

    /// clears the pending-connect flag if the peripheral is not actually connecting. Returns true if cleared
    @discardableResult
    private func reconcileStalePendingConnect() -> Bool {
        let status = getConnectionStatus()
        let isConnecting = status == .connecting || status == .connected
        let cleared: Bool = withStateLock { reconnectPolicy.reconcilePendingConnect(peripheralIsConnecting: isConnecting) }
        if cleared {
            traceICan("stale pending connect flag cleared, peripheral state = \(status.map { String(describing: $0.rawValue) } ?? "none")")
        }
        return cleared
    }

    /// own disconnect: xDrip's connect request (pending or not) ends here
    override func disconnect() {
        withStateLock { reconnectPolicy.pendingConnectEnded() }
        super.disconnect()
    }

    private func result(for centralState: CBManagerState?) -> BluetoothTransmitter.startScanningResult {
        switch centralState {
        case .poweredOff:
            return .poweredOff
        case .unauthorized:
            return .unauthorized
        default:
            // "looking for the official app's connection", a retry is scheduled
            return .alreadyScanning
        }
    }

    private func scheduleRetryIfNeeded() {

        // a stale pending-connect flag must never block the retry
        reconcileStalePendingConnect()

        let delay: TimeInterval? = withStateLock {
            guard !retryPending, !isReleased, !reconnectPolicy.pendingConnectOutstanding else { return nil }
            retryPending = true
            return max(0.5, reconnectPolicy.nextAllowedAttempt.timeIntervalSinceNow)
        }

        guard let delay else { return }

        let generation = withStateLock { retryGeneration }

        let backgroundTask: ICanI6BackgroundTask? = UserDefaults.standard.appInForeGround ? nil : ICanI6BackgroundTask()
        backgroundTask?.begin()
        withStateLock {
            retryBackgroundTask?.end()
            retryBackgroundTask = backgroundTask
        }

        traceICan("scheduling retrieveConnected retry in \(String(format: "%.1f", delay)) seconds")

        runOnCentralQueue(after: delay) { [weak self] in
            guard let self else {
                backgroundTask?.end()
                return
            }
            let released: Bool = self.withStateLock {
                guard self.retryGeneration == generation else { return true }
                self.retryPending = false
                if self.retryBackgroundTask === backgroundTask {
                    self.retryBackgroundTask = nil
                }
                return self.isReleased
            }
            defer { backgroundTask?.end() }

            guard !released else { return }

            switch self.getConnectionStatus() {
            case .connected, .connecting:
                return
            default:
                _ = self.attemptRetrieveConnected(trigger: "back-off retry")
            }
        }
    }

    // MARK: - watchdog

    private func startWatchdog() {
        let generation: Int = withStateLock {
            watchdogGeneration += 1
            watchdogReferenceDate = Date()
            resubscribedSinceReference = false
            return watchdogGeneration
        }
        scheduleWatchdogTick(generation: generation)
    }

    private func scheduleWatchdogTick(generation: Int) {
        runOnCentralQueue(after: watchdogTickInterval) { [weak self] in
            self?.watchdogTick(generation: generation)
        }
    }

    private func watchdogTick(generation: Int) {

        let (action, characteristics, elapsed): (ICanI6Watchdog.Action?, [CBCharacteristic], TimeInterval) = withStateLock {
            guard !isReleased, watchdogGeneration == generation else { return (nil, [], 0) }
            let elapsed = Date().timeIntervalSince(watchdogReferenceDate)
            let action = ICanI6Watchdog.action(secondsWithoutPacket: elapsed, alreadyResubscribed: resubscribedSinceReference)
            if action == .resubscribe { resubscribedSinceReference = true }
            if action == .release { watchdogGeneration += 1 }
            return (action, subscribedCharacteristics, elapsed)
        }

        guard let action else { return }

        guard getConnectionStatus() == .connected else { return }

        switch action {

        case .none:
            break

        case .resubscribe:
            if characteristics.isEmpty {
                traceICan("watchdog: no valid packet for \(Int(elapsed)) seconds, but no subscribed characteristic is discovered, nothing to re-subscribe", type: .error)
            } else {
                traceICan("watchdog: no valid packet for \(Int(elapsed)) seconds, re-subscribing to \(characteristics.map { $0.uuid.uuidString }.joined(separator: ", "))", type: .error)
                updateDiagnostics { $0.statusMessage = Self.resubscribedMessage }
                for characteristic in characteristics {
                    setNotifyValue(false, for: characteristic)
                    setNotifyValue(true, for: characteristic)
                }
            }

        case .release:
            traceICan("watchdog: no valid packet for \(Int(elapsed)) seconds, releasing own connection and retrieving again", type: .error)
            updateDiagnostics { $0.statusMessage = Self.releasedMessage }
            // base disconnect unsubscribes 2AA7 first, then cancels only xDrip's own connection request.
            // didDisconnect then goes through reconnectAfterDisconnect, i.e. the back-off retrieve
            disconnect()
            return

        }

        scheduleWatchdogTick(generation: generation)
    }

    // MARK: - discovery, subscriptions and reads

    override func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {

        // base subscribes 2AA7 (the receive characteristic) with setNotifyValue(true)
        super.peripheral(peripheral, didDiscoverCharacteristicsFor: service, error: error)

        guard let characteristics = service.characteristics else { return }

        var toSubscribe = [CBCharacteristic]()
        var toRead = [CBCharacteristic]()

        for characteristic in characteristics {
            traceICan("discovered characteristic \(characteristic.uuid.uuidString) in service \(service.uuid.uuidString), properties = \(Self.describe(characteristic.properties))")
            switch characteristic.uuid {
            case measurementCBUUID:
                withStateLock { subscribedCharacteristics.append(characteristic) }
            case opsCBUUID, racpCBUUID:
                withStateLock { subscribedCharacteristics.append(characteristic) }
                toSubscribe.append(characteristic)
            case statusCBUUID, sessionStartCBUUID:
                toRead.append(characteristic)
            case modelCBUUID, serialCBUUID, softwareCBUUID:
                withStateLock { _ = pendingDeviceInfoReads.insert(characteristic.uuid) }
                toRead.append(characteristic)
            default:
                break
            }
        }

        // CCCD only: the challenge arrives on 2AAC, so subscribe before reading
        for characteristic in toSubscribe {
            setNotifyValue(true, for: characteristic)
        }
        for characteristic in toRead {
            readValueForCharacteristic(for: characteristic)
        }
    }

    override func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        super.peripheral(peripheral, didUpdateNotificationStateFor: characteristic, error: error)

        guard [measurementCBUUID, opsCBUUID, racpCBUUID].contains(characteristic.uuid) else { return }
        traceICan("\(characteristic.uuid.uuidString) notifications enabled = \(characteristic.isNotifying), error = \(error?.localizedDescription ?? "none")")
    }

    override func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        super.peripheral(peripheral, didUpdateValueFor: characteristic, error: error)

        let uuid = characteristic.uuid

        if [modelCBUUID, serialCBUUID, softwareCBUUID].contains(uuid) {
            // a failed read counts as an empty value, so device information is still completed
            deviceInfoValueRead(uuid: uuid, value: error == nil ? characteristic.value : nil)
            return
        }

        guard error == nil, let value = characteristic.value else { return }

        let now = Date()

        switch uuid {
        case measurementCBUUID:
            handleMeasurement(value, now: now)
        case opsCBUUID:
            handleOpsIndication(value, now: now)
        case racpCBUUID:
            traceICan("ICAN-RACP raw=\(Self.hex(value))")
        case statusCBUUID:
            handleStatus(value, now: now)
        case sessionStartCBUUID:
            // the session start written by the app is not reliable, it is never used for timing
            traceICan("ICAN-SESSION-START raw=\(Self.hex(value))")
        default:
            traceICan("value for characteristic \(uuid.uuidString), raw=\(Self.hex(value))")
        }
    }

    /// collects the device information reads of one connection, handleDeviceInfo runs once all have answered
    private func deviceInfoValueRead(uuid: CBUUID, value: Data?) {
        let complete: (model: Data?, serial: Data?, software: Data?)? = withStateLock {
            guard pendingDeviceInfoReads.remove(uuid) != nil else { return nil }
            if let value { deviceInfoValues[uuid] = value }
            guard pendingDeviceInfoReads.isEmpty else { return nil }
            return (deviceInfoValues[modelCBUUID], deviceInfoValues[serialCBUUID], deviceInfoValues[softwareCBUUID])
        }
        guard let complete else { return }
        handleDeviceInfo(model: Self.string(complete.model), serialBytes: complete.serial, software: Self.string(complete.software))
    }

    // MARK: - device information

    /// model, serial and software revision of the connected sensor. Called once per connection, internal for tests
    func handleDeviceInfo(model: String?, serialBytes: Data?, software: String?) {

        let model = Self.nonEmpty(model)
        let software = Self.nonEmpty(software)
        let sensorID: String? = serialBytes.flatMap { $0.isEmpty ? nil : ICanI6Protocol.sensorID(serialBytes: $0) }
        // the key family selector needs the serial as text; a non printable serial falls back to the software revision
        let serialText: String? = serialBytes.flatMap { bytes in
            guard bytes.allSatisfy({ $0 >= 0x20 && $0 <= 0x7E }) else { return nil }
            return Self.nonEmpty(String(data: bytes, encoding: .ascii))
        }

        let supported = ICanI6Protocol.isI6(model: model, serial: serialText, software: software)
        let selected = ICanI6Protocol.keyFamily(serial: serialText, softwareVersion: software)

        let defaults = UserDefaults.standard
        let previousSensorID = defaults.icanI6ActiveSensorID
        let sensorChanged = sensorID != nil && sensorID != previousSensorID

        let (family, keptFallback, firmwareChanged): (ICanI6KeyFamily, Bool, Bool) = withStateLock {
            deviceInfoRead = true
            // a family proven by a live packet is kept for the same sensor
            let keep = diagnosticsStorage.usingFallbackFamily && !sensorChanged
            if !keep {
                activeFamily = selected.family
            }
            let firmwareChanged = software != nil && diagnosticsStorage.softwareVersion != software
            // evaluated before the model changes, the unsupported-model text contains the model
            let showsStreamStatus = [Self.receivingMessage, Self.waitingForDeviceInfoMessage,
                                     Self.unsupportedModelMessage(model: diagnosticsStorage.model)].contains(diagnosticsStorage.statusMessage)
            diagnosticsStorage.model = model
            diagnosticsStorage.serial = sensorID
            diagnosticsStorage.softwareVersion = software
            diagnosticsStorage.isSupportedModel = supported
            diagnosticsStorage.keyFamily = activeFamily
            diagnosticsStorage.selectedKeyFamily = selected.family
            diagnosticsStorage.keyFamilySource = selected.source
            // packets may have arrived before device information: the status now knows the model
            if showsStreamStatus {
                diagnosticsStorage.statusMessage = receivingStatusLocked()
            }
            return (activeFamily, keep && activeFamily != selected.family, firmwareChanged)
        }

        traceICan("ICAN-DEVICE model=\(model ?? "-") serial=\(sensorID ?? "-") software=\(software ?? "-") supported=\(supported ? "yes" : "no")")
        traceICan("ICAN-KEYFAMILY family=\(family.rawValue) source=\(selected.source)\(keptFallback ? " fallback=kept selected=\(selected.family.rawValue)" : "")")
        if !supported {
            traceICan("ICAN-UNSUPPORTED-MODEL model=\(model ?? "-") serial=\(sensorID ?? "-") software=\(software ?? "-"), no glucose is stored", type: .error)
        }

        if firmwareChanged, let software {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.cGMICanI6TransmitterDelegate?.received(firmware: software, from: self)
            }
        }

        guard sensorChanged, let sensorID else { return }

        if let previousSensorID {
            traceICan("ICAN-SENSOR-CHANGED previous=\(previousSensorID) new=\(sensorID), session state is reset")
            saveSessionState(ICanI6SessionState())
            updateDiagnostics {
                $0.sessionStart = nil
                $0.lastSeq = nil
                $0.lastRawField = nil
            }
            DispatchQueue.main.async { [weak self] in
                // revoke first: nothing triggered by the new sensor may see an old verification
                UserDefaults.standard.setICanI6Verified(false, sensorID: nil, reason: "sensor-mismatch")
                // no start date: the coordinator stops the old sensor and starts the new one from the
                // anchor-derived sensorAge delivered with the first reading of the new session
                self?.cgmTransmitterDelegate?.newSensorDetected(sensorStartDate: nil)
            }
        }

        // written immediately: a second device information read must not see the old ID again
        defaults.icanI6ActiveSensorID = sensorID
    }

    // MARK: - packet handling

    /// processes one 2AAC indication. Called by didUpdateValueFor, internal for tests
    func handleOpsIndication(_ data: Data, now: Date) {
        if let newChallenge = ICanI6Protocol.challenge(from: data) {
            // xDrip holds the link, so there is no disconnect between official cycles: a new challenge ends the previous cycle
            let previousCycle: CycleSummary? = withStateLock {
                let summary = currentCycleSummaryLocked()
                let hadCycle = summary.challenge || summary.live != .none || summary.historyRecords > 0
                resetCycleLocked()
                challenge = newChallenge
                cycleChallenge = true
                diagnosticsStorage.lastChallengeDate = now
                return hadCycle ? summary : nil
            }
            if let previousCycle {
                closeCycle(previousCycle, end: "challenge")
            }
            traceICan("ICAN-CHALLENGE raw=\(Self.hex(data))")
            return
        }
        let bytes = Array(data)
        if bytes.count >= 3, bytes[0] == 0x1C, bytes[1] == 0xF4, bytes[2] == 0x02 {
            // the official app's authentication failed: no challenge, no values for this connection
            traceICan("ICAN-AUTH-REJECTED raw=\(Self.hex(data))", type: .error)
            return
        }
        traceICan("ICAN-OPS raw=\(Self.hex(data))")
    }

    /// processes one 2AA7 notification (live or SN history). Called by didUpdateValueFor, internal for tests
    func handleMeasurement(_ data: Data, now: Date) {

        traceICan("2AA7 raw=\(Self.hex(data))")
        logAnomalies(data)

        let (currentChallenge, family): (Data?, ICanI6KeyFamily) = withStateLock { (challenge, activeFamily) }

        var packet = ICanI6Protocol.parseMeasurement(data, challenge: currentChallenge, family: family)

        // the selected family may be wrong: only a live packet, whose checks are strict, may switch the family
        if case .rejected("DECRYPT", _) = packet {
            let alternative = ICanI6Protocol.parseMeasurement(data, challenge: currentChallenge, family: family.other)
            if case .live = alternative {
                packet = alternative
                withStateLock {
                    activeFamily = family.other
                    diagnosticsStorage.keyFamily = family.other
                }
                traceICan("ICAN-KEYFAMILY-FALLBACK from=\(family.rawValue) to=\(family.other.rawValue)", type: .error)
            }
        }

        traceICan(ICanI6Protocol.logLine(packet))

        let isLiveFrame = data.count == 19 && !(data[data.startIndex] == 0x53 && data[data.startIndex + 1] == 0x4E)

        var decoded = false
        var unusualStatus: UInt8?
        switch packet {
        case .live, .history, .historyOriginal:
            decoded = true
        case .rejected, .unknown:
            decoded = false
        }

        withStateLock {
            decodeWindow.append(decoded)
            if decodeWindow.count > Self.decodeWindowSize {
                decodeWindow.removeFirst(decodeWindow.count - Self.decodeWindowSize)
            }
            diagnosticsStorage.decodeOK = decodeWindow.filter { $0 }.count
            diagnosticsStorage.decodeTotal = decodeWindow.count

            switch packet {
            case let .live(seq, rawField, status):
                if status != Self.normalLiveStatus && status != lastLiveStatus {
                    unusualStatus = status
                }
                lastLiveStatus = status
                cycleLive = .ok
                diagnosticsStorage.lastSeq = seq
                diagnosticsStorage.lastRawField = rawField
            case let .history(_, rawFields):
                cycleHistoryRecords += rawFields.count
            case .rejected, .unknown:
                if isLiveFrame && cycleLive != .ok { cycleLive = .rejected }
            case .historyOriginal:
                break
            }
        }

        if let unusualStatus, case let .live(seq, _, _) = packet {
            traceICan("ICAN-STATUS-UNUSUAL status=0x\(String(format: "%02X", unusualStatus)) seq=\(seq)")
        }

        switch packet {
        case .live, .history:
            markValidPacket(now: now)
            processSession(packet: packet, now: now) { state in
                ICanI6Session.process(packet, state: &state, receivedAt: now)
            }
        case .historyOriginal, .rejected, .unknown:
            break
        }
    }

    /// processes one 2AA9 read (minutes since sensor start). Called by didUpdateValueFor, internal for tests
    func handleStatus(_ data: Data, now: Date) {
        guard let minutes = ICanI6Protocol.statusMinutes(data) else {
            traceICan("ICAN-STATUS-INVALID raw=\(Self.hex(data))", type: .error)
            return
        }
        traceICan("2AA9 raw=\(Self.hex(data)) minutes=\(minutes)")
        processSession(packet: nil, now: now) { state in
            ICanI6Session.applyStatus(minutes: minutes, state: &state, readAt: now)
        }
    }

    /// end of a connection: the challenge is dropped, held history is released, the cycle summary is written.
    /// Called by didDisconnectPeripheral, internal for tests
    func handleDisconnect() {
        let summary: CycleSummary = withStateLock {
            let summary = currentCycleSummaryLocked()
            challenge = nil
            resetCycleLocked()
            pendingDeviceInfoReads = []
            deviceInfoValues = [:]
            return summary
        }
        closeCycle(summary, end: "disconnect")
    }

    private struct CycleSummary {
        let challenge: Bool
        let live: LiveOutcome
        let historyRecords: Int
    }

    /// to be called with stateLock held
    private func currentCycleSummaryLocked() -> CycleSummary {
        CycleSummary(challenge: cycleChallenge, live: cycleLive, historyRecords: cycleHistoryRecords)
    }

    /// to be called with stateLock held
    private func resetCycleLocked() {
        cycleChallenge = false
        cycleLive = .none
        cycleHistoryRecords = 0
    }

    /// end of an official cycle (disconnect or next challenge): history held without anchor is dropped, the summary is written
    private func closeCycle(_ summary: CycleSummary, end: String) {
        let previousState = loadSessionState()
        var state = previousState
        for line in ICanI6Session.connectionClosed(state: &state) {
            traceICan(line)
        }
        if state != previousState {
            saveSessionState(state)
        }

        traceICan("ICAN-CYCLE challenge=\(summary.challenge ? "yes" : "no") live=\(summary.live.rawValue) history=\(summary.historyRecords) end=\(end)")
    }

    /// status of a stream that delivers packets: only "receiving" when the readings are actually stored. To be called with stateLock held
    private func receivingStatusLocked() -> String {
        guard deviceInfoRead else { return Self.waitingForDeviceInfoMessage }
        return diagnosticsStorage.isSupportedModel ? Self.receivingMessage : Self.unsupportedModelMessage(model: diagnosticsStorage.model)
    }

    /// a decoded measurement packet proves that the stream is alive: feed the watchdog and reset the back-off
    private func markValidPacket(now: Date) {
        withStateLock {
            diagnosticsStorage.lastPacketDate = now
            diagnosticsStorage.statusMessage = receivingStatusLocked()
            watchdogReferenceDate = Date()
            resubscribedSinceReference = false
            reconnectPolicy.reset()
            packetOnCurrentLink = true
        }
    }

    /// the parser accepts these frames, the anomalies are only traced
    private func logAnomalies(_ data: Data) {
        let bytes = Array(data)
        if bytes.count >= 3, bytes[0] == 0x53, bytes[1] == 0x4E {
            if Int(bytes[2]) != bytes.count - 3 {
                traceICan("ICAN-PKT-ANOMALY type=history len=\(bytes[2]) expected=\(bytes.count - 3) raw=\(Self.hex(data))")
            }
        } else if bytes.count == 19, bytes[2] != 0x02 {
            traceICan("ICAN-PKT-ANOMALY type=live b2=0x\(String(format: "%02X", bytes[2])) raw=\(Self.hex(data))")
        }
    }

    // MARK: - session and delivery

    private enum ModelState {
        /// device information not read yet
        case unknown
        case supported
        case unsupported(String)
    }

    /// runs one session step, persists the state only when it changed, and delivers readings
    private func processSession(packet: ICanI6Packet?, now: Date, _ step: (inout ICanI6SessionState) -> ICanI6SessionResult) {

        let previousState = loadSessionState()
        var state = previousState
        let result = step(&state)

        for line in result.log {
            traceICan(line)
        }

        // seenSeqs can hold thousands of entries: only encode when something changed
        if state != previousState {
            saveSessionState(state)
        }

        let sessionStart = ICanI6Session.sensorStart(state)
        let modelState: ModelState = withStateLock {
            diagnosticsStorage.sessionStart = sessionStart
            guard deviceInfoRead else { return .unknown }
            return diagnosticsStorage.isSupportedModel ? .supported : .unsupported(diagnosticsStorage.model ?? "-")
        }

        let readings = result.readings
        let newSessionStart = result.newSessionStart

        guard !readings.isEmpty || newSessionStart != nil else { return }

        let rawFields = Self.rawFieldsBySeq(packet: packet, pendingHistory: previousState.pendingHistory)

        // newest first, as expected by CGMTransmitterDelegate. glucoseLevelRaw is mg/dL, NoCalibrator is used
        let newestFirst = readings.sorted { $0.timeStamp > $1.timeStamp }
        var glucoseData = newestFirst.map { GlucoseData(timeStamp: $0.timeStamp, glucoseLevelRaw: $0.mgDl) }

        let sensorAge: TimeInterval? = sessionStart.map { start in
            max(0, (glucoseData.first?.timeStamp ?? now).timeIntervalSince(start))
        }

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }

            if let newSessionStart {
                self.traceICan("new sensor session detected, start = \(newSessionStart.description(with: .current))")
                // revoke first: nothing triggered by the new sensor may see an old verification
                UserDefaults.standard.setICanI6Verified(false, sensorID: nil, reason: "new-sensor")
                self.cgmTransmitterDelegate?.newSensorDetected(sensorStartDate: newSessionStart)
            }

            guard !glucoseData.isEmpty else { return }

            switch modelState {
            case .unknown:
                // these sequence numbers are marked seen in the session state and are not delivered later
                self.traceICan("ICAN-MODEL-UNKNOWN device information not read yet, \(glucoseData.count) reading(s) not delivered, seqs=\(newestFirst.map { String($0.seq) }.joined(separator: ","))", type: .error)
                return
            case .unsupported(let model):
                self.traceICan("ICAN-UNSUPPORTED-MODEL model=\(model), \(glucoseData.count) reading(s) not delivered", type: .error)
                return
            case .supported:
                break
            }

            let verified = UserDefaults.standard.icanI6ExportVerified
            for reading in newestFirst {
                let rawField = rawFields[reading.seq].map(String.init) ?? "?"
                self.traceICan("ICAN-RDG;\(reading.seq);\(rawField);\(reading.rawMmol);\(reading.mgDl);\(reading.clamped);\(reading.fromHistory);\(verified)")
            }

            self.cgmTransmitterDelegate?.cgmTransmitterInfoReceived(glucoseData: &glucoseData, transmitterBatteryInfo: nil, sensorAge: sensorAge)
        }
    }

    /// raw fields of the packet and of the history held before it, for the ICAN-RDG trace
    private static func rawFieldsBySeq(packet: ICanI6Packet?, pendingHistory: [ICanI6PendingHistory]) -> [Int: Int] {
        var fields = [Int: Int]()
        func add(baseSeq: Int, rawFields: [Int]) {
            for (i, field) in rawFields.enumerated() { fields[baseSeq + 3 * i] = field }
        }
        for held in pendingHistory { add(baseSeq: held.baseSeq, rawFields: held.rawFields) }
        switch packet {
        case let .live(seq, rawField, _)?:
            fields[seq] = rawField
        case let .history(baseSeq, rawFields)?:
            add(baseSeq: baseSeq, rawFields: rawFields)
        default:
            break
        }
        return fields
    }

    // MARK: - session state persistence

    /// decoded on every session step, so that several instances (temporary scan transmitter, restart) share the state
    private func loadSessionState() -> ICanI6SessionState {
        guard let stored = UserDefaults.standard.object(forKey: DefaultsKey.sessionState) else {
            return ICanI6SessionState()
        }
        guard let data = stored as? Data else {
            traceICan("session state is not data, starting from a fresh state", type: .error)
            return ICanI6SessionState()
        }
        do {
            return try JSONDecoder().decode(ICanI6SessionState.self, from: data)
        } catch {
            traceICan("session state could not be decoded (\(error.localizedDescription)), starting from a fresh state", type: .error)
            return ICanI6SessionState()
        }
    }

    private func saveSessionState(_ state: ICanI6SessionState) {
        do {
            UserDefaults.standard.set(try JSONEncoder().encode(state), forKey: DefaultsKey.sessionState)
        } catch {
            traceICan("session state could not be encoded: \(error.localizedDescription)", type: .error)
        }
    }

    // MARK: - release

    override func prepareForRelease() {
        let characteristics: [CBCharacteristic] = withStateLock {
            isReleased = true
            watchdogGeneration += 1
            retryGeneration += 1
            reconnectPolicy.pendingConnectEnded()
            retryBackgroundTask?.end()
            retryBackgroundTask = nil
            let characteristics = subscribedCharacteristics
            subscribedCharacteristics = []
            return characteristics
        }

        // release the subscriptions before the base clears the delegates (both run in order on the Core Bluetooth queue)
        if !characteristics.isEmpty, getConnectionStatus() == .connected {
            traceICan("in prepareForRelease, unsubscribing \(characteristics.map { $0.uuid.uuidString }.joined(separator: ", "))")
            for characteristic in characteristics {
                setNotifyValue(false, for: characteristic)
            }
        }

        super.prepareForRelease()
    }

    // MARK: - helpers

    @discardableResult
    private func withStateLock<T>(_ block: () -> T) -> T {
        stateLock.lock()
        defer { stateLock.unlock() }
        return block()
    }

    private func updateDiagnostics(_ block: (inout ICanI6Diagnostics) -> Void) {
        withStateLock { block(&diagnosticsStorage) }
    }

    /// writes one line to the trace and keeps it in recentLogLines
    private func traceICan(_ line: String, type: OSLogType = .info) {
        trace("%{public}@", log: log, category: ConstantsLog.categoryCGMICanI6, type: type, line)
        withStateLock {
            logLines.append(line)
            if logLines.count > Self.recentLogLineLimit {
                logLines.removeFirst(logLines.count - Self.recentLogLineLimit)
            }
        }
    }

    private static func hex(_ data: Data) -> String {
        data.map { String(format: "%02X", $0) }.joined()
    }

    /// Device Information strings may be padded with spaces or NUL bytes
    private static func string(_ data: Data?) -> String? {
        guard let data else { return nil }
        return nonEmpty(String(data: data, encoding: .utf8))
    }

    private static func nonEmpty(_ string: String?) -> String? {
        guard let trimmed = string?.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\0"))),
              !trimmed.isEmpty else { return nil }
        return trimmed
    }

    private static func describe(_ origin: LinkOrigin) -> String {
        switch origin {
        case .official: return "official (peripheral was already system-connected)"
        case .xdrip: return "xdrip (own pending connect)"
        case .unknown: return "unknown (restored or external connect)"
        }
    }

    private static func describe(_ properties: CBCharacteristicProperties) -> String {
        var names = [String]()
        if properties.contains(.broadcast) { names.append("broadcast") }
        if properties.contains(.read) { names.append("read") }
        if properties.contains(.writeWithoutResponse) { names.append("writeWithoutResponse") }
        if properties.contains(.write) { names.append("write") }
        if properties.contains(.notify) { names.append("notify") }
        if properties.contains(.indicate) { names.append("indicate") }
        if properties.contains(.authenticatedSignedWrites) { names.append("authenticatedSignedWrites") }
        if properties.contains(.extendedProperties) { names.append("extendedProperties") }
        return names.isEmpty ? "none" : names.joined(separator: ",")
    }

    // MARK: - CGMTransmitter

    func cgmTransmitterType() -> CGMTransmitterType {
        return .icanI6
    }

    func maxSensorAgeInDays() -> Double? {
        return ConstantsICanI6.sensorLifeDays
    }

    func sensorWarmupDurationInMinutes() -> Double? {
        return ConstantsICanI6.displayedWarmupMinutes
    }

    func getCBUUID_Service() -> String { return ConstantsICanI6.cgmServiceUUID }

    func getCBUUID_Receive() -> String { return ConstantsICanI6.measurementUUID }

    /// the official app owns the sensor lifecycle, the start is inferred from the sequence numbers
    func needsSensorStartTime() -> Bool { return false }

    /// mmol/L computed by the sensor, not calibrated (NoCalibrator)
    func isWebOOPEnabled() -> Bool { return false }

    func isNonFixedSlopeEnabled() -> Bool { return false }

}
