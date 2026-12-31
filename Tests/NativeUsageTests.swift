import Foundation
import XCTest
@testable import Thinspace

final class NativeUsageTests: XCTestCase {
    private func fixture(_ json: String) throws -> AgentJSON {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? AgentJSON)
    }

    func testCodexPrefersDedicatedLimitsAndSortsByDuration() throws {
        let usage = NativeUsage.codex(try fixture("""
        {
          "rateLimits": {"primary": {"windowDurationMins": 60, "usedPercent": 75}},
          "rateLimitsByLimitId": {"codex": {
            "primary": {"windowDurationMins": 10080, "usedPercent": 0},
            "secondary": {"windowDurationMins": 300, "usedPercent": 100, "resetsAt": 1704067200}
          }}
        }
        """))
        let windows = try XCTUnwrap(usage.group(for: nil)?.windows)
        XCTAssertEqual(windows.map(\.minutes), [300, 10_080])
        XCTAssertEqual(windows.map(\.remaining), [0, 1])
        XCTAssertEqual(windows.first?.reset, Date(timeIntervalSince1970: 1_704_067_200))
        XCTAssertNil(windows.last?.reset)
    }

    func testCodexLegacyLimitsRequireValidDurationAndPercentage() throws {
        let usage = NativeUsage.codex(try fixture("""
        {"rateLimits": {
          "primary": {"windowDurationMins": 300, "usedPercent": 25},
          "secondary": {"windowDurationMins": 10080}
        }}
        """))
        XCTAssertEqual(usage.groups.first?.windows.map(\.remaining), [0.75])

        let invalid = NativeUsage.codex(try fixture("""
        {"rateLimits": {
          "primary": {"windowDurationMins": 0, "usedPercent": 25},
          "secondary": {"windowDurationMins": 300, "usedPercent": false}
        }}
        """))
        XCTAssertTrue(invalid.groups.isEmpty)

        let booleanDuration = try fixture("""
        {"rateLimits": {"primary": {"windowDurationMins": true, "usedPercent": 0}}}
        """)
        XCTAssertTrue(NativeUsage.codex(booleanDuration).groups.isEmpty)
    }

    func testClaudeUsageAliasesAndISOResetTimes() throws {
        let usage = NativeUsage.claude(try fixture("""
        {"rate_limits": {
          "five_hour": {"utilization": 0, "resets_at": "2024-01-01T00:00:00Z"},
          "seven_day": {"used_percentage": 100, "resets_at": "2024-01-01T00:00:00.250Z"}
        }}
        """))
        let windows = try XCTUnwrap(usage.group(for: nil)?.windows)
        XCTAssertEqual(windows.map(\.minutes), [300, 10_080])
        XCTAssertEqual(windows.map(\.remaining), [1, 0])
        XCTAssertEqual(windows.compactMap { $0.reset?.timeIntervalSince1970 }, [1_704_067_200, 1_704_067_200.25])
    }

    func testClaudeUnavailableOrMalformedUsageProducesNoGroup() throws {
        let unavailable = try fixture("""
        {"rate_limits_available": false, "rate_limits": {"five_hour": {"utilization": 0}}}
        """)
        XCTAssertTrue(NativeUsage.claude(unavailable).groups.isEmpty)
        let invalid = try fixture("""
        {"rate_limits": {"five_hour": {"utilization": null}, "seven_day": {"utilization": 101}}}
        """)
        XCTAssertTrue(NativeUsage.claude(invalid).groups.isEmpty)
    }

    func testAntigravityMatchesModelBeforeFamilyAndKeepsZeroRemaining() throws {
        let usage = NativeUsage.agy(try fixture("""
        {"command": {"data": {"groups": [
          {"name": "Other", "buckets": [{"window": "daily", "remaining_fraction": 0.25}]},
          {"name": "Gemini", "buckets": [{"window": "weekly", "remaining_fraction": 1}]},
          {"name": "Pro", "description": "Gemini Pro", "buckets": [
            {"window": "daily", "remaining_fraction": 0.5, "reset_time": "invalid"},
            {"window": "5h", "remaining_fraction": 0},
            {"window": "daily", "remaining_fraction": 0.75}
          ]}
        ]}}}
        """))
        let pro = try XCTUnwrap(usage.group(for: AgentModel(id: "pro", name: "Gemini Pro")))
        XCTAssertEqual(pro.name, "Pro")
        XCTAssertEqual(pro.windows.map(\.minutes), [300, 1_440])
        XCTAssertEqual(pro.windows.map(\.remaining), [0, 0.5])
        XCTAssertNil(pro.windows.last?.reset)
        XCTAssertEqual(usage.group(for: AgentModel(id: "flash", name: "Gemini Flash"))?.name, "Gemini")
    }

    func testAntigravityOmitsUnsupportedAndInvalidBuckets() throws {
        let usage = NativeUsage.agy(try fixture("""
        {"command": {"data": {"groups": [
          {"name": "Unknown", "buckets": [{"window": "monthly", "remaining_fraction": 0}]},
          {"name": "Invalid", "buckets": [
            {"window": "daily"},
            {"window": "weekly", "remaining_fraction": -0.1},
            {"window": "5h", "remaining_fraction": 1.1},
            {"window": "5h", "remaining_fraction": true}
          ]}
        ]}}}
        """))
        XCTAssertTrue(usage.groups.isEmpty)
    }
}
