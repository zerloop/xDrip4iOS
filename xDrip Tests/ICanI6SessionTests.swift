// Protocol facts from JugglucoNG (https://github.com/Naitskaut/JugglucoNG, docs/ican-cgm-protocol.md and drivers/icanhealth), GPL-3.0. Independent Swift implementation.

import XCTest
@testable import xdrip

final class ICanI6SessionTests: XCTestCase {

    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func live(_ seq: Int, _ field: Int = 525) -> ICanI6Packet {
        .live(seq: seq, rawField: field, status: 0)
    }

    func testLiveReadingAfterWarmupIsStampedNowAndAnchors() {
        var state = ICanI6SessionState()
        let result = ICanI6Session.process(live(840), state: &state, receivedAt: t0)
        XCTAssertEqual(result.readings.count, 1)
        XCTAssertEqual(result.readings.first?.timeStamp, t0)
        XCTAssertEqual(result.readings.first?.seq, 840)
        XCTAssertEqual(result.readings.first?.fromHistory, false)
        XCTAssertEqual(ICanI6Session.sensorStart(state), t0.addingTimeInterval(-840 * 60))
        XCTAssertEqual(state.lastLiveSeq, 840)
    }

    func testLiveBelow120IsDroppedButHistoryFrom30IsKept() {
        var state = ICanI6SessionState()
        let r1 = ICanI6Session.process(live(60, 600), state: &state, receivedAt: t0)
        XCTAssertTrue(r1.readings.isEmpty)
        XCTAssertTrue(r1.log.contains { $0.contains("WARMUP-LIVE-DROPPED") })
        XCTAssertEqual(state.anchor, ICanI6Anchor(seq: 60, date: t0))

        let r2 = ICanI6Session.process(.history(baseSeq: 27, rawFields: [500, 510, 520]), state: &state, receivedAt: t0)
        XCTAssertEqual(r2.readings.map { $0.seq }, [30, 33])
        XCTAssertEqual(r2.readings.map { $0.timeStamp }, [t0.addingTimeInterval(-1800), t0.addingTimeInterval(-1620)])
        XCTAssertTrue(r2.readings.allSatisfy { $0.fromHistory })
    }

    func testLiveWarmupBelow30IsNotStoredForCompare() {
        var state = ICanI6SessionState()
        _ = ICanI6Session.process(live(20, 400), state: &state, receivedAt: t0)
        XCTAssertTrue(state.warmupLiveFields.isEmpty)
        _ = ICanI6Session.process(live(60, 600), state: &state, receivedAt: t0)
        XCTAssertEqual(state.warmupLiveFields, [60: 600])
    }

    func testWarmupCompareIsLogged() {
        var state = ICanI6SessionState()
        _ = ICanI6Session.process(live(60, 600), state: &state, receivedAt: t0)
        let result = ICanI6Session.process(.history(baseSeq: 60, rawFields: [600]), state: &state, receivedAt: t0)
        XCTAssertTrue(result.log.contains("ICAN-WARMUP-COMPARE seq=60 live=600 history=600"), "\(result.log)")
    }

    func testHistoryWithoutAnchorIsHeldUntilAnchor() {
        var state = ICanI6SessionState()
        let r1 = ICanI6Session.process(.history(baseSeq: 840, rawFields: [525]), state: &state, receivedAt: t0)
        XCTAssertTrue(r1.readings.isEmpty)
        XCTAssertTrue(r1.log.contains { $0.contains("HISTORY-HELD") })
        XCTAssertEqual(state.pendingHistory.count, 1)

        let r2 = ICanI6Session.process(live(846), state: &state, receivedAt: t0)
        XCTAssertEqual(r2.readings.map { $0.seq }, [840, 846])
        XCTAssertEqual(r2.readings.map { $0.timeStamp }, [t0.addingTimeInterval(-360), t0])
        XCTAssertTrue(state.pendingHistory.isEmpty)
    }

    func testStatusAnchorsHeldHistory() {
        var state = ICanI6SessionState()
        _ = ICanI6Session.process(.history(baseSeq: 840, rawFields: [525]), state: &state, receivedAt: t0)
        let result = ICanI6Session.applyStatus(minutes: 843, state: &state, readAt: t0)
        XCTAssertEqual(result.readings.map { $0.seq }, [840])
        XCTAssertEqual(result.readings.first?.timeStamp, t0.addingTimeInterval(-180))
        XCTAssertEqual(state.anchor, ICanI6Anchor(seq: 843, date: t0))
    }

    func testStatusDoesNotMoveExistingAnchor() {
        var state = ICanI6SessionState()
        _ = ICanI6Session.process(live(840), state: &state, receivedAt: t0)
        let result = ICanI6Session.applyStatus(minutes: 900, state: &state, readAt: t0.addingTimeInterval(60))
        XCTAssertTrue(result.readings.isEmpty)
        XCTAssertEqual(state.anchor, ICanI6Anchor(seq: 840, date: t0))
    }

    func testConnectionClosedDropsHeldHistory() {
        var state = ICanI6SessionState()
        _ = ICanI6Session.process(.history(baseSeq: 840, rawFields: [525]), state: &state, receivedAt: t0)
        let log = ICanI6Session.connectionClosed(state: &state)
        XCTAssertTrue(state.pendingHistory.isEmpty)
        XCTAssertTrue(log.contains { $0.contains("HISTORY-DROPPED-NO-ANCHOR") })
        XCTAssertTrue(ICanI6Session.connectionClosed(state: &state).isEmpty)
    }

    func testDuplicateSeqIsNotEmittedTwice() {
        var state = ICanI6SessionState()
        _ = ICanI6Session.process(live(840), state: &state, receivedAt: t0)
        let h1 = ICanI6Session.process(.history(baseSeq: 831, rawFields: [500, 510, 520]), state: &state, receivedAt: t0)
        XCTAssertEqual(h1.readings.map { $0.seq }, [831, 834, 837])
        let h2 = ICanI6Session.process(.history(baseSeq: 831, rawFields: [500, 510, 520]), state: &state, receivedAt: t0)
        XCTAssertTrue(h2.readings.isEmpty)
        // a history record for the live seq is not emitted again either
        let h3 = ICanI6Session.process(.history(baseSeq: 840, rawFields: [525]), state: &state, receivedAt: t0)
        XCTAssertTrue(h3.readings.isEmpty)
    }

    func testClockMismatchIsLoggedNotApplied() {
        var state = ICanI6SessionState()
        _ = ICanI6Session.process(live(840), state: &state, receivedAt: t0)
        _ = ICanI6Session.process(.history(baseSeq: 831, rawFields: [500]), state: &state, receivedAt: t0)
        let stored = state.seenSeqs[831]
        XCTAssertEqual(stored, t0.addingTimeInterval(-540))
        // anchor moves by 10 minutes of drift
        _ = ICanI6Session.process(live(852), state: &state, receivedAt: t0.addingTimeInterval(1320))
        let result = ICanI6Session.process(.history(baseSeq: 831, rawFields: [500]), state: &state, receivedAt: t0.addingTimeInterval(1320))
        XCTAssertTrue(result.readings.isEmpty)
        XCTAssertTrue(result.log.contains { $0.contains("CLOCK-MISMATCH") }, "\(result.log)")
        XCTAssertEqual(state.seenSeqs[831], stored)
    }

    func testFutureHistoryIsDropped() {
        var state = ICanI6SessionState()
        _ = ICanI6Session.process(live(840), state: &state, receivedAt: t0)
        let result = ICanI6Session.process(.history(baseSeq: 843, rawFields: [500, 500]), state: &state, receivedAt: t0)
        XCTAssertTrue(result.readings.isEmpty)
    }

    func testLowClampedTo40AndHighTo450() {
        var state = ICanI6SessionState()
        let low = ICanI6Session.process(live(840, 210), state: &state, receivedAt: t0)
        XCTAssertEqual(low.readings.first?.mgDl, 40)
        XCTAssertEqual(low.readings.first?.clamped, true)
        XCTAssertTrue(low.log.contains { $0.contains("OUT-OF-RANGE") })
        let high = ICanI6Session.process(live(843, 2600), state: &state, receivedAt: t0.addingTimeInterval(180))
        XCTAssertEqual(high.readings.first?.mgDl, 450)
        XCTAssertEqual(high.readings.first?.clamped, true)
        let normal = ICanI6Session.process(live(846, 525), state: &state, receivedAt: t0.addingTimeInterval(360))
        XCTAssertEqual(normal.readings.first?.clamped, false)
        XCTAssertEqual(normal.readings.first!.mgDl, 5.25 * ConstantsBloodGlucose.mmollToMgdl, accuracy: 0.001)
    }

    func testZeroIsDropped() {
        var state = ICanI6SessionState()
        let result = ICanI6Session.process(live(840, 0), state: &state, receivedAt: t0)
        XCTAssertTrue(result.readings.isEmpty)
        XCTAssertTrue(result.log.contains { $0.contains("OUT-OF-RANGE") })
        // the packet itself is valid, so it still anchors
        XCTAssertEqual(state.anchor, ICanI6Anchor(seq: 840, date: t0))
        XCTAssertEqual(state.lastLiveSeq, 840)
    }

    func testSingleLowerSequenceDoesNotStartNewSession() {
        var state = ICanI6SessionState(lastLiveSeq: 3000)
        let r1 = ICanI6Session.process(live(150), state: &state, receivedAt: t0)
        XCTAssertTrue(r1.readings.isEmpty)
        XCTAssertNil(r1.newSessionStart)
        XCTAssertNotNil(state.suspect)
        XCTAssertTrue(r1.log.contains { $0.contains("SESSION-SUSPECT") })

        let r2 = ICanI6Session.process(live(3003), state: &state, receivedAt: t0.addingTimeInterval(180))
        XCTAssertEqual(r2.readings.map { $0.seq }, [3003])
        XCTAssertNil(r2.newSessionStart)
        XCTAssertNil(state.suspect)
        XCTAssertTrue(r2.log.contains { $0.contains("SESSION-SUSPECT-CLEARED") })
    }

    func testTwoConsistentLowerSequencesStartNewSession() {
        var state = ICanI6SessionState(lastLiveSeq: 3000)
        _ = ICanI6Session.process(live(150), state: &state, receivedAt: t0)
        let t1 = t0.addingTimeInterval(180)
        let r2 = ICanI6Session.process(live(153), state: &state, receivedAt: t1)
        XCTAssertEqual(r2.newSessionStart, t1.addingTimeInterval(-153 * 60))
        XCTAssertEqual(r2.readings.map { $0.seq }, [153])
        XCTAssertNil(state.suspect)
        XCTAssertEqual(state.lastLiveSeq, 153)
        XCTAssertEqual(ICanI6Session.sensorStart(state), t1.addingTimeInterval(-153 * 60))
    }

    func testNewSessionInWarmupSetsAnchorWithoutReading() {
        var state = ICanI6SessionState(lastLiveSeq: 3000, seenSeqs: [2000: t0])
        _ = ICanI6Session.process(live(60), state: &state, receivedAt: t0)
        let t1 = t0.addingTimeInterval(180)
        let r2 = ICanI6Session.process(live(63), state: &state, receivedAt: t1)
        XCTAssertNotNil(r2.newSessionStart)
        XCTAssertTrue(r2.readings.isEmpty)
        XCTAssertEqual(state.anchor, ICanI6Anchor(seq: 63, date: t1))
        XCTAssertTrue(state.seenSeqs.isEmpty)
    }

    func testInconsistentSecondPacketClearsSuspect() {
        var state = ICanI6SessionState(lastLiveSeq: 3000)
        _ = ICanI6Session.process(live(150), state: &state, receivedAt: t0)
        // 200 is more than 15 above the suspect and still far below lastLiveSeq: becomes the new suspect
        let r = ICanI6Session.process(live(200), state: &state, receivedAt: t0.addingTimeInterval(180))
        XCTAssertNil(r.newSessionStart)
        XCTAssertEqual(state.suspect?.seq, 200)
    }

    func testHistoryInSuspectWindowIsDrainedAgainstNewAnchorOnConfirm() {
        var state = ICanI6SessionState(lastLiveSeq: 3000)
        _ = ICanI6Session.process(live(150), state: &state, receivedAt: t0)
        let h = ICanI6Session.process(.history(baseSeq: 141, rawFields: [500]), state: &state, receivedAt: t0.addingTimeInterval(60))
        XCTAssertTrue(h.readings.isEmpty)
        XCTAssertTrue(h.log.contains { $0.contains("HISTORY-HELD") })
        let t1 = t0.addingTimeInterval(180)
        let r = ICanI6Session.process(live(153), state: &state, receivedAt: t1)
        XCTAssertNotNil(r.newSessionStart)
        XCTAssertEqual(r.readings.map { $0.seq }, [141, 153])
        XCTAssertEqual(r.readings.first?.timeStamp, t1.addingTimeInterval(-12 * 60))
        XCTAssertTrue(state.pendingHistory.isEmpty)
    }

    func testHistoryInSuspectWindowIsDrainedAgainstOldAnchorOnClear() {
        var state = ICanI6SessionState(anchor: ICanI6Anchor(seq: 2997, date: t0.addingTimeInterval(-180)), lastLiveSeq: 2997)
        _ = ICanI6Session.process(live(150), state: &state, receivedAt: t0)
        let h = ICanI6Session.process(.history(baseSeq: 2988, rawFields: [500]), state: &state, receivedAt: t0.addingTimeInterval(60))
        XCTAssertTrue(h.readings.isEmpty)
        let t1 = t0.addingTimeInterval(180)
        let r = ICanI6Session.process(live(3003), state: &state, receivedAt: t1)
        XCTAssertNil(r.newSessionStart)
        XCTAssertEqual(r.readings.map { $0.seq }, [2988, 3003])
        XCTAssertEqual(r.readings.first?.timeStamp, t1.addingTimeInterval(-15 * 60))
    }

    func testStaleSuspectIsExpiredNotConfirmed() {
        var state = ICanI6SessionState(lastLiveSeq: 3000)
        _ = ICanI6Session.process(live(150), state: &state, receivedAt: t0)
        let r = ICanI6Session.process(live(153), state: &state, receivedAt: t0.addingTimeInterval(16 * 60))
        XCTAssertNil(r.newSessionStart)
        XCTAssertTrue(r.log.contains { $0.contains("SESSION-SUSPECT-EXPIRED") })
        // evaluated afresh: it becomes the new suspect
        XCTAssertEqual(state.suspect?.seq, 153)
        XCTAssertTrue(r.readings.isEmpty)
    }

    func testIgnoredPacketsChangeNothing() {
        var state = ICanI6SessionState()
        let before = state
        for p in [ICanI6Packet.historyOriginal, .rejected(reason: "DECRYPT", raw: Data()), .unknown(raw: Data())] {
            let r = ICanI6Session.process(p, state: &state, receivedAt: t0)
            XCTAssertTrue(r.readings.isEmpty)
        }
        XCTAssertEqual(state, before)
    }

    func testStateRoundTrips() throws {
        var state = ICanI6SessionState()
        _ = ICanI6Session.process(live(60, 600), state: &state, receivedAt: t0)
        _ = ICanI6Session.process(live(840), state: &state, receivedAt: t0)
        state.pendingHistory = [ICanI6PendingHistory(baseSeq: 1, rawFields: [2])]
        let data = try JSONEncoder().encode(state)
        XCTAssertEqual(try JSONDecoder().decode(ICanI6SessionState.self, from: data), state)
    }

    func testLegacyStateDecodes() throws {
        let state = try JSONDecoder().decode(ICanI6SessionState.self, from: Data(#"{"lastLiveSeq": 5}"#.utf8))
        XCTAssertEqual(state.lastLiveSeq, 5)
        XCTAssertNil(state.anchor)
        XCTAssertTrue(state.seenSeqs.isEmpty)
        XCTAssertTrue(state.pendingHistory.isEmpty)
        XCTAssertNil(state.suspect)
    }
}
