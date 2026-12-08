import XCTest
@testable import xdrip

/// Safety gates of the iCan i6 verification toggle: nothing is exported, shared with OS-AID or alarmed on
/// glucose values until the user confirmed the values, and the toggle cannot be turned on without the confirmation.
final class ICanI6SafetyGateTests: XCTestCase {

    private let defaults = UserDefaults.standard

    private let touchedKeys = [
        UserDefaults.Key.isMaster.rawValue,
        UserDefaults.Key.transmitterTypeAsString.rawValue,
        UserDefaults.Key.icanI6ExportVerified.rawValue,
        UserDefaults.Key.icanI6VerifiedSensorID.rawValue,
        UserDefaults.Key.icanI6ActiveSensorID.rawValue,
        UserDefaults.Key.timeStampLatestLoopSharedBgReading.rawValue,
        UserDefaults.Key.timeStampLatestNSUploadedBgReadingToNightscout.rawValue,
        UserDefaults.Key.timeStampLatestHealthKitStoreBgReading.rawValue,
        UserDefaults.Key.timeStampLatestDexcomShareUploadedBgReading.rawValue,
        UserDefaults.Key.glucoseExportFloorTimeStamp.rawValue,
        UserDefaults.Key.loopShareType.rawValue,
        UserDefaults.Key.loopDelaySchedule.rawValue,
        UserDefaults.Key.readingsStoredInSharedUserDefaultsAsDictionary.rawValue
    ]
    private var savedValues = [String: Any]()

    private let threeDaysAgo = Date(timeIntervalSinceNow: -3 * 86400)
    private let sensorID = "ICAN-SN-1"

    override func setUp() {
        super.setUp()
        savedValues = [:]
        for key in touchedKeys {
            savedValues[key] = defaults.object(forKey: key)
        }
        defaults.removeObject(forKey: UserDefaults.Key.icanI6ExportVerified.rawValue)
        defaults.removeObject(forKey: UserDefaults.Key.icanI6VerifiedSensorID.rawValue)
        defaults.icanI6ActiveSensorID = sensorID
        defaults.isMaster = true
        defaults.set(CGMTransmitterType.icanI6.rawValue, forKey: UserDefaults.Key.transmitterTypeAsString.rawValue)
    }

    override func tearDown() {
        for key in touchedKeys {
            if let value = savedValues[key] {
                defaults.set(value, forKey: key)
            } else {
                defaults.removeObject(forKey: key)
            }
        }
        super.tearDown()
    }

    private func setAllCursors(_ date: Date) {
        defaults.timeStampLatestLoopSharedBgReading = date
        defaults.timeStampLatestNightscoutUploadedBgReading = date
        defaults.timeStampLatestHealthKitStoreBgReading = date
        defaults.timeStampLatestDexcomShareUploadedBgReading = date
        defaults.removeObject(forKey: UserDefaults.Key.glucoseExportFloorTimeStamp.rawValue)
    }

    // MARK: - gates

    func testExportAndAidBlockedWhenUnverified() {
        XCTAssertFalse(defaults.icanI6ExportVerified)
        XCTAssertFalse(defaults.activeSourceAllowsGlucoseExport)
        XCTAssertEqual(defaults.activeOSAidSharingPolicy, .blocked)
        XCTAssertFalse(defaults.canConfigureOSAidSharing)
    }

    func testExportAndAidAllowedWhenVerified() {
        defaults.setICanI6Verified(true, sensorID: sensorID, reason: "test")
        XCTAssertTrue(defaults.activeSourceAllowsGlucoseExport)
        XCTAssertEqual(defaults.activeOSAidSharingPolicy, .allowed)
        XCTAssertTrue(defaults.canConfigureOSAidSharing)
    }

    func testValueAlarmsBlockedWhenUnverifiedButMissedReadingAllowed() {
        XCTAssertFalse(defaults.activeSourceAllowsGlucoseAlarms)
        for kind in AlertKind.allCases {
            XCTAssertEqual(
                AlertManager.alertIsPermitted(kind, sourceAllowsAlarms: defaults.activeSourceAllowsGlucoseAlarms),
                !AlertManager.glucoseValueAlertKinds.contains(kind),
                "\(kind)"
            )
        }
        XCTAssertTrue(AlertManager.alertIsPermitted(.missedreading, sourceAllowsAlarms: defaults.activeSourceAllowsGlucoseAlarms))
    }

    func testVeryLowAllowedWhenVerified() {
        defaults.setICanI6Verified(true, sensorID: sensorID, reason: "test")
        XCTAssertTrue(defaults.activeSourceAllowsGlucoseAlarms)
        XCTAssertTrue(AlertManager.alertIsPermitted(.verylow, sourceAllowsAlarms: defaults.activeSourceAllowsGlucoseAlarms))
    }

    // MARK: - export cursors

    func testEnablingAdvancesExportCursorsSoBacklogIsNotExported() {
        setAllCursors(threeDaysAgo)
        // a reading stored while the toggle was off
        let backlogReadingTime = Date(timeIntervalSinceNow: -60)
        defaults.setICanI6Verified(true, sensorID: sensorID, reason: "test")
        XCTAssertLessThan(backlogReadingTime, defaults.timeStampLatestNightscoutUploadedBgReading ?? .distantPast)
        XCTAssertLessThan(backlogReadingTime, defaults.timeStampLatestHealthKitStoreBgReading ?? .distantPast)
        XCTAssertLessThan(backlogReadingTime, defaults.timeStampLatestLoopSharedBgReading ?? .distantPast)
        XCTAssertLessThan(backlogReadingTime, defaults.timeStampLatestDexcomShareUploadedBgReading ?? .distantPast)
    }

    func testLeavingUnverifiedICanForOtherSourceAdvancesCursors() {
        setAllCursors(threeDaysAgo)
        let switchTime = Date()
        defaults.cgmTransmitterTypeAsString = CGMTransmitterType.dexcomG7.rawValue
        XCTAssertGreaterThanOrEqual(defaults.timeStampLatestNightscoutUploadedBgReading ?? .distantPast, switchTime)
        XCTAssertGreaterThanOrEqual(defaults.timeStampLatestHealthKitStoreBgReading ?? .distantPast, switchTime)
        XCTAssertGreaterThanOrEqual(defaults.timeStampLatestLoopSharedBgReading ?? .distantPast, switchTime)
        XCTAssertGreaterThanOrEqual(defaults.timeStampLatestDexcomShareUploadedBgReading ?? .distantPast, switchTime)
        XCTAssertGreaterThanOrEqual(defaults.glucoseExportFloorTimeStamp ?? .distantPast, switchTime)
    }

    func testLeavingVerifiedICanDoesNotAdvanceCursors() {
        defaults.setICanI6Verified(true, sensorID: sensorID, reason: "test")
        setAllCursors(threeDaysAgo)
        defaults.cgmTransmitterTypeAsString = CGMTransmitterType.dexcomG7.rawValue
        XCTAssertEqual(defaults.timeStampLatestNightscoutUploadedBgReading, threeDaysAgo)
        XCTAssertEqual(defaults.timeStampLatestHealthKitStoreBgReading, threeDaysAgo)
        XCTAssertEqual(defaults.timeStampLatestLoopSharedBgReading, threeDaysAgo)
        XCTAssertEqual(defaults.timeStampLatestDexcomShareUploadedBgReading, threeDaysAgo)
        XCTAssertNil(defaults.glucoseExportFloorTimeStamp)
    }

    // MARK: - OS-AID share on a toggle change (F3)

    private func makeLoopManager(_ coreDataManager: CoreDataManager) -> LoopManager {
        LoopManager(
            coreDataManager: coreDataManager,
            activeSensorIsAnubisProvider: { false },
            metadataContextProvider: {
                XDripCGMMetadataContext(activeSensor: nil, transmitter: nil, sensorHealthIssue: nil, hasInitialCalibration: nil, lastCalibrationAt: nil, dexcomAlgorithmState: nil, libreSensorState: nil)
            }
        )
    }

    /// runs body with loopShareType .loop and the Loop app group's latestReadings restored afterwards
    private func withLoopShare(_ body: (UserDefaults) throws -> Void) throws {
        defaults.loopShareType = .loop
        defaults.removeObject(forKey: UserDefaults.Key.loopDelaySchedule.rawValue)
        let suiteName = try XCTUnwrap(defaults.loopShareType.sharedUserDefaultsSuiteName.toNilIfLength0())
        let shared = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let previous = shared.object(forKey: "latestReadings")
        defer {
            if let previous { shared.set(previous, forKey: "latestReadings") } else { shared.removeObject(forKey: "latestReadings") }
        }
        try body(shared)
    }

    private func addReading(_ timeStamp: Date, _ coreDataManager: CoreDataManager) {
        let reading = BgReading(timeStamp: timeStamp, sensor: nil, calibration: nil, rawData: 120, deviceName: nil, nsManagedObjectContext: coreDataManager.mainManagedObjectContext)
        reading.calculatedValue = 120
    }

    private func sharedReadingCount(_ shared: UserDefaults) throws -> Int? {
        guard let data = shared.data(forKey: "latestReadings") else { return nil }
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [Any]).count
    }

    @MainActor
    func testShareWhenUnverifiedClearsLoopReadings() throws {
        try withLoopShare { shared in
            shared.set(Data("[]".utf8), forKey: "latestReadings")
            defaults.readingsStoredInSharedUserDefaultsAsDictionary = [["Value": 123.0]]
            makeLoopManager(CoreDataManager(inMemoryModelName: ConstantsCoreData.modelName)).share()
            XCTAssertNil(shared.object(forKey: "latestReadings"))
            XCTAssertNil(defaults.readingsStoredInSharedUserDefaultsAsDictionary)
        }
    }

    @MainActor
    func testShareRightAfterEnablingSharesNoBacklog() throws {
        try withLoopShare { shared in
            shared.removeObject(forKey: "latestReadings")
            setAllCursors(threeDaysAgo)
            let coreDataManager = CoreDataManager(inMemoryModelName: ConstantsCoreData.modelName)
            // stored while the toggle was off
            addReading(Date(timeIntervalSinceNow: -600), coreDataManager)
            defaults.setICanI6Verified(true, sensorID: sensorID, reason: "test")
            let loopManager = makeLoopManager(coreDataManager)
            loopManager.share()
            XCTAssertNil(try sharedReadingCount(shared), "backlog must not be shared")
            // a reading after enabling is shared normally
            addReading(Date().addingTimeInterval(0.5), coreDataManager)
            loopManager.share()
            XCTAssertEqual(try sharedReadingCount(shared), 1)
        }
    }

    // MARK: - restore check

    func testVerificationForOtherSensorIsRevokedOnRestore() {
        XCTAssertFalse(RootApplicationCoordinator.icanVerificationIsValid(verifiedSensorID: "A", activeSensorID: "B"))
        XCTAssertTrue(RootApplicationCoordinator.icanVerificationIsValid(verifiedSensorID: "A", activeSensorID: "A"))
        XCTAssertFalse(RootApplicationCoordinator.icanVerificationIsValid(verifiedSensorID: nil, activeSensorID: "A"))
        XCTAssertFalse(RootApplicationCoordinator.icanVerificationIsValid(verifiedSensorID: "A", activeSensorID: nil))
    }

    // MARK: - KVO

    func testToggleChangeNotifiesKVO() {
        let observer = KeyPathObserver()
        defaults.addObserver(observer, forKeyPath: UserDefaults.Key.icanI6ExportVerified.rawValue, options: .new, context: nil)
        defer { defaults.removeObserver(observer, forKeyPath: UserDefaults.Key.icanI6ExportVerified.rawValue) }

        defaults.setICanI6Verified(true, sensorID: sensorID, reason: "test")
        XCTAssertEqual(observer.changeCount, 1)
        defaults.setICanI6Verified(false, sensorID: nil, reason: "test")
        XCTAssertEqual(observer.changeCount, 2)

        let typed = expectation(description: "typed KVO change")
        let observation = defaults.observe(\.icanI6ExportVerified, options: [.new]) { _, change in
            if change.newValue == true { typed.fulfill() }
        }
        defaults.setICanI6Verified(true, sensorID: sensorID, reason: "test")
        wait(for: [typed], timeout: 1)
        observation.invalidate()
    }

    func testActiveSensorIDChangePostsNotificationForTheDetailScreen() {
        var count = 0
        let token = NotificationCenter.default.addObserver(forName: .icanI6ActiveSensorIDChanged, object: nil, queue: nil) { _ in count += 1 }
        defer { NotificationCenter.default.removeObserver(token) }

        defaults.icanI6ActiveSensorID = "ICAN-SN-2"
        XCTAssertEqual(count, 1)
        defaults.icanI6ActiveSensorID = "ICAN-SN-2"
        XCTAssertEqual(count, 1, "an unchanged ID posts nothing")
        defaults.icanI6ActiveSensorID = nil
        XCTAssertEqual(count, 2)
    }

    // MARK: - toggle needs the confirmation

    func testTurningOnRequiresConfirmation() throws {
        var refreshCount = 0
        let alert = ICanI6VerificationToggle.handleChange(to: true, activeSensorID: sensorID, defaults: defaults) { refreshCount += 1 }

        // nothing changes before the user confirms
        XCTAssertFalse(defaults.icanI6ExportVerified)
        XCTAssertFalse(defaults.activeSourceAllowsGlucoseExport)

        let confirmation = try XCTUnwrap(alert)
        XCTAssertEqual(confirmation.title, Texts_BluetoothPeripheralView.icanI6VerificationConfirmTitle)
        XCTAssertEqual(confirmation.message, "Bu sensörün değerlerini resmi iCan uygulamasıyla karşılaştırdım ve tutarlı buldum. Değerler Loop'ta insülin dozlamasında kullanılacak. Yeni sensörde bu onay sıfırlanır.")
        XCTAssertEqual(confirmation.primaryButtonTitle, Texts_BluetoothPeripheralView.icanI6VerificationConfirm)
        XCTAssertEqual(confirmation.secondaryButtonTitle, Texts_BluetoothPeripheralView.icanI6VerificationCancel)

        confirmation.primaryAction?()
        XCTAssertTrue(defaults.icanI6ExportVerified)
        XCTAssertEqual(defaults.icanI6VerifiedSensorID, sensorID)
        XCTAssertGreaterThan(refreshCount, 0)
    }

    func testCancellingConfirmationKeepsToggleOff() {
        var refreshCount = 0
        let alert = ICanI6VerificationToggle.handleChange(to: true, activeSensorID: sensorID, defaults: defaults) { refreshCount += 1 }
        alert?.secondaryAction?()
        XCTAssertNotNil(alert)
        XCTAssertFalse(defaults.icanI6ExportVerified)
        XCTAssertNil(defaults.icanI6VerifiedSensorID)
        // the switch is redrawn as off
        XCTAssertGreaterThan(refreshCount, 0)
    }

    func testTurningOnWithoutActiveSensorIsImpossible() {
        let alert = ICanI6VerificationToggle.handleChange(to: true, activeSensorID: nil, defaults: defaults) {}
        XCTAssertNil(alert)
        XCTAssertFalse(defaults.icanI6ExportVerified)
        XCTAssertFalse(ICanI6VerificationToggle.isEnabled(activeSensorID: nil))
        XCTAssertEqual(ICanI6VerificationToggle.footer(activeSensorID: nil), Texts_BluetoothPeripheralView.icanI6VerificationNeedsSensorData)
        XCTAssertTrue(ICanI6VerificationToggle.isEnabled(activeSensorID: sensorID))
    }

    func testTurningOffNeedsNoConfirmation() {
        defaults.setICanI6Verified(true, sensorID: sensorID, reason: "test")
        let alert = ICanI6VerificationToggle.handleChange(to: false, activeSensorID: sensorID, defaults: defaults) {}
        XCTAssertNil(alert)
        XCTAssertFalse(defaults.icanI6ExportVerified)
        XCTAssertNil(defaults.icanI6VerifiedSensorID)
    }

    func testToggleTexts() {
        XCTAssertEqual(Texts_BluetoothPeripheralView.icanI6VerificationToggle, "Değerleri doğruladım — Loop ve paylaşımı aç")
        XCTAssertEqual(Texts_BluetoothPeripheralView.icanI6VerificationConfirmTitle, "Değerleri doğruladınız mı?")
        XCTAssertEqual(Texts_BluetoothPeripheralView.icanI6VerificationConfirm, "Onaylıyorum")
        XCTAssertEqual(Texts_BluetoothPeripheralView.icanI6VerificationCancel, "Vazgeç")
        XCTAssertEqual(Texts_BluetoothPeripheralView.icanI6VerificationNeedsSensorData, "Önce sensör verisi gelmeli")
    }
}

private final class KeyPathObserver: NSObject {
    private(set) var changeCount = 0

    override func observeValue(forKeyPath keyPath: String?, of object: Any?, change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
        changeCount += 1
    }
}
