import Foundation

public struct WalletBalance: Codable, Hashable, Sendable {
    public let amount: Double
    public let currency: String
    public var peak: Double

    public var standardAllowance: Double?

    public var scale: Double { max(peak, standardAllowance ?? 0) }

    public var fraction: Double {
        scale > 0 ? min(1, max(0, amount / scale)) : 0
    }

    public func formatted(_ value: Double) -> String {
        value.formatted(.currency(code: currency).precision(.fractionLength(2...6)))
    }
}

public struct GroqModel: Codable, Hashable, Sendable, Identifiable {
    public let id: String
    let active: Bool?
    public let contextWindow: Int?
    public let maxCompletionTokens: Int?

    public var tokenLimits: String {
        var values: [String] = []
        if let contextWindow { values.append("\(contextWindow.formatted()) context") }
        if let maxCompletionTokens { values.append("\(maxCompletionTokens.formatted()) max output") }
        return values.isEmpty ? "Token limits unavailable" : values.joined(separator: " · ") + " tokens"
    }

    // Published Free plan reference, 2026-12-24. Never used as an account measurement.
    public var freePlan: String? {
        let limits: String
        switch id {
        case "openai/gpt-oss-20b", "openai/gpt-oss-120b", "qwen/qwen3.8-27b":
            limits = "10 RPM · 100 RPD · 8K TPM · 200K TPD"
        case "openai/gpt-oss-safeguard-20b":
            limits = "3 RPM · 100 RPD · 2K TPM · 200K TPD"
        case "meta-llama/llama-prompt-guard-2-22m", "meta-llama/llama-prompt-guard-2-86m":
            limits = "10 RPM · 100 RPD · 15K TPM · 500K TPD"
        case "canopylabs/orpheus-arabic-saudi", "canopylabs/orpheus-v1-english":
            limits = "10 RPM · 100 RPD · 1.2K TPM · 3.6K TPD"
        case "whisper-large-v3", "whisper-large-v3-turbo":
            limits = "10 RPM · 100 RPD · 1,800 audio s/h · 7,200 audio s/day"
        default: return nil
        }
        return "Free plan reference · \(limits)"
    }
}

extension UsageFetcher {
    static func groqModels(_ data: Data) throws -> [GroqModel] {
        struct List: Decodable { let data: [GroqModel] }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(List.self, from: data).data.filter { $0.active != false }.sorted {
            let preferred = "openai/gpt-oss-20b"
            return ($0.id != preferred ? 1 : 0, $0.id) < ($1.id != preferred ? 1 : 0, $1.id)
        }
    }

    // Read only the quota fields. Never save or forward the clipboard contents.
    public static func groqHeaders(_ text: String, accountID: UUID, model: String) -> UsageSnapshot? {
        var fields: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let name = parts[0].trimmingCharacters(in: .whitespaces).lowercased()
            if name.hasPrefix("x-ratelimit-") || name == "date" {
                fields[name] = parts[1].trimmingCharacters(in: .whitespaces)
            }
        }
        guard let response = HTTPURLResponse(url: URL(string: "https://api.groq.com")!,
                                             statusCode: 200, httpVersion: nil, headerFields: fields) else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss z"
        let date = fields["date"].flatMap(formatter.date(from:))
        var sample = parseGroqResponse(accountID: accountID, response: response, model: model, now: date ?? Date())
        if date == nil {
            for index in sample.windows.indices { sample.windows[index].resetsAt = nil }
        }
        sample.creditsSummary = date.map { "Response from \($0.formatted())" } ?? "Pasted response · time unknown"
        return sample.windows.isEmpty ? nil : sample
    }

    static func parseWalletResponse(accountID: UUID, provider: ProviderKind, data: Data) -> UsageSnapshot {
        struct TinyFish: Decodable {
            struct Rates: Decodable {
                struct Meter: Decodable { let label, unit_amount, currency, per: String }
                let meters: [Meter]
            }
            let available_balance, currency: String
            let rates: Rates?
        }
        struct Keenable: Decodable {
            struct Money: Decodable { let amount_decimal, currency: String }
            struct Account: Decodable {
                struct Balance: Decodable { let available: Money }
                let balance: Balance
            }
            struct Price: Decodable { let sku: String; let unit_price: Money }
            let account: Account?
            let prices: [Price]?
        }

        let decoder = JSONDecoder()
        let amountText: String?
        let currency: String?
        var prices: [(String, String)] = []
        if provider == .tinyFish {
            let wallet = try? decoder.decode(TinyFish.self, from: data)
            amountText = wallet?.available_balance
            currency = wallet?.currency
            for meter in wallet?.rates?.meters ?? [] where meter.currency == currency {
                switch (meter.label, meter.per) {
                case ("TinyFish Agent", "step"): prices.append(("agent steps", meter.unit_amount))
                case ("TinyFish Browser", "minute"): prices.append(("browser minutes", meter.unit_amount))
                default: break
                }
            }
        } else {
            let billing = try? decoder.decode(Keenable.self, from: data)
            let available = billing?.account?.balance.available
            amountText = available?.amount_decimal
            currency = available?.currency
            for price in billing?.prices ?? [] where price.unit_price.currency == currency {
                switch price.sku {
                case "search.pro": prices.append(("Pro searches", price.unit_price.amount_decimal))
                case "fetch": prices.append(("page fetches", price.unit_price.amount_decimal))
                default: break
                }
            }
        }
        guard let currency, !currency.isEmpty, let amountText, let amount = Double(amountText),
              amount.isFinite, let funds = Decimal(string: amountText, locale: Locale(identifier: "en_US_POSIX"))
        else { return UsageSnapshot(accountID: accountID, creditsSummary: "Account balance unavailable", status: .unverified) }

        let estimates = prices.compactMap { label, raw -> String? in
            guard let price = Decimal(string: raw, locale: Locale(identifier: "en_US_POSIX")), price > 0 else { return nil }
            var units = max(0, funds) / price
            var whole = Decimal()
            NSDecimalRound(&whole, &units, 0, .down)
            return "\(whole.formatted()) \(label)"
        }
        var result = UsageSnapshot(accountID: accountID, status: amount <= 0 ? .warning : .ok)
        // Keenable combines free and purchased funds. The standard allowance sets
        // a reference scale only. A larger observed balance expands the scale.
        let standardUSD = provider == .keenable && currency.uppercased() == "USD"
        result.wallet = WalletBalance(amount: amount, currency: currency.uppercased(),
                                      peak: max(0, amount), standardAllowance: standardUSD ? 400 : nil)
        if !estimates.isEmpty { result.creditsSummary = "≈ " + estimates.joined(separator: " or ") }
        return result
    }

    static func calendarMonthUsage(_ data: Data, from: String, to: String) -> Decimal? {
        struct Usage: Decodable {
            struct Key: Decodable { let credits_total: Decimal }
            let keys: [Key]
            let from, to: String
        }
        guard let usage = try? JSONDecoder().decode(Usage.self, from: data),
              usage.from == from, usage.to == to, usage.keys.allSatisfy({ $0.credits_total >= 0 }) else { return nil }
        // The billing cycle can start on any day. Calendar totals cannot tell us
        // how many free credits are left in the current billing cycle.
        return usage.keys.reduce(Decimal.zero) { $0 + $1.credits_total }
    }
}
