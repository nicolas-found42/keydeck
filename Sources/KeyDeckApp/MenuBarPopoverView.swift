import AppKit
import KeyDeckCore
import SwiftUI

struct MenuBarPopoverView: View {
    @Bindable var store: AppStore
    @Environment(\.openWindow) private var openWindow

    private var activeProviders: [ProviderConfig] {
        store.manifest.providers.filter { !$0.accounts.isEmpty }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header

            Divider()

            if activeProviders.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "key.fill")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    Text("No API keys added yet")
                        .font(.headline)
                    Text("Open KeyDeck to import from ~/.zshenv or add your subscriptions.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Button("Open KeyDeck Manager") {
                        openManagerWindow()
                    }
                    .buttonStyle(.borderedProminent)
                    .help("Open the KeyDeck window to import or add API keys")
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 20)
            } else {
                ScrollView(.vertical, showsIndicators: true) {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(activeProviders) { provider in
                            ProviderPopoverCard(store: store, provider: provider)
                        }
                    }
                    .padding(.trailing, 4)
                }
                .frame(height: 440)
            }

            if let error = store.statusError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .lineLimit(2)
            }

            Divider()

            footer
        }
        .padding(12)
        .frame(width: 380)
        .onAppear {
            if store.snapshots.isEmpty && !store.isRefreshing && store.hasAnyAccount {
                Task { await store.refreshAllUsage() }
            }
        }
    }

    private var header: some View {
        HStack {
            Label("KeyDeck", systemImage: "key.horizontal.fill")
                .font(.headline)
            Spacer()
            Button {
                Task { await store.refreshAllUsage() }
            } label: {
                if store.isRefreshing {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: "arrow.clockwise")
                }
            }
            .buttonStyle(.borderless)
            .help("Refresh all usage limits")
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Button("Manage Keys…") {
                openManagerWindow()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .help("Open the KeyDeck window to manage providers, keys, and settings")

            Button("Sync Env") {
                store.syncNow()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("Write active keys to ~/.config/keydeck/env.zsh and run launchctl setenv")

            Spacer()

            Button("Quit") {
                NSApplication.shared.terminate(nil)
            }
            .buttonStyle(.borderless)
            .font(.caption)
            .foregroundStyle(.secondary)
            .help("Quit KeyDeck")
        }
    }

    private func openManagerWindow() {
        NSApp.activate(ignoringOtherApps: true)
        openWindow(id: "manager")
    }
}

private struct ProviderPopoverCard: View {
    @Bindable var store: AppStore
    let provider: ProviderConfig

    var body: some View {
        let theme = ProviderTheme.forKind(provider.kind)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                ProviderLogoView(provider: provider, size: 18)
                Text(provider.name)
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text(provider.primaryEnvVar)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
            }

            ForEach(provider.accounts) { account in
                let isActive = account.id == provider.activeAccount?.id
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(account.label)
                            .font(.caption.weight(.semibold))
                        if isActive {
                            Text("ACTIVE")
                                .font(.system(size: 9, weight: .bold))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(theme.primary.opacity(0.22), in: Capsule())
                                .foregroundStyle(theme.secondary)
                        }
                        Spacer()
                        if !isActive && !account.isUsageOnly {
                            Button("Use") {
                                store.setActiveAccount(providerID: provider.id, accountID: account.id)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                            .help("Switch \(provider.name) active key to \(account.label)")
                        }
                    }

                    if let snap = store.snapshots[account.id] {
                        if let err = snap.errorMessage {
                            Text(err)
                                .font(.caption2)
                                .foregroundStyle(.red)
                        } else if provider.isHuggingFace || provider.kind == .groq || snap.wallet != nil {
                            ProviderUsageView(store: store, provider: provider, snapshot: snap, compact: true)
                        } else {
                            if let balance = snap.balanceDollars {
                                MoneyBalanceBar(balanceDollars: balance, compact: true)
                            }
                            ForEach(snap.windows) { window in
                                QuotaBarRow(window: window, compact: true, brandColor: theme.primary)
                            }
                            if let summary = snap.creditsSummary {
                                Text(summary)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    } else {
                        Text("Loading usage…")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.top, 2)
            }
        }
        .padding(9)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(theme.primary.opacity(0.08))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(theme.primary.opacity(0.25), lineWidth: 0.8)
        )
    }
}

struct QuotaBarRow: View {
    let window: QuotaWindow
    var compact: Bool = false
    var brandColor: Color = .green

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(window.label)
                    .font(compact ? .caption2.weight(.medium) : .caption.weight(.medium))
                Spacer()
                if let detail = window.detailText {
                    Text(detail)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Text("\(Int(window.remainingPercent.rounded()))% left")
                    .font(compact ? .caption2.monospacedDigit() : .caption.monospacedDigit())
                    .foregroundStyle(barColor)
                if let resetText = formattedReset(window.resetsAt) {
                    Text("· \(resetText)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            ProgressView(value: window.usedPercent, total: 100)
                .tint(barColor)
                .controlSize(.small)
        }
    }

    private var barColor: Color {
        if window.isRateLimited || window.usedPercent >= 99 { return .red }
        if window.usedPercent >= 80 { return .orange }
        return brandColor
    }

    private func formattedReset(_ date: Date?) -> String? {
        guard let date else { return nil }
        let seconds = Int(date.timeIntervalSinceNow)
        guard seconds > 0 else { return "resetting" }
        let days = seconds / 86_400
        let hours = (seconds % 86_400) / 3_600
        let mins = (seconds % 3_600) / 60
        if days > 0 { return "\(days)d \(hours)h" }
        if hours > 0 { return "\(hours)h \(mins)m" }
        return "\(max(1, mins))m"
    }
}
