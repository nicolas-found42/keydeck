import AppKit
import KeyDeckCore
import SwiftUI

/// Shared by the manager and menu. Fill always means remaining capacity here.
struct ProviderUsageView: View {
    @Bindable var store: AppStore
    let provider: ProviderConfig
    let snapshot: UsageSnapshot
    var compact = false

    private var accent: Color { ProviderTheme.forKind(provider.kind).primary }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 5 : 8) {
            if let wallet = snapshot.wallet {
                HStack {
                    Text("Available").fontWeight(.medium)
                    Spacer()
                    Text(wallet.formatted(wallet.amount)).bold()
                    if wallet.standardAllowance == wallet.scale {
                        Text("· \(wallet.formatted(wallet.scale)) standard allowance").foregroundStyle(.secondary)
                    } else if wallet.peak > 0 {
                        Text("of \(wallet.formatted(wallet.peak)) observed high").foregroundStyle(.secondary)
                    }
                }
                meter(wallet.fraction)
                    .help(wallet.standardAllowance == wallet.scale
                          ? "Combined spendable balance compared with the standard monthly allowance. Includes any prepaid funds."
                          : "The scale follows the highest balance seen for this key on this Mac.")
            }
            if let models = snapshot.groqModels, let first = models.first {
                groq(models, selected: models.first { $0.id == store.groqSelection[snapshot.accountID] } ?? first)
            }
            if !snapshot.windows.isEmpty {
                windows(snapshot)
            }
            if let summary = snapshot.creditsSummary {
                Text(summary).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if provider.isHuggingFace {
                HStack {
                    Link("Billing & storage", destination: URL(string: "https://huggingface.co/settings/billing")!)
                    Link("Token permissions", destination: URL(string: "https://huggingface.co/settings/tokens")!)
                    Spacer()
                    Text(snapshot.fetchedAt, style: .time).foregroundStyle(.secondary)
                }
            }
        }
        .font(compact ? .caption2 : .caption)
        .monospacedDigit()
    }

    private func meter(_ fraction: Double) -> some View {
        let fill: Color = fraction <= 0.01 ? .red : fraction <= 0.2 ? .orange : accent
        return GeometryReader { geometry in
            Capsule().fill(.secondary.opacity(0.18))
                .overlay(alignment: .leading) {
                    Capsule().fill(fill).frame(width: geometry.size.width * fraction)
                }
        }
        .frame(height: compact ? 4 : 5)
        .accessibilityHidden(true)
    }

    private func timeLeft(_ date: Date, from now: Date) -> String {
        let seconds = max(0, Int(date.timeIntervalSince(now)))
        if seconds >= 86400 { return "\(seconds / 86400)d \(seconds / 3600 % 24)h" }
        if seconds >= 3600 { return "\(seconds / 3600)h \(seconds / 60 % 60)m" }
        return "\(seconds / 60)m \(seconds % 60)s"
    }

    private func windows(_ reading: UsageSnapshot) -> some View {
        TimelineView(.periodic(from: .now, by: 15)) { context in
            VStack(alignment: .leading, spacing: compact ? 4 : 7) {
                ForEach(reading.windows) { window in
                    let expired = window.resetsAt.map { $0 <= context.date } ?? false
                    VStack(spacing: 2) {
                        HStack(spacing: 5) {
                            Text(window.label).fontWeight(.medium)
                            Spacer(minLength: 2)
                            Text(window.detailText ?? "").foregroundStyle(.secondary)
                            if expired {
                                Text("Past reset").foregroundStyle(.secondary)
                            } else {
                                Text("\(window.remainingPercent.formatted(.number.precision(.fractionLength(0...2))))% left")
                                if let reset = window.resetsAt {
                                    Text("· \(timeLeft(reset, from: context.date))").foregroundStyle(.secondary)
                                }
                            }
                        }
                        meter(window.remainingPercent / 100).opacity(expired ? 0.35 : 1)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    @ViewBuilder
    private func groq(_ models: [GroqModel], selected: GroqModel) -> some View {
        let id = snapshot.accountID
        Picker("Model", selection: Binding(get: { selected.id }, set: { model in
            store.groqSelection[id] = model
            store.groqSamples[id] = nil
            store.invalidGroqHeaders.remove(id)
        })) {
            ForEach(models) { model in Text(model.id).tag(model.id) }
        }
        .controlSize(.small)
        Text(selected.tokenLimits).fontWeight(.medium)
        if let plan = selected.freePlan {
            Link(plan, destination: URL(string: "https://console.groq.com/docs/rate-limits")!)
                .foregroundStyle(.secondary)
                .help("Published December 2026. RPM and RPD are requests per minute and day. TPM and TPD are tokens per minute and day. Your organization may differ.")
        }
        if let sample = store.groqSamples[id], store.groqSelection[id] == selected.id {
            Divider()
            Text(sample.creditsSummary ?? "Pasted response").foregroundStyle(.secondary)
            windows(sample)
        }
        if !compact {
            Text("Refresh only reads model details. For remaining requests and tokens, copy the response headers from an existing call to this model.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        HStack(spacing: 12) {
            Link("Organization limits", destination: URL(string: "https://console.groq.com/settings/limits")!)
            Link("Usage", destination: URL(string: "https://console.groq.com/dashboard/usage")!)
            if !compact {
                Spacer()
                Button("Paste quota headers") {
                    let text = NSPasteboard.general.string(forType: .string) ?? ""
                    guard let sample = UsageFetcher.groqHeaders(text, accountID: id, model: selected.id) else {
                        store.invalidGroqHeaders.insert(id)
                        return
                    }
                    store.invalidGroqHeaders.remove(id)
                    store.groqSelection[id] = selected.id
                    store.groqSamples[id] = sample
                }
                .controlSize(.small)
                .help("Reads rate limits and the response date locally. No request is sent.")
            }
        }
        if !compact && store.invalidGroqHeaders.contains(id) {
            Text("No matching x-ratelimit-limit and remaining headers found.").foregroundStyle(.orange)
        }
    }
}
