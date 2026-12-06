import Foundation
@testable import KeyDeckCore
import Testing

struct KeyDeckCoreTests {
    @Test func `Groq uses the documented windows and preserves provider reset durations`() throws {
        let response = try #require(HTTPURLResponse(
            url: URL(string: "https://api.groq.com/openai/v1/chat/completions")!,
            statusCode: 200,
            httpVersion: nil,
            headerFields: [
                "x-ratelimit-limit-requests": "1000",
                "x-ratelimit-remaining-requests": "750",
                "x-ratelimit-reset-requests": "1m26.4s",
                "x-ratelimit-limit-tokens": "8000",
                "x-ratelimit-remaining-tokens": "4000",
                "x-ratelimit-reset-tokens": "547ms",
            ]
        ))
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let sample = UsageFetcher.parseGroqResponse(accountID: UUID(), response: response, model: "fixture", now: now)
        #expect(sample.windows.map(\.label) == ["Requests / day", "Tokens / minute"])
        #expect(sample.windows.map(\.usedPercent) == [25, 50])
        #expect(sample.windows.map(\.resetsAt) == [now.addingTimeInterval(86.4), now.addingTimeInterval(0.547)])
        #expect(sample.windows.allSatisfy { !$0.countsForAutoSwap })
    }

    @Test func `Groq marks a headerless throttle without inventing a window`() throws {
        let response = try #require(HTTPURLResponse(
            url: URL(string: "https://api.groq.com/openai/v1/chat/completions")!,
            statusCode: 429,
            httpVersion: nil,
            headerFields: ["retry-after": "2"]
        ))
        let sample = UsageFetcher.parseGroqResponse(accountID: UUID(), response: response, model: "fixture")
        #expect(sample.status == .rateLimited)
        #expect(sample.windows.isEmpty)
    }

    @Test func `service wallets distinguish negative, available, and missing balances`() {
        let tinyFish = Data(#"{"available_balance":"-1.25","currency":"USD"}"#.utf8)
        let keenable = Data(#"{"account":{"balance":{"available":{"amount_decimal":"0.004","currency":"USD"}}}}"#.utf8)
        let keyless = Data(#"{"account":null,"prices":[]}"#.utf8)
        let overdrawn = UsageFetcher.parseWalletResponse(accountID: UUID(), provider: .tinyFish, data: tinyFish)
        let available = UsageFetcher.parseWalletResponse(accountID: UUID(), provider: .keenable, data: keenable)
        let missing = UsageFetcher.parseWalletResponse(accountID: UUID(), provider: .keenable, data: keyless)
        #expect(overdrawn.status == .warning)
        #expect(available.status == .ok)
        #expect(missing.status == .unverified)
        #expect([overdrawn, available, missing].allSatisfy { $0.windows.isEmpty })
    }

    @Test func `Meta device allowance preserves reported percentages and omits absent windows`() throws {
        let accountID = UUID()
        let payload = Data(#"{"subs_tier_name":"Coding Plan","subs_usage":{"window":{"used_percent":1,"resets_at":1800000000},"weekly":null}}"#.utf8)
        let active = try #require(UsageFetcher.parseMetaMuseCodeResponse(accountID: accountID, data: payload))
        #expect(active.windows.map(\.label) == ["5 Hour"])
        #expect(active.windows.map(\.usedPercent) == [1])
        #expect(active.windows.first?.resetsAt == Date(timeIntervalSince1970: 1_800_000_000))
        let idle = Data(#"{"subs_tier_name":"Coding Plan","subs_usage":null}"#.utf8)
        #expect(UsageFetcher.parseMetaMuseCodeResponse(accountID: accountID, data: idle) == nil)
    }

    @Test func `Meta device credentials stay out of environment exports`() {
        let modelKey = AccountEntry(label: "Model API", keyHint: "masked")
        let deviceToken = AccountEntry(label: "Device session", keyHint: "masked")
        let secrets = [modelKey.id: "LLM_fixture", deviceToken.id: "dca:fixture"]
        var provider = ProviderConfig(kind: .metaMuse, exportNumberedSiblings: true, accounts: [modelKey, deviceToken])
        let engine = EnvSyncEngine()
        let exports = engine.buildExports(providers: [provider], secrets: secrets)
        #expect(exports.map(\.0) == ["META_MUSE_API_KEY", "META_API_KEY"])
        #expect(exports.map(\.1) == ["LLM_fixture", "LLM_fixture"])
        provider.activeAccountID = deviceToken.id
        #expect(engine.buildExports(providers: [provider], secrets: secrets).isEmpty)
    }

    @Test func `a Meta usage account does not take the active key slot`() throws {
        let usage = AccountEntry(label: "Muse Code subscription", keyHint: "device session", usageOnly: true)
        let key = AccountEntry(label: "Model API", keyHint: "masked")
        let provider = ProviderConfig(kind: .metaMuse, accounts: [usage, key], activeAccountID: usage.id)
        #expect(provider.activeAccount?.id == key.id)

        let usageOnly = ProviderConfig(kind: .metaMuse, accounts: [usage])
        #expect(usageOnly.activeAccount == nil)
        let oldAccount = Data(#"{"id":"00000000-0000-0000-0000-000000000001","label":"Legacy","keyHint":"masked","enabled":true,"createdAt":0}"#.utf8)
        #expect(try JSONDecoder().decode(AccountEntry.self, from: oldAccount).isUsageOnly == false)
    }

    @Test func `does not swap below 99 percent to preserve prompt caching`() {
        let acct1 = AccountEntry(label: "Go 1", keyHint: "oc_sk_…1111")
        let acct2 = AccountEntry(label: "Go 2", keyHint: "oc_sk_…2222")
        let provider = ProviderConfig(
            kind: .opencodeGo,
            autoSwapEnabled: true,
            autoSwapThresholdPercent: 99,
            accounts: [acct1, acct2],
            activeAccountID: acct1.id
        )

        let snapshots: [UUID: UsageSnapshot] = [
            acct1.id: UsageSnapshot(
                accountID: acct1.id,
                windows: [
                    QuotaWindow(id: "5h", label: "5 Hour", usedPercent: 98.4),
                    QuotaWindow(id: "weekly", label: "Weekly", usedPercent: 85),
                ],
                status: .warning
            ),
            acct2.id: UsageSnapshot(
                accountID: acct2.id,
                windows: [
                    QuotaWindow(id: "5h", label: "5 Hour", usedPercent: 0),
                    QuotaWindow(id: "weekly", label: "Weekly", usedPercent: 10),
                ],
                status: .ok
            ),
        ]

        let decision = QuotaSwapEngine().evaluate(provider: provider, snapshots: snapshots)
        #expect(decision == nil)
    }

    @Test func `swaps at 99 percent to healthiest account`() throws {
        let acct1 = AccountEntry(label: "Go 1", keyHint: "oc_sk_…1111")
        let acct2 = AccountEntry(label: "Go 2", keyHint: "oc_sk_…2222")
        let acct3 = AccountEntry(label: "Go 3", keyHint: "oc_sk_…3333")
        let provider = ProviderConfig(
            kind: .opencodeGo,
            autoSwapEnabled: true,
            autoSwapThresholdPercent: 99,
            accounts: [acct1, acct2, acct3],
            activeAccountID: acct1.id
        )

        let snapshots: [UUID: UsageSnapshot] = [
            acct1.id: UsageSnapshot(
                accountID: acct1.id,
                windows: [QuotaWindow(id: "5h", label: "5 Hour", usedPercent: 99)],
                status: .rateLimited
            ),
            acct2.id: UsageSnapshot(
                accountID: acct2.id,
                windows: [QuotaWindow(id: "5h", label: "5 Hour", usedPercent: 60)],
                status: .ok
            ),
            acct3.id: UsageSnapshot(
                accountID: acct3.id,
                windows: [QuotaWindow(id: "5h", label: "5 Hour", usedPercent: 15)],
                status: .ok
            ),
        ]

        let decision = try #require(QuotaSwapEngine().evaluate(provider: provider, snapshots: snapshots))
        #expect(decision.fromAccountID == acct1.id)
        #expect(decision.toAccountID == acct3.id)
    }

    @Test func `stays sticky on account 2 even after account 1 resets`() {
        let acct1 = AccountEntry(label: "Go 1", keyHint: "oc_sk_…1111")
        let acct2 = AccountEntry(label: "Go 2", keyHint: "oc_sk_…2222")
        let provider = ProviderConfig(
            kind: .opencodeGo,
            autoSwapEnabled: true,
            autoSwapThresholdPercent: 99,
            accounts: [acct1, acct2],
            activeAccountID: acct2.id
        )

        let snapshots: [UUID: UsageSnapshot] = [
            acct1.id: UsageSnapshot(
                accountID: acct1.id,
                windows: [QuotaWindow(id: "5h", label: "5 Hour", usedPercent: 0)],
                status: .ok
            ),
            acct2.id: UsageSnapshot(
                accountID: acct2.id,
                windows: [QuotaWindow(id: "5h", label: "5 Hour", usedPercent: 88)],
                status: .warning
            ),
        ]

        let decision = QuotaSwapEngine().evaluate(provider: provider, snapshots: snapshots)
        #expect(decision == nil)
    }

    @Test func `exports active key first and numbered siblings for Hermes`() throws {
        let tempHome = FileManager.default.temporaryDirectory.appendingPathComponent("keydeck-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempHome) }
        try FileManager.default.createDirectory(at: tempHome, withIntermediateDirectories: true)

        let acct1 = AccountEntry(label: "Go 1", keyHint: "k1")
        let acct2 = AccountEntry(label: "Go 2", keyHint: "k2")
        let provider = ProviderConfig(
            kind: .opencodeGo,
            exportNumberedSiblings: true,
            accounts: [acct1, acct2],
            activeAccountID: acct2.id
        )

        let secrets: [UUID: String] = [
            acct1.id: "key-one",
            acct2.id: "key-two",
        ]

        let engine = EnvSyncEngine(homeDirectory: tempHome)
        let result = try engine.sync(providers: [provider], secrets: secrets, updateLaunchctl: false)

        #expect(result.exportedVariables == ["OPENCODE_API_KEY", "OPENCODE_GO_API_KEY", "OPENCODE_GO_API_KEY_2"])
        #expect(result.zshenvPatched)

        let envContent = try String(contentsOf: engine.envFileURL, encoding: .utf8)
        #expect(envContent.contains("export OPENCODE_API_KEY='key-two'"))
        #expect(envContent.contains("export OPENCODE_GO_API_KEY='key-two'"))
        #expect(envContent.contains("export OPENCODE_GO_API_KEY_2='key-one'"))

        let zshenvContent = try String(contentsOf: engine.zshenvURL, encoding: .utf8)
        #expect(zshenvContent.contains(EnvSyncEngine.beginMarker))
    }

    @Test func `parses OpenCode Go, Zai, OpenRouter, and MiniMax payloads`() throws {
        let id = UUID()

        let goJSON = Data("""
        {"usage":{"rolling":{"status":"ok","percent":12,"resetsAt":"2026-12-06T04:23:01.911Z"},"weekly":{"status":"ok","percent":79,"resetsAt":"2026-12-07T00:00:00.000Z"},"monthly":{"status":"ok","percent":39,"resetsAt":"2026-12-18T20:51:22.000Z"}}}
        """.utf8)
        let goSnap = UsageFetcher.parseOpenCodeGoResponse(accountID: id, data: goJSON)
        #expect(goSnap.windows.count == 3)
        #expect(goSnap.windows[0].usedPercent == 12)
        #expect(goSnap.windows[1].usedPercent == 79)

        let zaiJSON = Data("""
        {"code":200,"msg":"Operation successful","data":{"limits":[{"type":"TOKENS_LIMIT","unit":3,"number":5,"percentage":15},{"type":"TOKENS_LIMIT","unit":6,"number":1,"percentage":42,"nextResetTime":1796807855998}]}}
        """.utf8)
        let zaiSnap = UsageFetcher.parseZaiResponse(accountID: id, data: zaiJSON)
        #expect(zaiSnap.windows.count == 2)
        #expect(zaiSnap.windows[1].usedPercent == 42)

        let mmJSON = Data("""
        {"base_resp":{"status_code":0,"status_msg":"success"},"model_remains":[{"model_name":"general","end_time":1773914400000,"current_interval_remaining_percent":93,"current_interval_status":1,"weekly_end_time":1773964800000,"current_weekly_remaining_percent":85,"current_weekly_status":1}]}
        """.utf8)
        let mmSnap = UsageFetcher.parseMiniMaxResponse(accountID: id, data: mmJSON)
        #expect(mmSnap.windows.count == 2)
        #expect(mmSnap.windows[0].usedPercent == 7)
        #expect(mmSnap.windows[1].usedPercent == 15)

        // OpenRouter unlimited key: balance only (no percentage bar) + end date
        let orUnlimitedKey = Data("""
        {"data":{"limit":null,"limit_remaining":null,"usage_daily":3.31,"usage_weekly":31.93,"usage_monthly":29.78,"expires_at":"2027-01-20T05:47:00.000Z"}}
        """.utf8)
        let orCredits = Data("""
        {"data":{"total_credits":1517.53,"total_usage":1510.36}}
        """.utf8)
        let orUnlimitedSnap = UsageFetcher.parseOpenRouterResponse(accountID: id, keyData: orUnlimitedKey, creditsData: orCredits)
        #expect(orUnlimitedSnap.windows.isEmpty)
        #expect(orUnlimitedSnap.balanceDollars != nil)
        #expect(abs((orUnlimitedSnap.balanceDollars ?? 0) - 7.17) < 0.01)
        #expect(orUnlimitedSnap.creditsSummary?.contains("Ends ") == true)

        // OpenRouter limited key: percentage only (no dollar balance) + end date
        let orLimitedKey = Data("""
        {"data":{"limit":50.0,"limit_remaining":20.0,"limit_reset":"monthly","expires_at":"2027-01-20T05:47:00.000Z"}}
        """.utf8)
        let orLimitedSnap = UsageFetcher.parseOpenRouterResponse(accountID: id, keyData: orLimitedKey, creditsData: orCredits)
        #expect(orLimitedSnap.windows.count == 1)
        #expect(orLimitedSnap.windows[0].usedPercent == 60)
        #expect(orLimitedSnap.windows[0].detailText == nil)
        #expect(orLimitedSnap.creditsSummary?.contains("balance") != true)
        #expect(orLimitedSnap.creditsSummary?.contains("Ends ") == true)

        // Firecrawl credits + tokens
        let fcCredits = Data("""
        {"success":true,"data":{"remainingCredits":57704,"planCredits":1000,"billingPeriodEnd":"2026-12-13T21:38:51.000Z"}}
        """.utf8)
        let fcTokens = Data("""
        {"success":true,"data":{"remainingTokens":865560,"planTokens":15000}}
        """.utf8)
        let fcSnap = UsageFetcher.parseFirecrawlResponse(accountID: id, creditData: fcCredits, tokenData: fcTokens)
        #expect(fcSnap.windows.count == 2)
        #expect(fcSnap.windows[0].detailText == "57,704 left")
        #expect(fcSnap.windows[1].detailText == "865,560 left")

        // Ollama Cloud balance + plan + 24h/7d/30d request counts
        let ollBal = Data("""
        {"included":{"session":{"remaining_percent":100,"resets_at":"2026-12-06T03:00:00Z"},"weekly":{"remaining_percent":85.5,"resets_at":"2026-12-07T00:00:00Z"}},"purchased":{"balance_usd":0}}
        """.utf8)
        let ollMe = Data("""
        {"Plan":"pro","Email":"test@example.com"}
        """.utf8)
        let oll24 = Data("""
        {"totals":{"request_count":12}}
        """.utf8)
        let oll7 = Data("""
        {"totals":{"request_count":8666}}
        """.utf8)
        let oll30 = Data("""
        {"totals":{"request_count":16149}}
        """.utf8)
        let ollSnap = UsageFetcher.parseOllamaCloudResponse(accountID: id, balanceData: ollBal, meData: ollMe, usage24h: oll24, usage7d: oll7, usage30d: oll30)
        #expect(ollSnap.windows.count == 2)
        #expect(ollSnap.windows[0].usedPercent == 0)
        #expect(abs(ollSnap.windows[1].usedPercent - 14.5) < 0.01)
        #expect(ollSnap.creditsSummary?.contains("Pro plan") == true)
        #expect(ollSnap.creditsSummary?.contains("7d: 8,666") == true)

        // Mistral Vibe billing/budget + subscription
        let mistralBudget = Data("""
        {"vibe_budget":{"usage_percentage":0.555,"initial_budget":300.0,"currency":"USD","reset_at":"2027-01-01T00:00:00Z","payg_enabled":false},"api_budget":{"usage_percentage":0.0025,"initial_budget":30.0,"currency":"USD","reset_at":"2027-01-01T00:00:00Z","payg_enabled":false}}
        """.utf8)
        let mistralSub = Data("""
        {"plan_name":"INDIVIDUAL","payg_enabled":false,"vibe_payg_enabled":false}
        """.utf8)
        let mistralSnap = UsageFetcher.parseMistralVibeResponse(accountID: id, budgetData: mistralBudget, subscriptionData: mistralSub)
        #expect(mistralSnap.windows.count == 2)
        #expect(abs(mistralSnap.windows[0].usedPercent - 55.5) < 0.01)
        #expect(mistralSnap.creditsSummary?.contains("Individual plan") == true)
    }
}
