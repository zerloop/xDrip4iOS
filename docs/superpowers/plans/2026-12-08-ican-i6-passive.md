# iCan i6 (Sinocare) Pasif Dinleme — Uygulama Planı

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Resmi iCan uygulamasının Bluetooth bağlantısını pasif dinleyen, her bağlantının challenge'ını yakalayıp i6'nın şifreli canlı ve geçmiş paketlerini çözen, kullanıcı bir anahtarla doğrulayana kadar Loop, Nightscout, Health, Dexcom Share ve değer alarmlarını kapalı tutan bir CGM tipi eklemek.

**Architecture:**
- **Saf protokol katmanı** (`ICanI6Protocol`): challenge, IV, AES-128-CBC/PKCS7, canlı ve `SN` paketi, anahtar ailesi, model tanıma.
- **Saf oturum katmanı** (`ICanI6Session`): çapa, zaman, ısınma, aralık, tekrar ayıklama, yeni oturum.
- **Transmitter** (`CGMICanI6Transmitter`): bu ikisinin üzerine Instara G1'in pasif bağlantı mantığını kendi dosyasında yeniden kurar.
- **Kapılar:** `CGMTransmitterType.icanI6`'nın üç politika özelliği `UserDefaults.icanI6ExportVerified` anahtarını okur.

Bütün yapı Instara G1 uygulamasının (`git log afbb8efe..3d2c0a72`) birebir karşılığıdır. Farklar bu planda yazılıdır.

**Tech Stack:** Swift 5, CoreBluetooth, CommonCrypto (`CCCrypt`, AES-128-CBC), Core Data (model v40), XCTest (`xdripTests`), `xdrip.xcworkspace`, scheme `xdrip`.

**Spec:** `docs/superpowers/specs/2026-12-08-ican-i6-design.md`

## Global Constraints

- **Yazma yok:** sensöre hiçbir yazma yapılmaz. Üç `writeDataToPeripheral` overload'u engellenir, `false` döner ve "BLOCKED WRITE" log'lanır. İzinli işlemler yalnızca CCCD aboneliği ve okumalar (Device Information, `0x2AA9`, `0x2AAA`).
- **UUID'ler** (16 bit, `CBUUID(string:)`):
  - CGM servisi `181F`: ölçüm `2AA7` (notify), üretici komut noktası `2AAC` (indicate), RACP `2A52` (indicate), durum `2AA9` (read), oturum başlangıcı `2AAA` (read);
  - Device Information `180A`: model `2A24`, seri `2A25`, yazılım `2A28`.
- **Challenge:** `2AAC` üzerinden tam 7 bayt `06 F3 01 c0 c1 c2 c3`.
- **IV:** 16 bayt sıfır; `c0..c3` sırasıyla 1, 6, 10, 15. indekslere.
- **Glikoz anahtarları** (ASCII → 16 bayt):
  - OLD `4&13E6G24w6ZL3rF`;
  - NEW `y67BbdK!3qN?75t8`.
- **Anahtar ailesi:** seçici, seri numarasının (trim) 10..<12 karakterleri hex olarak; seri en az 12 karakter değilse ya da hex değilse yazılım sürümünden aynı biçimde. `0x04...0x07` → NEW; değilse ya da seçici yoksa OLD.
- **Canlı paket:** tam 19 bayt; `seq = b0 | b1<<8`; `b2` beklenen `0x02` (farklıysa yalnızca log).
  - Kalan 16 bayt CBC çözülür, PKCS7 doğrulanır.
  - Düz metin tam 13 bayt, `p[0] == 0x0D`, `p[4] | p[5]<<8 == seq` olmalı.
  - Ham alan `p[2] | p[3]<<8`; değer `(alan & 0x0FFF) / 100` mmol/L; `nibble = alan >> 12`; durum `p[1]`.
- **`SN` paketi:** `53 4E len 2A 52 subtype …`, en az 8 bayt; `len != count − 3` yalnızca log.
  - Şifreli kısım `data[6 ..< count−1]` (son bayt trailer). Glikoz anahtarıyla CBC çözülür.
  - Düz metin `55 base_lo base_hi kayıtlar… AA` olmalı.
  - Kayıtlar 3. bayttan başlar, 2'şer bayt; `offset + 2 <= lastIndex` iken okunur. Kayıt *i*: `seq = base + 3·i`.
  - Yalnızca `subtype 0x02` işlenir.
- **i6 profili:** okuma aralığı 3 dk; canlı ısınma sınırı `seq < 120` (kaydedilmez); geçmiş ısınma sınırı `seq < 30` (kaydedilmez); ekranda ısınma 30 dk; sensör ömrü 15 gün.
- **Aralık dışı:** ham alan 0 → at; `< 2.2` mmol → 40 mg/dL, clamped; `> 25.0` mmol → 450 mg/dL, clamped. Her biri OUT-OF-RANGE log'lanır. Dönüşüm `ConstantsBloodGlucose.mmollToMgdl`.
- **Model tanıma** (`isI6`): Device Information model + seri + yazılım sürümü küçük harfe çevrilir, `_` ve `-` boşluğa çevrilir, boşlukla birleştirilir. Sırayla:
  - `i7e`, `i7pro`, `h7pro`, `i7s`, ` i7` ya da `i7` ile başlıyorsa → i6 değil;
  - `h6`, `h3` içeriyorsa → i6 değil;
  - `i6pro`, `i6s`, ` i6`, `i6` ile başlıyor ya da `t6` içeriyorsa → i6;
  - hiçbiri değilse → i6 değil.
- **Sensör kimliği:** seri baytları yazdırılabilir ASCII ise trim + büyük harf; değilse büyük harf hex.
- **Kalibratör** `NoCalibrator`. `BgPostProcessingManager`'daki Sibionics istisnası iCan'e uygulanmaz.
- **Anahtar kapalıyken:** `osAidSharingPolicy == .blocked`, `allowsGlucoseExport == false`, `allowsGlucoseAlarms == false`. Açıkken `.allowed`, `true`, `true`.
- **Plan kararı (spec'te sayı yok):** gözetleyici 600 sn (son geçerli pakete göre aboneliği yenile) ve 1200 sn (bağlantıyı bırak). 3 dakikalık döngünün yaklaşık 3 ve 6 katı.
- **Kalıcı raw değerler:**
  - `BluetoothPeripheralType.ICanI6Type = "iCan i6"`;
  - `CGMTransmitterType.icanI6 = "iCan i6"`;
  - `CGMSensorType.ICan = "iCan"`;
  - peripheral başlığı `iCan i6 (Deneysel, resmi uygulamayla)`;
  - LoopManager tanımlayıcısı `"ican_i6"`; `directExpectedInterval(.icanI6) == 180`.
- **Log kategorisi:** `ConstantsLog.categoryCGMICanI6 = "CGMICanI6"`.
- **UserDefaults:**
  - oturum durumu öneki `icanI6.` (`icanI6.sessionState`);
  - aktif sensör kimliği `icanI6.activeSensorID`;
  - bu önek ve `icanI6ExportVerified`, `icanI6VerifiedSensorID`, `icanI6ExperimentalWarningAcknowledged` yedeğe alınmaz.
- **Kaynak atfı** (Swift dosyalarının başında; kod kopyalanmaz): `Protocol facts from JugglucoNG (https://github.com/Naitskaut/JugglucoNG, docs/ican-cgm-protocol.md and drivers/icanhealth), GPL-3.0. Independent Swift implementation.`
- **Dokunulmayanlar:** Sibionics GS1 ve Instara G1 dosyalarına ve davranışına dokunulmaz. Mevcut `Sibionics*`, `InstaraG1*` ve `CGMInstaraG1*` testleri değişmeden geçmeli.
- **Metinler:** Türkçe, `tr.lproj`'a da eklenir. `en.lproj`'a eklenmez.
- **Test komutu** (tek sınıf): `xcodebuild test -workspace xdrip.xcworkspace -scheme xdrip -destination 'platform=iOS Simulator,name=iPhone 18 Pro' -only-testing:xdripTests/<TestClass>`. Beklenen çıktı: `** TEST SUCCEEDED **`.
- **Derleme komutu:** `xcodebuild build -workspace xdrip.xcworkspace -scheme xdrip -destination 'platform=iOS Simulator,name=iPhone 18 Pro'`. Beklenen çıktı: `** BUILD SUCCEEDED **`.
- **Bilinen, önceden de başarısız olan testler** (değerlendirmede yok sayılır):
  - BatteryHistory ×2, CareLink ×2, DexcomG6SensorLabel ×4, DexcomG7Calibration, FollowerSettings, GlucoseAdjustment.testRepeatedApply, GlucoseRangeDistribution ×2, TroubleshootingLog;
  - ara sıra başarısız olan `CGMInstaraG1TransmitterTests.testHandshakeFirmwareIsReportedOnceToTheFirmwareDelegate`.

## Review Focus

1. **Eski bir challenge yeni bağlantının paketine uygulanmamalı.** Bağlantı kopunca challenge silinir; challenge'sız canlı paket `NO-CHALLENGE` ile atılır. Test: Task 4 `testChallengeIsClearedOnDisconnect`.
2. **Isınmadaki karışık canlı değer kaydedilmemeli, aynı dönemin geçmiş kaydı kaydedilmeli.** Test: Task 3 `testLiveBelow120IsDroppedButHistoryFrom30IsKept`.
3. **Yanlış anahtar ailesiyle çözülen paket glikoz olmamalı; doğru aileye geçilmeli.** Test: Task 1 `testWrongFamilyIsRejected`; Task 4 `testFallbackFamilyIsUsedAndLogged`.
4. **Çapa yokken geçmiş kaybolmamalı ya da yanlış zamana yazılmamalı.** Test: Task 3 `testHistoryWithoutAnchorIsHeldUntilAnchor`.
5. **Uygulama yeniden başladığında başka bir sensörün onayı geçerli sayılmamalı.** Test: Task 6 `testVerificationForOtherSensorIsRevokedOnRestore`.

---

### Task 1: Protokol katmanı

**Files:**
- Create: `xDrip/BluetoothTransmitter/CGM/ICan/I6/ICanI6Protocol.swift`
- Create: `xDrip/Constants/ConstantsICanI6.swift`
- Test: `xDrip Tests/ICanI6ProtocolTests.swift`
- Modify: `xdrip.xcodeproj/project.pbxproj` (dosyalar `xdrip` ve `xdripTests` hedeflerine)

**Interfaces:**
- Produces:
  - `enum ConstantsICanI6`:
    - UUID'ler: `cgmServiceUUID`, `deviceInfoServiceUUID`, `measurementUUID`, `specificOpsUUID`, `racpUUID`, `statusUUID`, `sessionStartUUID`, `modelUUID`, `serialUUID`, `softwareUUID` (`String`);
    - `oldGlucoseKeyASCII`, `newGlucoseKeyASCII`;
    - `readingIntervalMinutes = 3`, `liveWarmupSeq = 120`, `historyWarmupSeq = 30`, `displayedWarmupMinutes = 30.0`, `sensorLifeDays = 15.0`;
    - `minValidMmol = 2.2`, `maxValidMmol = 25.0`, `clampLowMgDl = 40.0`, `clampHighMgDl = 450.0`;
    - `newSessionSeqDrop = 30`, `clockMismatchSeconds: TimeInterval = 120`;
    - `resubscribeAfterSeconds: TimeInterval = 600`, `releaseAfterSeconds: TimeInterval = 1200`, `reconnectDelays: [TimeInterval] = [5, 10, 15]`;
    - `loopExpectedIntervalSeconds: TimeInterval = 180`.
  - `enum ICanI6KeyFamily: String, Codable { case old, new }`, ayrıca `var other: ICanI6KeyFamily`.
  - `enum ICanI6Packet: Equatable`:
    - `case live(seq: Int, rawField: Int, status: UInt8)`
    - `case history(baseSeq: Int, rawFields: [Int])`
    - `case historyOriginal`
    - `case rejected(reason: String, raw: Data)`; `reason` şunlardan biri: `"NO-CHALLENGE"`, `"LENGTH"`, `"DECRYPT"` (PKCS7, uzunluk ya da `0x0D` tutmuyor), `"SEQ-MISMATCH"`, `"HISTORY-ENVELOPE"`
    - `case unknown(raw: Data)`
  - `enum ICanI6Protocol`:
    - `static func challenge(from opsIndication: Data) -> Data?`
    - `static func iv(challenge: Data) -> Data`
    - `static func decryptCBC(_ ciphertext: Data, key: Data, iv: Data) -> Data?` (PKCS7 çıkarılmış; geçersiz dolguda `nil`)
    - `static func key(_ family: ICanI6KeyFamily) -> Data`
    - `static func keyFamily(serial: String?, softwareVersion: String?) -> (family: ICanI6KeyFamily, source: String)` (`source`: `"serial"`, `"software"` ya da `"default"`)
    - `static func parseMeasurement(_ data: Data, challenge: Data?, family: ICanI6KeyFamily) -> ICanI6Packet`
    - `static func mmol(rawField: Int) -> Double`, `static func nibble(rawField: Int) -> Int`
    - `static func statusMinutes(_ data: Data) -> Int?` (`2AA9`, ilk iki bayt LE; 2 bayttan kısaysa `nil`)
    - `static func isI6(model: String?, serial: String?, software: String?) -> Bool`
    - `static func sensorID(serialBytes: Data) -> String`
    - `static func logLine(_ packet: ICanI6Packet) -> String` (`ICAN-PKT;type=…;…`; `rejected` ve `unknown` için ham hex)

- [ ] **Step 1: Testleri yaz.** Vektörler JugglucoNG `ICanHealthLiveCbcVectorTests`'ten alındı ve bu plan yazılırken OpenSSL ile doğrulandı.

```swift
final class ICanI6ProtocolTests: XCTestCase {
    func hex(_ s: String) -> Data { /* boşlukları atlayan hex → Data */ }
    let t6Challenge = Data([0xF1, 0x18, 0x6B, 0xD2])
    let t3Challenge = Data([0x30, 0x13, 0xAA, 0x84])

    func testIvLayout() {
        XCTAssertEqual(ICanI6Protocol.iv(challenge: t6Challenge), hex("00 F1 00 00 00 00 18 00 00 00 6B 00 00 00 00 D2"))
    }
    func testChallengeExtraction() {
        XCTAssertEqual(ICanI6Protocol.challenge(from: hex("06 F3 01 F1 18 6B D2")), t6Challenge)
        XCTAssertNil(ICanI6Protocol.challenge(from: hex("1C F4 01")))
        XCTAssertNil(ICanI6Protocol.challenge(from: hex("06 F3 01 F1 18 6B")))
    }
    // iCGM-t6, OLD family, seq 0x0348 = 840 → 525 → 5.25 mmol/L
    func testT6LiveVector() {
        let frame = hex("48 03 02 3B AB 61 F4 F5 B4 2F 9F 48 79 A9 05 C0 A1 26 F9")
        XCTAssertEqual(ICanI6Protocol.parseMeasurement(frame, challenge: t6Challenge, family: .old), .live(seq: 840, rawField: 0x020D, status: 0x80))
        XCTAssertEqual(ICanI6Protocol.mmol(rawField: 0x020D), 5.25, accuracy: 0.0001)
    }
    // Official iPhone app capture, iCGM-t3, NEW family, seq 18 (warm-up: raw field only)
    func testIphoneCaptureLiveVector() {
        let frame = hex("12 00 02 C1 CD 90 F4 FD AF 6C 42 AC D5 C9 87 B6 52 2B 7D")
        XCTAssertEqual(ICanI6Protocol.parseMeasurement(frame, challenge: t3Challenge, family: .new), .live(seq: 18, rawField: 0xF6DB, status: 0x80))
        XCTAssertEqual(ICanI6Protocol.mmol(rawField: 0xF6DB), 17.55, accuracy: 0.0001)
        XCTAssertEqual(ICanI6Protocol.nibble(rawField: 0xF6DB), 0xF)
    }
    func testWrongFamilyIsRejected() {
        let frame = hex("12 00 02 C1 CD 90 F4 FD AF 6C 42 AC D5 C9 87 B6 52 2B 7D")
        guard case .rejected(let r, _) = ICanI6Protocol.parseMeasurement(frame, challenge: t3Challenge, family: .old) else { return XCTFail() }
        XCTAssertEqual(r, "DECRYPT")
    }
    func testWrongChallengeIsRejected() { /* t6 frame with t3Challenge → .rejected */ }
    func testNoChallengeIsRejected() { /* t6 frame, challenge nil → reason "NO-CHALLENGE" */ }
    func testOuterSeqMismatchIsRejected() { /* t6 frame with header 49 03 → "SEQ-MISMATCH" */ }
    func testWrongLengthIsRejected() { /* 18-byte frame not starting with 53 4E → "LENGTH" */ }
    // SN glucose batch generated for this plan: base 840, records 0x020D, 0x020E; OLD family, t6Challenge
    func testSnGlucoseHistoryVector() {
        let frame = hex("53 4E 14 2A 52 02 64 91 27 B6 F5 23 0B A8 69 09 76 25 07 AD 3A 91 00")
        XCTAssertEqual(ICanI6Protocol.parseMeasurement(frame, challenge: t6Challenge, family: .old), .history(baseSeq: 840, rawFields: [0x020D, 0x020E]))
    }
    func testSnOriginalIsIgnoredAndBadEnvelopeRejected() {
        // subtype 01 → .historyOriginal; the same ciphertext under t3Challenge → .rejected("HISTORY-ENVELOPE" or "DECRYPT")
    }
    func testKeyFamilySelection() {
        XCTAssertEqual(ICanI6Protocol.keyFamily(serial: "ABCDEFGHIJ05XYZ", softwareVersion: nil).family, .new)
        XCTAssertEqual(ICanI6Protocol.keyFamily(serial: "ABCDEFGHIJ03XYZ", softwareVersion: nil).family, .old)
        XCTAssertEqual(ICanI6Protocol.keyFamily(serial: "SHORT", softwareVersion: "V1.0.0.00007").source, "software")
        XCTAssertEqual(ICanI6Protocol.keyFamily(serial: nil, softwareVersion: nil), (.old, "default"))  // compare fields
    }
    func testIsI6() {
        XCTAssertTrue(ICanI6Protocol.isI6(model: "iCGM-t6", serial: nil, software: nil))
        XCTAssertTrue(ICanI6Protocol.isI6(model: "i6", serial: nil, software: nil))
        XCTAssertFalse(ICanI6Protocol.isI6(model: "iCGM-t3", serial: nil, software: nil))
        XCTAssertFalse(ICanI6Protocol.isI6(model: "i7 Pro", serial: nil, software: nil))
        XCTAssertFalse(ICanI6Protocol.isI6(model: nil, serial: nil, software: nil))
    }
    func testSensorIDAndStatusMinutes() {
        XCTAssertEqual(ICanI6Protocol.sensorID(serialBytes: Data(" ab12cd ".utf8)), "AB12CD")
        XCTAssertEqual(ICanI6Protocol.sensorID(serialBytes: Data([0x01, 0xAB])), "01AB")
        XCTAssertEqual(ICanI6Protocol.statusMinutes(hex("48 03 00 00 00 00")), 840)
        XCTAssertNil(ICanI6Protocol.statusMinutes(hex("48")))
    }
}
```

- [ ] **Step 2: FAIL gör.** `<TestClass>` = `ICanI6ProtocolTests`; derleme hatası beklenir.
- [ ] **Step 3: Uygula.**
  - `decryptCBC`: `CCCrypt(kCCDecrypt, kCCAlgorithmAES, 0 /* no padding */)`, ardından PKCS7'yi kendisi doğrulayıp çıkarır. Böylece geçersiz dolgu bir hata değil, `nil` olur.
  - `parseMeasurement`: `53 4E` önekiyle başlıyorsa `SN`; değilse uzunluk 19 değilse `"LENGTH"`.
  - Hiçbir indeksleme sınır kontrolü olmadan yapılmaz.
  - `keyFamily` testinde tuple karşılaştırması için alanlar ayrı ayrı karşılaştırılır.
- [ ] **Step 4: PASS gör.**
- [ ] **Step 5: Commit.** `feat(ican): add i6 protocol decoder`

---

### Task 2: Tip, dinamik politika, veri modeli v40

**Files:** Instara'nın `c1184ac8` ve `cef42778` commit'lerinin karşılıkları.
- Modify: `xDrip/BluetoothTransmitter/CGM/Generic/CGMTransmitter.swift` (`CGMTransmitterType.icanI6` ve bütün switch'ler)
- Modify: `CGMSensorType.swift`, `BluetoothPeripheralType.swift`
- Create: `xDrip/Core Data/xdrip.xcdatamodeld/xdrip v40.xcdatamodel/contents` (v39'un kopyası, artı `ICanI6` entity'si ve `BLEPeripheral.icanI6` ilişkisi). `.xccurrentversion` → v40.
- Create: `xDrip/Core Data/classes/ICanI6+CoreDataClass.swift`, `ICanI6+CoreDataProperties.swift`
- Modify: `BLEPeripheral+CoreDataProperties.swift`
- Create: `xDrip/BluetoothPeripheral/CGM/ICan/I6/ICanI6+BluetoothPeripheral.swift`
- Modify: `xDrip/Extensions/UserDefaults.swift`, `xDrip/Utilities/Backup/BackupService.swift`
- Test: `xDrip Tests/ICanI6TypePolicyTests.swift`

**Interfaces:**
- Produces:
  - `CGMTransmitterType.icanI6`:
    - `sensorType() == .ICan`
    - `canDetectNewSensor() == true`
    - `allowManualSensorStart() == false`
    - `detailedDescription() == "iCan i6 (experimental, passive)"`
  - `@objc dynamic var UserDefaults.icanI6ExportVerified: Bool` (anahtar `icanI6ExportVerified`)
  - `UserDefaults.icanI6VerifiedSensorID: String?` (salt okunur)
  - `UserDefaults.icanI6ExperimentalWarningAcknowledged: Bool`
  - `UserDefaults.icanI6ActiveSensorID: String?` (anahtar `icanI6.activeSensorID`; transmitter yazar)
  - `UserDefaults.setICanI6Verified(_ on: Bool, sensorID: String?, reason: String)`:
    - tek yazıcı;
    - kapalıdan açığa geçişte, yalnızca aktif ana kaynak `.icanI6` ise, `advanceGlucoseExportCursors(to: Date())` çağırır;
    - her değişimi `ICAN-VERIFY on|off reason=… sensorID=…` olarak trace'e yazar;
    - kapatırken `icanI6VerifiedSensorID`'yi siler.
  - `BluetoothPeripheralType.ICanI6Type`: bayraklar `InstaraG1Type` ile aynı; başlık Global Constraints'teki gibi.
  - `class ICanI6: NSManagedObject`:
    - `init(address:name:alias:nsManagedObjectContext:)`;
    - `blePeripheral`;
    - `firmware: String?` (yazılım sürümü);
    - `BLEPeripheral.icanI6: ICanI6?`.

- [ ] **Step 1: Testleri yaz.** `InstaraG1TypePolicyTests` testlerinin iCan karşılıkları:
  - `testUnverifiedIsBlocked`
  - `testVerifiedIsAllowed`
  - `testOtherPassiveTypesUnaffectedByICanToggle`: iCan anahtarı açıkken `.sibionicsGS1` ve (Instara anahtarı kapalıyken) `.instaraG1` engelli kalır.
  - `testEnablingAdvancesExportCursorsOnlyForActiveICanMaster`
  - `testDisablingClearsSensorBinding`
  - `testICanKeysExcludedFromBackup`: `icanI6ExportVerified`, `icanI6VerifiedSensorID` ve `icanI6.` önekli anahtarlar.
  - `testRawValuesAreStable`
  - `testPeripheralTypeFlags`
- [ ] **Step 2: FAIL gör** (`ICanI6TypePolicyTests`).
- [ ] **Step 3: Uygula.** Derleyicinin gösterdiği her eksik switch dalı Instara karşılığına bakarak doldurulur. Model v40 hafif migration ile gelir.
- [ ] **Step 4: Testi ve tam derlemeyi çalıştır.**
- [ ] **Step 5: Commit.** `feat(ican): add i6 type, verification-driven policy and data model v40`

---

### Task 3: Oturum katmanı

**Files:**
- Create: `xDrip/BluetoothTransmitter/CGM/ICan/I6/ICanI6Session.swift`
- Test: `xDrip Tests/ICanI6SessionTests.swift`

**Interfaces:**
- Consumes: `ICanI6Packet`, `ICanI6Protocol.mmol`, `ConstantsICanI6` (Task 1).
- Produces:
  - `struct ICanI6Reading: Equatable { let seq: Int; let timeStamp: Date; let rawMmol: Double; let mgDl: Double; let clamped: Bool; let fromHistory: Bool }`
  - `struct ICanI6Anchor: Codable, Equatable { let seq: Int; let date: Date }`
  - `struct ICanI6SessionState: Codable, Equatable`:
    - `var anchor: ICanI6Anchor?`
    - `var lastLiveSeq: Int?`
    - `var seenSeqs: [Int: Date]` (son 16 güne sınırlı)
    - `var pendingHistory: [ICanI6PendingHistory]`
    - `var suspect: ICanI6Anchor?`
    - `var warmupLiveFields: [Int: Int]` (30–120 arası canlı ham alanlar, karşılaştırma için)
    - Hoşgörülü çözülür (`decodeIfPresent`; eksik alan → varsayılan).
  - `struct ICanI6PendingHistory: Codable, Equatable { let baseSeq: Int; let rawFields: [Int] }`
  - `struct ICanI6SessionResult { let readings: [ICanI6Reading]; let newSessionStart: Date?; let log: [String] }`
  - `enum ICanI6Session`:
    - `static func process(_ packet: ICanI6Packet, state: inout ICanI6SessionState, receivedAt: Date) -> ICanI6SessionResult`
    - `static func applyStatus(minutes: Int, state: inout ICanI6SessionState, readAt: Date) -> ICanI6SessionResult`
    - `static func connectionClosed(state: inout ICanI6SessionState) -> [String]` (bekleyen geçmişi atar, `HISTORY-DROPPED-NO-ANCHOR` log'lar)
    - `static func sensorStart(_ state: ICanI6SessionState) -> Date?` (`anchor.date − anchor.seq × 60`)

**Kurallar (spec 6.4):**
- **Değerler:** Global Constraints'teki aralık kuralları.
- **Canlı okuma:**
  - `timeStamp = receivedAt`;
  - `seq < 120` ise kaydedilmez (`WARMUP-LIVE-DROPPED`); `30 ≤ seq < 120` ise ham alan `warmupLiveFields`'a yazılır;
  - geçerli her canlı paket (ısınmada olsa bile) çapayı `(seq, receivedAt)` yapar ve `lastLiveSeq`'i günceller.
- **`applyStatus`:** çapa yoksa çapayı `(minutes, readAt)` yapar; varsa yalnızca log'lar. Ardından bekleyen geçmişi işler.
- **Geçmiş:**
  - kayıt *i*: `seq = baseSeq + 3·i`, `t = anchor.date − (anchor.seq − seq) × 60`;
  - `seq < 30` atılır; `t > receivedAt + 60` ise atılır;
  - çapa yoksa paket `pendingHistory`'ye eklenir, `HISTORY-HELD` log'lanır ve çapa oluşunca aynı çağrı içinde işlenir;
  - `warmupLiveFields[seq]` varsa `ICAN-WARMUP-COMPARE seq=… live=… history=…` log'lanır.
- **Tekrar:** `seenSeqs` içindeki seq tekrar üretilmez. Hesaplanan zaman saklanandan `clockMismatchSeconds`'tan fazla farklıysa `CLOCK-MISMATCH` log'lanır; saklanan zaman değişmez.
- **Yeni oturum:**
  - Aday: canlı `seq < lastLiveSeq − 30`. İlk aday `suspect` olarak saklanır, okuma üretilmez, `SESSION-SUSPECT` log'lanır.
  - Onay: sonraki canlı paket `suspect.seq < seq ≤ suspect.seq + 15` ise yeni oturum açılır. `state` sıfırlanır, çapa yeni pakete taşınır, `newSessionStart = sensorStart` döner ve okumalar kurallara göre üretilir.
  - Sağlamazsa `suspect` temizlenir (`SESSION-SUSPECT-CLEARED`) ve paket normal işlenir.
  - Seri numarası değişimi transmitter'da ele alınır (Task 4).

- [ ] **Step 1: Testleri yaz** (`t0` sabit bir tarih)
  - `testLiveReadingAfterWarmupIsStampedNowAndAnchors`: live seq 840 @t0 → 1 okuma, `timeStamp == t0`, `sensorStart == t0 − 840×60`.
  - `testLiveBelow120IsDroppedButHistoryFrom30IsKept`: live seq 60 @t0 → okuma yok, çapa (60, t0). History base 27 [500, 510, 520] → seq 27 atılır; seq 30 @t0−1800 ve 33 @t0−1620 kaydedilir.
  - `testWarmupCompareIsLogged`: live seq 60 (alan 600), ardından aynı seq'i içeren history (alan 600) → log'da `ICAN-WARMUP-COMPARE seq=60 live=600 history=600`.
  - `testHistoryWithoutAnchorIsHeldUntilAnchor`: önce history base 840 [525] → okuma yok, `HISTORY-HELD`; sonra live seq 846 @t0 → seq 840 @t0−360 ve seq 846 @t0 üretilir.
  - `testStatusAnchorsHeldHistory`: history base 840 [525] bekliyor; `applyStatus(minutes: 843, readAt: t0)` → seq 840 @t0−180.
  - `testConnectionClosedDropsHeldHistory`
  - `testDuplicateSeqIsNotEmittedTwice`
  - `testClockMismatchIsLoggedNotApplied`
  - `testLowClampedTo40AndHighTo450`: alan 210 → 40, clamped; alan 2600 → 450, clamped.
  - `testZeroIsDropped`
  - `testSingleLowerSequenceDoesNotStartNewSession`: lastLiveSeq 3000; live 150 → okuma yok; ardından live 3003 → normal okuma, suspect temiz.
  - `testTwoConsistentLowerSequencesStartNewSession`: lastLiveSeq 3000; live 150 @t, live 153 @t+180 → ikincide `newSessionStart` set.
  - `testLegacyStateDecodes`: yalnızca `{"lastLiveSeq": 5}` olan JSON çözülür.
- [ ] **Step 2: FAIL gör** (`ICanI6SessionTests`).
- [ ] **Step 3: Uygula.**
- [ ] **Step 4: PASS gör.**
- [ ] **Step 5: Commit.** `feat(ican): add i6 session anchoring, warm-up filter and new-session detection`

---

### Task 4: Pasif transmitter

**Files:**
- Create: `xDrip/BluetoothTransmitter/CGM/ICan/I6/CGMICanI6Transmitter.swift`
- Modify: `xDrip/Constants/ConstantsLog.swift` (`categoryCGMICanI6`)
- Test: `xDrip Tests/CGMICanI6TransmitterTests.swift`

**Interfaces:**
- Consumes: Task 1, 2 ve 3.
- Produces: `class CGMICanI6Transmitter: BluetoothTransmitter, CGMTransmitter`.
  - Kurucu `init(address:name:bluetoothTransmitterDelegate:cGMTransmitterDelegate:)`.
  - Sabit cevaplar: `cgmTransmitterType() == .icanI6`, `maxSensorAgeInDays() == 15`, `sensorWarmupDurationInMinutes() == 30`.
  - `private(set) var diagnostics: ICanI6Diagnostics` alanları:
    - `model: String?`, `serial: String?`, `softwareVersion: String?`, `isSupportedModel: Bool`;
    - `keyFamily: ICanI6KeyFamily?`, `keyFamilySource: String?`, `usingFallbackFamily: Bool`;
    - `sessionStart: Date?`, `lastSeq: Int?`, `lastRawField: Int?`;
    - `lastChallengeDate: Date?`, `lastPacketDate: Date?`;
    - `decodeSuccessRecent: (ok: Int, total: Int)` (son 20 ölçüm paketi);
    - `statusMessage: String`.
  - Test seam'leri:
    - `func handleOpsIndication(_ data: Data, now: Date)`
    - `func handleMeasurement(_ data: Data, now: Date)`
    - `func handleDeviceInfo(model: String?, serialBytes: Data?, software: String?)`
    - `func handleStatus(_ data: Data, now: Date)`
    - `func handleDisconnect()`
    - `var retrieveConnectedAttemptCount: Int`

**Davranış:** `CGMInstaraG1Transmitter.swift` model alınır ve kendi tipleriyle yeniden yazılır.
- **Bağlantı:**
  - back-off, `retrieveConnectedPeripheral(withServiceUUIDs: [181F])`;
  - tek bekleyen bağlantı (resmi uygulama kopsa da tutulur; spec 6.2);
  - gözetleyici (`resubscribeAfterSeconds` → `setNotifyValue(false/true)` üç karakteristikte; `releaseAfterSeconds` → `disconnect()`);
  - LINK-OWNER log'u, yazma engeli.
- **Keşif:** servisler `181F` ve `180A`. Abonelik `2AA7`, `2AAC`, `2A52`. Okuma: `2A24`, `2A25`, `2A28`, `2AA9`, `2AAA` (`2AAA` yalnızca ham hex log'u).
- **`handleDeviceInfo`:**
  - `isSupportedModel`, sensör kimliği ve anahtar ailesi belirlenir; `ICAN-KEYFAMILY family=… source=…` log'lanır.
  - Kimlik `icanI6ActiveSensorID`'den farklıysa:
    - eski değer dolu idi ise oturum durumu sıfırlanır, `newSensorDetected(sensorStartDate: Date())` çağrılır ve `setICanI6Verified(false, sensorID: nil, reason: "sensor-mismatch")` yapılır;
    - ardından yeni kimlik yazılır.
- **RACP (`2A52`) bildirimleri:** yalnızca ham hex log (`ICAN-RACP`).
- **`handleOpsIndication`:** challenge ise saklanır ve `lastChallengeDate` güncellenir; diğer yanıtlar ham hex log'lanır (`1C F4 02` için `ICAN-AUTH-REJECTED`).
- **`handleMeasurement`:**
  - Seçilen aileyle `parseMeasurement` çağrılır. Sonuç `rejected("DECRYPT")` ise diğer aile denenir; geçerse `usingFallbackFamily = true`, aile oturum boyunca değişir ve `ICAN-KEYFAMILY-FALLBACK` log'lanır.
  - Paket `ICanI6Session.process`'e verilir (durum `icanI6.sessionState`'te JSON).
  - `isSupportedModel` ise okumalar en yeni önce `GlucoseData(timeStamp:glucoseLevelRaw:)` ile `cgmTransmitterInfoReceived`'a gider. Desteklenmiyorsa okuma teslim edilmez ve `ICAN-UNSUPPORTED-MODEL` log'lanır.
  - Her okuma için trace satırı: `ICAN-RDG;seq;rawField;mmol;mgDl;clamped;history;verified`.
- **`newSessionStart` gelirse:** `newSensorDetected(sensorStartDate:)` ve `setICanI6Verified(false, sensorID: nil, reason: "new-sensor")`.
- **`handleDisconnect`:** challenge silinir, `ICanI6Session.connectionClosed` çağrılır, `ICAN-CYCLE challenge=yes|no live=ok|none|rejected history=N` satırı yazılır.

- [ ] **Step 1: Testleri yaz** (UserDefaults anahtarları `setUp`/`tearDown`'da temizlenir; vektörler Task 1'deki t6 vektörleri)
  - `testWriteIsBlocked`
  - `testTypeAndLimits`
  - `testNoConnectedPeripheralSchedulesBackoffNotTightLoop`
  - `testLiveIsDeliveredOnceAfterChallenge`: `handleDeviceInfo(model: "iCGM-t6", serial seçici OLD)`, `handleOpsIndication(06 F3 01 F1 18 6B D2)`, t6 canlı paketi iki kez → 1 `GlucoseData`, `glucoseLevelRaw == 5.25 × mmollToMgdl`.
  - `testChallengeIsClearedOnDisconnect`: challenge → `handleDisconnect()` → t6 canlı paketi → teslim yok, log'da `NO-CHALLENGE`.
  - `testFallbackFamilyIsUsedAndLogged`: seri NEW seçicili, ama t6 (OLD) paketi gelir → yine 1 okuma, `usingFallbackFamily == true`.
  - `testUnsupportedModelDeliversNothing`: model `"iCGM-t3"` → teslim yok.
  - `testSerialChangeRevokesVerificationAndStartsNewSensor`
  - `testNewSessionRevokesVerification`
- [ ] **Step 2: FAIL gör** (`CGMICanI6TransmitterTests`).
- [ ] **Step 3: Uygula.**
- [ ] **Step 4: PASS gör.** `CGMInstaraG1TransmitterTests` ve `CGMSibionicsGS1TransmitterTests` da geçmeli.
- [ ] **Step 5: Commit.** `feat(ican): add passive i6 co-listener transmitter`

---

### Task 5: Uygulama geneline bağlama

**Files:** Instara'nın `7fdce998` commit'inin dokunduğu her yer; derleyici eksikleri gösterir.
- Modify: `BluetoothPeripheralManager.swift` ve `+BluetoothTransmitterDelegate.swift`: oluşturma, tip eşleme, `getBluetoothTransmitter`, Core Data getirme; cihaz silinince `setICanI6Verified(false, sensorID: nil, reason: "device-removed")`.
- Modify: `RootApplicationCoordinator.swift` `getCalibrator` (`case .icanI6: calibrator = NoCalibrator()`).
- Modify: `LoopManager.swift`: tanımlayıcı `"ican_i6"`, `directExpectedInterval(.icanI6) == ConstantsICanI6.loopExpectedIntervalSeconds`.
- Modify: `AlertKind.swift`, `TroubleshootingLog.swift`, `Trace.swift`, `OnlineHelp.swift`, `SensorManagementView.swift`, `BluetoothPeripheralsViewModel.swift`.
- Modify: `BluetoothPeripheralDetailState.swift`. Tanılama satırları:
  - Bağlantı durumu;
  - Model (destekleniyor / "Desteklenmeyen model: …");
  - Seri;
  - Yazılım;
  - Anahtar ailesi (yedekse "(yedek)");
  - Oturum başlangıcı ve sensör yaşı;
  - Isınma ("Isınıyor, kalan ~N dk" ya da "Bitti");
  - Son sıra no;
  - Son ham değer (mmol/L);
  - Son challenge zamanı;
  - Son paket zamanı;
  - Çözme başarısı ("17/20").
- Modify: `TextsBluetoothPeripheralView.swift` ve `tr.lproj/BluetoothPeripheralView.strings`. İlk eklemede tek seferlik uyarı `icanI6ExperimentalWarning`, metni: "iCan i6 desteği deneyseldir. xDrip resmi iCan uygulamasının bağlantısını dinler; resmi uygulama telefonda kurulu ve sensöre bağlı kalmalıdır. Değerleri resmi uygulamayla karşılaştırıp doğrulayana kadar Loop, paylaşım ve glikoz alarmları kapalıdır."
- Test: `BluetoothPeripheralDisplayStatusTests.swift`, `OnlineHelpTests.swift`, `xDrip Tests/ICanI6WiringTests.swift`

- [ ] **Step 1: Testleri ekle.**
  - `XCTAssertFalse(BluetoothPeripheralType.ICanI6Type.usesIntermittentConnection)`
  - iCan için yardım anahtarı boş değil
  - `LoopManager.directExpectedInterval(.icanI6) == 180`
  - `getCalibrator` `.icanI6` için `NoCalibrator`
- [ ] **Step 2: FAIL gör.**
- [ ] **Step 3: Uygula.**
- [ ] **Step 4: Tam test paketini çalıştır.** Yalnızca bilinen başarısızlıklar kalmalı.
- [ ] **Step 5: Commit.** `feat(ican): wire i6 into peripherals, Loop interval and UI`

---

### Task 6: Doğrulama anahtarı arayüzü ve güvenlik kapıları

**Files:** Instara'nın `2e1736fc` ve `eb9afc15` commit'lerinin karşılıkları.
- Modify: `BluetoothPeripheralDetailState.swift`, `BluetoothPeripheralsViewModel.swift`: iCan cihaz ekranında anahtar satırı ve onay penceresi.
- Modify: `RootApplicationCoordinator.swift`:
  - KVO listesine `icanI6ExportVerified`; değişince `loopManager?.share()` ve `shareMetadata()`.
  - Açılışta, anahtar açık ama `icanI6VerifiedSensorID != icanI6ActiveSensorID` ise `reason: "restore-mismatch"` ile kapatılır.
- Modify: OS-AID görünürlüğü (`canConfigureOSAidSharing` kullanan view model'ler), anahtar değişiminde yenilenmeli.
- Modify: metinler (tr):
  - satır `"Değerleri doğruladım — Loop ve paylaşımı aç"`;
  - pencere başlığı `"Değerleri doğruladınız mı?"`;
  - metin spec 6.5'teki cümle aynen;
  - düğmeler `"Onaylıyorum"` / `"Vazgeç"`;
  - sensör kimliği yokken satır devre dışı ve altında `"Önce sensör verisi gelmeli"`.
- Test: `xDrip Tests/ICanI6SafetyGateTests.swift`

**Interfaces:**
- Produces: `static func RootApplicationCoordinator.icanVerificationIsValid(verifiedSensorID: String?, activeSensorID: String?) -> Bool` (saf; ikisi de dolu ve eşitse `true`).

- [ ] **Step 1: Testleri yaz.** `InstaraG1SafetyGateTests`'in iCan karşılıkları:
  - `testExportAndAidBlockedWhenUnverified`
  - `testExportAndAidAllowedWhenVerified`
  - `testValueAlarmsBlockedWhenUnverifiedButMissedReadingAllowed`
  - `testVeryLowAllowedWhenVerified`
  - `testEnablingAdvancesExportCursorsSoBacklogIsNotExported`
  - `testLeavingUnverifiedICanForOtherSourceAdvancesCursors`
  - `testLeavingVerifiedICanDoesNotAdvanceCursors`
  - `testToggleChangeNotifiesKVO`
  - `testToggleOffClearsLoopShare`
  - `testVerificationForOtherSensorIsRevokedOnRestore`: `("A", "B") == false`, `("A", "A") == true`, `(nil, "A") == false`, `("A", nil) == false`.
- [ ] **Step 2: FAIL gör** (`ICanI6SafetyGateTests`).
- [ ] **Step 3: Uygula.** Anahtar onay penceresinden geçmeden `true` olmaz. Açarken `setICanI6Verified(true, sensorID: icanI6ActiveSensorID, reason: "user")` çağrılır.
- [ ] **Step 4: PASS gör ve tam paketi çalıştır.**
- [ ] **Step 5: Commit.** `feat(ican): add verification toggle and gate tests`

---

### Task 7: Müşteri test talimatı

**Files:**
- Create: `docs/superpowers/specs/2026-12-08-ican-i6-test-talimati.md`

- [ ] **Step 1: Talimatı yaz.** Yapısı `2026-11-27-instara-g1-test-talimati.md` ile aynı, Türkçe ve sade dil. Farklar:
  - Cihaz adı "iCan i6 (Deneysel, resmi uygulamayla)".
  - İlk 2 saat yalnızca geçmişten gelen değerler, yaklaşık 3 dakika gecikmeyle; ilk 30 dakika değer yok.
  - Sensör değişiminde iCan cihazının xDrip'te silinip yeniden eklenmesi.
  - Resmi uygulamada bağlantı sorunu, uyarı ya da pil uyarısı görülürse hemen haber verilmesi.
  - Sorulacaklar: kutudaki tam model, resmi uygulamanın sürümü, iPhone ve iOS sürümü.
- [ ] **Step 2: Tam derleme ve tam test paketi.**
- [ ] **Step 3: Commit.** `docs(ican): add customer test instructions`

TestFlight yüklemesi bu planın dışındadır ve kullanıcı onayıyla yapılır.
