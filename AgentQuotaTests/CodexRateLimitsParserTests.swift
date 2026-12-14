import Foundation
import Testing

@testable import AgentQuota

private func parseResult(_ json: String) -> ProviderFetchResult {
    CodexRateLimitsParser.parseResult(Data(json.utf8), fetchedAt: codexTestFetchedAt)
}

private func parseRPCResponse(_ json: String) -> ProviderFetchResult {
    CodexRateLimitsParser.parseRPCResponse(Data(json.utf8), fetchedAt: codexTestFetchedAt)
}

private func singleFallbackJSON(mapField: String?) -> String {
    let base =
        #""rateLimits":{"limitId":"codex","#
        + #""primary":{"usedPercent":30,"windowDurationMins":300,"resetsAt":1797122697},"#
        + #""secondary":null,"planType":"plus"}"#
    if let mapField {
        return "{\(base),\"rateLimitsByLimitId\":\(mapField)}"
    }
    return "{\(base)}"
}

struct CodexRateLimitsParserTests {
    @Test func sortsMultipleLimitIDsDeterministicallyWithCodexFirstAndAcceptsUnknownPlanType() throws {
        let json = """
            {
              "rateLimits": {
                "limitId": "codex",
                "primary": {"usedPercent": 25, "windowDurationMins": 300, "resetsAt": 1797122697},
                "secondary": {"usedPercent": 40, "windowDurationMins": 10080, "resetsAt": 1797724800},
                "planType": "future_ultra_tier"
              },
              "rateLimitsByLimitId": {
                "zeta": {
                  "limitId": "zeta",
                  "limitName": null,
                  "primary": {"usedPercent": 15, "windowDurationMins": 1440, "resetsAt": 1797200000},
                  "secondary": {"usedPercent": 5, "windowDurationMins": null, "resetsAt": 0},
                  "planType": "unknown_future_plan"
                },
                "alpha": {
                  "limitId": "alpha",
                  "limitName": "Alpha Models",
                  "primary": {"usedPercent": 60, "windowDurationMins": 90, "resetsAt": -10},
                  "planType": "pro"
                },
                "codex": {
                  "limitId": "codex",
                  "limitName": null,
                  "primary": {"usedPercent": 25, "windowDurationMins": 300, "resetsAt": 1797122697},
                  "secondary": {"usedPercent": 40, "windowDurationMins": 10080, "resetsAt": 1797724800},
                  "planType": "future_ultra_tier"
                }
              }
            }
            """

        let snapshot = try codexExtractSnapshot(parseResult(json))

        #expect(snapshot.agentID == .codex)
        #expect(snapshot.updatedAt == codexTestFetchedAt)
        #expect(snapshot.groups.map(\.id) == ["codex", "alpha", "zeta"])
        #expect(snapshot.groups.map(\.title) == ["Codex", "Alpha Models", "zeta"])

        let codexBuckets = snapshot.groups[0].buckets
        try #require(codexBuckets.count == 2)
        #expect(codexBuckets.map(\.id) == ["codex-primary", "codex-secondary"])
        #expect(codexBuckets.map(\.window) == [.fiveHour, .weekly])
        #expect(codexBuckets.map(\.remainingPercent) == [75, 60])
        #expect(codexBuckets[0].resetsAt == Date(timeIntervalSince1970: 1_797_122_697))
        #expect(codexBuckets[1].resetsAt == Date(timeIntervalSince1970: 1_797_724_800))
    }

    @Test func mapsCustomAndNullWindowDurationsAndResetTimes() throws {
        let json = """
            {
              "rateLimitsByLimitId": {
                "a": {
                  "limitId": "a",
                  "primary": {"usedPercent": 60, "windowDurationMins": 90, "resetsAt": -10},
                  "secondary": {"usedPercent": 20, "windowDurationMins": 180, "resetsAt": 0}
                },
                "b": {
                  "limitId": "b",
                  "primary": {"usedPercent": 15, "windowDurationMins": 1440, "resetsAt": 1797200000},
                  "secondary": {"usedPercent": 5, "windowDurationMins": null, "resetsAt": null}
                }
              }
            }
            """

        let snapshot = try codexExtractSnapshot(parseResult(json))
        let groupA = snapshot.groups[0].buckets
        #expect(groupA[0].window == .other("90m"))
        #expect(groupA[0].title == "90-Minute Limit")
        #expect(groupA[0].resetsAt == nil)
        #expect(groupA[1].window == .other("180m"))
        #expect(groupA[1].title == "3-Hour Limit")
        #expect(groupA[1].resetsAt == nil)

        let groupB = snapshot.groups[1].buckets
        #expect(groupB[0].window == .other("1440m"))
        #expect(groupB[0].title == "1-Day Limit")
        #expect(groupB[0].resetsAt == Date(timeIntervalSince1970: 1_797_200_000))
        #expect(groupB[1].window == .other(""))
        #expect(groupB[1].title == "Secondary Limit")
        #expect(groupB[1].resetsAt == nil)
    }

    @Test func treatsZeroAndNegativeWindowDurationsAsUnknown() throws {
        let json = """
            {
              "rateLimits": {
                "primary": {"usedPercent": 20, "windowDurationMins": 0},
                "secondary": {"usedPercent": 40, "windowDurationMins": -60}
              }
            }
            """

        let buckets = try codexExtractSnapshot(parseResult(json)).groups[0].buckets
        try #require(buckets.count == 2)
        #expect(buckets[0].window == .other(""))
        #expect(buckets[0].title == "Primary Limit")
        #expect(buckets[1].window == .other(""))
        #expect(buckets[1].title == "Secondary Limit")
    }

    @Test func preservesUniqueGroupAndBucketIDsWhenLimitIDsCollideOrDifferFromKeys() throws {
        let json = """
            {
              "rateLimitsByLimitId": {
                "zeta": {
                  "limitId": "codex",
                  "limitName": null,
                  "primary": {"usedPercent": 30, "windowDurationMins": 300}
                },
                "codex": {
                  "limitId": "codex",
                  "limitName": null,
                  "primary": {"usedPercent": 10, "windowDurationMins": 300}
                },
                "alpha": {
                  "limitId": "codex",
                  "limitName": "Alias",
                  "primary": {"usedPercent": 20, "windowDurationMins": 300}
                }
              }
            }
            """

        let snapshot = try codexExtractSnapshot(parseResult(json))

        #expect(snapshot.groups.map(\.id) == ["codex", "alpha", "zeta"])
        #expect(snapshot.groups.map(\.title) == ["Codex", "Alias", "Codex"])
        let bucketIDs = snapshot.groups.flatMap(\.buckets).map(\.id)
        #expect(bucketIDs == ["codex-primary", "alpha-primary", "zeta-primary"])
        #expect(Set(bucketIDs).count == bucketIDs.count)
    }

    @Test(arguments: [
        singleFallbackJSON(mapField: "{}"),
        singleFallbackJSON(mapField: "null"),
        singleFallbackJSON(mapField: nil),
    ])
    func fallsBackToRateLimitsWhenMapIsEmptyNullOrOmitted(json: String) throws {
        let snapshot = try codexExtractSnapshot(parseResult(json))

        #expect(snapshot.groups.count == 1)
        #expect(snapshot.groups[0].id == "codex")
        #expect(snapshot.groups[0].title == nil)
        #expect(snapshot.groups[0].buckets.count == 1)
        #expect(snapshot.groups[0].buckets[0].window == .fiveHour)
        #expect(snapshot.groups[0].buckets[0].remainingPercent == 70)
    }

    @Test func supportsSecondaryOnlyWindow() throws {
        let json = """
            {
              "rateLimits": {
                "primary": null,
                "secondary": {"usedPercent": 80, "windowDurationMins": 10080, "resetsAt": 1797122697}
              }
            }
            """

        let snapshot = try codexExtractSnapshot(parseResult(json))

        #expect(snapshot.groups.count == 1)
        #expect(snapshot.groups[0].title == nil)
        let bucket = snapshot.groups[0].buckets[0]
        #expect(bucket.id == "codex-secondary")
        #expect(bucket.window == .weekly)
        #expect(bucket.remainingPercent == 20)
    }

    @Test(arguments: [(-15.0, 1.0), (0.0, 1.0), (25.0, 0.75), (100.0, 0.0), (140.0, 0.0)])
    func clampsRemainingFractionFromUsedPercent(usedPercent: Double, expectedRemaining: Double) throws {
        let json = #"{"rateLimits":{"primary":{"usedPercent":\#(usedPercent),"windowDurationMins":300}}}"#

        let bucket = try codexExtractSnapshot(parseResult(json)).groups[0].buckets[0]
        #expect(abs(bucket.remainingFraction - expectedRemaining) < 0.000_001)
    }

    @Test(arguments: [
        #"{"rateLimits":{"primary":null,"secondary":null,"planType":"free"}}"#,
        #"{"rateLimits":{},"rateLimitsByLimitId":{}}"#,
        #"{"rateLimits":{"primary":null,"secondary":null},"#
            + #""rateLimitsByLimitId":{"codex":{"primary":null,"secondary":null}}}"#,
    ])
    func classifiesBothWindowsNilAsNotAuthenticated(json: String) {
        #expect(parseResult(json) == .failure(.notAuthenticated))
    }

    @Test func skipsEmptySnapshotsInMapAndHidesSingleGroupTitle() throws {
        let json = """
            {
              "rateLimits": {"primary": null, "secondary": null},
              "rateLimitsByLimitId": {
                "empty": {"limitId": "empty", "primary": null, "secondary": null},
                "codex_spark": {
                  "limitId": "codex_spark",
                  "limitName": "Spark",
                  "primary": {"usedPercent": 10, "windowDurationMins": 300}
                }
              }
            }
            """

        let snapshot = try codexExtractSnapshot(parseResult(json))

        #expect(snapshot.groups.count == 1)
        #expect(snapshot.groups[0].id == "codex_spark")
        #expect(snapshot.groups[0].title == nil)
        #expect(snapshot.groups[0].buckets[0].remainingPercent == 90)
    }

    @Test(arguments: [
        "",
        "not json",
        "{}",
        #"{"rateLimits":null,"rateLimitsByLimitId":null}"#,
        #"{"rateLimits":{"primary":{"usedPercent":NaN}}}"#,
        #"{"rateLimits":{"primary":{"usedPercent":"20"}}}"#,
        #"{"rateLimits":{"primary":{}}}"#,
    ])
    func reportsMalformedPayloadsAsUnavailable(json: String) {
        #expect(codexIsUnavailable(parseResult(json)))
    }

    @Test func parsesRPCResponseEnvelopeAndRejectsMalformedEnvelope() throws {
        let valid = #"{"id":2,"result":{"rateLimits":{"primary":{"usedPercent":35,"windowDurationMins":300}}}}"#
        let snapshot = try codexExtractSnapshot(parseRPCResponse(valid))
        #expect(snapshot.groups[0].buckets[0].remainingPercent == 65)

        #expect(codexIsUnavailable(parseRPCResponse(#"{"id":2}"#)))
        #expect(codexIsUnavailable(parseRPCResponse("not json")))
    }

    @Test(arguments: [
        (-32_600, "codex account authentication required to read rate limits"),
        (-32_600, "ChatGPT authentication required to read rate limits"),
        (-32_600, "User is not authenticated"),
        (-32_600, "Request unauthenticated"),
        (-32_600, "Not logged in"),
        (-32_600, "Not signed in"),
        (-32_600, "Login required to continue"),
        (-32_603, "upstream returned 401 Unauthorized"),
        (-32_603, "Provided authentication token is expired (token_expired)"),
        (-32_603, "Your access token could not be refreshed because your refresh token has expired."),
    ])
    func classifiesAuthenticationRPCErrorsAsNotAuthenticated(code: Int, message: String) {
        #expect(CodexRateLimitsParser.classifyRPCError(code: code, message: message) == .notAuthenticated)
    }

    @Test(arguments: [
        (-32_600, "invalid request"),
        (-32_600, "407 Proxy Authentication Required"),
        (-32_601, "method not found"),
        (-32_603, "upstream returned 503 Service Unavailable"),
        (-32_000, ""),
    ])
    func classifiesNonAuthRPCErrorsAsUnavailable(code: Int, message: String) {
        let issue = CodexRateLimitsParser.classifyRPCError(code: code, message: message)
        if case .unavailable(let reason) = issue {
            #expect(reason.contains("\(code)"))
        } else {
            Issue.record("Expected .unavailable, got \(issue)")
        }
    }
}
