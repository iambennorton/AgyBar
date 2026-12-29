import CoreFoundation
import Foundation

/// Represents the rolling reset window for a quota bucket.
public enum QuotaWindow: Codable, Sendable, Equatable, Hashable {
    case fiveHour
    case weekly
    case custom(String)

    public init(rawWindow: String?, bucketID: String? = nil) {
        let normalizedWindow = rawWindow?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()

        if let normalizedWindow, !normalizedWindow.isEmpty {
            switch normalizedWindow {
            case "5h", "5hr", "5-hour", "5hour", "five_hour", "five-hour", "fivehour":
                self = .fiveHour
                return
            case "weekly", "week", "7d", "7-day", "7day", "1w":
                self = .weekly
                return
            default:
                self = .custom(rawWindow!.trimmingCharacters(in: .whitespacesAndNewlines))
                return
            }
        }

        let normalizedID = bucketID?.lowercased() ?? ""
        if normalizedID.contains("5h") || normalizedID.contains("5-h") || normalizedID.contains("five") {
            self = .fiveHour
        } else if normalizedID.contains("weekly") || normalizedID.contains("7d") || normalizedID.contains("week") {
            self = .weekly
        } else {
            self = .custom("Unknown")
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        self.init(rawWindow: raw)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .fiveHour:
            try container.encode("5h")
        case .weekly:
            try container.encode("weekly")
        case .custom(let value):
            try container.encode(value)
        }
    }

    /// Fixed duration in seconds for pace calculations, if known.
    public var durationSeconds: TimeInterval? {
        switch self {
        case .fiveHour:
            return 5 * 60 * 60
        case .weekly:
            return 7 * 24 * 60 * 60
        case .custom:
            return nil
        }
    }

    /// Compact label for UI and tooltips.
    public var shortLabel: String {
        switch self {
        case .fiveHour:
            return "5h"
        case .weekly:
            return "Weekly"
        case .custom(let raw):
            return raw
        }
    }
}

/// Qualitative comparison of quota burned vs. elapsed window time.
public enum PaceStatus: String, Codable, Sendable, Equatable {
    case onPace = "On pace"
    case ahead = "Ahead"
    case behind = "Behind"
}

/// Linear pace calculation for a quota bucket with a known window and reset time.
public struct PaceAssessment: Sendable, Equatable {
    /// Fraction of the rolling window that has elapsed (`0...1`).
    public let elapsedFraction: Double
    /// Remaining fraction expected under linear usage (`1 - elapsedFraction`, tick position on a remaining-% bar).
    public let expectedRemainingFraction: Double
    /// Positive when burning faster than linear pace; negative when headroom remains.
    public let burnDelta: Double
    public let status: PaceStatus

    public init(
        elapsedFraction: Double,
        expectedRemainingFraction: Double,
        burnDelta: Double,
        status: PaceStatus
    ) {
        self.elapsedFraction = elapsedFraction
        self.expectedRemainingFraction = expectedRemainingFraction
        self.burnDelta = burnDelta
        self.status = status
    }
}

/// A single quota bucket inside a model group.
public struct QuotaBucket: Identifiable, Codable, Sendable, Equatable {
    public let id: String
    public let window: QuotaWindow
    public let remainingFraction: Double
    public let resetTime: Date?
    public let isDisabled: Bool

    public init(
        id: String,
        window: QuotaWindow,
        remainingFraction: Double,
        resetTime: Date? = nil,
        isDisabled: Bool = false
    ) {
        self.id = id
        self.window = window
        self.remainingFraction = min(max(remainingFraction, 0.0), 1.0)
        self.resetTime = resetTime
        self.isDisabled = isDisabled
    }

    public var remainingPercent: Int {
        Int((remainingFraction * 100.0).rounded())
    }

    public var usedFraction: Double {
        1.0 - remainingFraction
    }

    /// Computes linear pace status relative to `now`, or `nil` when disabled, missing `resetTime`, unknown window, or already past reset.
    public func paceAssessment(at now: Date = Date(), tolerance: Double = 0.05) -> PaceAssessment? {
        guard !isDisabled,
              let resetTime,
              let duration = window.durationSeconds,
              duration > 0 else {
            return nil
        }

        let remainingSeconds = resetTime.timeIntervalSince(now)
        guard remainingSeconds > 0 else {
            return nil
        }

        let elapsed = min(max(1.0 - (remainingSeconds / duration), 0.0), 1.0)
        let expectedRemaining = 1.0 - elapsed
        let delta = usedFraction - elapsed

        let status: PaceStatus
        if delta > tolerance {
            status = .ahead
        } else if delta < -tolerance {
            status = .behind
        } else {
            status = .onPace
        }

        return PaceAssessment(
            elapsedFraction: elapsed,
            expectedRemainingFraction: expectedRemaining,
            burnDelta: delta,
            status: status
        )
    }

    public func resetCountdown(from now: Date = Date()) -> String? {
        guard let resetTime else { return nil }
        return UsageFormatter.countdown(to: resetTime, from: now)
    }
}

/// Recognized model family used to render a brand glyph beside quota group headings.
public enum ModelGroupBrand: String, Codable, Sendable, Equatable, Hashable {
    case gemini
    case claude
}

/// A logical model group containing one or more quota buckets.
public struct QuotaGroup: Identifiable, Codable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let buckets: [QuotaBucket]

    public init(id: String, name: String, buckets: [QuotaBucket]) {
        self.id = id
        self.name = name
        self.buckets = buckets
    }

    public var activeBuckets: [QuotaBucket] {
        buckets.filter { !$0.isDisabled }
    }

    /// Infers the model family brand from the group name, falling back to group/bucket identifiers.
    public var brand: ModelGroupBrand? {
        let normalizedName = name.lowercased()
        if normalizedName.contains("gemini") {
            return .gemini
        }
        if normalizedName.contains("claude")
            || normalizedName.contains("third-party")
            || normalizedName.contains("third party") {
            return .claude
        }

        let identifiers = [id.lowercased()] + buckets.map { $0.id.lowercased() }
        if identifiers.contains(where: { $0.contains("gemini") }) {
            return .gemini
        }
        if identifiers.contains(where: {
            $0.contains("claude") || $0 == "3p" || $0.hasPrefix("3p-") || $0.hasPrefix("3p_")
        }) {
            return .claude
        }
        return nil
    }
}

/// Snapshot of quota state returned by `agy usage --json`.
public struct UsageSnapshot: Codable, Sendable, Equatable {
    public let status: String
    public let groups: [QuotaGroup]
    public let fetchedAt: Date
    public let rawJSON: String?

    public init(
        status: String = "SUCCESS",
        groups: [QuotaGroup],
        fetchedAt: Date = Date(),
        rawJSON: String? = nil
    ) {
        self.status = status
        self.groups = groups
        self.fetchedAt = fetchedAt
        self.rawJSON = rawJSON
    }

    public var activeBuckets: [QuotaBucket] {
        groups.flatMap(\.activeBuckets)
    }

    public var tightestRemainingFraction: Double? {
        activeBuckets.map(\.remainingFraction).min()
    }

    public var tightestRemainingPercent: Int? {
        tightestRemainingFraction.map { Int(($0 * 100.0).rounded()) }
    }

    public func soonestResetTime(after now: Date = Date()) -> Date? {
        activeBuckets
            .compactMap(\.resetTime)
            .filter { $0 > now }
            .min()
    }

    public func tooltipSummary(at now: Date = Date()) -> String {
        let active = activeBuckets
        guard !active.isEmpty else {
            return "AgyBar — No active quota buckets"
        }

        var lines: [String] = []
        if let tightest = tightestRemainingPercent {
            lines.append("AgyBar — \(tightest)% tightest remaining")
        } else {
            lines.append("AgyBar")
        }

        for group in groups where !group.activeBuckets.isEmpty {
            let bucketSummary = group.activeBuckets
                .map { "\($0.window.shortLabel) \($0.remainingPercent)%" }
                .joined(separator: " · ")
            lines.append("\(group.name): \(bucketSummary)")
        }

        lines.append("Updated \(UsageFormatter.relativeAge(from: fetchedAt, to: now))")
        return lines.joined(separator: "\n")
    }
}

/// Human-readable formatting helpers for countdowns and cache age.
public enum UsageFormatter {
    public static func countdown(to target: Date, from now: Date = Date()) -> String {
        let interval = target.timeIntervalSince(now)
        if interval <= 0 {
            return "Resetting…"
        }
        if interval < 60 {
            return "< 1m"
        }

        let totalMinutes = Int(interval / 60)
        let days = totalMinutes / (24 * 60)
        let hours = (totalMinutes % (24 * 60)) / 60
        let minutes = totalMinutes % 60

        if days > 0 {
            return hours > 0 ? "\(days)d \(hours)h" : "\(days)d"
        }
        if hours > 0 {
            return minutes > 0 ? "\(hours)h \(minutes)m" : "\(hours)h"
        }
        return "\(minutes)m"
    }

    public static func relativeAge(from timestamp: Date, to now: Date = Date()) -> String {
        let interval = max(0, now.timeIntervalSince(timestamp))
        if interval < 60 {
            return "Just now"
        }

        let minutes = Int(interval / 60)
        if minutes < 60 {
            return "\(minutes)m ago"
        }

        let hours = minutes / 60
        if hours < 24 {
            return "\(hours)h ago"
        }

        let days = hours / 24
        return "\(days)d ago"
    }
}

/// Errors produced when decoding `agy usage --json` payloads.
public enum UsageParseError: Error, LocalizedError, Equatable, Sendable {
    case invalidUTF8
    case invalidJSON(String)
    case nonSuccessStatus(status: String, message: String?)
    case missingGroups

    public var errorDescription: String? {
        switch self {
        case .invalidUTF8:
            return "CLI output was not valid UTF-8 text."
        case .invalidJSON(let reason):
            return "Could not parse JSON output: \(reason)"
        case .nonSuccessStatus(let status, let message):
            if let message, !message.isEmpty {
                return "CLI reported status '\(status)': \(message)"
            }
            return "CLI reported non-success status '\(status)'."
        case .missingGroups:
            return "JSON output did not contain quota groups."
        }
    }
}

/// Tolerant parser for `agy usage --json` output.
public enum UsageParser {
    public static func parse(data: Data, fetchedAt: Date = Date()) throws -> UsageSnapshot {
        guard let rawJSON = String(data: data, encoding: .utf8) else {
            throw UsageParseError.invalidUTF8
        }

        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            throw UsageParseError.invalidJSON(error.localizedDescription)
        }

        guard let root = object as? [String: Any] else {
            throw UsageParseError.invalidJSON("Top-level JSON value must be an object.")
        }

        let status = extractString(root, keys: ["status"]) ?? "SUCCESS"
        let upperStatus = status.uppercased()
        if upperStatus != "SUCCESS" && upperStatus != "OK" {
            let message = extractString(root, keys: ["message", "error"])
            throw UsageParseError.nonSuccessStatus(status: status, message: message)
        }

        let rawGroups: [Any]
        if let command = root["command"] as? [String: Any],
           let commandData = command["data"] as? [String: Any],
           let groups = commandData["groups"] as? [Any] {
            rawGroups = groups
        } else if let topData = root["data"] as? [String: Any],
                  let groups = topData["groups"] as? [Any] {
            rawGroups = groups
        } else if let groups = root["groups"] as? [Any] {
            rawGroups = groups
        } else {
            throw UsageParseError.missingGroups
        }

        var groups: [QuotaGroup] = []
        groups.reserveCapacity(rawGroups.count)

        for (groupIndex, entry) in rawGroups.enumerated() {
            guard let groupDict = entry as? [String: Any] else { continue }
            let name = extractString(groupDict, keys: ["name", "display_name", "displayName", "title"]) ?? "Unknown Group"
            let groupID = extractString(groupDict, keys: ["id", "group_id", "groupId"]) ?? "\(name)-\(groupIndex)"
            let rawBuckets = groupDict["buckets"] as? [Any] ?? []

            var buckets: [QuotaBucket] = []
            buckets.reserveCapacity(rawBuckets.count)

            for (bucketIndex, rawBucket) in rawBuckets.enumerated() {
                guard let bucketDict = rawBucket as? [String: Any] else { continue }

                let rawID = extractString(bucketDict, keys: ["id", "bucket_id", "bucketId"])
                let rawWindow = extractString(bucketDict, keys: ["window", "window_type", "windowType", "period"])
                let window = QuotaWindow(rawWindow: rawWindow, bucketID: rawID)
                let id = rawID ?? "\(groupID)-\(window.shortLabel.lowercased())-\(bucketIndex)"

                let isDisabled = isBucketDisabled(bucketDict)

                let remainingFraction: Double
                if let parsedFraction = extractRemainingFraction(bucketDict) {
                    remainingFraction = min(max(parsedFraction, 0.0), 1.0)
                } else if isDisabled {
                    remainingFraction = 0.0
                } else {
                    continue
                }

                let resetValue = extractFirstValue(
                    bucketDict,
                    keys: ["reset_time", "resetTime", "resets_at", "resetsAt"]
                )
                let resetTime = parseDate(resetValue)

                buckets.append(
                    QuotaBucket(
                        id: id,
                        window: window,
                        remainingFraction: remainingFraction,
                        resetTime: resetTime,
                        isDisabled: isDisabled
                    )
                )
            }

            groups.append(QuotaGroup(id: groupID, name: name, buckets: buckets))
        }

        return UsageSnapshot(
            status: status,
            groups: groups,
            fetchedAt: fetchedAt,
            rawJSON: rawJSON
        )
    }

    private static func isBucketDisabled(_ dict: [String: Any]) -> Bool {
        if extractBool(dict, keys: ["disabled", "is_disabled", "isDisabled"]) == true {
            return true
        }
        if extractBool(dict, keys: ["enabled", "is_enabled", "isEnabled"]) == false {
            return true
        }
        if extractString(dict, keys: ["status"])?.uppercased() == "DISABLED" {
            return true
        }
        return false
    }

    private static func extractRemainingFraction(_ dict: [String: Any]) -> Double? {
        if let value = extractDouble(dict, keys: ["remaining_fraction", "remainingFraction"]) {
            return value
        }
        if let percent = extractDouble(dict, keys: ["remaining_percent", "remainingPercent", "remaining_percentage", "remainingPercentage"]) {
            return percent / 100.0
        }
        if let used = extractDouble(dict, keys: ["used_fraction", "usedFraction"]) {
            return 1.0 - used
        }
        if let usedPercent = extractDouble(dict, keys: ["used_percent", "usedPercent", "used_percentage", "usedPercentage"]) {
            return 1.0 - (usedPercent / 100.0)
        }
        return nil
    }

    private static func extractFirstValue(_ dict: [String: Any], keys: [String]) -> Any? {
        for key in keys {
            if let value = dict[key], !(value is NSNull) {
                return value
            }
        }
        return nil
    }

    private static func extractString(_ dict: [String: Any], keys: [String]) -> String? {
        for key in keys {
            guard let value = dict[key] as? String else { continue }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        return nil
    }

    private static func extractBool(_ dict: [String: Any], keys: [String]) -> Bool? {
        for key in keys {
            guard let number = dict[key] as? NSNumber,
                  CFGetTypeID(number) == CFBooleanGetTypeID() else {
                continue
            }
            return number.boolValue
        }
        return nil
    }

    private static func extractDouble(_ dict: [String: Any], keys: [String]) -> Double? {
        for key in keys {
            guard let number = dict[key] as? NSNumber,
                  CFGetTypeID(number) != CFBooleanGetTypeID() else {
                continue
            }
            let doubleValue = number.doubleValue
            if doubleValue.isFinite {
                return doubleValue
            }
        }
        return nil
    }

    private static func parseDate(_ raw: Any?) -> Date? {
        guard let raw, !(raw is NSNull) else { return nil }

        if let string = raw as? String {
            let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }

            let fractionalFormatter = ISO8601DateFormatter()
            fractionalFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = fractionalFormatter.date(from: trimmed) {
                return date
            }

            let standardFormatter = ISO8601DateFormatter()
            standardFormatter.formatOptions = [.withInternetDateTime]
            return standardFormatter.date(from: trimmed)
        }

        if let number = raw as? NSNumber,
           CFGetTypeID(number) != CFBooleanGetTypeID() {
            let value = number.doubleValue
            guard value.isFinite, value > 0 else { return nil }
            let seconds = value > 1_000_000_000_000 ? value / 1000.0 : value
            return Date(timeIntervalSince1970: seconds)
        }

        return nil
    }
}
