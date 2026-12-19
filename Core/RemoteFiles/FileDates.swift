import Foundation

/// Which dates can be passed to and from a server.
///
/// SMB and SFTP both send a date as a count of seconds since 1970 in an
/// unsigned number. The libraries underneath turn a `Date` into that count
/// without checking it fits, and stop the app when it doesn't, so every date
/// is checked here before it's handed over.
nonisolated enum FileDates {
    /// The last second SFTP has room for: its count is 32 bits, which runs
    /// out in 2106.
    static let lastForSFTP = TimeInterval(UInt32.max)

    /// The end of the year 9999. Nothing real is dated after it.
    static let lastBelievable: TimeInterval = 253_402_300_799

    /// Whether `date` can be sent as seconds since 1970, no later than `last`.
    static func canBeSent(_ date: Date, upTo last: TimeInterval) -> Bool {
        let seconds = date.timeIntervalSince1970
        return seconds.isFinite && seconds >= 0 && seconds <= last
    }

    /// `date` as a server gave it, or nil for one that can't be right.
    ///
    /// A share counts from 1601, and the SMB library subtracts the gap to
    /// 1970 without minding the sign. A file with no date, or one from before
    /// 1970, comes out tens of thousands of years ahead. Better no date than
    /// that one, which would also be copied along with the file.
    static func believable(_ date: Date?) -> Date? {
        guard let date, date.timeIntervalSince1970.isFinite, date.timeIntervalSince1970 <= lastBelievable else {
            return nil
        }
        return date
    }
}
