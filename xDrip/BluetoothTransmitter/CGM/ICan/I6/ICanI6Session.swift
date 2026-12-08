// Protocol facts from JugglucoNG (https://github.com/Naitskaut/JugglucoNG, docs/ican-cgm-protocol.md and drivers/icanhealth), GPL-3.0. Independent Swift implementation.

import Foundation

/// one glucose reading produced by the session
struct ICanI6Reading: Equatable {
    let seq: Int
    let timeStamp: Date
    /// value as sent by the sensor, mmol/L
    let rawMmol: Double
    /// value to store, possibly clamped
    let mgDl: Double
    /// true if mgDl is a clamped value
    let clamped: Bool
    let fromHistory: Bool
}

/// sequence number (minutes since sensor start) paired with the moment it was observed
struct ICanI6Anchor: Codable, Equatable {
    let seq: Int
    let date: Date
}

/// a history batch received before any anchor exists
struct ICanI6PendingHistory: Codable, Equatable {
    let baseSeq: Int
    let rawFields: [Int]
}

/// persistent (by the caller) state of the i6 session
struct ICanI6SessionState: Codable, Equatable {
    /// reference for all time stamps: newest live packet, or the status minutes
    var anchor: ICanI6Anchor?
    var lastLiveSeq: Int?
    /// emitted sequence numbers and their time stamps, kept 48 hours (dedupe only)
    var seenSeqs: [Int: Date] = [:]
    /// history received while no anchor existed
    var pendingHistory: [ICanI6PendingHistory] = []
    /// a live packet that may belong to a new sensor, waiting for a second consistent packet
    var suspect: ICanI6Anchor?
    /// raw fields of live packets with 30 <= seq < 120, kept to compare with history later
    var warmupLiveFields: [Int: Int] = [:]

    enum CodingKeys: String, CodingKey {
        case anchor, lastLiveSeq, seenSeqs, pendingHistory, suspect, warmupLiveFields
    }
}

extension ICanI6SessionState {

    /// tolerant: a missing or unreadable field gets the value of a fresh state, so the session is kept
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func value<T: Decodable>(_ type: T.Type, _ key: CodingKeys) -> T? {
            (try? container.decodeIfPresent(type, forKey: key)) ?? nil
        }
        let fresh = ICanI6SessionState()
        self = fresh
        anchor = value(ICanI6Anchor.self, .anchor) ?? fresh.anchor
        lastLiveSeq = value(Int.self, .lastLiveSeq) ?? fresh.lastLiveSeq
        seenSeqs = value([Int: Date].self, .seenSeqs) ?? fresh.seenSeqs
        pendingHistory = value([ICanI6PendingHistory].self, .pendingHistory) ?? fresh.pendingHistory
        suspect = value(ICanI6Anchor.self, .suspect) ?? fresh.suspect
        warmupLiveFields = value([Int: Int].self, .warmupLiveFields) ?? fresh.warmupLiveFields
    }
}

struct ICanI6SessionResult {
    /// oldest first
    let readings: [ICanI6Reading]
    /// set when a new sensor session was confirmed
    let newSessionStart: Date?
    let log: [String]
}

/// pure session logic: no I/O, state is passed in and out
enum ICanI6Session {

    /// a live packet may be this much ahead of its anchor before it is considered too new
    private static let futureToleranceSeconds: TimeInterval = 60
    /// a second packet confirms a suspected new session if it is at most this many steps above the first
    private static let confirmWindow = 15
    /// a suspect older than this can no longer be confirmed (it may be from an earlier connection)
    private static let suspectMaxAgeSeconds: TimeInterval = 15 * 60
    /// seenSeqs only dedupes repeated packets, which arrive within a few cycles
    private static let seenRetention: TimeInterval = 48 * 3600
    /// history may reach back one sensor life from the anchor (one step = one minute)
    private static let historyWindowPastSteps = Int(ConstantsICanI6.sensorLifeDays * 1440)
    /// history may be at most one reading interval ahead of the anchor
    private static let historyWindowFutureSteps = ConstantsICanI6.readingIntervalMinutes

    // MARK: - API

    static func process(_ packet: ICanI6Packet, state: inout ICanI6SessionState, receivedAt: Date) -> ICanI6SessionResult {
        switch packet {
        case let .live(seq, rawField, _):
            return processLive(seq: seq, rawField: rawField, state: &state, receivedAt: receivedAt)
        case let .history(baseSeq, rawFields):
            return processHistory(baseSeq: baseSeq, rawFields: rawFields, state: &state, receivedAt: receivedAt)
        case .historyOriginal, .rejected, .unknown:
            return ICanI6SessionResult(readings: [], newSessionStart: nil, log: [])
        }
    }

    /// minutes since sensor start as read from 2AA9. Anchors the session if no anchor exists yet
    static func applyStatus(minutes: Int, state: inout ICanI6SessionState, readAt: Date) -> ICanI6SessionResult {
        var log = [String]()
        if state.anchor == nil {
            state.anchor = ICanI6Anchor(seq: minutes, date: readAt)
            log.append("ICAN-STATUS-ANCHOR minutes=\(minutes)")
        } else {
            log.append("ICAN-STATUS minutes=\(minutes)")
        }
        let readings = drainPending(state: &state, receivedAt: readAt, log: &log)
        return ICanI6SessionResult(readings: readings, newSessionStart: nil, log: log)
    }

    /// held history can no longer be placed in time once the connection is gone or the next official cycle
    /// started (a new challenge while xDrip holds the link)
    static func connectionClosed(state: inout ICanI6SessionState) -> [String] {
        let log = state.pendingHistory.map {
            "HISTORY-DROPPED-NO-ANCHOR baseSeq=\($0.baseSeq) count=\($0.rawFields.count)"
        }
        state.pendingHistory = []
        return log
    }

    static func sensorStart(_ state: ICanI6SessionState) -> Date? {
        state.anchor.map { $0.date.addingTimeInterval(-Double($0.seq) * 60) }
    }

    // MARK: - live

    private static func processLive(seq: Int, rawField: Int, state: inout ICanI6SessionState, receivedAt: Date) -> ICanI6SessionResult {
        var log = [String]()
        var newSessionStart: Date?

        // a suspected new session is confirmed or dropped by the next live packet
        if let suspect = state.suspect {
            if receivedAt.timeIntervalSince(suspect.date) > suspectMaxAgeSeconds {
                state.suspect = nil
                log.append("SESSION-SUSPECT-EXPIRED seq=\(seq) suspect=\(suspect.seq)")
            } else if seq > suspect.seq && seq <= suspect.seq + confirmWindow {
                // history held since the suspect packet belongs to the new sensor: keep it across the reset
                let held = state.pendingHistory
                state = ICanI6SessionState()
                state.pendingHistory = held
                log.append("SESSION-NEW seq=\(seq)")
                newSessionStart = receivedAt.addingTimeInterval(-Double(seq) * 60)
            } else {
                state.suspect = nil
                log.append("SESSION-SUSPECT-CLEARED seq=\(seq) suspect=\(suspect.seq)")
            }
        }

        if newSessionStart == nil, let last = state.lastLiveSeq, seq < last - ConstantsICanI6.newSessionSeqDrop {
            state.suspect = ICanI6Anchor(seq: seq, date: receivedAt)
            log.append("SESSION-SUSPECT seq=\(seq) last=\(last)")
            return ICanI6SessionResult(readings: [], newSessionStart: nil, log: log)
        }

        // only a newer live packet moves the anchor. A repeated seq keeps the earliest receipt, a slightly
        // lower seq (late or replayed) is placed against the existing anchor
        let time: Date
        if let anchor = state.anchor, let last = state.lastLiveSeq, seq <= last {
            time = anchor.date.addingTimeInterval(-Double(anchor.seq - seq) * 60)
        } else {
            state.anchor = ICanI6Anchor(seq: seq, date: receivedAt)
            state.lastLiveSeq = seq
            time = receivedAt
        }

        var readings = [ICanI6Reading]()
        if seq < ConstantsICanI6.liveWarmupSeq {
            log.append("WARMUP-LIVE-DROPPED seq=\(seq)")
            if seq >= ConstantsICanI6.historyWarmupSeq {
                state.warmupLiveFields[seq] = rawField
            }
        } else if let reading = emit(seq: seq, rawField: rawField, time: time, fromHistory: false,
                                     state: &state, now: receivedAt, log: &log) {
            readings.append(reading)
        }

        readings += drainPending(state: &state, receivedAt: receivedAt, log: &log)
        return ICanI6SessionResult(readings: readings.sorted { $0.seq < $1.seq }, newSessionStart: newSessionStart, log: log)
    }

    // MARK: - history

    private static func processHistory(baseSeq: Int, rawFields: [Int], state: inout ICanI6SessionState, receivedAt: Date) -> ICanI6SessionResult {
        var log = [String]()
        // while a new session is suspected the anchor may belong to the old sensor, so history waits
        guard state.anchor != nil, state.suspect == nil else {
            state.pendingHistory.append(ICanI6PendingHistory(baseSeq: baseSeq, rawFields: rawFields))
            log.append("HISTORY-HELD baseSeq=\(baseSeq) count=\(rawFields.count)")
            return ICanI6SessionResult(readings: [], newSessionStart: nil, log: log)
        }
        let readings = applyHistory(baseSeq: baseSeq, rawFields: rawFields, state: &state, receivedAt: receivedAt, log: &log)
        return ICanI6SessionResult(readings: readings, newSessionStart: nil, log: log)
    }

    private static func drainPending(state: inout ICanI6SessionState, receivedAt: Date, log: inout [String]) -> [ICanI6Reading] {
        guard state.anchor != nil, state.suspect == nil, !state.pendingHistory.isEmpty else { return [] }
        let pending = state.pendingHistory
        state.pendingHistory = []
        return pending.flatMap {
            applyHistory(baseSeq: $0.baseSeq, rawFields: $0.rawFields, state: &state, receivedAt: receivedAt, log: &log)
        }
    }

    private static func applyHistory(baseSeq: Int, rawFields: [Int], state: inout ICanI6SessionState, receivedAt: Date, log: inout [String]) -> [ICanI6Reading] {
        guard let anchor = state.anchor else { return [] }
        var readings = [ICanI6Reading]()
        for (i, field) in rawFields.enumerated() {
            let seq = baseSeq + 3 * i
            if seq < ConstantsICanI6.historyWarmupSeq {
                log.append("HISTORY-WARMUP-DROPPED seq=\(seq)")
                continue
            }
            if seq < anchor.seq - historyWindowPastSteps || seq > anchor.seq + historyWindowFutureSteps {
                log.append("HISTORY-OUT-OF-WINDOW seq=\(seq)")
                continue
            }
            let time = anchor.date.addingTimeInterval(-Double(anchor.seq - seq) * 60)
            if time > receivedAt.addingTimeInterval(futureToleranceSeconds) {
                log.append("HISTORY-FUTURE-DROPPED seq=\(seq)")
                continue
            }
            if let live = state.warmupLiveFields[seq] {
                log.append("ICAN-WARMUP-COMPARE seq=\(seq) live=\(live) history=\(field)")
            }
            if let reading = emit(seq: seq, rawField: field, time: time, fromHistory: true,
                                  state: &state, now: receivedAt, log: &log) {
                readings.append(reading)
            }
        }
        return readings
    }

    // MARK: - value rules

    /// dedupe, range rules and clamping. Returns nil if nothing is to be emitted
    private static func emit(seq: Int, rawField: Int, time: Date, fromHistory: Bool, state: inout ICanI6SessionState,
                             now: Date, log: inout [String]) -> ICanI6Reading? {
        if let stored = state.seenSeqs[seq] {
            if abs(stored.timeIntervalSince(time)) > ConstantsICanI6.clockMismatchSeconds {
                log.append("CLOCK-MISMATCH seq=\(seq) stored=\(stored.timeIntervalSince1970) computed=\(time.timeIntervalSince1970)")
            }
            return nil
        }

        if ICanI6Protocol.isMissingValueMarker(rawField: rawField) {
            log.append("ICAN-MARKER-DROPPED seq=\(seq) raw=0x\(String(format: "%04X", rawField))")
            return nil
        }

        let mmol = ICanI6Protocol.mmol(rawField: rawField)
        var mgDl = mmol * ConstantsBloodGlucose.mmollToMgdl
        var clamped = false
        if mmol == 0 {
            log.append("OUT-OF-RANGE seq=\(seq) raw=\(rawField) dropped")
            return nil
        } else if mmol < ConstantsICanI6.minValidMmol {
            mgDl = ConstantsICanI6.clampLowMgDl
            clamped = true
            log.append("OUT-OF-RANGE seq=\(seq) mmol=\(mmol) clamped=\(mgDl)")
        } else if mmol > ConstantsICanI6.maxValidMmol {
            mgDl = ConstantsICanI6.clampHighMgDl
            clamped = true
            log.append("OUT-OF-RANGE seq=\(seq) mmol=\(mmol) clamped=\(mgDl)")
        }

        state.seenSeqs = state.seenSeqs.filter { $0.value > now.addingTimeInterval(-seenRetention) }
        state.seenSeqs[seq] = time
        return ICanI6Reading(seq: seq, timeStamp: time, rawMmol: mmol, mgDl: mgDl, clamped: clamped, fromHistory: fromHistory)
    }
}
