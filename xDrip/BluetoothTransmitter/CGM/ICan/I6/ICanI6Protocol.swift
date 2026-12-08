// Protocol facts from JugglucoNG (https://github.com/Naitskaut/JugglucoNG, docs/ican-cgm-protocol.md and drivers/icanhealth), GPL-3.0. Independent Swift implementation.

import Foundation
import CommonCrypto

/// glucose key family of an i6 sensor
enum ICanI6KeyFamily: String, Codable {
    case old, new

    /// the other family
    var other: ICanI6KeyFamily { self == .old ? .new : .old }
}

/// a decoded iCan i6 measurement frame
enum ICanI6Packet: Equatable {
    case live(seq: Int, rawField: Int, status: UInt8)
    case history(baseSeq: Int, rawFields: [Int])
    /// subtype 01 batch, recognised but ignored
    case historyOriginal
    /// reason is one of "NO-CHALLENGE", "LENGTH", "DECRYPT", "SEQ-MISMATCH", "HISTORY-ENVELOPE"
    case rejected(reason: String, raw: Data)
    case unknown(raw: Data)
}

/// passive decoder, the sensor is never written to
enum ICanI6Protocol {

    private static let livePacketLength = 19
    private static let challengeLength = 7

    // MARK: - challenge and IV

    /// challenge from a 2AAC indication: exactly 7 bytes, 06 F3 01 c0 c1 c2 c3
    static func challenge(from opsIndication: Data) -> Data? {
        let b = Array(opsIndication)
        guard b.count == challengeLength, b[0] == 0x06, b[1] == 0xF3, b[2] == 0x01 else { return nil }
        return Data(b[3..<7])
    }

    /// 16 zero bytes, c0..c3 at indexes 1, 6, 10, 15
    static func iv(challenge: Data) -> Data {
        var iv = [UInt8](repeating: 0, count: 16)
        let c = Array(challenge)
        guard c.count == 4 else { return Data(iv) }
        iv[1] = c[0]
        iv[6] = c[1]
        iv[10] = c[2]
        iv[15] = c[3]
        return Data(iv)
    }

    // MARK: - crypto

    /// AES-128-CBC decrypt, PKCS7 validated and stripped here; invalid input or padding gives nil
    static func decryptCBC(_ ciphertext: Data, key: Data, iv: Data) -> Data? {
        guard key.count == kCCKeySizeAES128, iv.count == kCCBlockSizeAES128,
              !ciphertext.isEmpty, ciphertext.count % kCCBlockSizeAES128 == 0 else { return nil }

        var output = [UInt8](repeating: 0, count: ciphertext.count + kCCBlockSizeAES128)
        var outLength = 0
        let status = key.withUnsafeBytes { keyPtr in
            iv.withUnsafeBytes { ivPtr in
                ciphertext.withUnsafeBytes { dataPtr in
                    CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), 0,
                            keyPtr.baseAddress, key.count, ivPtr.baseAddress,
                            dataPtr.baseAddress, ciphertext.count,
                            &output, output.count, &outLength)
                }
            }
        }
        guard status == kCCSuccess, outLength == ciphertext.count, outLength > 0 else { return nil }

        let plain = Array(output[0..<outLength])
        guard let padByte = plain.last else { return nil }
        let pad = Int(padByte)
        guard pad >= 1, pad <= kCCBlockSizeAES128, pad <= plain.count else { return nil }
        guard plain[(plain.count - pad)...].allSatisfy({ $0 == padByte }) else { return nil }
        return Data(plain[0..<(plain.count - pad)])
    }

    static func key(_ family: ICanI6KeyFamily) -> Data {
        switch family {
        case .old: return Data(ConstantsICanI6.oldGlucoseKeyASCII.utf8)
        case .new: return Data(ConstantsICanI6.newGlucoseKeyASCII.utf8)
        }
    }

    /// selector is characters 10..<12 of the trimmed serial (else software version), exactly two hex digits; 0x04...0x07 is NEW
    static func keyFamily(serial: String?, softwareVersion: String?) -> (family: ICanI6KeyFamily, source: String) {
        if let selector = selector(from: serial) {
            return (family(forSelector: selector), "serial")
        }
        if let selector = selector(from: softwareVersion) {
            return (family(forSelector: selector), "software")
        }
        return (.old, "default")
    }

    private static func family(forSelector selector: Int) -> ICanI6KeyFamily {
        (0x04...0x07).contains(selector) ? .new : .old
    }

    private static func selector(from string: String?) -> Int? {
        guard let trimmed = string?.trimmingCharacters(in: .whitespacesAndNewlines), trimmed.count >= 12 else { return nil }
        let selector = Array(trimmed)[10..<12]
        // Int(_:radix:) would also accept a sign ("+5", "-1")
        guard selector.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }
        return Int(String(selector), radix: 16)
    }

    // MARK: - parsing

    static func parseMeasurement(_ data: Data, challenge: Data?, family: ICanI6KeyFamily) -> ICanI6Packet {
        let b = Array(data)

        if b.count >= 2, b[0] == 0x53, b[1] == 0x4E {
            return parseHistory(b, raw: data, challenge: challenge, family: family)
        }

        guard b.count == livePacketLength else { return .rejected(reason: "LENGTH", raw: data) }
        guard let challenge = challenge, challenge.count == 4 else { return .rejected(reason: "NO-CHALLENGE", raw: data) }

        // b[2] is expected to be 0x02; a different value is only worth a log line, not a rejection
        let seq = Int(b[0]) | (Int(b[1]) << 8)
        guard let p = decryptCBC(Data(b[3..<19]), key: key(family), iv: iv(challenge: challenge)).map(Array.init),
              p.count == 13, p[0] == 0x0D else {
            return .rejected(reason: "DECRYPT", raw: data)
        }
        guard (Int(p[4]) | (Int(p[5]) << 8)) == seq else { return .rejected(reason: "SEQ-MISMATCH", raw: data) }

        return .live(seq: seq, rawField: Int(p[2]) | (Int(p[3]) << 8), status: p[1])
    }

    /// SN batch: 53 4E len 2A 52 subtype ciphertext trailer
    private static func parseHistory(_ b: [UInt8], raw: Data, challenge: Data?, family: ICanI6KeyFamily) -> ICanI6Packet {
        // len != count - 3 would only be logged
        guard b.count >= 8 else { return .rejected(reason: "LENGTH", raw: raw) }
        guard b[3] == 0x2A, b[4] == 0x52 else { return .unknown(raw: raw) }
        switch b[5] {
        case 0x01:
            return .historyOriginal
        case 0x02:
            break
        default:
            return .unknown(raw: raw)
        }
        guard let challenge = challenge, challenge.count == 4 else { return .rejected(reason: "NO-CHALLENGE", raw: raw) }
        // last byte is a trailer
        let cipher = Data(b[6..<(b.count - 1)])
        guard let p = decryptCBC(cipher, key: key(family), iv: iv(challenge: challenge)).map(Array.init) else {
            return .rejected(reason: "DECRYPT", raw: raw)
        }
        // 55, base_lo, base_hi, AA: a shorter plaintext would read the trailer as base
        guard p.count >= 4, p[0] == 0x55, p[p.count - 1] == 0xAA else { return .rejected(reason: "HISTORY-ENVELOPE", raw: raw) }

        let base = Int(p[1]) | (Int(p[2]) << 8)
        let lastIndex = p.count - 1
        var fields = [Int]()
        var offset = 3
        while offset + 2 <= lastIndex {
            fields.append(Int(p[offset]) | (Int(p[offset + 1]) << 8))
            offset += 2
        }
        return .history(baseSeq: base, rawFields: fields)
    }

    // MARK: - values

    static func mmol(rawField: Int) -> Double { Double(rawField & 0x0FFF) / 100.0 }

    /// raw 0xFFFF or a masked value of 0x0FFF (40.95 mmol/L, physically impossible) marks a missing value.
    /// The nibble alone is no marker: it was seen constant at 0x1 on a working i6
    static func isMissingValueMarker(rawField: Int) -> Bool {
        rawField & 0xFFFF == 0xFFFF || rawField & 0x0FFF == 0x0FFF
    }

    static func nibble(rawField: Int) -> Int { (rawField >> 12) & 0x0F }

    /// 2AA9: first two bytes little endian
    static func statusMinutes(_ data: Data) -> Int? {
        let b = Array(data)
        guard b.count >= 2 else { return nil }
        return Int(b[0]) | (Int(b[1]) << 8)
    }

    // MARK: - identification

    static func isI6(model: String?, serial: String?, software: String?) -> Bool {
        let text = [model, serial, software]
            .compactMap { $0 }
            .map { $0.lowercased().replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ") }
            .joined(separator: " ")

        if ["i7e", "i7pro", "h7pro", "i7s", " i7"].contains(where: { text.contains($0) }) || text.hasPrefix("i7") { return false }
        if ["h6", "h3"].contains(where: { text.contains($0) }) { return false }
        if ["i6pro", "i6s", " i6", "t6"].contains(where: { text.contains($0) }) || text.hasPrefix("i6") { return true }
        return false
    }

    /// printable ASCII serial: trimmed, upper case; otherwise upper case hex
    static func sensorID(serialBytes: Data) -> String {
        let hexString = serialBytes.map { String(format: "%02X", $0) }.joined()
        guard !serialBytes.isEmpty, serialBytes.allSatisfy({ $0 >= 0x20 && $0 <= 0x7E }),
              let ascii = String(data: serialBytes, encoding: .ascii) else { return hexString }
        let trimmed = ascii.trimmingCharacters(in: .whitespaces).uppercased()
        return trimmed.isEmpty ? hexString : trimmed
    }

    // MARK: - logging

    static func logLine(_ packet: ICanI6Packet) -> String {
        func hex(_ d: Data) -> String { d.map { String(format: "%02X", $0) }.joined() }
        switch packet {
        case let .live(seq, rawField, status):
            return "ICAN-PKT;type=live;seq=\(seq);raw=0x\(String(format: "%04X", rawField));nibble=\(nibble(rawField: rawField));mmol=\(mmol(rawField: rawField));status=0x\(String(format: "%02X", status))"
        case let .history(baseSeq, rawFields):
            return "ICAN-PKT;type=history;baseSeq=\(baseSeq);count=\(rawFields.count);raw=\(rawFields.map { String(format: "%04X", $0) }.joined(separator: ","))"
        case .historyOriginal:
            return "ICAN-PKT;type=historyOriginal"
        case let .rejected(reason, raw):
            return "ICAN-PKT;type=rejected;reason=\(reason);raw=\(hex(raw))"
        case let .unknown(raw):
            return "ICAN-PKT;type=unknown;raw=\(hex(raw))"
        }
    }
}
