import CoreData
import XCTest
@testable import xdrip

final class ICanI6TypePolicyTests: XCTestCase {

    private let defaults = UserDefaults.standard

    private let touchedKeys = [
        UserDefaults.Key.isMaster.rawValue,
        UserDefaults.Key.transmitterTypeAsString.rawValue,
        UserDefaults.Key.icanI6ExportVerified.rawValue,
        UserDefaults.Key.icanI6VerifiedSensorID.rawValue,
        UserDefaults.Key.icanI6ExperimentalWarningAcknowledged.rawValue,
        UserDefaults.Key.icanI6ActiveSensorID.rawValue,
        UserDefaults.Key.instaraG1ExportVerified.rawValue,
        UserDefaults.Key.instaraG1VerifiedSensorStart.rawValue,
        UserDefaults.Key.timeStampLatestLoopSharedBgReading.rawValue,
        UserDefaults.Key.timeStampLatestNSUploadedBgReadingToNightscout.rawValue,
        UserDefaults.Key.timeStampLatestHealthKitStoreBgReading.rawValue,
        UserDefaults.Key.timeStampLatestDexcomShareUploadedBgReading.rawValue,
        UserDefaults.Key.glucoseExportFloorTimeStamp.rawValue
    ]
    private var savedValues = [String: Any]()

    override func setUp() {
        super.setUp()
        savedValues = [:]
        for key in touchedKeys {
            savedValues[key] = defaults.object(forKey: key)
        }
        defaults.removeObject(forKey: UserDefaults.Key.icanI6ExportVerified.rawValue)
        defaults.removeObject(forKey: UserDefaults.Key.icanI6VerifiedSensorID.rawValue)
        defaults.removeObject(forKey: UserDefaults.Key.instaraG1ExportVerified.rawValue)
        defaults.removeObject(forKey: UserDefaults.Key.instaraG1VerifiedSensorStart.rawValue)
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

    // MARK: - verification driven policy

    func testUnverifiedIsBlocked() {
        defaults.setICanI6Verified(false, sensorID: nil, reason: "test")
        XCTAssertFalse(defaults.icanI6ExportVerified)
        XCTAssertEqual(CGMTransmitterType.icanI6.osAidSharingPolicy, .blocked)
        XCTAssertFalse(CGMTransmitterType.icanI6.allowsGlucoseExport)
        XCTAssertFalse(CGMTransmitterType.icanI6.allowsGlucoseAlarms)
    }

    func testVerifiedIsAllowed() {
        defaults.setICanI6Verified(true, sensorID: "SN123", reason: "test")
        XCTAssertTrue(defaults.icanI6ExportVerified)
        XCTAssertEqual(defaults.icanI6VerifiedSensorID, "SN123")
        XCTAssertEqual(CGMTransmitterType.icanI6.osAidSharingPolicy, .allowed)
        XCTAssertTrue(CGMTransmitterType.icanI6.allowsGlucoseExport)
        XCTAssertTrue(CGMTransmitterType.icanI6.allowsGlucoseAlarms)
    }

    func testOtherPassiveTypesUnaffectedByICanToggle() {
        defaults.setInstaraG1Verified(false, sensorStart: nil, reason: "test")
        defaults.setICanI6Verified(true, sensorID: "SN123", reason: "test")

        XCTAssertEqual(CGMTransmitterType.sibionicsGS1.osAidSharingPolicy, .blocked)
        XCTAssertFalse(CGMTransmitterType.sibionicsGS1.allowsGlucoseExport)
        XCTAssertFalse(CGMTransmitterType.sibionicsGS1.allowsGlucoseAlarms)

        XCTAssertEqual(CGMTransmitterType.instaraG1.osAidSharingPolicy, .blocked)
        XCTAssertFalse(CGMTransmitterType.instaraG1.allowsGlucoseExport)
        XCTAssertFalse(CGMTransmitterType.instaraG1.allowsGlucoseAlarms)
    }

    func testVerifiedIsKVOObservable() {
        let changed = expectation(description: "KVO change for icanI6ExportVerified")
        let observation = defaults.observe(\.icanI6ExportVerified, options: [.new]) { _, change in
            if change.newValue == true {
                changed.fulfill()
            }
        }
        defaults.setICanI6Verified(true, sensorID: "SN123", reason: "test")
        wait(for: [changed], timeout: 1)
        observation.invalidate()
    }

    // MARK: - export cursors

    private func setAllCursors(_ date: Date) {
        defaults.timeStampLatestLoopSharedBgReading = date
        defaults.timeStampLatestNightscoutUploadedBgReading = date
        defaults.timeStampLatestHealthKitStoreBgReading = date
        defaults.timeStampLatestDexcomShareUploadedBgReading = date
        defaults.glucoseExportFloorTimeStamp = date
    }

    private func allCursors() -> [String: Date] {
        return [
            "loop": defaults.timeStampLatestLoopSharedBgReading ?? .distantPast,
            "nightscout": defaults.timeStampLatestNightscoutUploadedBgReading ?? .distantPast,
            "healthkit": defaults.timeStampLatestHealthKitStoreBgReading ?? .distantPast,
            "dexcom share": defaults.timeStampLatestDexcomShareUploadedBgReading ?? .distantPast,
            "floor": defaults.glucoseExportFloorTimeStamp ?? .distantPast
        ]
    }

    /// sets the active source without going through cgmTransmitterTypeAsString, whose setter has side effects
    private func setActiveMasterSource(_ type: CGMTransmitterType) {
        defaults.isMaster = true
        defaults.set(type.rawValue, forKey: UserDefaults.Key.transmitterTypeAsString.rawValue)
    }

    func testEnablingAdvancesExportCursorsOnlyForActiveICanMaster() {
        setActiveMasterSource(.icanI6)
        setAllCursors(.distantPast)

        let callTime = Date()
        defaults.setICanI6Verified(true, sensorID: "SN123", reason: "test")
        for (name, cursor) in allCursors() {
            XCTAssertGreaterThanOrEqual(cursor, callTime, name)
        }

        // on -> on must not advance the cursors again
        let fixed = Date(timeIntervalSince1970: 1_700_000_000)
        setAllCursors(fixed)
        defaults.setICanI6Verified(true, sensorID: "SN123", reason: "test")
        for (name, cursor) in allCursors() {
            XCTAssertEqual(cursor, fixed, name)
        }

        // another active source: the cursors are left alone
        defaults.setICanI6Verified(false, sensorID: nil, reason: "test")
        setActiveMasterSource(.dexcomG7)
        setAllCursors(fixed)
        defaults.setICanI6Verified(true, sensorID: "SN123", reason: "test")
        XCTAssertTrue(defaults.icanI6ExportVerified)
        for (name, cursor) in allCursors() {
            XCTAssertEqual(cursor, fixed, name)
        }

        // iCan selected but follower mode: the cursors are left alone
        defaults.setICanI6Verified(false, sensorID: nil, reason: "test")
        defaults.isMaster = false
        defaults.set(CGMTransmitterType.icanI6.rawValue, forKey: UserDefaults.Key.transmitterTypeAsString.rawValue)
        setAllCursors(fixed)
        defaults.setICanI6Verified(true, sensorID: "SN123", reason: "test")
        for (name, cursor) in allCursors() {
            XCTAssertEqual(cursor, fixed, name)
        }
    }

    func testDisablingClearsSensorBinding() {
        defaults.setICanI6Verified(true, sensorID: "SN123", reason: "test")
        XCTAssertTrue(defaults.icanI6ExportVerified)
        XCTAssertEqual(defaults.icanI6VerifiedSensorID, "SN123")

        defaults.setICanI6Verified(false, sensorID: "SN123", reason: "test")
        XCTAssertFalse(defaults.icanI6ExportVerified)
        XCTAssertNil(defaults.icanI6VerifiedSensorID)
    }

    // MARK: - backup

    func testICanKeysExcludedFromBackup() {
        XCTAssertFalse(BackupService.isPortableSetting("icanI6ExportVerified"))
        XCTAssertFalse(BackupService.isPortableSetting("icanI6VerifiedSensorID"))
        XCTAssertFalse(BackupService.isPortableSetting("icanI6ExperimentalWarningAcknowledged"))
        XCTAssertFalse(BackupService.isPortableSetting("icanI6.sessionState"))
        XCTAssertFalse(BackupService.isPortableSetting("icanI6.activeSensorID"))
        XCTAssertFalse(BackupService.isPortableSetting(UserDefaults.Key.icanI6ExportVerified.rawValue))
        XCTAssertFalse(BackupService.isPortableSetting(UserDefaults.Key.icanI6VerifiedSensorID.rawValue))
        XCTAssertFalse(BackupService.isPortableSetting(UserDefaults.Key.icanI6ExperimentalWarningAcknowledged.rawValue))
        XCTAssertFalse(BackupService.isPortableSetting(UserDefaults.Key.icanI6ActiveSensorID.rawValue))
    }

    // MARK: - type

    func testRawValuesAreStable() {
        XCTAssertEqual(BluetoothPeripheralType.ICanI6Type.rawValue, "iCan i6")
        XCTAssertEqual(CGMTransmitterType.icanI6.rawValue, "iCan i6")
        XCTAssertEqual(CGMSensorType.ICan.rawValue, "iCan")
        XCTAssertEqual(UserDefaults.Key.icanI6ExportVerified.rawValue, "icanI6ExportVerified")
        XCTAssertEqual(UserDefaults.Key.icanI6VerifiedSensorID.rawValue, "icanI6VerifiedSensorID")
        XCTAssertEqual(UserDefaults.Key.icanI6ActiveSensorID.rawValue, "icanI6.activeSensorID")
    }

    func testTypeDetectsNewSensor() {
        let type = CGMTransmitterType.icanI6
        XCTAssertEqual(type.sensorType(), .ICan)
        XCTAssertTrue(type.canDetectNewSensor())
        XCTAssertFalse(type.allowManualSensorStart())
        XCTAssertEqual(type.detailedDescription(), "iCan i6 (experimental, passive)")
    }

    func testPeripheralTypeFlags() {
        let type = BluetoothPeripheralType.ICanI6Type
        XCTAssertEqual(type.category(), .CGM)
        XCTAssertFalse(type.needsTransmitterId())
        XCTAssertFalse(type.canWebOOP())
        XCTAssertFalse(type.canUseNonFixedSlope())
        XCTAssertFalse(type.needsNFCScanToConnect())
        XCTAssertFalse(type.usesIntermittentConnection)
        XCTAssertEqual(type.bluetoothPeripheralDisplayTitle, "iCan i6 (Deneysel, resmi uygulamayla)")
    }

    func testICanI6IsOfferedInAddFlowAfterInstara() throws {
        let types = BluetoothPeripheralType.addFlowTypes(for: .CGM)
        let i6 = try XCTUnwrap(types.firstIndex(of: .ICanI6Type))
        let instara = try XCTUnwrap(types.firstIndex(of: .InstaraG1Type))
        XCTAssertEqual(i6, instara + 1)
    }

    // MARK: - data model

    func testCreateNewBluetoothPeripheralReturnsICanI6() throws {
        let context = try makeInMemoryContext()
        let peripheral = BluetoothPeripheralType.ICanI6Type.createNewBluetoothPeripheral(
            withAddress: "AA:BB", withName: "i6", nsManagedObjectContext: context)

        let i6 = try XCTUnwrap(peripheral as? ICanI6)
        XCTAssertEqual(i6.bluetoothPeripheralType(), .ICanI6Type)
        XCTAssertNil(i6.firmware)
        XCTAssertTrue(i6.blePeripheral.icanI6 === i6)
        XCTAssertEqual(i6.blePeripheral.address, "AA:BB")
    }

    func testModelV40SupportsLightweightMigrationFromV39() throws {
        let directory = try XCTUnwrap(Bundle.main.url(forResource: ConstantsCoreData.modelName, withExtension: "momd"))
        let previous = try XCTUnwrap(NSManagedObjectModel(contentsOf: directory.appendingPathComponent("xdrip v39.mom")))
        let current = try XCTUnwrap(NSManagedObjectModel(contentsOf: directory.appendingPathComponent("xdrip v40.mom")))
        XCTAssertNoThrow(try NSMappingModel.inferredMappingModel(forSourceModel: previous, destinationModel: current))

        let entity = try XCTUnwrap(current.entitiesByName["ICanI6"])
        XCTAssertTrue(try XCTUnwrap(entity.attributesByName["firmware"]).isOptional)
        let toBLE = try XCTUnwrap(entity.relationshipsByName["blePeripheral"])
        XCTAssertEqual(toBLE.destinationEntity?.name, "BLEPeripheral")
        XCTAssertEqual(toBLE.inverseRelationship?.name, "icanI6")

        let fromBLE = try XCTUnwrap(current.entitiesByName["BLEPeripheral"]?.relationshipsByName["icanI6"])
        XCTAssertTrue(fromBLE.isOptional)
        XCTAssertEqual(fromBLE.deleteRule, .cascadeDeleteRule)
        XCTAssertEqual(fromBLE.destinationEntity?.name, "ICanI6")

        // Sibionics and Instara stay as they were in v39
        XCTAssertNotNil(current.entitiesByName["BLEPeripheral"]?.relationshipsByName["sibionicsGS1"])
        XCTAssertNotNil(current.entitiesByName["BLEPeripheral"]?.relationshipsByName["instaraG1"])
    }

    private func makeInMemoryContext() throws -> NSManagedObjectContext {
        let directory = try XCTUnwrap(Bundle.main.url(forResource: ConstantsCoreData.modelName, withExtension: "momd"))
        let model = try XCTUnwrap(NSManagedObjectModel(contentsOf: directory.appendingPathComponent("xdrip v40.mom")))
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        try coordinator.addPersistentStore(ofType: NSInMemoryStoreType, configurationName: nil, at: nil, options: nil)
        let context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        context.persistentStoreCoordinator = coordinator
        return context
    }
}
