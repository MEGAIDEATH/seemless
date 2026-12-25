import Foundation

/// A calendar date without time zone (port of java.time.LocalDate's behaviour that the recap code
/// uses). Stored as days since 1970-01-01 in the proleptic Gregorian calendar.
public struct LocalDate: Hashable, Comparable, Codable, CustomStringConvertible, Sendable {
    public let epochDay: Int

    public init(epochDay: Int) { self.epochDay = epochDay }

    public init(_ year: Int, _ month: Int, _ day: Int) {
        // days_from_civil (Howard Hinnant)
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let mp = (month + 9) % 12
        let doy = (153 * mp + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        epochDay = era * 146_097 + doe - 719_468
    }

    public var components: (year: Int, month: Int, day: Int) {
        let z = epochDay + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let doe = z - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365
        let y = yoe + era * 400
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let d = doy - (153 * mp + 2) / 5 + 1
        let m = mp < 10 ? mp + 3 : mp - 9
        return (m <= 2 ? y + 1 : y, m, d)
    }

    public var year: Int { components.year }
    public var month: Int { components.month }
    public var day: Int { components.day }
    /// ISO day of week: Monday = 1 … Sunday = 7.
    public var dayOfWeek: Int { ((epochDay + 3) % 7 + 7) % 7 + 1 }

    public func plusDays(_ n: Int) -> LocalDate { LocalDate(epochDay: epochDay + n) }
    public func plusMonths(_ n: Int) -> LocalDate {
        let c = components
        let total = c.year * 12 + (c.month - 1) + n
        let y = Int((Double(total) / 12).rounded(.down)), m = total - y * 12 + 1
        return LocalDate(y, m, min(c.day, LocalDate.lengthOfMonth(y, m)))
    }
    public func plusYears(_ n: Int) -> LocalDate { plusMonths(12 * n) }
    public var lengthOfMonth: Int { LocalDate.lengthOfMonth(year, month) }

    public static func lengthOfMonth(_ y: Int, _ m: Int) -> Int {
        switch m {
        case 2: return (y % 4 == 0 && y % 100 != 0) || y % 400 == 0 ? 29 : 28
        case 4, 6, 9, 11: return 30
        default: return 31
        }
    }

    /// The local date of an instant (ms since 1970) at a fixed UTC offset.
    public static func of(epochMs: Int64, offsetSeconds: Int) -> LocalDate {
        let secs = Int64((Double(epochMs) / 1000).rounded(.down)) + Int64(offsetSeconds)
        return LocalDate(epochDay: Int((Double(secs) / 86_400).rounded(.down)))
    }

    public static func hourOf(epochMs: Int64, offsetSeconds: Int) -> Int {
        let secs = Int64((Double(epochMs) / 1000).rounded(.down)) + Int64(offsetSeconds)
        let inDay = ((secs % 86_400) + 86_400) % 86_400
        return Int(inDay / 3600)
    }

    public static func today(zone: TimeZone = .current, now: Date = Date()) -> LocalDate {
        of(epochMs: Int64(now.timeIntervalSince1970 * 1000), offsetSeconds: zone.secondsFromGMT(for: now))
    }

    public init?(iso: String) {
        let p = iso.split(separator: "-").compactMap { Int($0) }
        guard p.count == 3 else { return nil }
        self.init(p[0], p[1], p[2])
    }

    public var description: String { String(format: "%04ld-%02ld-%02ld", year, month, day) }
    public static func < (a: LocalDate, b: LocalDate) -> Bool { a.epochDay < b.epochDay }

    public init(from decoder: Decoder) throws {
        let s = try decoder.singleValueContainer().decode(String.self)
        guard let d = LocalDate(iso: s) else { throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "bad date \(s)")) }
        self = d
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(description)
    }
}
