// Protocol facts from JugglucoNG (https://github.com/Naitskaut/JugglucoNG, docs/ican-cgm-protocol.md and drivers/icanhealth), GPL-3.0. Independent Swift implementation.

import Foundation

/// constants for the iCan i6 passive co-listener
enum ConstantsICanI6 {

    // MARK: - UUIDs (16 bit)

    /// continuous glucose monitoring service
    static let cgmServiceUUID = "181F"

    /// device information service
    static let deviceInfoServiceUUID = "180A"

    /// glucose measurement, notify
    static let measurementUUID = "2AA7"

    /// CGM specific ops control point, indicate (carries the challenge)
    static let specificOpsUUID = "2AAC"

    /// record access control point, indicate
    static let racpUUID = "2A52"

    /// CGM status, read
    static let statusUUID = "2AA9"

    /// CGM session start time, read
    static let sessionStartUUID = "2AAA"

    /// model number string
    static let modelUUID = "2A24"

    /// serial number string
    static let serialUUID = "2A25"

    /// software revision string
    static let softwareUUID = "2A28"

    // MARK: - glucose keys

    /// glucose key of the old family (ASCII, 16 bytes)
    static let oldGlucoseKeyASCII = "4&13E6G24w6ZL3rF"

    /// glucose key of the new family (ASCII, 16 bytes)
    static let newGlucoseKeyASCII = "y67BbdK!3qN?75t8"

    // MARK: - i6 profile

    /// minutes between two readings
    static let readingIntervalMinutes = 3

    /// live packets with a seq below this are warm-up and not stored
    static let liveWarmupSeq = 120

    /// history records with a seq below this are warm-up and not stored
    static let historyWarmupSeq = 30

    /// warm-up duration shown in the UI, minutes
    static let displayedWarmupMinutes = 30.0

    /// sensor life, days
    static let sensorLifeDays = 15.0

    // MARK: - value limits

    /// lower limit of valid values, mmol/L
    static let minValidMmol = 2.2

    /// upper limit of valid values, mmol/L
    static let maxValidMmol = 25.0

    /// mg/dL value used for readings below minValidMmol
    static let clampLowMgDl = 40.0

    /// mg/dL value used for readings above maxValidMmol
    static let clampHighMgDl = 450.0

    // MARK: - session and watchdog

    /// a seq drop of at least this much means a new sensor session
    static let newSessionSeqDrop = 30

    /// maximum accepted difference between sensor clock and phone clock, seconds
    static let clockMismatchSeconds: TimeInterval = 120

    /// resubscribe when no valid packet arrived for this long, seconds
    static let resubscribeAfterSeconds: TimeInterval = 600

    /// release the connection when no valid packet arrived for this long, seconds
    static let releaseAfterSeconds: TimeInterval = 1200

    /// delays between reconnect attempts, seconds
    static let reconnectDelays: [TimeInterval] = [5, 10, 15]

    /// expected interval between two loop readings, seconds
    static let loopExpectedIntervalSeconds: TimeInterval = 180
}
