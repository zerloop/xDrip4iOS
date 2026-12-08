// Protocol facts from JugglucoNG (https://github.com/Naitskaut/JugglucoNG, docs/ican-cgm-protocol.md and drivers/icanhealth), GPL-3.0. Independent Swift implementation.

import XCTest
import CoreBluetooth
import CommonCrypto
@testable import xdrip

final class CGMICanI6TransmitterTests: XCTestCase {

    private let sessionStateKey = "icanI6.sessionState"

    /// t6 vectors from ICanI6ProtocolTests: OLD family, seq 840, raw field 0x020D (5.25 mmol/L)
    private let t6Ops = "06 F3 01 F1 18 6B D2"
    private let t6Challenge = Data([0xF1, 0x18, 0x6B, 0xD2])
    private let t6Frame = "48 03 02 3B AB 61 F4 F5 B4 2F 9F 48 79 A9 05 C0 A1 26 F9"
    /// SN glucose batch: base 840, records 0x020D, 0x020E; OLD family, t6 challenge
    private let snFrame = "53 4E 14 2A 52 02 64 91 27 B6 F5 23 0B A8 69 09 76 25 07 AD 3A 91 00"

    /// characters 10..<12 = "00": OLD family
    private let oldSerial = "P6A123456700AB"
    /// characters 10..<12 = "05": NEW family
    private let newSerial = "P6A123456705AB"

    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private var bluetoothDelegate: ICanFakeBluetoothTransmitterDelegate!
    private var cgmDelegate: ICanFakeCGMTransmitterDelegate!
    private var transmitter: CGMICanI6Transmitter!

    override func setUp() {
        super.setUp()
        clearDefaults()
        bluetoothDelegate = ICanFakeBluetoothTransmitterDelegate()
        cgmDelegate = ICanFakeCGMTransmitterDelegate()
        transmitter = CGMICanI6Transmitter(address: nil, name: nil, bluetoothTransmitterDelegate: bluetoothDelegate, cGMTransmitterDelegate: cgmDelegate)
    }

    override func tearDown() {
        transmitter.prepareForRelease()
        transmitter = nil
        cgmDelegate = nil
        bluetoothDelegate = nil
        clearDefaults()
        super.tearDown()
    }

    private func clearDefaults() {
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: sessionStateKey)
        defaults.removeObject(forKey: UserDefaults.Key.icanI6ActiveSensorID.rawValue)
        defaults.removeObject(forKey: UserDefaults.Key.icanI6ExportVerified.rawValue)
        defaults.removeObject(forKey: UserDefaults.Key.icanI6VerifiedSensorID.rawValue)
    }

    // MARK: - helpers

    private func hex(_ s: String) -> Data {
        let compact = s.replacingOccurrences(of: " ", with: "")
        var data = Data()
        var index = compact.startIndex
        while index < compact.endIndex {
            let next = compact.index(index, offsetBy: 2)
            data.append(UInt8(compact[index..<next], radix: 16)!)
            index = next
        }
        return data
    }

    /// encrypts a live frame for seq / raw field with the given family and the t6 challenge
    private func liveFrame(seq: Int, rawField: Int, family: ICanI6KeyFamily = .old, status: UInt8 = 0x80) -> Data {
        let plain: [UInt8] = [0x0D, status, UInt8(rawField & 0xFF), UInt8(rawField >> 8), UInt8(seq & 0xFF), UInt8(seq >> 8), 0, 0, 0, 0, 0, 0, 0]
        let key = ICanI6Protocol.key(family)
        let iv = ICanI6Protocol.iv(challenge: t6Challenge)
        var out = [UInt8](repeating: 0, count: 32)
        var outLength = 0
        let status = key.withUnsafeBytes { k in
            iv.withUnsafeBytes { v in
                CCCrypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                        k.baseAddress, key.count, v.baseAddress, plain, plain.count, &out, out.count, &outLength)
            }
        }
        XCTAssertEqual(status, CCCryptorStatus(kCCSuccess))
        XCTAssertEqual(outLength, 16)
        return Data([UInt8(seq & 0xFF), UInt8(seq >> 8), 0x02] + out[0..<16])
    }

    private func deviceInfo(model: String = "iCGM-t6", serial: String? = nil, software: String? = "V1.0") {
        transmitter.handleDeviceInfo(model: model, serialBytes: (serial ?? oldSerial).data(using: .ascii), software: software)
    }

    private func storedState() -> ICanI6SessionState? {
        guard let data = UserDefaults.standard.data(forKey: sessionStateKey) else { return nil }
        return try? JSONDecoder().decode(ICanI6SessionState.self, from: data)
    }

    private func persist(_ state: ICanI6SessionState) {
        UserDefaults.standard.set(try! JSONEncoder().encode(state), forKey: sessionStateKey)
    }

    private func spinMainRunLoop(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    private func logContains(_ text: String) -> Bool {
        transmitter.recentLogLines.contains { $0.contains(text) }
    }

    // MARK: - tests from the brief

    func testWriteIsBlocked() {
        XCTAssertFalse(transmitter.writeDataToPeripheral(data: Data([1]), type: .withoutResponse))
        XCTAssertFalse(transmitter.writeDataToPeripheral(data: Data([1]), type: .withResponse))

        let characteristic = CBMutableCharacteristic(type: CBUUID(string: ConstantsICanI6.specificOpsUUID), properties: [.write], value: nil, permissions: [.writeable])
        XCTAssertFalse(transmitter.writeDataToPeripheral(data: Data([1]), characteristicToWriteTo: characteristic, type: .withResponse))
        XCTAssertFalse(transmitter.writeDataToPeripheral(data: Data([1]), characteristicToWriteTo: characteristic, type: .withoutResponse, logPayload: false))

        XCTAssertEqual(transmitter.blockedWriteCount, 4)
        XCTAssertTrue(logContains("BLOCKED WRITE"))
    }

    func testTypeAndLimits() {
        XCTAssertEqual(transmitter.cgmTransmitterType(), .icanI6)
        XCTAssertEqual(transmitter.maxSensorAgeInDays(), 15)
        XCTAssertEqual(transmitter.sensorWarmupDurationInMinutes(), 30)
        XCTAssertEqual(transmitter.getCBUUID_Service(), "181F")
        XCTAssertEqual(transmitter.getCBUUID_Receive(), "2AA7")
        XCTAssertFalse(transmitter.isWebOOPEnabled())
        XCTAssertFalse(transmitter.isNonFixedSlopeEnabled())
        XCTAssertFalse(transmitter.needsSensorStartTime())
    }

    func testNoConnectedPeripheralSchedulesBackoffNotTightLoop() {
        // the simulator has no system-connected 181F peripheral
        let result = transmitter.startScanning()

        XCTAssertNotEqual(result, .success, "no real scan may be started and no peripheral can be connected")
        XCTAssertFalse(transmitter.isScanning())
        XCTAssertEqual(transmitter.diagnostics.statusMessage, CGMICanI6Transmitter.officialAppNotConnectedMessage)
        XCTAssertEqual(transmitter.retrieveConnectedAttemptCount, 1)

        _ = transmitter.startScanning()
        _ = transmitter.startScanning()
        XCTAssertEqual(transmitter.retrieveConnectedAttemptCount, 1)

        // the scheduled retry does not fire within 1 second (first back-off is 5 s)
        spinMainRunLoop(1.0)
        XCTAssertEqual(transmitter.retrieveConnectedAttemptCount, 1)
        XCTAssertFalse(transmitter.isScanning())
    }

    func testLiveIsDeliveredOnceAfterChallenge() {
        let delivered = expectation(description: "glucose delivered")
        cgmDelegate.onInfoReceived = { delivered.fulfill() }

        deviceInfo(serial: oldSerial)
        transmitter.handleOpsIndication(hex(t6Ops), now: t0)
        transmitter.handleMeasurement(hex(t6Frame), now: t0)
        transmitter.handleMeasurement(hex(t6Frame), now: t0.addingTimeInterval(1))

        wait(for: [delivered], timeout: 2)
        spinMainRunLoop(0.3)

        let all = cgmDelegate.received.flatMap { $0 }
        XCTAssertEqual(all.count, 1)
        XCTAssertEqual(all.first?.timeStamp, t0)
        XCTAssertEqual(all.first?.glucoseLevelRaw ?? 0, 5.25 * ConstantsBloodGlucose.mmollToMgdl, accuracy: 1e-9)

        let diagnostics = transmitter.diagnostics
        XCTAssertEqual(diagnostics.keyFamily, .old)
        XCTAssertEqual(diagnostics.keyFamilySource, "serial")
        XCTAssertFalse(diagnostics.usingFallbackFamily)
        XCTAssertTrue(diagnostics.isSupportedModel)
        XCTAssertEqual(diagnostics.lastSeq, 840)
        XCTAssertEqual(diagnostics.lastRawField, 0x020D)
        XCTAssertEqual(diagnostics.lastChallengeDate, t0)
        XCTAssertEqual(diagnostics.lastPacketDate, t0.addingTimeInterval(1))
        // the repeated seq keeps the anchor of its first receipt
        XCTAssertEqual(diagnostics.sessionStart, t0.addingTimeInterval(-840 * 60))
        XCTAssertEqual(diagnostics.decodeSuccessRecent.ok, 2)
        XCTAssertEqual(diagnostics.decodeSuccessRecent.total, 2)
        XCTAssertEqual(diagnostics.statusMessage, CGMICanI6Transmitter.receivingMessage)
        XCTAssertEqual(storedState()?.lastLiveSeq, 840)
        XCTAssertTrue(logContains("ICAN-RDG;840;525;5.25;"))
        XCTAssertEqual(UserDefaults.standard.icanI6ActiveSensorID, oldSerial)
    }

    func testChallengeIsClearedOnDisconnect() {
        deviceInfo(serial: oldSerial)
        transmitter.handleOpsIndication(hex(t6Ops), now: t0)
        transmitter.handleDisconnect()
        transmitter.handleMeasurement(hex(t6Frame), now: t0.addingTimeInterval(180))
        spinMainRunLoop(0.3)

        XCTAssertTrue(cgmDelegate.received.isEmpty)
        XCTAssertTrue(logContains("NO-CHALLENGE"))
        XCTAssertTrue(logContains("ICAN-CYCLE challenge=yes live=none history=0"))
        XCTAssertEqual(transmitter.diagnostics.decodeSuccessRecent.ok, 0)
        XCTAssertEqual(transmitter.diagnostics.decodeSuccessRecent.total, 1)
        XCTAssertNil(storedState(), "a rejected packet does not create a session")
    }

    func testFallbackFamilyIsUsedAndLogged() {
        let delivered = expectation(description: "glucose delivered")
        cgmDelegate.onInfoReceived = { delivered.fulfill() }

        deviceInfo(serial: newSerial)
        XCTAssertEqual(transmitter.diagnostics.keyFamily, .new)
        transmitter.handleOpsIndication(hex(t6Ops), now: t0)
        transmitter.handleMeasurement(hex(t6Frame), now: t0)

        wait(for: [delivered], timeout: 2)
        XCTAssertEqual(cgmDelegate.received.flatMap { $0 }.count, 1)
        XCTAssertTrue(transmitter.diagnostics.usingFallbackFamily)
        XCTAssertEqual(transmitter.diagnostics.keyFamily, .old)
        XCTAssertTrue(logContains("ICAN-KEYFAMILY-FALLBACK"))

        // the fallback family stays for the same sensor when device information is read again
        deviceInfo(serial: newSerial)
        XCTAssertEqual(transmitter.diagnostics.keyFamily, .old)
        XCTAssertTrue(transmitter.diagnostics.usingFallbackFamily)
    }

    func testUnsupportedModelDeliversNothing() {
        deviceInfo(model: "iCGM-t3", serial: oldSerial)
        transmitter.handleOpsIndication(hex(t6Ops), now: t0)
        transmitter.handleMeasurement(hex(t6Frame), now: t0)
        spinMainRunLoop(0.3)

        XCTAssertFalse(transmitter.diagnostics.isSupportedModel)
        XCTAssertTrue(cgmDelegate.received.isEmpty)
        XCTAssertTrue(logContains("ICAN-UNSUPPORTED-MODEL"))
        XCTAssertEqual(transmitter.diagnostics.statusMessage, String(format: Texts_BluetoothPeripheralView.icanI6StatusUnsupportedModel, "iCGM-t3"))
        XCTAssertEqual(storedState()?.lastLiveSeq, 840, "the packet is still decoded into the session")
    }

    func testSerialChangeRevokesVerificationAndStartsNewSensor() {
        var state = ICanI6SessionState()
        state.anchor = ICanI6Anchor(seq: 900, date: t0)
        state.lastLiveSeq = 900
        persist(state)
        UserDefaults.standard.icanI6ActiveSensorID = oldSerial
        UserDefaults.standard.setICanI6Verified(true, sensorID: oldSerial, reason: "test")
        XCTAssertTrue(UserDefaults.standard.icanI6ExportVerified)

        deviceInfo(serial: newSerial)
        spinMainRunLoop(0.3)

        XCTAssertFalse(UserDefaults.standard.icanI6ExportVerified)
        XCTAssertNil(UserDefaults.standard.icanI6VerifiedSensorID)
        XCTAssertEqual(cgmDelegate.newSensorStartDates.count, 1)
        // no start date: the coordinator starts the sensor from the anchor-derived sensor age of the first reading
        XCTAssertNil(cgmDelegate.newSensorStartDates.first ?? Date())
        XCTAssertEqual(UserDefaults.standard.icanI6ActiveSensorID, newSerial)
        XCTAssertNil(storedState()?.anchor, "the session of the old sensor is reset")

        let delivered = expectation(description: "glucose delivered")
        cgmDelegate.onInfoReceived = { delivered.fulfill() }
        transmitter.handleOpsIndication(hex(t6Ops), now: t0)
        transmitter.handleMeasurement(hex(t6Frame), now: t0)
        wait(for: [delivered], timeout: 2)
        XCTAssertEqual(cgmDelegate.sensorAges.first ?? nil, 840 * 60, "sensor start = receipt - seq minutes")
    }

    func testNewSessionRevokesVerification() {
        var state = ICanI6SessionState()
        state.anchor = ICanI6Anchor(seq: 5000, date: t0.addingTimeInterval(-180))
        state.lastLiveSeq = 5000
        persist(state)
        UserDefaults.standard.icanI6ActiveSensorID = oldSerial
        UserDefaults.standard.setICanI6Verified(true, sensorID: oldSerial, reason: "test")

        deviceInfo(serial: oldSerial)
        transmitter.handleOpsIndication(hex(t6Ops), now: t0)
        transmitter.handleMeasurement(liveFrame(seq: 200, rawField: 600), now: t0)
        transmitter.handleMeasurement(liveFrame(seq: 203, rawField: 610), now: t0.addingTimeInterval(180))
        spinMainRunLoop(0.3)

        XCTAssertEqual(cgmDelegate.newSensorStartDates.count, 1)
        XCTAssertEqual(cgmDelegate.newSensorStartDates.first ?? nil, t0.addingTimeInterval(180 - 203 * 60))
        XCTAssertFalse(UserDefaults.standard.icanI6ExportVerified)
        XCTAssertEqual(storedState()?.lastLiveSeq, 203)
        XCTAssertEqual(cgmDelegate.received.flatMap { $0 }.map(\.glucoseLevelRaw), [6.10 * ConstantsBloodGlucose.mmollToMgdl])
    }

    // MARK: - additional tests

    func testReadingsAreNotDeliveredBeforeDeviceInfo() {
        transmitter.handleOpsIndication(hex(t6Ops), now: t0)
        transmitter.handleMeasurement(hex(t6Frame), now: t0)
        spinMainRunLoop(0.3)

        XCTAssertTrue(cgmDelegate.received.isEmpty)
        XCTAssertFalse(logContains("ICAN-UNSUPPORTED-MODEL"), "the model is not known yet, it is not unsupported")
        XCTAssertTrue(logContains("ICAN-MODEL-UNKNOWN"))
        XCTAssertEqual(storedState()?.anchor, ICanI6Anchor(seq: 840, date: t0), "the session is anchored anyway")
        XCTAssertEqual(transmitter.diagnostics.statusMessage, CGMICanI6Transmitter.waitingForDeviceInfoMessage)

        // device information turns the status into receiving
        deviceInfo(serial: oldSerial)
        XCTAssertEqual(transmitter.diagnostics.statusMessage, CGMICanI6Transmitter.receivingMessage)
    }

    func testStatusAnchorsHeldHistoryWhichIsDelivered() {
        let delivered = expectation(description: "glucose delivered")
        cgmDelegate.onInfoReceived = { delivered.fulfill() }

        deviceInfo(serial: oldSerial)
        transmitter.handleOpsIndication(hex(t6Ops), now: t0)
        transmitter.handleMeasurement(hex(snFrame), now: t0)
        XCTAssertEqual(storedState()?.pendingHistory.count, 1)

        // 2AA9: 843 minutes since sensor start
        transmitter.handleStatus(hex("4B 03 00 00 00 00"), now: t0)

        wait(for: [delivered], timeout: 2)
        let all = cgmDelegate.received.flatMap { $0 }
        XCTAssertEqual(all.map(\.timeStamp), [t0, t0.addingTimeInterval(-180)], "newest first")
        XCTAssertEqual(all.map(\.glucoseLevelRaw), [5.26 * ConstantsBloodGlucose.mmollToMgdl, 5.25 * ConstantsBloodGlucose.mmollToMgdl])
        XCTAssertTrue(logContains("ICAN-RDG;843;526;5.26;"))
        XCTAssertTrue(storedState()?.pendingHistory.isEmpty ?? false)

        transmitter.handleDisconnect()
        XCTAssertTrue(logContains("ICAN-CYCLE challenge=yes live=none history=2"))
    }

    func testOpsRejectionAndRacpAreOnlyLogged() {
        transmitter.handleOpsIndication(hex("1C F4 02 05"), now: t0)
        transmitter.handleOpsIndication(hex("1C F4 01"), now: t0)
        XCTAssertTrue(logContains("ICAN-AUTH-REJECTED raw=1CF40205"))
        XCTAssertTrue(logContains("ICAN-OPS raw=1CF401"))
        XCTAssertNil(transmitter.diagnostics.lastChallengeDate)
    }

    func testAnomaliesAreLoggedWithoutChangingAcceptance() {
        let delivered = expectation(description: "glucose delivered")
        cgmDelegate.onInfoReceived = { delivered.fulfill() }

        deviceInfo(serial: oldSerial)
        transmitter.handleOpsIndication(hex(t6Ops), now: t0)
        var frame = hex(t6Frame)
        frame[2] = 0x03
        transmitter.handleMeasurement(frame, now: t0)

        wait(for: [delivered], timeout: 2)
        XCTAssertTrue(logContains("ICAN-PKT-ANOMALY"))

        var sn = hex(snFrame)
        sn[2] = 0x15
        transmitter.handleMeasurement(sn, now: t0.addingTimeInterval(10))
        XCTAssertTrue(logContains("ICAN-PKT-ANOMALY type=history"))
    }

    func testSoftwareRevisionIsReportedOnceToTheFirmwareDelegate() {
        let firmwareDelegate = ICanFakeFirmwareDelegate()
        transmitter.cGMICanI6TransmitterDelegate = firmwareDelegate

        deviceInfo(software: "V1.0")
        deviceInfo(software: "V1.0")
        spinMainRunLoop(0.2)
        XCTAssertEqual(firmwareDelegate.firmwares, ["V1.0"])

        deviceInfo(software: "V1.1")
        spinMainRunLoop(0.2)
        XCTAssertEqual(firmwareDelegate.firmwares, ["V1.0", "V1.1"])
    }

    func testWatchdogResubscribesAt600AndReleasesAt1200() {
        XCTAssertEqual(ICanI6Watchdog.action(secondsWithoutPacket: 599, alreadyResubscribed: false), .none)
        XCTAssertEqual(ICanI6Watchdog.action(secondsWithoutPacket: 600, alreadyResubscribed: false), .resubscribe)
        XCTAssertEqual(ICanI6Watchdog.action(secondsWithoutPacket: 900, alreadyResubscribed: true), .none)
        XCTAssertEqual(ICanI6Watchdog.action(secondsWithoutPacket: 1200, alreadyResubscribed: true), .release)
    }

    func testReconnectPolicyBacksOffAndKeepsOnePendingConnect() {
        var policy = ICanI6ReconnectPolicy(delays: [5, 10, 15])
        XCTAssertEqual(policy.requestAttempt(now: t0), 5)
        XCTAssertNil(policy.requestAttempt(now: t0.addingTimeInterval(4.9)))
        XCTAssertEqual(policy.requestAttempt(now: t0.addingTimeInterval(5)), 10)

        XCTAssertEqual(policy.afterFailedAttempt(hasKnownPeripheral: true, now: t0), .pendingConnect)
        XCTAssertEqual(policy.afterFailedAttempt(hasKnownPeripheral: true, now: t0), .waitForPendingConnect)
        XCTAssertEqual(policy.afterFailedAttempt(hasKnownPeripheral: false, now: t0), .retryWithBackoff)
    }
    // MARK: - final review fixes

    func testNewChallengeEndsTheCycleWithoutDisconnect() {
        deviceInfo(serial: oldSerial)
        transmitter.handleOpsIndication(hex(t6Ops), now: t0)
        XCTAssertFalse(logContains("ICAN-CYCLE"), "the first challenge has no previous cycle")
        // history before any anchor is held
        transmitter.handleMeasurement(hex(snFrame), now: t0)
        XCTAssertEqual(storedState()?.pendingHistory.count, 1)

        // xDrip holds the link: the next official cycle starts with a new challenge, no disconnect
        transmitter.handleOpsIndication(hex(t6Ops), now: t0.addingTimeInterval(180))
        XCTAssertTrue(logContains("ICAN-CYCLE challenge=yes live=none history=2 end=challenge"))
        XCTAssertTrue(logContains("HISTORY-DROPPED-NO-ANCHOR baseSeq=840"))
        XCTAssertEqual(storedState()?.pendingHistory.count ?? 0, 0)

        transmitter.handleMeasurement(hex(t6Frame), now: t0.addingTimeInterval(181))
        transmitter.handleDisconnect()
        XCTAssertTrue(logContains("ICAN-CYCLE challenge=yes live=ok history=0 end=disconnect"), "counters were reset at the challenge")
    }

    func testUnusualStatusByteIsLoggedOncePerChange() {
        deviceInfo(serial: oldSerial)
        transmitter.handleOpsIndication(hex(t6Ops), now: t0)
        transmitter.handleMeasurement(liveFrame(seq: 840, rawField: 525, status: 0x81), now: t0)
        transmitter.handleMeasurement(liveFrame(seq: 843, rawField: 525, status: 0x81), now: t0.addingTimeInterval(180))
        transmitter.handleMeasurement(liveFrame(seq: 846, rawField: 525, status: 0x80), now: t0.addingTimeInterval(360))
        transmitter.handleMeasurement(liveFrame(seq: 849, rawField: 525, status: 0x81), now: t0.addingTimeInterval(540))
        spinMainRunLoop(0.3)

        let lines = transmitter.recentLogLines.filter { $0.hasPrefix("ICAN-STATUS-UNUSUAL") }
        XCTAssertEqual(lines, ["ICAN-STATUS-UNUSUAL status=0x81 seq=840", "ICAN-STATUS-UNUSUAL status=0x81 seq=849"])
        XCTAssertEqual(cgmDelegate.received.flatMap { $0 }.count, 4, "the status byte does not filter")
    }

    func testFallbackFlagIsDerivedFromTheFamilies() {
        // short serial: the family comes from the software revision
        let serial = "SN1"
        deviceInfo(serial: serial, software: "V1.0.0.00005")
        XCTAssertEqual(transmitter.diagnostics.keyFamily, .new)
        transmitter.handleOpsIndication(hex(t6Ops), now: t0)
        transmitter.handleMeasurement(hex(t6Frame), now: t0)
        XCTAssertEqual(transmitter.diagnostics.keyFamily, .old)
        XCTAssertTrue(transmitter.diagnostics.usingFallbackFamily)

        // same sensor, the selection now agrees with the proven family: no fallback any more
        deviceInfo(serial: serial, software: "V1.0.0.00000")
        XCTAssertEqual(transmitter.diagnostics.keyFamily, .old)
        XCTAssertFalse(transmitter.diagnostics.usingFallbackFamily)
    }
}

// MARK: - fakes

private final class ICanFakeCGMTransmitterDelegate: CGMTransmitterDelegate {
    var received = [[GlucoseData]]()
    var newSensorStartDates = [Date?]()
    var onInfoReceived: (() -> Void)?

    var sensorAges = [TimeInterval?]()

    func newSensorDetected(sensorStartDate: Date?) { newSensorStartDates.append(sensorStartDate) }
    func sensorStopDetected() {}
    func sensorNotDetected() {}
    func cgmTransmitterInfoReceived(glucoseData: inout [GlucoseData], transmitterBatteryInfo: TransmitterBatteryInfo?, sensorAge: TimeInterval?) {
        received.append(glucoseData)
        sensorAges.append(sensorAge)
        onInfoReceived?()
    }
    func errorOccurred(xDripError: XdripError) {}
}

private final class ICanFakeBluetoothTransmitterDelegate: BluetoothTransmitterDelegate {
    func didConnectTo(bluetoothTransmitter: BluetoothTransmitter) {}
    func didDisconnectFrom(bluetoothTransmitter: BluetoothTransmitter) {}
    func deviceDidUpdateBluetoothState(state: CBManagerState, bluetoothTransmitter: BluetoothTransmitter) {}
    func transmitterNeedsPairing(bluetoothTransmitter: BluetoothTransmitter) {}
    func successfullyPaired() {}
    func pairingFailed() {}
    func error(message: String) {}
    func heartBeat() {}
}

private final class ICanFakeFirmwareDelegate: CGMICanI6TransmitterDelegate {
    private(set) var firmwares: [String] = []
    func received(firmware: String, from cGMICanI6Transmitter: CGMICanI6Transmitter) {
        XCTAssertTrue(Thread.isMainThread)
        firmwares.append(firmware)
    }
}
