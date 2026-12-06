import Foundation

public struct SwapDecision: Equatable, Sendable {
    public let providerID: UUID
    public let fromAccountID: UUID
    public let toAccountID: UUID
    public let reason: String

    public init(providerID: UUID, fromAccountID: UUID, toAccountID: UUID, reason: String) {
        self.providerID = providerID
        self.fromAccountID = fromAccountID
        self.toAccountID = toAccountID
        self.reason = reason
    }
}

/// Pure, deterministic sticky-swap engine designed to preserve upstream prompt caches.
///
/// Rules:
/// 1. Never swaps before the active account reaches `thresholdPercent` (default 99%) or `rateLimited`.
/// 2. Sticky / no flapping: once swapped to Account B, stays on Account B until Account B itself
///    hits `>= thresholdPercent` or `rateLimited` — even if Account A resets in the meantime.
/// 3. Never swaps blindly when usage data for the active account is missing.
public struct QuotaSwapEngine: Sendable {
    public init() {}

    public func evaluate(
        provider: ProviderConfig,
        snapshots: [UUID: UsageSnapshot]
    ) -> SwapDecision? {
        guard provider.autoSwapEnabled else { return nil }

        let enabledAccounts = provider.accounts.filter { $0.enabled && !$0.isUsageOnly }
        guard enabledAccounts.count >= 2 else { return nil }

        guard let active = provider.activeAccount, active.enabled else { return nil }
        guard let activeSnapshot = snapshots[active.id] else { return nil }

        let threshold = max(1, min(100, provider.autoSwapThresholdPercent))
        guard activeSnapshot.isExhausted(thresholdPercent: threshold) else {
            return nil
        }

        let candidates = enabledAccounts.enumerated().filter { $0.element.id != active.id }

        // First preference: candidates with a verified healthy snapshot below threshold,
        // ordered by lowest peak usage (most headroom), tie-breaking by account list order.
        let healthyMeasured = candidates
            .compactMap { pair -> (index: Int, account: AccountEntry, peak: Double)? in
                guard let snap = snapshots[pair.element.id],
                      snap.status != .error,
                      !snap.isExhausted(thresholdPercent: threshold)
                else {
                    return nil
                }
                return (pair.offset, pair.element, snap.peakSwapPercent)
            }
            .sorted { lhs, rhs in
                if lhs.peak != rhs.peak { return lhs.peak < rhs.peak }
                return lhs.index < rhs.index
            }

        let chosen: AccountEntry?
        if let best = healthyMeasured.first {
            chosen = best.account
        } else {
            // Fallback: enabled candidate with no snapshot yet
            chosen = candidates.first(where: { snapshots[$0.element.id] == nil })?.element
        }

        guard let target = chosen else { return nil }

        let triggerDetail: String
        if let hitWindow = activeSnapshot.windows.first(where: {
            $0.countsForAutoSwap && ($0.isRateLimited || $0.usedPercent >= Double(threshold))
        }) {
            let pct = Int(hitWindow.usedPercent.rounded())
            triggerDetail = "\(hitWindow.label) reached \(pct)%"
        } else {
            triggerDetail = "rate-limited"
        }

        return SwapDecision(
            providerID: provider.id,
            fromAccountID: active.id,
            toAccountID: target.id,
            reason: "\(active.label) \(triggerDetail) → switched to \(target.label)"
        )
    }
}
