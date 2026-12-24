import Foundation
@testable import KeyDeckCore
import Testing

private final class CatalogOnly: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url, url.absoluteString == "https://api.groq.com/openai/v1/models",
              request.httpMethod == "GET", request.httpBody == nil, request.httpBodyStream == nil,
              request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture" else {
            Issue.record("Groq refresh must only fetch model metadata")
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                       headerFields: ["x-ratelimit-limit-requests": "100",
                                                      "x-ratelimit-remaining-requests": "99"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("""
        {"data":[{"id":"other"},{"id":"retired","active":false},
        {"id":"openai/gpt-oss-20b","active":true,"context_window":131072,"max_completion_tokens":65536}]}
        """.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

struct ProviderUsageTests {
    @Test func groqRefreshNeverRunsInferenceOrUsesCatalogRateHeaders() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CatalogOnly.self]
        let fetcher = UsageFetcher(session: URLSession(configuration: config))
        let account = AccountEntry(label: "Test", keyHint: "hidden")
        let result = await fetcher.fetchUsage(provider: ProviderConfig(kind: .groq), account: account, apiKey: "fixture")
        let models = try #require(result.groqModels)
        #expect(models.map(\.id) == ["openai/gpt-oss-20b", "other"])
        #expect(models.first?.contextWindow == 131072)
        #expect(models.first?.maxCompletionTokens == 65536)
        #expect(models.last?.freePlan == nil)
        #expect(result.windows.isEmpty)
    }

    @Test func pastedHeadersUseResponseTimeAndDiscardUnrelatedData() throws {
        let headers = """
        HTTP/2 200
        Authorization: Bearer dont-store-this
        X-RateLimit-Limit-Requests: 100
        x-ratelimit-remaining-requests: 1
        x-ratelimit-reset-requests: 1h
        """
        let accountID = UUID()
        let undated = try #require(UsageFetcher.groqHeaders(headers, accountID: accountID, model: "test"))
        #expect(undated.windows.first?.resetsAt == nil)
        let dated = try #require(UsageFetcher.groqHeaders(headers + "\r\nDate: Thu, 01 Jan 1970 00:00:00 GMT",
                                                         accountID: accountID, model: "test"))
        #expect(dated.windows.first?.remainingPercent == 1)
        #expect(dated.windows.first?.resetsAt == Date(timeIntervalSince1970: 3600))
        let invalid = try #require(UsageFetcher.groqHeaders(
            headers.replacingOccurrences(of: "1h", with: "99999999999999999999h") +
                "\nDate: Thu, 01 Jan 1970 00:00:00 GMT", accountID: accountID, model: "test"))
        #expect(invalid.windows.first?.resetsAt == nil)
        let encoded = try JSONEncoder().encode(dated)
        #expect(!String(decoding: encoded, as: UTF8.self).contains("dont-store-this"))
        #expect(UsageFetcher.groqHeaders("unrelated", accountID: accountID, model: "test") == nil)
    }

    @Test func walletUsesExactUnitPricesAndClampsOverdrafts() throws {
        let data = Data("""
        {"available_balance":"0.048","currency":"USD","rates":{"meters":[
          {"unit_amount":"0.016","currency":"USD","per":"step","label":"TinyFish Agent"},
          {"unit_amount":"0","currency":"USD","per":"minute","label":"TinyFish Browser"}]}}
        """.utf8)
        let result = UsageFetcher.parseWalletResponse(accountID: UUID(), provider: .tinyFish, data: data)
        #expect(result.creditsSummary == "≈ 3 agent steps")
        var wallet = try #require(result.wallet)
        #expect(wallet.fraction == 1)
        wallet.peak = 0.096
        #expect(wallet.fraction == 0.5)
        let negative = Data(#"{"available_balance":"-1.25","currency":"USD"}"#.utf8)
        let empty = UsageFetcher.parseWalletResponse(accountID: UUID(), provider: .tinyFish, data: negative)
        #expect(empty.wallet?.fraction == 0)
        #expect(empty.wallet?.amount == -1.25)
    }

    @Test func keenableCalendarUsageIsIndependentOfSpendableFunds() throws {
        let data = Data("""
        {"from":"2026-12-01","to":"2026-12-24","keys":[
          {"credits_total":1000},{"revoked":true,"credits_total":250},{"key_id":null,"credits_total":500.25}]}
        """.utf8)
        let used = try #require(UsageFetcher.calendarMonthUsage(data, from: "2026-12-01", to: "2026-12-24"))
        #expect(used == 1750.25)
        #expect(UsageFetcher.calendarMonthUsage(data, from: "2026-11-01", to: "2026-12-24") == nil)
        let account = Data("""
        {"account":{"balance":{"available":{"amount_decimal":"0.012","currency":"usd"}}},
        "prices":[{"sku":"search.pro","unit_price":{"amount_decimal":"0.004","currency":"usd"}}]}
        """.utf8)
        let result = UsageFetcher.parseWalletResponse(accountID: UUID(), provider: .keenable, data: account)
        #expect(result.creditsSummary == "≈ 3 Pro searches")
        #expect(result.windows.isEmpty)
        #expect(result.wallet?.scale == 400)
    }

    @Test func keenableBalanceCanExceedTheStandardAllowance() throws {
        let account = Data(#"{"account":{"balance":{"available":{"amount_decimal":"500","currency":"USD"}}}}"#.utf8)
        let result = UsageFetcher.parseWalletResponse(accountID: UUID(), provider: .keenable, data: account)
        var wallet = try #require(result.wallet)
        #expect(wallet.scale == 500)
        #expect(wallet.fraction == 1)
        wallet.peak = 625
        #expect(wallet.fraction == 0.8)
    }

    private func response(_ status: Int = 200, _ headers: [String: String] = [:]) -> HTTPURLResponse {
        HTTPURLResponse(url: URL(string: "https://huggingface.co")!, statusCode: status,
                        httpVersion: nil, headerFields: headers)!
    }

    @Test func hubBucketsMatchByNameAndSurvivePermissionErrors() {
        #expect(ProviderConfig(kind: .custom, primaryEnvVar: "HF_TOKEN").isHuggingFace)
        #expect(!ProviderConfig(kind: .custom, name: "Hugging Face", primaryEnvVar: "OTHER").isHuggingFace)
        var hub = HubUsage(accountID: UUID())
        let headers = [
            "ratelimit": #""api";r=25;t=15, "pages";t=25;r=90"#,
            "ratelimit-policy": #""fixed window";"pages";q=100;w=300, "fixed window";"api";w=300;q=2500"#,
        ]
        hub.record("pages", data: nil, response: response(200, headers))
        hub.addRate(response(200, headers), bucket: "api", label: "Hub API")
        hub.record("resolvers", data: nil, response: response(307, headers))
        hub.record("Credits", data: nil, response: response(403))
        let snapshot = hub.snapshot
        #expect(snapshot.windows.map(\.id) == ["api", "pages"])
        #expect(snapshot.windows.first?.usedPercent == 99)
        #expect(snapshot.windows.last?.resetsAt != nil)
        #expect(snapshot.creditsSummary?.contains("billing read") == true)
        #expect(!snapshot.isExhausted(thresholdPercent: 99))
    }

    @Test func hubTracksSeparateGpuWindowsCreditsAndAcceleratorCapacity() throws {
        var hub = HubUsage(accountID: UUID())
        let gpu = Data("""
        {"base":2400,"current":600,"overquotaUsed":15,"resetsAt":"2026-12-31T12:00:00.000Z",
         "runs":{"limit":10,"remaining":0,"resetsAt":null}}
        """.utf8)
        hub.record("ZeroGPU", data: gpu, response: response())
        let credits = Data("""
        {"balanceUsd":1.5,"billingMode":"postpaid","balances":[{"type":"granted","balanceUsd":1.5}]}
        """.utf8)
        hub.record("Credits", data: credits, response: response())
        let hardware = Data("""
        {"computes":[{"instanceType":"l4","instanceSize":"x1","quota":{"maxAccelerators":4,"usedAccelerators":1}}]}
        """.utf8)
        hub.record("Endpoints", data: hardware, response: response())
        hub.record("Jobs", data: Data(#"{"usage":{"usedMicroUsd":500000,"totalMinutes":8}}"#.utf8), response: response())
        hub.record("Inference", data: Data(#"{"periods":[],"currency":"USD"}"#.utf8), response: response())
        let snapshot = hub.snapshot
        #expect(snapshot.windows.map(\.remainingPercent) == [25, 0, 75])
        #expect(snapshot.windows[0].resetsAt != nil)
        #expect(snapshot.windows[1].resetsAt == nil)
        #expect(!snapshot.isExhausted(thresholdPercent: 99))
        let summary = try #require(snapshot.creditsSummary)
        #expect(summary.contains("postpaid") && summary.contains("Granted"))
        #expect(summary.contains("8 min") && summary.contains("0 requests"))
    }
}
