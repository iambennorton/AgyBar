import Foundation
import XCTest
@testable import AgyBarCore

final class ParsingTests: XCTestCase {
    private func loadFixtureData() throws -> Data {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // AgyBarTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // repo root
        let fixtureURL = repoRoot.appendingPathComponent("Fixtures/usage_sample.json")
        return try Data(contentsOf: fixtureURL)
    }

    private func isoDate(_ string: String) throws -> Date {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return try XCTUnwrap(formatter.date(from: string))
    }

    func testParsesSyntheticFixture() throws {
        let data = try loadFixtureData()
        let now = try isoDate("2026-12-28T10:00:00Z")
        let snapshot = try UsageParser.parse(data: data, fetchedAt: now)

        XCTAssertEqual(snapshot.status, "SUCCESS")
        XCTAssertEqual(snapshot.groups.count, 2)
        XCTAssertEqual(snapshot.groups[0].name, "Gemini Models")
        XCTAssertEqual(snapshot.groups[1].name, "Third-Party Models")
        XCTAssertNotNil(snapshot.rawJSON)

        let allBuckets = snapshot.activeBuckets
        XCTAssertEqual(allBuckets.count, 4)

        let gemini5h = try XCTUnwrap(allBuckets.first { $0.id == "gemini-5h" })
        XCTAssertEqual(gemini5h.window, .fiveHour)
        XCTAssertEqual(gemini5h.remainingFraction, 0.43, accuracy: 0.0001)
        XCTAssertEqual(gemini5h.remainingPercent, 43)
        XCTAssertEqual(gemini5h.resetTime, try isoDate("2026-12-28T13:00:00Z"))

        let geminiWeekly = try XCTUnwrap(allBuckets.first { $0.id == "gemini-weekly" })
        XCTAssertEqual(geminiWeekly.window, .weekly)
        XCTAssertEqual(geminiWeekly.remainingFraction, 0.70, accuracy: 0.0001)

        XCTAssertEqual(snapshot.tightestRemainingFraction ?? -1, 0.43, accuracy: 0.0001)
        XCTAssertEqual(snapshot.tightestRemainingPercent, 43)
        XCTAssertEqual(snapshot.soonestResetTime(after: now), try isoDate("2026-12-28T11:30:00Z"))

        let tooltip = snapshot.tooltipSummary(at: now)
        XCTAssertTrue(tooltip.contains("43%"))
        XCTAssertTrue(tooltip.contains("Gemini Models"))
        XCTAssertTrue(tooltip.contains("Third-Party Models"))
        XCTAssertTrue(tooltip.contains("Updated Just now"))
    }

    func testToleratesCamelCasePercentUsedAndFractionalTimestamps() throws {
        let json = """
        {
          "status": "OK",
          "command": {
            "name": "usage",
            "data": {
              "groups": [
                {
                  "displayName": "Experimental Models",
                  "buckets": [
                    {
                      "bucketId": "exp-5h",
                      "windowType": "5h",
                      "remainingFraction": 0.62,
                      "resetTime": "2026-12-28T13:00:00.250Z"
                    },
                    {
                      "id": "exp-weekly",
                      "window": "weekly",
                      "remainingPercent": 80,
                      "resetTime": null
                    },
                    {
                      "id": "exp-used",
                      "window": "5h",
                      "used_fraction": 0.25
                    },
                    {
                      "id": "exp-disabled",
                      "window": "weekly",
                      "remaining_fraction": 0.05,
                      "disabled": true
                    }
                  ]
                }
              ]
            }
          }
        }
        """

        let snapshot = try UsageParser.parse(data: Data(json.utf8))
        XCTAssertEqual(snapshot.groups.count, 1)
        XCTAssertEqual(snapshot.groups[0].name, "Experimental Models")
        XCTAssertEqual(snapshot.groups[0].buckets.count, 4)
        XCTAssertEqual(snapshot.activeBuckets.count, 3)

        let exp5h = try XCTUnwrap(snapshot.groups[0].buckets.first { $0.id == "exp-5h" })
        XCTAssertEqual(exp5h.remainingFraction, 0.62, accuracy: 0.0001)
        XCTAssertNotNil(exp5h.resetTime)

        let expWeekly = try XCTUnwrap(snapshot.groups[0].buckets.first { $0.id == "exp-weekly" })
        XCTAssertEqual(expWeekly.remainingFraction, 0.80, accuracy: 0.0001)
        XCTAssertNil(expWeekly.resetTime)
        XCTAssertNil(expWeekly.paceAssessment())

        let expUsed = try XCTUnwrap(snapshot.groups[0].buckets.first { $0.id == "exp-used" })
        XCTAssertEqual(expUsed.remainingFraction, 0.75, accuracy: 0.0001)

        // Disabled bucket at 5% must not dominate tightest remaining %.
        XCTAssertEqual(snapshot.tightestRemainingFraction ?? -1, 0.62, accuracy: 0.0001)
    }

    func testBooleanValuesAreNotDecodedAsNumbers() throws {
        let json = """
        {
          "status": "SUCCESS",
          "command": {
            "data": {
              "groups": [
                {
                  "name": "Test Group",
                  "buckets": [
                    { "id": "bool-bucket", "window": "5h", "remaining_fraction": true }
                  ]
                }
              ]
            }
          }
        }
        """

        let snapshot = try UsageParser.parse(data: Data(json.utf8))
        XCTAssertTrue(snapshot.activeBuckets.isEmpty)
    }

    func testNonSuccessStatusThrows() {
        let json = """
        {
          "status": "ERROR",
          "message": "Not logged in"
        }
        """

        XCTAssertThrowsError(try UsageParser.parse(data: Data(json.utf8))) { error in
            XCTAssertEqual(
                error as? UsageParseError,
                .nonSuccessStatus(status: "ERROR", message: "Not logged in")
            )
        }
    }

    func testMissingGroupsThrows() {
        let json = """
        {
          "status": "SUCCESS",
          "command": { "name": "usage", "data": {} }
        }
        """

        XCTAssertThrowsError(try UsageParser.parse(data: Data(json.utf8))) { error in
            XCTAssertEqual(error as? UsageParseError, .missingGroups)
        }
    }

    func testPaceAssessmentStatusesAndEdgeCases() throws {
        let now = try isoDate("2026-12-28T10:00:00Z")
        // 5h window with 2.5h remaining => elapsed = 0.5, expected remaining = 0.5
        let halfWayReset = now.addingTimeInterval(2.5 * 3600)

        let onPace = QuotaBucket(id: "g-on", window: .fiveHour, remainingFraction: 0.48, resetTime: halfWayReset)
        let onPaceResult = try XCTUnwrap(onPace.paceAssessment(at: now))
        XCTAssertEqual(onPaceResult.status, .onPace)
        XCTAssertEqual(onPaceResult.elapsedFraction, 0.5, accuracy: 0.0001)
        XCTAssertEqual(onPaceResult.expectedRemainingFraction, 0.5, accuracy: 0.0001)

        // Used 70% when only 50% elapsed => burning faster ("Ahead")
        let ahead = QuotaBucket(id: "g-ahead", window: .fiveHour, remainingFraction: 0.30, resetTime: halfWayReset)
        XCTAssertEqual(ahead.paceAssessment(at: now)?.status, .ahead)

        // Used 20% when 50% elapsed => headroom remaining ("Behind")
        let behind = QuotaBucket(id: "g-behind", window: .fiveHour, remainingFraction: 0.80, resetTime: halfWayReset)
        XCTAssertEqual(behind.paceAssessment(at: now)?.status, .behind)

        // Missing or past reset time yields nil.
        let missingReset = QuotaBucket(id: "g-none", window: .fiveHour, remainingFraction: 0.5, resetTime: nil)
        XCTAssertNil(missingReset.paceAssessment(at: now))

        let pastReset = QuotaBucket(id: "g-past", window: .fiveHour, remainingFraction: 0.5, resetTime: now.addingTimeInterval(-10))
        XCTAssertNil(pastReset.paceAssessment(at: now))

        let customWindow = QuotaBucket(id: "g-custom", window: .custom("daily"), remainingFraction: 0.5, resetTime: halfWayReset)
        XCTAssertNil(customWindow.paceAssessment(at: now))
    }

    func testUsageFormatter() throws {
        let now = try isoDate("2026-12-28T10:00:00Z")

        XCTAssertEqual(UsageFormatter.countdown(to: now, from: now), "Resetting…")
        XCTAssertEqual(UsageFormatter.countdown(to: now.addingTimeInterval(-5), from: now), "Resetting…")
        XCTAssertEqual(UsageFormatter.countdown(to: now.addingTimeInterval(30), from: now), "< 1m")
        XCTAssertEqual(UsageFormatter.countdown(to: now.addingTimeInterval(14 * 60), from: now), "14m")
        XCTAssertEqual(UsageFormatter.countdown(to: now.addingTimeInterval(2 * 3600), from: now), "2h")
        XCTAssertEqual(UsageFormatter.countdown(to: now.addingTimeInterval(2 * 3600 + 14 * 60), from: now), "2h 14m")
        XCTAssertEqual(UsageFormatter.countdown(to: now.addingTimeInterval(2 * 86400), from: now), "2d")
        XCTAssertEqual(UsageFormatter.countdown(to: now.addingTimeInterval(2 * 86400 + 3 * 3600), from: now), "2d 3h")

        XCTAssertEqual(UsageFormatter.relativeAge(from: now.addingTimeInterval(-20), to: now), "Just now")
        XCTAssertEqual(UsageFormatter.relativeAge(from: now.addingTimeInterval(-12 * 60), to: now), "12m ago")
        XCTAssertEqual(UsageFormatter.relativeAge(from: now.addingTimeInterval(-3 * 3600), to: now), "3h ago")
        XCTAssertEqual(UsageFormatter.relativeAge(from: now.addingTimeInterval(-2 * 86400), to: now), "2d ago")
    }

    func testModelGroupBrandDetection() throws {
        let gemini = QuotaGroup(id: "g1", name: "Gemini Models", buckets: [])
        XCTAssertEqual(gemini.brand, .gemini)

        let claudeLower = QuotaGroup(id: "c1", name: "Claude and GPT models", buckets: [])
        XCTAssertEqual(claudeLower.brand, .claude)

        let claudeTitle = QuotaGroup(id: "c2", name: "Claude and GPT Models", buckets: [])
        XCTAssertEqual(claudeTitle.brand, .claude)

        let data = try loadFixtureData()
        let snapshot = try UsageParser.parse(data: data)
        XCTAssertEqual(snapshot.groups[0].brand, .gemini)
        XCTAssertEqual(snapshot.groups[1].brand, .claude)

        let fallbackGemini = QuotaGroup(
            id: "unknown-1",
            name: "Unknown Group",
            buckets: [QuotaBucket(id: "gemini-5h", window: .fiveHour, remainingFraction: 0.5)]
        )
        XCTAssertEqual(fallbackGemini.brand, .gemini)

        let fallbackClaude = QuotaGroup(
            id: "unknown-2",
            name: "Unknown Group",
            buckets: [QuotaBucket(id: "claude-weekly", window: .weekly, remainingFraction: 0.5)]
        )
        XCTAssertEqual(fallbackClaude.brand, .claude)

        let fallbackThirdParty = QuotaGroup(
            id: "unknown-3",
            name: "Unknown Group",
            buckets: [QuotaBucket(id: "3p-5h", window: .fiveHour, remainingFraction: 0.5)]
        )
        XCTAssertEqual(fallbackThirdParty.brand, .claude)

        let experimental = QuotaGroup(
            id: "exp-group",
            name: "Experimental Models",
            buckets: [QuotaBucket(id: "exp-5h", window: .fiveHour, remainingFraction: 0.5)]
        )
        XCTAssertNil(experimental.brand)

        let gptOnly = QuotaGroup(
            id: "gpt-group",
            name: "GPT Models",
            buckets: [QuotaBucket(id: "gpt-5h", window: .fiveHour, remainingFraction: 0.5)]
        )
        XCTAssertNil(gptOnly.brand)
    }
}
