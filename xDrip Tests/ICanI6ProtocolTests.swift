// Protocol facts from JugglucoNG (https://github.com/Naitskaut/JugglucoNG, docs/ican-cgm-protocol.md and drivers/icanhealth), GPL-3.0. Independent Swift implementation.

import XCTest
import CommonCrypto
@testable import xdrip

final class ICanI6ProtocolTests: XCTestCase {

    func hex(_ s: String) -> Data {
        let chars = Array(s.filter { !$0.isWhitespace })
        var data = Data()
        var i = 0
        while i + 1 < chars.count {
            data.append(UInt8(String(chars[i...i + 1]), radix: 16)!)
            i += 2
        }
        return data
    }

    let t6Challenge = Data([0xF1, 0x18, 0x6B, 0xD2])
    let t3Challenge = Data([0x30, 0x13, 0xAA, 0x84])
    let t6Frame = "48 03 02 3B AB 61 F4 F5 B4 2F 9F 48 79 A9 05 C0 A1 26 F9"
    let iphoneFrame = "12 00 02 C1 CD 90 F4 FD AF 6C 42 AC D5 C9 87 B6 52 2B 7D"
    let snFrame = "53 4E 14 2A 52 02 64 91 27 B6 F5 23 0B A8 69 09 76 25 07 AD 3A 91 00"

    func testIvLayout() {
        XCTAssertEqual(ICanI6Protocol.iv(challenge: t6Challenge), hex("00 F1 00 00 00 00 18 00 00 00 6B 00 00 00 00 D2"))
    }

    func testChallengeExtraction() {
        XCTAssertEqual(ICanI6Protocol.challenge(from: hex("06 F3 01 F1 18 6B D2")), t6Challenge)
        XCTAssertNil(ICanI6Protocol.challenge(from: hex("1C F4 01")))
        XCTAssertNil(ICanI6Protocol.challenge(from: hex("06 F3 01 F1 18 6B")))
        XCTAssertNil(ICanI6Protocol.challenge(from: hex("06 F3 01 F1 18 6B D2 00")))
    }

    // iCGM-t6, OLD family, seq 0x0348 = 840 -> 525 -> 5.25 mmol/L
    func testT6LiveVector() {
        XCTAssertEqual(ICanI6Protocol.parseMeasurement(hex(t6Frame), challenge: t6Challenge, family: .old), .live(seq: 840, rawField: 0x020D, status: 0x80))
        XCTAssertEqual(ICanI6Protocol.mmol(rawField: 0x020D), 5.25, accuracy: 0.0001)
    }

    // official iPhone app capture, iCGM-t3, NEW family, seq 18 (warm-up: raw field only)
    func testIphoneCaptureLiveVector() {
        XCTAssertEqual(ICanI6Protocol.parseMeasurement(hex(iphoneFrame), challenge: t3Challenge, family: .new), .live(seq: 18, rawField: 0xF6DB, status: 0x80))
        XCTAssertEqual(ICanI6Protocol.mmol(rawField: 0xF6DB), 17.55, accuracy: 0.0001)
        XCTAssertEqual(ICanI6Protocol.nibble(rawField: 0xF6DB), 0xF)
    }

    func testWrongFamilyIsRejected() {
        guard case .rejected(let r, _) = ICanI6Protocol.parseMeasurement(hex(iphoneFrame), challenge: t3Challenge, family: .old) else { return XCTFail() }
        XCTAssertEqual(r, "DECRYPT")
    }

    func testWrongChallengeIsRejected() {
        guard case .rejected = ICanI6Protocol.parseMeasurement(hex(t6Frame), challenge: t3Challenge, family: .old) else { return XCTFail() }
    }

    func testNoChallengeIsRejected() {
        guard case .rejected(let r, let raw) = ICanI6Protocol.parseMeasurement(hex(t6Frame), challenge: nil, family: .old) else { return XCTFail() }
        XCTAssertEqual(r, "NO-CHALLENGE")
        XCTAssertEqual(raw, hex(t6Frame))
    }

    func testOuterSeqMismatchIsRejected() {
        var frame = hex(t6Frame)
        frame[0] = 0x49
        guard case .rejected(let r, _) = ICanI6Protocol.parseMeasurement(frame, challenge: t6Challenge, family: .old) else { return XCTFail() }
        XCTAssertEqual(r, "SEQ-MISMATCH")
    }

    func testWrongLengthIsRejected() {
        let frame = Data(hex(t6Frame).prefix(18))
        guard case .rejected(let r, _) = ICanI6Protocol.parseMeasurement(frame, challenge: t6Challenge, family: .old) else { return XCTFail() }
        XCTAssertEqual(r, "LENGTH")
        guard case .rejected(let r2, _) = ICanI6Protocol.parseMeasurement(Data(), challenge: t6Challenge, family: .old) else { return XCTFail() }
        XCTAssertEqual(r2, "LENGTH")
    }

    // SN glucose batch generated for this plan: base 840, records 0x020D, 0x020E; OLD family, t6Challenge
    func testSnGlucoseHistoryVector() {
        XCTAssertEqual(ICanI6Protocol.parseMeasurement(hex(snFrame), challenge: t6Challenge, family: .old), .history(baseSeq: 840, rawFields: [0x020D, 0x020E]))
    }

    func testSnOriginalIsIgnoredAndBadEnvelopeRejected() {
        var original = hex(snFrame)
        original[5] = 0x01
        XCTAssertEqual(ICanI6Protocol.parseMeasurement(original, challenge: nil, family: .old), .historyOriginal)
        XCTAssertEqual(ICanI6Protocol.parseMeasurement(original, challenge: t6Challenge, family: .old), .historyOriginal)

        guard case .rejected(let r, _) = ICanI6Protocol.parseMeasurement(hex(snFrame), challenge: t3Challenge, family: .old) else { return XCTFail() }
        XCTAssertTrue(["HISTORY-ENVELOPE", "DECRYPT"].contains(r), r)

        guard case .rejected(let r2, _) = ICanI6Protocol.parseMeasurement(hex(snFrame), challenge: nil, family: .old) else { return XCTFail() }
        XCTAssertEqual(r2, "NO-CHALLENGE")

        // too short
        guard case .rejected(let r3, _) = ICanI6Protocol.parseMeasurement(hex("53 4E 04 2A 52 02 00"), challenge: t6Challenge, family: .old) else { return XCTFail() }
        XCTAssertEqual(r3, "LENGTH")
    }

    func testKeyFamilySelection() {
        XCTAssertEqual(ICanI6Protocol.keyFamily(serial: "ABCDEFGHIJ05XYZ", softwareVersion: nil).family, .new)
        XCTAssertEqual(ICanI6Protocol.keyFamily(serial: "ABCDEFGHIJ03XYZ", softwareVersion: nil).family, .old)
        XCTAssertEqual(ICanI6Protocol.keyFamily(serial: "SHORT", softwareVersion: "V1.0.0.00007").source, "software")
        XCTAssertEqual(ICanI6Protocol.keyFamily(serial: "SHORT", softwareVersion: "V1.0.0.00007").family, .new)
        let fallback = ICanI6Protocol.keyFamily(serial: nil, softwareVersion: nil)
        XCTAssertEqual(fallback.family, .old)
        XCTAssertEqual(fallback.source, "default")
        XCTAssertEqual(ICanI6Protocol.keyFamily(serial: "ABCDEFGHIJ05XYZ", softwareVersion: nil).source, "serial")
        // non hex selector falls through to default
        XCTAssertEqual(ICanI6Protocol.keyFamily(serial: "ABCDEFGHIJZZXYZ", softwareVersion: nil).source, "default")
        XCTAssertEqual(ICanI6KeyFamily.old.other, .new)
        XCTAssertEqual(ICanI6KeyFamily.new.other, .old)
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

    func testDecryptRejectsInvalidInput() {
        let key = ICanI6Protocol.key(.old)
        let iv = ICanI6Protocol.iv(challenge: t6Challenge)
        XCTAssertNil(ICanI6Protocol.decryptCBC(Data(), key: key, iv: iv))
        XCTAssertNil(ICanI6Protocol.decryptCBC(Data(repeating: 0, count: 15), key: key, iv: iv))
        XCTAssertEqual(key.count, 16)
        XCTAssertEqual(ICanI6Protocol.key(.new).count, 16)
    }

    func testLogLine() {
        XCTAssertEqual(ICanI6Protocol.logLine(.rejected(reason: "LENGTH", raw: hex("01 AB"))), "ICAN-PKT;type=rejected;reason=LENGTH;raw=01AB")
        XCTAssertEqual(ICanI6Protocol.logLine(.unknown(raw: hex("0A"))), "ICAN-PKT;type=unknown;raw=0A")
        XCTAssertTrue(ICanI6Protocol.logLine(.live(seq: 840, rawField: 0x020D, status: 0x80)).hasPrefix("ICAN-PKT;type=live;seq=840"))
    }
    // MARK: - final review fixes

    func testSelectorMustBeTwoHexDigits() {
        XCTAssertEqual(ICanI6Protocol.keyFamily(serial: "ABCDEFGHIJ+5XYZ", softwareVersion: nil).source, "default")
        XCTAssertEqual(ICanI6Protocol.keyFamily(serial: "ABCDEFGHIJ-1XYZ", softwareVersion: nil).source, "default")
        let software = ICanI6Protocol.keyFamily(serial: "ABCDEFGHIJ+5XYZ", softwareVersion: "V1.0.0.00007")
        XCTAssertEqual(software.source, "software")
        XCTAssertEqual(software.family, .new)
    }

    /// SN glucose frame around the given plaintext, OLD family, t6Challenge
    private func snFrame(plaintext: [UInt8]) -> Data {
        let key = ICanI6Protocol.key(.old)
        let iv = ICanI6Protocol.iv(challenge: t6Challenge)
        var out = [UInt8](repeating: 0, count: plaintext.count + 32)
        var outLength = 0
        let status = key.withUnsafeBytes { k in
            iv.withUnsafeBytes { v in
                CCCrypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                        k.baseAddress, key.count, v.baseAddress, plaintext, plaintext.count, &out, out.count, &outLength)
            }
        }
        XCTAssertEqual(status, CCCryptorStatus(kCCSuccess))
        let body: [UInt8] = [0x2A, 0x52, 0x02] + out[0..<outLength] + [0x00]
        return Data([0x53, 0x4E, UInt8(body.count)] + body)
    }

    func testHistoryEnvelopeNeedsAtLeastFourBytes() {
        guard case .rejected(let r, _) = ICanI6Protocol.parseMeasurement(snFrame(plaintext: [0x55, 0x48, 0xAA]), challenge: t6Challenge, family: .old) else { return XCTFail() }
        XCTAssertEqual(r, "HISTORY-ENVELOPE")
        XCTAssertEqual(ICanI6Protocol.parseMeasurement(snFrame(plaintext: [0x55, 0x48, 0x03, 0xAA]), challenge: t6Challenge, family: .old), .history(baseSeq: 840, rawFields: []))
    }

    func testMissingValueMarkers() {
        XCTAssertTrue(ICanI6Protocol.isMissingValueMarker(rawField: 0xFFFF))
        XCTAssertTrue(ICanI6Protocol.isMissingValueMarker(rawField: 0x0FFF))
        XCTAssertTrue(ICanI6Protocol.isMissingValueMarker(rawField: 0x1FFF))
        XCTAssertFalse(ICanI6Protocol.isMissingValueMarker(rawField: 0x0FFE))
        XCTAssertFalse(ICanI6Protocol.isMissingValueMarker(rawField: 0x120D))
        XCTAssertFalse(ICanI6Protocol.isMissingValueMarker(rawField: 0))
    }
}
