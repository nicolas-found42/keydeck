import Foundation

public struct UsageFetcher: Sendable {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func fetchUsage(
        provider: ProviderConfig,
        account: AccountEntry,
        apiKey: String
    ) async -> UsageSnapshot {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            return UsageSnapshot(
                accountID: account.id,
                status: .error,
                errorMessage: "API key is empty"
            )
        }

        switch provider.kind {
        case .opencodeGo:
            return await fetchOpenCodeGo(accountID: account.id, apiKey: trimmedKey)
        case .openRouter:
            return await fetchOpenRouter(accountID: account.id, apiKey: trimmedKey)
        case .zai:
            return await fetchZai(accountID: account.id, apiKey: trimmedKey)
        case .minimax:
            return await fetchMiniMax(accountID: account.id, apiKey: trimmedKey)
        case .firecrawl:
            return await fetchFirecrawl(accountID: account.id, apiKey: trimmedKey)
        case .ollamaCloud:
            return await fetchOllamaCloud(accountID: account.id, apiKey: trimmedKey)
        case .groq:
            return await fetchGroq(accountID: account.id, apiKey: trimmedKey)
        case .metaMuse:
            return await fetchMetaMuse(accountID: account.id, apiKey: trimmedKey)
        case .mistral:
            return await fetchMistral(accountID: account.id, apiKey: trimmedKey)
        case .custom:
            return UsageSnapshot(
                accountID: account.id,
                creditsSummary: "Synced via \(provider.primaryEnvVar)",
                status: .ok
            )
        }
    }

    // MARK: - OpenCode Go

    private func fetchOpenCodeGo(accountID: UUID, apiKey: String) async -> UsageSnapshot {
        let urls = [
            "https://opencode.ai/inference/go/v1/usage",
            "https://opencode.ai/zen/go/v1/usage",
        ]

        var lastError = "Failed to fetch OpenCode Go usage"
        for urlString in urls {
            guard let url = URL(string: urlString) else { continue }
            var req = URLRequest(url: url)
            req.httpMethod = "GET"
            req.timeoutInterval = 12
            req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            req.setValue("KeyDeck/1.0", forHTTPHeaderField: "User-Agent")
            req.setValue("keydeck-usage-\(accountID.uuidString.prefix(8))", forHTTPHeaderField: "x-opencode-session")

            do {
                let (data, response) = try await session.data(for: req)
                guard let http = response as? HTTPURLResponse else { continue }
                if http.statusCode == 200 {
                    return Self.parseOpenCodeGoResponse(accountID: accountID, data: data)
                } else if http.statusCode == 401 {
                    return UsageSnapshot(accountID: accountID, status: .error, errorMessage: "Invalid API key (401)")
                } else if http.statusCode == 403 {
                    return UsageSnapshot(accountID: accountID, status: .error, errorMessage: "No active Go subscription (403)")
                } else {
                    lastError = "HTTP \(http.statusCode)"
                }
            } catch {
                lastError = error.localizedDescription
            }
        }

        return UsageSnapshot(accountID: accountID, status: .error, errorMessage: lastError)
    }

    public static func parseOpenCodeGoResponse(accountID: UUID, data: Data) -> UsageSnapshot {
        struct WindowDTO: Decodable {
            let status: String?
            let percent: Double?
            let resetsAt: String?
        }
        struct UsageDTO: Decodable {
            let rolling: WindowDTO?
            let weekly: WindowDTO?
            let monthly: WindowDTO?
        }
        struct RootDTO: Decodable {
            let usage: UsageDTO
        }

        guard let dto = try? JSONDecoder().decode(RootDTO.self, from: data) else {
            return UsageSnapshot(accountID: accountID, status: .error, errorMessage: "Unexpected OpenCode Go response format")
        }

        var windows: [QuotaWindow] = []
        if let rolling = dto.usage.rolling {
            windows.append(makeOpenCodeWindow(id: "5h", label: "5 Hour", status: rolling.status, percent: rolling.percent, resetsAt: rolling.resetsAt))
        }
        if let weekly = dto.usage.weekly {
            windows.append(makeOpenCodeWindow(id: "weekly", label: "Weekly", status: weekly.status, percent: weekly.percent, resetsAt: weekly.resetsAt))
        }
        if let monthly = dto.usage.monthly {
            windows.append(makeOpenCodeWindow(id: "monthly", label: "Monthly", status: monthly.status, percent: monthly.percent, resetsAt: monthly.resetsAt))
        }

        let anyLimited = windows.contains(where: { $0.isRateLimited || $0.usedPercent >= 99 })
        let anyWarning = windows.contains(where: { $0.usedPercent >= 80 })
        let health: AccountHealth = anyLimited ? .rateLimited : (anyWarning ? .warning : .ok)

        return UsageSnapshot(accountID: accountID, windows: windows, status: health)
    }

    private static func makeOpenCodeWindow(
        id: String,
        label: String,
        status: String?,
        percent: Double?,
        resetsAt: String?
    ) -> QuotaWindow {
        let pct = percent ?? 0
        let limited = (status?.lowercased() == "rate-limited") || pct >= 100
        return QuotaWindow(
            id: id,
            label: label,
            usedPercent: pct,
            resetsAt: parseISO8601(resetsAt),
            isRateLimited: limited,
            countsForAutoSwap: true
        )
    }

    // MARK: - OpenRouter

    private func fetchOpenRouter(accountID: UUID, apiKey: String) async -> UsageSnapshot {
        guard let keyURL = URL(string: "https://openrouter.ai/api/v1/key"),
              let creditsURL = URL(string: "https://openrouter.ai/api/v1/credits")
        else {
            return UsageSnapshot(accountID: accountID, status: .error, errorMessage: "Invalid OpenRouter URL")
        }

        var keyReq = URLRequest(url: keyURL)
        keyReq.timeoutInterval = 12
        keyReq.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")

        var creditsReq = URLRequest(url: creditsURL)
        creditsReq.timeoutInterval = 12
        creditsReq.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")

        do {
            async let keyTuple = session.data(for: keyReq)
            async let creditsTuple = try? session.data(for: creditsReq)

            let (keyData, keyResp) = try await keyTuple
            guard let http = keyResp as? HTTPURLResponse else {
                return UsageSnapshot(accountID: accountID, status: .error, errorMessage: "No HTTP response")
            }
            if http.statusCode == 401 {
                return UsageSnapshot(accountID: accountID, status: .error, errorMessage: "Invalid API key (401)")
            }
            guard http.statusCode == 200 else {
                return UsageSnapshot(accountID: accountID, status: .error, errorMessage: "HTTP \(http.statusCode)")
            }

            let creditsData: Data? = await creditsTuple.flatMap { data, resp in
                (resp as? HTTPURLResponse)?.statusCode == 200 ? data : nil
            }

            return Self.parseOpenRouterResponse(accountID: accountID, keyData: keyData, creditsData: creditsData)
        } catch {
            return UsageSnapshot(accountID: accountID, status: .error, errorMessage: error.localizedDescription)
        }
    }

    public static func parseOpenRouterResponse(
        accountID: UUID,
        keyData: Data,
        creditsData: Data?
    ) -> UsageSnapshot {
        struct KeyInfo: Decodable {
            let limit: Double?
            let limit_reset: String?
            let limit_remaining: Double?
            let usage: Double?
            let usage_daily: Double?
            let usage_weekly: Double?
            let usage_monthly: Double?
            let expires_at: String?
        }
        struct KeyRoot: Decodable { let data: KeyInfo }
        struct CreditsInfo: Decodable {
            let total_credits: Double?
            let total_usage: Double?
        }
        struct CreditsRoot: Decodable { let data: CreditsInfo }

        guard let keyRoot = try? JSONDecoder().decode(KeyRoot.self, from: keyData) else {
            return UsageSnapshot(accountID: accountID, status: .error, errorMessage: "Unexpected OpenRouter response")
        }

        var windows: [QuotaWindow] = []
        var summaryParts: [String] = []
        var balanceDollars: Double? = nil
        var isExhausted = false

        if let limit = keyRoot.data.limit, limit > 0 {
            // Limited key: show ONLY percentage (no dollar balance)
            let remaining = keyRoot.data.limit_remaining ?? max(0, limit - (keyRoot.data.usage ?? 0))
            let used = max(0, limit - remaining)
            let pct = min(100, (used / limit) * 100)
            let windowLabel: String
            if let reset = keyRoot.data.limit_reset, !reset.isEmpty {
                windowLabel = "Key Limit (\(reset))"
            } else {
                windowLabel = "Key Limit"
            }
            isExhausted = remaining <= 0.001
            windows.append(
                QuotaWindow(
                    id: "key-limit",
                    label: windowLabel,
                    usedPercent: pct,
                    detailText: nil,
                    isRateLimited: isExhausted,
                    countsForAutoSwap: true
                )
            )
        } else {
            // Unlimited key: show dollar balance + money bar (no percentage)
            if let creditsData,
               let creditsRoot = try? JSONDecoder().decode(CreditsRoot.self, from: creditsData),
               let total = creditsRoot.data.total_credits,
               let used = creditsRoot.data.total_usage {
                let remaining = max(0, total - used)
                balanceDollars = remaining
                isExhausted = remaining <= 0.001
            }
            if let d = keyRoot.data.usage_daily, let w = keyRoot.data.usage_weekly, let m = keyRoot.data.usage_monthly {
                summaryParts.append(String(format: "Day $%.2f · Wk $%.2f · Mo $%.2f", d, w, m))
            }
        }

        if let expiresDate = parseISO8601(keyRoot.data.expires_at) {
            let formatted = expiresDate.formatted(date: .abbreviated, time: .omitted)
            summaryParts.append("Ends \(formatted)")
        }

        return UsageSnapshot(
            accountID: accountID,
            windows: windows,
            creditsSummary: summaryParts.isEmpty ? nil : summaryParts.joined(separator: " · "),
            balanceDollars: balanceDollars,
            status: isExhausted ? .rateLimited : .ok
        )
    }

    // MARK: - Z.ai (GLM)

    private func fetchZai(accountID: UUID, apiKey: String) async -> UsageSnapshot {
        guard let url = URL(string: "https://api.z.ai/api/monitor/usage/quota/limit") else {
            return UsageSnapshot(accountID: accountID, status: .error, errorMessage: "Invalid Z.ai URL")
        }

        var req = URLRequest(url: url)
        req.timeoutInterval = 12
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")

        do {
            let (data, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse else {
                return UsageSnapshot(accountID: accountID, status: .error, errorMessage: "No HTTP response")
            }
            if http.statusCode == 401 {
                return UsageSnapshot(accountID: accountID, status: .error, errorMessage: "Invalid API key (401)")
            }
            guard http.statusCode == 200 else {
                return UsageSnapshot(accountID: accountID, status: .error, errorMessage: "HTTP \(http.statusCode)")
            }
            return Self.parseZaiResponse(accountID: accountID, data: data)
        } catch {
            return UsageSnapshot(accountID: accountID, status: .error, errorMessage: error.localizedDescription)
        }
    }

    public static func parseZaiResponse(accountID: UUID, data: Data) -> UsageSnapshot {
        struct LimitDTO: Decodable {
            let type: String?
            let unit: Int?
            let number: Int?
            let usage: Double?
            let currentValue: Double?
            let remaining: Double?
            let percentage: Double?
            let nextResetTime: Double?
        }
        struct DataDTO: Decodable { let limits: [LimitDTO]? }
        struct RootDTO: Decodable {
            let code: Int?
            let msg: String?
            let data: DataDTO?
        }

        guard let root = try? JSONDecoder().decode(RootDTO.self, from: data) else {
            return UsageSnapshot(accountID: accountID, status: .error, errorMessage: "Unexpected Z.ai response")
        }
        if let code = root.code, code != 200 {
            return UsageSnapshot(accountID: accountID, status: .error, errorMessage: root.msg ?? "Z.ai error \(code)")
        }

        var windows: [QuotaWindow] = []
        for (idx, item) in (root.data?.limits ?? []).enumerated() {
            let type = item.type ?? "LIMIT"
            let label: String
            let countsForSwap: Bool

            if type == "TOKENS_LIMIT" && item.unit == 3 {
                label = "\(item.number ?? 5) Hour Tokens"
                countsForSwap = true
            } else if type == "TOKENS_LIMIT" && item.unit == 6 {
                label = "Weekly Tokens"
                countsForSwap = true
            } else if type == "TIME_LIMIT" {
                label = "Monthly Tools"
                countsForSwap = false
            } else {
                label = "\(type) #\(idx + 1)"
                countsForSwap = true
            }

            let pct = item.percentage ?? 0
            let resetDate = item.nextResetTime.map { Date(timeIntervalSince1970: $0 / 1000.0) }
            var detail: String? = nil
            if let cur = item.currentValue, let total = item.usage, total > 0 {
                detail = "\(Int(cur)) / \(Int(total))"
            }

            windows.append(
                QuotaWindow(
                    id: "\(type)-\(item.unit ?? idx)-\(item.number ?? 0)",
                    label: label,
                    usedPercent: pct,
                    resetsAt: resetDate,
                    detailText: detail,
                    isRateLimited: pct >= 100,
                    countsForAutoSwap: countsForSwap
                )
            )
        }

        let anyLimited = windows.contains(where: { $0.countsForAutoSwap && ($0.isRateLimited || $0.usedPercent >= 99) })
        let anyWarning = windows.contains(where: { $0.usedPercent >= 80 })
        return UsageSnapshot(
            accountID: accountID,
            windows: windows,
            status: anyLimited ? .rateLimited : (anyWarning ? .warning : .ok)
        )
    }

    // MARK: - MiniMax

    private func fetchMiniMax(accountID: UUID, apiKey: String) async -> UsageSnapshot {
        let urls = [
            "https://api.minimax.io/v1/api/openplatform/coding_plan/remains",
            "https://api.minimax.io/v1/token_plan/remains",
            "https://api.minimaxi.com/v1/api/openplatform/coding_plan/remains",
            "https://api.minimaxi.com/v1/token_plan/remains",
        ]

        var lastError = "Failed to fetch MiniMax usage"
        for urlString in urls {
            guard let url = URL(string: urlString) else { continue }
            var req = URLRequest(url: url)
            req.timeoutInterval = 12
            req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            req.setValue("application/json", forHTTPHeaderField: "Accept")

            do {
                let (data, response) = try await session.data(for: req)
                guard let http = response as? HTTPURLResponse else { continue }
                if http.statusCode == 401 {
                    return UsageSnapshot(accountID: accountID, status: .error, errorMessage: "Invalid API key (401)")
                }
                if http.statusCode == 200 {
                    return Self.parseMiniMaxResponse(accountID: accountID, data: data)
                }
                lastError = "HTTP \(http.statusCode)"
            } catch {
                lastError = error.localizedDescription
            }
        }

        return UsageSnapshot(accountID: accountID, status: .error, errorMessage: lastError)
    }

    public static func parseMiniMaxResponse(accountID: UUID, data: Data) -> UsageSnapshot {
        struct BaseResp: Decodable {
            let status_code: Int?
            let status_msg: String?
        }
        struct RemainDTO: Decodable {
            let model_name: String?
            let end_time: Double?
            let current_interval_total_count: Double?
            let current_interval_usage_count: Double?
            let current_interval_remaining_percent: Double?
            let current_interval_status: Int?
            let weekly_end_time: Double?
            let current_weekly_total_count: Double?
            let current_weekly_usage_count: Double?
            let current_weekly_remaining_percent: Double?
            let current_weekly_status: Int?
        }
        struct RootDTO: Decodable {
            let base_resp: BaseResp?
            let model_remains: [RemainDTO]?
        }

        guard let root = try? JSONDecoder().decode(RootDTO.self, from: data) else {
            return UsageSnapshot(accountID: accountID, status: .error, errorMessage: "Unexpected MiniMax response")
        }
        if let code = root.base_resp?.status_code, code != 0 {
            return UsageSnapshot(
                accountID: accountID,
                status: .error,
                errorMessage: root.base_resp?.status_msg ?? "MiniMax error \(code)"
            )
        }

        guard let primary = root.model_remains?.first(where: { ($0.model_name ?? "").lowercased() == "general" })
            ?? root.model_remains?.first
        else {
            return UsageSnapshot(accountID: accountID, creditsSummary: "Connected (no active coding plan windows)", status: .ok)
        }

        var windows: [QuotaWindow] = []

        if let remPct = primary.current_interval_remaining_percent {
            let usedPct = max(0, min(100, 100 - remPct))
            windows.append(
                QuotaWindow(
                    id: "5h",
                    label: "5 Hour",
                    usedPercent: usedPct,
                    resetsAt: primary.end_time.map { Date(timeIntervalSince1970: $0 / 1000.0) },
                    isRateLimited: primary.current_interval_status == 2 || usedPct >= 100,
                    countsForAutoSwap: true
                )
            )
        } else if let total = primary.current_interval_total_count, total > 0,
                  let remCount = primary.current_interval_usage_count {
            let usedPct = max(0, min(100, ((total - remCount) / total) * 100))
            windows.append(
                QuotaWindow(
                    id: "5h",
                    label: "5 Hour",
                    usedPercent: usedPct,
                    resetsAt: primary.end_time.map { Date(timeIntervalSince1970: $0 / 1000.0) },
                    isRateLimited: primary.current_interval_status == 2 || usedPct >= 100,
                    countsForAutoSwap: true
                )
            )
        }

        if let weeklyRemPct = primary.current_weekly_remaining_percent {
            let usedPct = max(0, min(100, 100 - weeklyRemPct))
            windows.append(
                QuotaWindow(
                    id: "weekly",
                    label: "Weekly",
                    usedPercent: usedPct,
                    resetsAt: primary.weekly_end_time.map { Date(timeIntervalSince1970: $0 / 1000.0) },
                    isRateLimited: primary.current_weekly_status == 2 || usedPct >= 100,
                    countsForAutoSwap: true
                )
            )
        }

        let anyLimited = windows.contains(where: { $0.isRateLimited || $0.usedPercent >= 99 })
        let anyWarning = windows.contains(where: { $0.usedPercent >= 80 })
        return UsageSnapshot(
            accountID: accountID,
            windows: windows,
            status: anyLimited ? .rateLimited : (anyWarning ? .warning : .ok)
        )
    }

    // MARK: - Firecrawl

    private func fetchFirecrawl(accountID: UUID, apiKey: String) async -> UsageSnapshot {
        guard let creditURL = URL(string: "https://api.firecrawl.dev/v2/team/credit-usage"),
              let tokenURL = URL(string: "https://api.firecrawl.dev/v2/team/token-usage")
        else {
            return UsageSnapshot(accountID: accountID, status: .error, errorMessage: "Invalid Firecrawl URL")
        }

        var creditReq = URLRequest(url: creditURL)
        creditReq.timeoutInterval = 12
        creditReq.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        creditReq.setValue("KeyDeck/1.0", forHTTPHeaderField: "User-Agent")

        var tokenReq = URLRequest(url: tokenURL)
        tokenReq.timeoutInterval = 12
        tokenReq.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        tokenReq.setValue("KeyDeck/1.0", forHTTPHeaderField: "User-Agent")

        do {
            async let creditTuple = session.data(for: creditReq)
            async let tokenTuple = try? session.data(for: tokenReq)

            let (creditData, creditResp) = try await creditTuple
            guard let http = creditResp as? HTTPURLResponse else {
                return UsageSnapshot(accountID: accountID, status: .error, errorMessage: "No HTTP response")
            }
            if http.statusCode == 401 {
                return UsageSnapshot(accountID: accountID, status: .error, errorMessage: "Invalid API key (401)")
            }
            guard http.statusCode == 200 else {
                return UsageSnapshot(accountID: accountID, status: .error, errorMessage: "HTTP \(http.statusCode)")
            }

            let tokenData: Data? = await tokenTuple.flatMap { data, resp in
                (resp as? HTTPURLResponse)?.statusCode == 200 ? data : nil
            }
            return Self.parseFirecrawlResponse(accountID: accountID, creditData: creditData, tokenData: tokenData)
        } catch {
            return UsageSnapshot(accountID: accountID, status: .error, errorMessage: error.localizedDescription)
        }
    }

    public static func parseFirecrawlResponse(
        accountID: UUID,
        creditData: Data,
        tokenData: Data?
    ) -> UsageSnapshot {
        struct CreditData: Decodable {
            let remainingCredits: Double?
            let planCredits: Double?
            let billingPeriodEnd: String?
        }
        struct CreditRoot: Decodable {
            let success: Bool?
            let data: CreditData?
        }
        struct TokenData: Decodable {
            let remainingTokens: Double?
            let planTokens: Double?
        }
        struct TokenRoot: Decodable {
            let success: Bool?
            let data: TokenData?
        }

        guard let root = try? JSONDecoder().decode(CreditRoot.self, from: creditData),
              let data = root.data
        else {
            return UsageSnapshot(accountID: accountID, status: .error, errorMessage: "Unexpected Firecrawl response")
        }

        let fmt = NumberFormatter()
        fmt.numberStyle = .decimal
        fmt.maximumFractionDigits = 0

        var windows: [QuotaWindow] = []
        var parts: [String] = []
        let resetDate = parseISO8601(data.billingPeriodEnd)
        var exhausted = false

        if let rem = data.remainingCredits {
            exhausted = rem <= 0
            let remStr = fmt.string(from: NSNumber(value: rem)) ?? "\(Int(rem))"
            let plan = data.planCredits ?? 0
            let usedPct: Double
            let detail: String
            if plan > 0 && rem <= plan {
                usedPct = max(0, min(100, ((plan - rem) / plan) * 100))
                let planStr = fmt.string(from: NSNumber(value: plan)) ?? "\(Int(plan))"
                detail = "\(remStr) / \(planStr)"
            } else {
                usedPct = exhausted ? 100 : 0
                detail = "\(remStr) left"
            }
            windows.append(
                QuotaWindow(
                    id: "credits",
                    label: "Credits",
                    usedPercent: usedPct,
                    resetsAt: resetDate,
                    detailText: detail,
                    isRateLimited: exhausted,
                    countsForAutoSwap: true
                )
            )
        }

        if let tokenData,
           let tokenRoot = try? JSONDecoder().decode(TokenRoot.self, from: tokenData),
           let remTok = tokenRoot.data?.remainingTokens {
            let tokStr = fmt.string(from: NSNumber(value: remTok)) ?? "\(Int(remTok))"
            let planTok = tokenRoot.data?.planTokens ?? 0
            let usedPct: Double
            let detail: String
            if planTok > 0 && remTok <= planTok {
                usedPct = max(0, min(100, ((planTok - remTok) / planTok) * 100))
                let planStr = fmt.string(from: NSNumber(value: planTok)) ?? "\(Int(planTok))"
                detail = "\(tokStr) / \(planStr)"
            } else {
                usedPct = remTok <= 0 ? 100 : 0
                detail = "\(tokStr) left"
            }
            windows.append(
                QuotaWindow(
                    id: "tokens",
                    label: "Tokens",
                    usedPercent: usedPct,
                    resetsAt: resetDate,
                    detailText: detail,
                    isRateLimited: remTok <= 0,
                    countsForAutoSwap: false
                )
            )
        }

        if let plan = data.planCredits, plan > 0 {
            let planStr = fmt.string(from: NSNumber(value: plan)) ?? "\(Int(plan))"
            parts.append("Plan: \(planStr) credits/mo")
        }

        return UsageSnapshot(
            accountID: accountID,
            windows: windows,
            creditsSummary: parts.isEmpty ? nil : parts.joined(separator: " · "),
            status: exhausted ? .rateLimited : .ok
        )
    }

    // MARK: - Ollama Cloud

    private func fetchOllamaCloud(accountID: UUID, apiKey: String) async -> UsageSnapshot {
        guard let balanceURL = URL(string: "https://ollama.com/api/balance"),
              let meURL = URL(string: "https://ollama.com/api/me"),
              let u24URL = URL(string: "https://ollama.com/api/usage?range=24h"),
              let u7URL = URL(string: "https://ollama.com/api/usage?range=7d"),
              let u30URL = URL(string: "https://ollama.com/api/usage?range=30d")
        else {
            return UsageSnapshot(accountID: accountID, status: .error, errorMessage: "Invalid Ollama URL")
        }

        func makeReq(_ url: URL, method: String = "GET") -> URLRequest {
            var r = URLRequest(url: url)
            r.httpMethod = method
            r.timeoutInterval = 12
            r.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            r.setValue("KeyDeck/1.0", forHTTPHeaderField: "User-Agent")
            return r
        }

        do {
            async let balTuple = session.data(for: makeReq(balanceURL))
            async let meTuple = try? session.data(for: makeReq(meURL, method: "POST"))
            async let d24Tuple = try? session.data(for: makeReq(u24URL))
            async let d7Tuple = try? session.data(for: makeReq(u7URL))
            async let d30Tuple = try? session.data(for: makeReq(u30URL))

            let (balData, balResp) = try await balTuple
            guard let http = balResp as? HTTPURLResponse else {
                return UsageSnapshot(accountID: accountID, status: .error, errorMessage: "No HTTP response")
            }
            if http.statusCode == 401 {
                return UsageSnapshot(accountID: accountID, status: .error, errorMessage: "Invalid API key (401)")
            }
            guard http.statusCode == 200 else {
                return UsageSnapshot(accountID: accountID, status: .error, errorMessage: "HTTP \(http.statusCode)")
            }

            let meData = await meTuple.flatMap { ($1 as? HTTPURLResponse)?.statusCode == 200 ? $0 : nil }
            let data24 = await d24Tuple.flatMap { ($1 as? HTTPURLResponse)?.statusCode == 200 ? $0 : nil }
            let data7 = await d7Tuple.flatMap { ($1 as? HTTPURLResponse)?.statusCode == 200 ? $0 : nil }
            let data30 = await d30Tuple.flatMap { ($1 as? HTTPURLResponse)?.statusCode == 200 ? $0 : nil }
            return Self.parseOllamaCloudResponse(
                accountID: accountID,
                balanceData: balData,
                meData: meData,
                usage24h: data24,
                usage7d: data7,
                usage30d: data30
            )
        } catch {
            return UsageSnapshot(accountID: accountID, status: .error, errorMessage: error.localizedDescription)
        }
    }

    public static func parseOllamaCloudResponse(
        accountID: UUID,
        balanceData: Data?,
        meData: Data?,
        usage24h: Data?,
        usage7d: Data?,
        usage30d: Data?
    ) -> UsageSnapshot {
        struct WindowDTO: Decodable {
            let remaining_percent: Double?
            let resets_at: String?
        }
        struct IncludedDTO: Decodable {
            let session: WindowDTO?
            let weekly: WindowDTO?
        }
        struct PurchasedDTO: Decodable {
            let balance_usd: Double?
        }
        struct BalanceRoot: Decodable {
            let included: IncludedDTO?
            let purchased: PurchasedDTO?
        }
        struct MeDTO: Decodable {
            let Plan: String?
            let Email: String?
        }
        struct UsageTotals: Decodable {
            let request_count: Int?
        }
        struct UsageDTO: Decodable {
            let totals: UsageTotals?
        }

        let fmt = NumberFormatter()
        fmt.numberStyle = .decimal

        var windows: [QuotaWindow] = []
        var parts: [String] = []

        if let balanceData,
           let bal = try? JSONDecoder().decode(BalanceRoot.self, from: balanceData) {
            if let sess = bal.included?.session, let rem = sess.remaining_percent {
                let used = max(0, min(100, 100 - rem))
                windows.append(
                    QuotaWindow(
                        id: "session",
                        label: "Session",
                        usedPercent: used,
                        resetsAt: parseISO8601(sess.resets_at),
                        isRateLimited: used >= 100,
                        countsForAutoSwap: true
                    )
                )
            }
            if let week = bal.included?.weekly, let rem = week.remaining_percent {
                let used = max(0, min(100, 100 - rem))
                windows.append(
                    QuotaWindow(
                        id: "weekly",
                        label: "Weekly",
                        usedPercent: used,
                        resetsAt: parseISO8601(week.resets_at),
                        isRateLimited: used >= 100,
                        countsForAutoSwap: true
                    )
                )
            }
            if let usd = bal.purchased?.balance_usd, usd > 0 {
                parts.append(String(format: "+$%.2f extra", usd))
            }
        }

        if let meData,
           let me = try? JSONDecoder().decode(MeDTO.self, from: meData),
           let plan = me.Plan, !plan.isEmpty {
            parts.append("\(plan.capitalized) plan")
        }

        func reqCount(_ data: Data?) -> String? {
            guard let data,
                  let dto = try? JSONDecoder().decode(UsageDTO.self, from: data),
                  let count = dto.totals?.request_count
            else { return nil }
            return fmt.string(from: NSNumber(value: count)) ?? "\(count)"
        }

        var reqParts: [String] = []
        if let r24 = reqCount(usage24h) { reqParts.append("24h: \(r24)") }
        if let r7 = reqCount(usage7d) { reqParts.append("7d: \(r7)") }
        if let r30 = reqCount(usage30d) { reqParts.append("30d: \(r30)") }
        if !reqParts.isEmpty {
            parts.append("Reqs " + reqParts.joined(separator: " · "))
        }

        let anyLimited = windows.contains(where: { $0.isRateLimited || $0.usedPercent >= 99 })
        let anyWarning = windows.contains(where: { $0.usedPercent >= 80 })

        return UsageSnapshot(
            accountID: accountID,
            windows: windows,
            creditsSummary: parts.isEmpty ? "Connected" : parts.joined(separator: " · "),
            status: anyLimited ? .rateLimited : (anyWarning ? .warning : .ok)
        )
    }

    // MARK: - Groq (Key Health Check)

    private func fetchGroq(accountID: UUID, apiKey: String) async -> UsageSnapshot {
        guard let url = URL(string: "https://api.groq.com/openai/v1/models") else {
            return UsageSnapshot(accountID: accountID, status: .error, errorMessage: "Invalid Groq URL")
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 12
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("KeyDeck/1.0", forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse else {
                return UsageSnapshot(accountID: accountID, status: .error, errorMessage: "No HTTP response")
            }
            if http.statusCode == 401 {
                return UsageSnapshot(accountID: accountID, status: .error, errorMessage: "Invalid API key (401)")
            }
            guard http.statusCode == 200 else {
                return UsageSnapshot(accountID: accountID, status: .error, errorMessage: "HTTP \(http.statusCode)")
            }
            struct ModelsRoot: Decodable {
                struct ModelItem: Decodable { let id: String }
                let data: [ModelItem]?
            }
            let count = (try? JSONDecoder().decode(ModelsRoot.self, from: data))?.data?.count
            let summary = count.map { "Key active · \($0) models (limits per-request only)" } ?? "Key active (limits per-request only)"
            return UsageSnapshot(accountID: accountID, creditsSummary: summary, status: .ok)
        } catch {
            return UsageSnapshot(accountID: accountID, status: .error, errorMessage: error.localizedDescription)
        }
    }

    // MARK: - Meta Muse

    private func fetchMetaMuse(accountID: UUID, apiKey: String) async -> UsageSnapshot {
        // 1. Try Muse Code subscription endpoint if token is an OAuth access token
        if let museCodeURL = URL(string: "https://api.meta.ai/muse-code/key") {
            var mcReq = URLRequest(url: museCodeURL)
            mcReq.httpMethod = "POST"
            mcReq.timeoutInterval = 10
            mcReq.httpBody = Data(#"{"onboard":false}"#.utf8)
            mcReq.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            mcReq.setValue("1.0.0", forHTTPHeaderField: "x-api-version")
            mcReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
            mcReq.setValue("KeyDeck/1.0", forHTTPHeaderField: "User-Agent")

            if let (mcData, mcResp) = try? await session.data(for: mcReq),
               let http = mcResp as? HTTPURLResponse,
               http.statusCode == 200,
               let parsed = Self.parseMetaMuseCodeResponse(accountID: accountID, data: mcData) {
                return parsed
            }
        }

        // 2. Standard Meta Model API key (LLM_...) health check — Meta does not expose a REST quota endpoint for LLM_ keys
        guard let url = URL(string: "https://api.meta.ai/v1/models") else {
            return UsageSnapshot(accountID: accountID, status: .error, errorMessage: "Invalid Meta API URL")
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 12
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("KeyDeck/1.0", forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse else {
                return UsageSnapshot(accountID: accountID, status: .error, errorMessage: "No HTTP response")
            }
            if http.statusCode == 401 {
                return UsageSnapshot(accountID: accountID, status: .error, errorMessage: "Invalid API key (401)")
            }
            guard http.statusCode == 200 else {
                return UsageSnapshot(accountID: accountID, status: .error, errorMessage: "HTTP \(http.statusCode)")
            }
            struct ModelsRoot: Decodable {
                struct ModelItem: Decodable { let id: String }
                let data: [ModelItem]?
            }
            let models = (try? JSONDecoder().decode(ModelsRoot.self, from: data))?.data ?? []
            let summary = models.isEmpty
                ? "Key active (Meta Model API keys have no quota endpoint)"
                : "Key active · \(models.count) models (Meta Model API keys have no quota endpoint)"
            return UsageSnapshot(accountID: accountID, creditsSummary: summary, status: .ok)
        } catch {
            return UsageSnapshot(accountID: accountID, status: .error, errorMessage: error.localizedDescription)
        }
    }

    public static func parseMetaMuseCodeResponse(accountID: UUID, data: Data) -> UsageSnapshot? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let subsUsage = json["subs_usage"] as? [String: Any]
        var windows: [QuotaWindow] = []

        if let windowsArr = subsUsage?["windows"] as? [[String: Any]] {
            for (idx, item) in windowsArr.enumerated() {
                let label = (item["label"] as? String) ?? (item["window_name"] as? String) ?? "Window \(idx + 1)"
                let pct = (item["usage_percent"] as? Double)
                    ?? (item["percent_used"] as? Double)
                    ?? (item["percent"] as? Double)
                    ?? 0
                let normalized = pct <= 1.0 && pct > 0 ? pct * 100.0 : pct
                let resetStr = (item["resets_at"] as? String) ?? (item["reset_at"] as? String)
                windows.append(
                    QuotaWindow(
                        id: "muse-\(idx)",
                        label: label,
                        usedPercent: normalized,
                        resetsAt: parseISO8601(resetStr),
                        isRateLimited: normalized >= 100,
                        countsForAutoSwap: true
                    )
                )
            }
        }

        if windows.isEmpty {
            // Muse Code window is idle (0% used) when authenticated via Muse Code OAuth
            windows.append(
                QuotaWindow(
                    id: "muse-5h",
                    label: "5 Hour (Muse Code)",
                    usedPercent: 0,
                    detailText: "Idle",
                    isRateLimited: false,
                    countsForAutoSwap: true
                )
            )
        }

        let plan = (json["plan_name"] as? String) ?? (subsUsage?["plan_name"] as? String)
        return UsageSnapshot(
            accountID: accountID,
            windows: windows,
            creditsSummary: plan,
            status: windows.contains(where: \.isRateLimited) ? .rateLimited : .ok
        )
    }

    // MARK: - Mistral Vibe

    private func fetchMistral(accountID: UUID, apiKey: String) async -> UsageSnapshot {
        guard let budgetURL = URL(string: "https://api.mistral.ai/v1/billing/budget"),
              let subURL = URL(string: "https://api.mistral.ai/v1/billing/subscription"),
              let modelsURL = URL(string: "https://api.mistral.ai/v1/models")
        else {
            return UsageSnapshot(accountID: accountID, status: .error, errorMessage: "Invalid Mistral URL")
        }

        func makeReq(_ url: URL) -> URLRequest {
            var r = URLRequest(url: url)
            r.timeoutInterval = 12
            r.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            r.setValue("KeyDeck/1.0", forHTTPHeaderField: "User-Agent")
            r.setValue("application/json", forHTTPHeaderField: "Accept")
            return r
        }

        do {
            async let budgetTuple = session.data(for: makeReq(budgetURL))
            async let subTuple = try? session.data(for: makeReq(subURL))

            let (budgetData, budgetResp) = try await budgetTuple
            guard let http = budgetResp as? HTTPURLResponse else {
                return UsageSnapshot(accountID: accountID, status: .error, errorMessage: "No HTTP response")
            }
            if http.statusCode == 401 {
                return UsageSnapshot(accountID: accountID, status: .error, errorMessage: "Invalid API key (401)")
            }
            if http.statusCode == 200 {
                let subData = await subTuple.flatMap { ($1 as? HTTPURLResponse)?.statusCode == 200 ? $0 : nil }
                return Self.parseMistralVibeResponse(accountID: accountID, budgetData: budgetData, subscriptionData: subData)
            }

            // Fallback to /v1/models if key lacks billing permission
            let (modelsData, modelsResp) = try await session.data(for: makeReq(modelsURL))
            guard let mHttp = modelsResp as? HTTPURLResponse, mHttp.statusCode == 200 else {
                return UsageSnapshot(accountID: accountID, status: .error, errorMessage: "HTTP \(http.statusCode)")
            }
            struct ModelsRoot: Decodable {
                struct ModelItem: Decodable { let id: String }
                let data: [ModelItem]?
            }
            let count = (try? JSONDecoder().decode(ModelsRoot.self, from: modelsData))?.data?.count
            let summary = count.map { "Key active · \($0) models (no billing scope)" } ?? "Key active (no billing scope)"
            return UsageSnapshot(accountID: accountID, creditsSummary: summary, status: .ok)
        } catch {
            return UsageSnapshot(accountID: accountID, status: .error, errorMessage: error.localizedDescription)
        }
    }

    public static func parseMistralVibeResponse(
        accountID: UUID,
        budgetData: Data,
        subscriptionData: Data?
    ) -> UsageSnapshot {
        struct BudgetDTO: Decodable {
            let usage_percentage: Double?
            let initial_budget: Double?
            let currency: String?
            let reset_at: String?
            let payg_enabled: Bool?
        }
        struct BudgetRoot: Decodable {
            let vibe_budget: BudgetDTO?
            let api_budget: BudgetDTO?
            let usage_percentage: Double?
            let initial_budget: Double?
            let reset_at: String?
        }
        struct SubDTO: Decodable {
            let plan_name: String?
            let vibe_payg_enabled: Bool?
            let payg_enabled: Bool?
        }

        guard let root = try? JSONDecoder().decode(BudgetRoot.self, from: budgetData) else {
            return UsageSnapshot(accountID: accountID, status: .error, errorMessage: "Unexpected Mistral Vibe response")
        }

        func makeBudgetWindow(id: String, label: String, dto: BudgetDTO, countsForSwap: Bool) -> QuotaWindow {
            let raw = dto.usage_percentage ?? 0
            let usedPct = max(0, min(100, raw <= 1.0 ? raw * 100.0 : raw))
            var detail: String? = nil
            if let total = dto.initial_budget, total > 0 {
                let remaining = max(0, total * (1.0 - usedPct / 100.0))
                detail = String(format: "$%.2f / $%.0f left", remaining, total)
            }
            return QuotaWindow(
                id: id,
                label: label,
                usedPercent: usedPct,
                resetsAt: parseISO8601(dto.reset_at),
                detailText: detail,
                isRateLimited: usedPct >= 100 && !(dto.payg_enabled ?? false),
                countsForAutoSwap: countsForSwap
            )
        }

        var windows: [QuotaWindow] = []
        if let vibe = root.vibe_budget {
            windows.append(makeBudgetWindow(id: "vibe-monthly", label: "Vibe Monthly", dto: vibe, countsForSwap: true))
        }
        if let api = root.api_budget {
            windows.append(makeBudgetWindow(id: "api-monthly", label: "API Monthly", dto: api, countsForSwap: false))
        }
        if windows.isEmpty, let pct = root.usage_percentage {
            let fallback = BudgetDTO(
                usage_percentage: pct,
                initial_budget: root.initial_budget,
                currency: "USD",
                reset_at: root.reset_at,
                payg_enabled: false
            )
            windows.append(makeBudgetWindow(id: "monthly", label: "Monthly Budget", dto: fallback, countsForSwap: true))
        }

        var summaryParts: [String] = []
        if let subscriptionData,
           let sub = try? JSONDecoder().decode(SubDTO.self, from: subscriptionData),
           let plan = sub.plan_name, !plan.isEmpty {
            summaryParts.append("\(plan.capitalized) plan")
            if sub.vibe_payg_enabled == true {
                summaryParts.append("Vibe PAYG on")
            }
        }

        let anyLimited = windows.contains(where: { $0.countsForAutoSwap && ($0.isRateLimited || $0.usedPercent >= 99) })
        let anyWarning = windows.contains(where: { $0.countsForAutoSwap && $0.usedPercent >= 80 })
        return UsageSnapshot(
            accountID: accountID,
            windows: windows,
            creditsSummary: summaryParts.isEmpty ? nil : summaryParts.joined(separator: " · "),
            status: anyLimited ? .rateLimited : (anyWarning ? .warning : .ok)
        )
    }

    // MARK: - ISO8601 Date Helper

    private static func parseISO8601(_ value: String?) -> Date? {
        guard let value, !value.isEmpty else { return nil }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = fractional.date(from: value) { return d }
        let standard = ISO8601DateFormatter()
        standard.formatOptions = [.withInternetDateTime]
        return standard.date(from: value)
    }
}
