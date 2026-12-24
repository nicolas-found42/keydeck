import Foundation

/// Keep independent Hub readings when another scope is denied or unavailable.
struct HubUsage {
    let accountID: UUID
    var windows: [QuotaWindow] = []
    private(set) var apiLimit: Int?
    var notes: [String] = []
    var denied: [String] = []

    var snapshot: UsageSnapshot {
        let order = ["api", "resolvers", "pages", "zero", "runs"]
        let sorted = windows.sorted {
            (order.firstIndex(of: $0.id) ?? order.count, $0.id) < (order.firstIndex(of: $1.id) ?? order.count, $1.id)
        }
        var lines = notes.sorted()
        let billing = denied.filter { $0 != "Endpoints" }.sorted()
        if !billing.isEmpty {
            lines.append("Enable billing read access for " + billing.joined(separator: " and ") + ".")
        }
        if denied.contains("Endpoints") { lines.append("Endpoint quotas require additional access.") }
        return UsageSnapshot(accountID: accountID, windows: sorted,
                             creditsSummary: lines.isEmpty ? nil : lines.joined(separator: "\n"),
                             status: !denied.isEmpty || sorted.isEmpty ? .unverified : .ok)
    }

    mutating func record(_ kind: String, data: Data?, response: HTTPURLResponse?) {
        if kind == "resolvers" || kind == "pages" {
            addRate(response, bucket: kind, label: kind == "pages" ? "Web pages" : "File resolves")
            return
        }
        if response?.statusCode == 403 {
            denied.append(kind)
            return
        }
        guard let data, response?.statusCode == 200 else {
            notes.append("\(kind) unavailable")
            return
        }
        do {
            try decode(kind, data)
        } catch {
            notes.append("\(kind) response unreadable")
        }
    }

    // Some billing routes advertise a different policy. Only refine the same API bucket.
    mutating func updateAPIRemaining(_ response: HTTPURLResponse?) {
        guard let index = windows.firstIndex(where: { $0.id == "api" }) else { return }
        var next = HubUsage(accountID: accountID)
        next.addRate(response, bucket: "api", label: "Hub API")
        if next.apiLimit == apiLimit, let reading = next.windows.first,
           reading.label == windows[index].label, reading.usedPercent > windows[index].usedPercent {
            windows[index] = reading
        }
    }

    mutating func addRate(_ response: HTTPURLResponse?, bucket: String, label: String) {
        func field(_ header: String, _ key: String) -> Int? {
            guard let value = response?.value(forHTTPHeaderField: header) else { return nil }
            for entry in value.split(separator: ",") {
                let parts = entry.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
                guard parts.contains("\"\(bucket)\"") else { continue }
                if let part = parts.first(where: { $0.hasPrefix(key + "=") }) { return Int(part.dropFirst(2)) }
            }
            return nil
        }
        guard let limit = field("RateLimit-Policy", "q"), limit > 0,
              let remaining = field("RateLimit", "r"), remaining >= 0, remaining <= limit,
              let seconds = field("RateLimit-Policy", "w"), seconds > 0 else {
            notes.append("\(label) limit unavailable")
            return
        }
        if bucket == "api" { apiLimit = limit }
        let duration = seconds.isMultiple(of: 60) ? "\(seconds / 60)m" : "\(seconds)s"
        let reset = field("RateLimit", "t").map { Date().addingTimeInterval(Double($0)) }
        add(bucket, "\(label) / \(duration)", Double(remaining), Double(limit), reset)
    }

    private mutating func add(_ id: String, _ label: String, _ remaining: Double, _ limit: Double,
                              _ reset: Date? = nil, unit: String = "") {
        guard limit > 0 else {
            notes.append("\(label) · no allocation")
            return
        }
        let left = max(0, remaining)
        windows.append(QuotaWindow(id: id, label: label, usedPercent: (1 - left / limit) * 100,
                                   resetsAt: reset, detailText: "\(left.formatted()) / \(limit.formatted())\(unit)",
                                   isRateLimited: left == 0, countsForAutoSwap: false))
    }

    private mutating func decode(_ kind: String, _ data: Data) throws {
        let decoder = JSONDecoder()
        func dollars(_ amount: Double) -> String {
            amount.formatted(.currency(code: "USD").precision(.fractionLength(2...6)))
        }
        switch kind {
        case "ZeroGPU":
            struct GPU: Decodable {
                struct Runs: Decodable { let remaining, limit: Double; let resetsAt: String? }
                let base, current: Double
                let overquotaUsed: Double?
                let resetsAt: String?
                let runs: Runs?
            }
            let gpu = try decoder.decode(GPU.self, from: data)
            add("zero", "ZeroGPU", gpu.current, gpu.base, UsageFetcher.parseISO8601(gpu.resetsAt), unit: " s")
            if let runs = gpu.runs { add("runs", "ZeroGPU runs", runs.remaining, runs.limit, UsageFetcher.parseISO8601(runs.resetsAt)) }
            if let paid = gpu.overquotaUsed, paid > 0 { notes.append("Paid ZeroGPU · \(paid.formatted()) s used") }
        case "Credits":
            struct Credits: Decodable {
                struct Balance: Decodable { let type: String; let balanceUsd: Double; let expiresAt: String? }
                let balanceUsd: Double
                let billingMode: String
                let balances: [Balance]
            }
            let credits = try decoder.decode(Credits.self, from: data)
            var lines = ["Credits · \(dollars(credits.balanceUsd)) available (\(credits.billingMode))"]
            for balance in credits.balances {
                let expiry = UsageFetcher.parseISO8601(balance.expiresAt).map { " · expires \($0.formatted(date: .abbreviated, time: .omitted))" } ?? ""
                lines.append("\(balance.type.capitalized) · \(dollars(balance.balanceUsd))\(expiry)")
            }
            notes.append(lines.joined(separator: "\n"))
        case "Endpoints":
            struct Hardware: Decodable {
                struct Compute: Decodable {
                    struct Quota: Decodable { let usedAccelerators, maxAccelerators: Double }
                    let instanceType, instanceSize: String
                    let quota: Quota
                    let deprecated: Bool?
                }
                let computes: [Compute]
            }
            let hardware = try decoder.decode(Hardware.self, from: data)
            for compute in hardware.computes where compute.deprecated != true {
                let q = compute.quota
                guard q.maxAccelerators > 0 else { continue }
                let label = "\(compute.instanceType) \(compute.instanceSize)"
                add("endpoint-\(label)", label, q.maxAccelerators - q.usedAccelerators, q.maxAccelerators)
            }
            if !windows.contains(where: { $0.id.hasPrefix("endpoint-") }) { notes.append("No endpoint capacity allocated") }
        case "Jobs":
            struct Jobs: Decodable {
                struct Usage: Decodable { let usedMicroUsd, totalMinutes: Double }
                let usage: Usage
            }
            let jobs = try decoder.decode(Jobs.self, from: data).usage
            notes.append("Jobs this period · \(jobs.totalMinutes.formatted()) min · \(dollars(jobs.usedMicroUsd / 1e6))")
        case "Inference":
            struct Report: Decodable {
                struct Period: Decodable {
                    struct Session: Decodable { let requestCount, costCents: Double }
                    let sessions: [Session]
                    let period: String
                }
                let periods: [Period]
                let currency: String
            }
            let report = try decoder.decode(Report.self, from: data)
            let month = Date().ISO8601Format().prefix(7)
            let sessions = report.periods.filter { $0.period.hasPrefix(month) }.flatMap(\.sessions)
            let count = sessions.reduce(0) { $0 + $1.requestCount }
            let cost = sessions.reduce(0) { $0 + $1.costCents } / 100
            notes.append("Inference sessions this month · \(count.formatted()) requests · \(cost.formatted(.currency(code: report.currency)))")
        default: break
        }
    }
}
