import XCTest
@testable import xdrip

/// App-wide wiring of the passive iCan i6 co-listener: manager, add flow, warning, diagnostics and Loop interval.
final class ICanI6WiringTests: XCTestCase {

    private final class CGMDelegateStub: CGMTransmitterDelegate {
        func newSensorDetected(sensorStartDate: Date?) {}
        func sensorStopDetected() {}
        func sensorNotDetected() {}
        func cgmTransmitterInfoReceived(glucoseData: inout [GlucoseData], transmitterBatteryInfo: TransmitterBatteryInfo?, sensorAge: TimeInterval?) {}
        func errorOccurred(xDripError: XdripError) {}
    }

    /// the manager holds its CGM delegate weakly
    private let cgmDelegate = CGMDelegateStub()

    private func makeManager(_ coreDataManager: CoreDataManager) -> BluetoothPeripheralManager {
        BluetoothPeripheralManager(
            coreDataManager: coreDataManager,
            cgmTransmitterDelegate: cgmDelegate,
            messageHandler: { _, _ in },
            heartBeatFunction: nil,
            cgmTransmitterInfoChanged: {}
        )
    }

    private func makeDefaults() throws -> (UserDefaults, String) {
        let suite = "ICanI6WiringTests." + UUID().uuidString
        return (try XCTUnwrap(UserDefaults(suiteName: suite)), suite)
    }

    func testAddFlowCreatesThePassiveICanTransmitter() {
        let manager = makeManager(CoreDataManager(inMemoryModelName: ConstantsCoreData.modelName))

        let transmitter = manager.createNewTransmitter(type: .ICanI6Type, transmitterId: nil, dexcomG6BluetoothSlot: .defaultSlot, bluetoothTransmitterDelegate: nil)
        defer { transmitter.prepareForRelease() }

        XCTAssertTrue(transmitter is CGMICanI6Transmitter)
        XCTAssertEqual(manager.getTransmitterType(for: transmitter), .ICanI6Type)
    }

    func testFirmwareIsSavedOnTheCoreDataObject() throws {
        let coreDataManager = CoreDataManager(inMemoryModelName: ConstantsCoreData.modelName)
        let i6 = ICanI6(address: "test-i6", name: "iCan", alias: nil, nsManagedObjectContext: coreDataManager.mainManagedObjectContext)
        // disabled, so loading it does not select it as the app's CGM source
        i6.blePeripheral.shouldconnect = false
        coreDataManager.saveChanges()

        let manager = makeManager(coreDataManager)
        let transmitter = try XCTUnwrap(manager.getBluetoothTransmitter(for: i6, createANewOneIfNecesssary: true) as? CGMICanI6Transmitter)
        defer { transmitter.prepareForRelease() }

        manager.received(firmware: "1.2.3", from: transmitter)

        XCTAssertEqual(i6.firmware, "1.2.3")
    }

    func testRemovingTheDeviceTurnsTheVerificationOff() {
        let coreDataManager = CoreDataManager(inMemoryModelName: ConstantsCoreData.modelName)
        let i6 = ICanI6(address: "test-i6-remove", name: "iCan", alias: nil, nsManagedObjectContext: coreDataManager.mainManagedObjectContext)
        i6.blePeripheral.shouldconnect = false
        coreDataManager.saveChanges()
        let manager = makeManager(coreDataManager)

        let wasVerified = UserDefaults.standard.icanI6ExportVerified
        let previousSensorID = UserDefaults.standard.icanI6VerifiedSensorID
        defer { UserDefaults.standard.setICanI6Verified(wasVerified, sensorID: previousSensorID, reason: "test-restore") }
        UserDefaults.standard.setICanI6Verified(true, sensorID: "SN-REMOVE", reason: "test")
        XCTAssertTrue(UserDefaults.standard.icanI6ExportVerified)

        manager.deleteBluetoothPeripheral(bluetoothPeripheral: i6)

        XCTAssertFalse(UserDefaults.standard.icanI6ExportVerified)
        XCTAssertNil(UserDefaults.standard.icanI6VerifiedSensorID)
    }

    func testAddFlowKeepsWaitingForTheOfficialAppConnection() {
        for result: BluetoothTransmitter.startScanningResult in [.alreadyScanning, .connecting] {
            XCTAssertTrue(BluetoothPeripheralDetailState.keepsWaitingForNewPeripheral(type: .ICanI6Type, scanningResult: result))
        }
        XCTAssertFalse(BluetoothPeripheralDetailState.keepsWaitingForNewPeripheral(type: .ICanI6Type, scanningResult: .poweredOff))
    }

    func testAddFlowFooterAsksToOpenTheOfficialApp() {
        XCTAssertEqual(
            BluetoothPeripheralDetailState.icanI6AddFlowFooter(type: .ICanI6Type, hasPeripheral: false, isWaiting: true),
            "Resmi iCan uygulamasını açın ve sensörün bağlı olduğundan emin olun."
        )
        XCTAssertNil(BluetoothPeripheralDetailState.icanI6AddFlowFooter(type: .ICanI6Type, hasPeripheral: true, isWaiting: false))
        XCTAssertNil(BluetoothPeripheralDetailState.icanI6AddFlowFooter(type: .InstaraG1Type, hasPeripheral: false, isWaiting: true))
        XCTAssertNil(BluetoothPeripheralDetailState.instaraG1AddFlowFooter(type: .ICanI6Type, hasPeripheral: false, isWaiting: true))
    }

    func testExperimentalWarningTextMatchesTheBrief() {
        XCTAssertEqual(
            Texts_BluetoothPeripheralView.icanI6ExperimentalWarning,
            "iCan i6 desteği deneyseldir. xDrip resmi iCan uygulamasının bağlantısını dinler; resmi uygulama telefonda kurulu ve sensöre bağlı kalmalıdır. Değerleri resmi uygulamayla karşılaştırıp doğrulayana kadar Loop, paylaşım ve glikoz alarmları kapalıdır."
        )
    }

    func testExperimentalWarningIsShownOnlyOnce() throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertFalse(defaults.icanI6ExperimentalWarningAcknowledged)
        let notice = try XCTUnwrap(BluetoothPeripheralDetailState.icanI6ExperimentalWarningNotice(type: .ICanI6Type, defaults: defaults))
        XCTAssertEqual(notice.message, Texts_BluetoothPeripheralView.icanI6ExperimentalWarning)
        XCTAssertNil(BluetoothPeripheralDetailState.icanI6ExperimentalWarningNotice(type: .InstaraG1Type, defaults: defaults))
        XCTAssertNil(BluetoothPeripheralDetailState.instaraG1ExperimentalWarningNotice(type: .ICanI6Type, defaults: defaults))

        notice.onAcknowledge?()
        XCTAssertTrue(defaults.icanI6ExperimentalWarningAcknowledged)
        XCTAssertFalse(defaults.instaraG1ExperimentalWarningAcknowledged)
        XCTAssertNil(BluetoothPeripheralDetailState.icanI6ExperimentalWarningNotice(type: .ICanI6Type, defaults: defaults))
    }

    func testDiagnosticsRowsShowTheSessionState() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var diagnostics = ICanI6Diagnostics()
        diagnostics.statusMessage = "Glikoz verisi alınıyor."
        diagnostics.model = "iCan i6"
        diagnostics.isSupportedModel = true
        diagnostics.serial = "SN12345"
        diagnostics.softwareVersion = "1.2.3"
        diagnostics.keyFamily = .new
        // selected OLD, decoding with NEW: fallback
        diagnostics.selectedKeyFamily = .old
        diagnostics.sessionStart = now.addingTimeInterval(-(2 * 86400 + 3 * 3600 + 600))
        diagnostics.lastSeq = 1234
        diagnostics.lastRawField = 0x1000 | 640
        diagnostics.lastChallengeDate = now
        diagnostics.lastPacketDate = now

        let rows = ICanI6DiagnosticsRows.make(diagnostics: diagnostics, now: now)
        func detail(_ id: String) -> String? { rows.first { $0.id == id }?.detail }

        XCTAssertEqual(detail("connection-status"), "Glikoz verisi alınıyor.")
        XCTAssertEqual(detail("model"), "iCan i6 (destekleniyor)")
        XCTAssertEqual(detail("serial"), "SN12345")
        XCTAssertEqual(detail("software"), "1.2.3")
        XCTAssertEqual(detail("key-family"), "NEW (yedek)")
        XCTAssertEqual(detail("sensor-age"), "2 gün 3 sa")
        XCTAssertEqual(detail("warmup"), "Bitti")
        XCTAssertEqual(detail("last-sequence"), "1234")
        XCTAssertEqual(detail("last-raw-value"), "6.40")
        XCTAssertEqual(detail("last-challenge-time"), now.toStringInUserLocale(timeStyle: .medium, dateStyle: .short))
        XCTAssertEqual(detail("last-packet-time"), now.toStringInUserLocale(timeStyle: .medium, dateStyle: .short))
        XCTAssertNil(detail("decode-success"))
    }

    func testDiagnosticsRowsShowWarmupAndUnsupportedModel() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var diagnostics = ICanI6Diagnostics()
        diagnostics.model = "H7 Pro"
        diagnostics.isSupportedModel = false
        diagnostics.sessionStart = now.addingTimeInterval(-10 * 60)

        let rows = ICanI6DiagnosticsRows.make(diagnostics: diagnostics, now: now)
        func detail(_ id: String) -> String? { rows.first { $0.id == id }?.detail }

        XCTAssertEqual(detail("model"), "Desteklenmeyen model: H7 Pro")
        XCTAssertEqual(detail("warmup"), "Isınıyor, kalan ~20 dk")
        XCTAssertEqual(detail("key-family"), nil)
    }

    func testDiagnosticsRowsWithoutDataStayEmpty() {
        let rows = ICanI6DiagnosticsRows.make(diagnostics: ICanI6Diagnostics())

        XCTAssertEqual(rows.count, 13)
        XCTAssertTrue(rows.allSatisfy { $0.detail == nil })
    }

    func testLoopExpectedIntervalIsThreeMinutes() {
        XCTAssertEqual(XDripCGMMetadataBuilder.directExpectedInterval(.icanI6), 180)
        XCTAssertEqual(XDripCGMMetadataBuilder.directExpectedInterval(.icanI6), ConstantsICanI6.loopExpectedIntervalSeconds)
        // the other sources are unchanged
        XCTAssertEqual(XDripCGMMetadataBuilder.directExpectedInterval(.sibionicsGS1), 60)
        XCTAssertEqual(XDripCGMMetadataBuilder.directExpectedInterval(.dexcom), 300)
    }

    @MainActor
    func testICanUsesNoCalibrator() {
        let manager = makeManager(CoreDataManager(inMemoryModelName: ConstantsCoreData.modelName))
        let transmitter = manager.createNewTransmitter(type: .ICanI6Type, transmitterId: nil, dexcomG6BluetoothSlot: .defaultSlot, bluetoothTransmitterDelegate: nil)
        defer { transmitter.prepareForRelease() }

        let cgmTransmitter = transmitter as? CGMTransmitter
        XCTAssertNotNil(cgmTransmitter)
        guard let cgmTransmitter else { return }

        XCTAssertTrue(RootApplicationCoordinator.calibrator(for: cgmTransmitter, log: .default) is NoCalibrator)
    }
}
