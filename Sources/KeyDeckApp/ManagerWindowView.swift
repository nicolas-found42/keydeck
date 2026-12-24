import AppKit
import KeyDeckCore
import SwiftUI

struct ManagerWindowView: View {
    @Bindable var store: AppStore

    private var selectedProvider: ProviderConfig? {
        if let id = store.selectedProviderID {
            return store.manifest.providers.first(where: { $0.id == id })
        }
        return store.manifest.providers.first
    }

    var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            if let provider = selectedProvider {
                providerDetail(provider)
            } else {
                ContentUnavailableView(
                    "Select a Provider",
                    systemImage: "key.horizontal.fill",
                    description: Text("Choose a provider on the left or click + Add Provider.")
                )
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    store.importDraft = ImportDraft(discovered: store.discoverKeys())
                } label: {
                    Label("Import Keys", systemImage: "square.and.arrow.down")
                        .labelStyle(.titleAndIcon)
                }
                .help("Find keys in shell and app configuration")

                Button {
                    store.syncNow()
                } label: {
                    Label("Sync Env", systemImage: "arrow.triangle.2.circlepath")
                        .labelStyle(.titleAndIcon)
                }
                .help("Write active keys to ~/.config/keydeck/env.zsh, source it in ~/.zshenv, and run launchctl setenv")

                Button {
                    Task { await store.refreshAllUsage() }
                } label: {
                    if store.isRefreshing {
                        HStack(spacing: 4) {
                            ProgressView().controlSize(.small)
                            Text("Refreshing…")
                        }
                    } else {
                        Label("Refresh Usage", systemImage: "arrow.clockwise")
                            .labelStyle(.titleAndIcon)
                    }
                }
                .help("Fetch live usage limits and credit balances for all accounts")
            }
        }
        .onAppear {
            if store.selectedProviderID == nil {
                store.selectedProviderID = store.manifest.providers.first?.id
            }
        }
        .sheet(isPresented: Binding(
            get: { store.providerDraft != nil },
            set: { if !$0 { store.providerDraft = nil } }
        )) {
            if let draft = store.providerDraft {
                ProviderEditorSheet(draft: draft) {
                    let secondary = draft.secondaryEnvVarsText
                        .split(separator: ",")
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                    let finalName = draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? draft.kind.displayName
                        : draft.name
                    if var existing = draft.existing {
                        existing.kind = draft.kind
                        existing.name = finalName
                        existing.primaryEnvVar = draft.primaryEnvVar
                        existing.secondaryEnvVars = secondary
                        existing.exportNumberedSiblings = draft.exportNumberedSiblings
                        existing.autoSwapEnabled = draft.autoSwapEnabled
                        existing.autoSwapThresholdPercent = draft.threshold
                        store.updateProvider(existing)
                    } else {
                        let created = store.addProvider(
                            kind: draft.kind,
                            name: finalName,
                            primaryEnvVar: draft.primaryEnvVar,
                            secondaryEnvVars: secondary,
                            exportNumberedSiblings: draft.exportNumberedSiblings,
                            autoSwapEnabled: draft.autoSwapEnabled,
                            autoSwapThresholdPercent: draft.threshold
                        )
                        store.selectedProviderID = created.id
                    }
                    store.providerDraft = nil
                } onCancel: {
                    store.providerDraft = nil
                }
            }
        }
        .sheet(isPresented: Binding(
            get: { store.accountDraft != nil },
            set: { if !$0 { store.accountDraft = nil } }
        )) {
            if let draft = store.accountDraft {
                AccountEditorSheet(draft: draft) {
                    if let existing = draft.existing {
                        store.updateAccount(
                            providerID: draft.providerID,
                            accountID: existing.id,
                            label: draft.label,
                            newAPIKey: draft.apiKey.isEmpty ? nil : draft.apiKey,
                            enabled: draft.enabled
                        )
                    } else {
                        store.addAccount(
                            to: draft.providerID,
                            label: draft.label,
                            apiKey: draft.apiKey
                        )
                    }
                    store.accountDraft = nil
                } onCancel: {
                    store.accountDraft = nil
                }
            }
        }
        .sheet(isPresented: Binding(
            get: { store.importDraft != nil },
            set: { if !$0 { store.importDraft = nil } }
        )) {
            if let draft = store.importDraft {
                ImportKeysSheet(draft: draft) {
                    let chosen = draft.discovered.filter { draft.selectedIDs.contains($0.id) }
                    store.importDiscoveredKeys(chosen)
                    store.importDraft = nil
                } onCancel: {
                    store.importDraft = nil
                }
            }
        }
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        VStack(spacing: 0) {
            List(selection: $store.selectedProviderID) {
                Section("Providers") {
                    ForEach(store.manifest.providers) { provider in
                        HStack(spacing: 8) {
                            ProviderLogoView(provider: provider, size: 18)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(provider.name)
                                    .font(.body)
                                Text(provider.primaryEnvVar.isEmpty ? "No env var" : provider.primaryEnvVar)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if !provider.accounts.isEmpty {
                                let pTheme = ProviderTheme.forKind(provider.kind)
                                Text("\(provider.accounts.count)")
                                    .font(.caption2.weight(.semibold).monospacedDigit())
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(pTheme.primary.opacity(0.18), in: Capsule())
                                    .foregroundStyle(pTheme.secondary)
                            }
                        }
                        .tag(provider.id)
                    }
                }
            }
            .listStyle(.sidebar)

            Divider()

            HStack {
                Button {
                    store.providerDraft = ProviderDraft(existing: nil)
                } label: {
                    Label("Add Provider", systemImage: "plus")
                }
                .buttonStyle(.borderless)
                .help("Add a new built-in or custom AI provider")
                Spacer()
            }
            .padding(10)
        }
        .navigationSplitViewColumnWidth(min: 210, ideal: 240, max: 290)
    }

    // MARK: - Detail

    private func providerDetail(_ provider: ProviderConfig) -> some View {
        let theme = ProviderTheme.forKind(provider.kind)
        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // Header
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 10) {
                            ProviderLogoView(provider: provider, size: 28)
                            Text(provider.name)
                                .font(.title2.weight(.semibold))
                        }

                        HStack(spacing: 6) {
                            EnvBadge(text: provider.primaryEnvVar, tint: theme.primary)
                            ForEach(provider.secondaryEnvVars, id: \.self) { sec in
                                EnvBadge(text: sec, tint: theme.primary)
                            }
                            if provider.exportNumberedSiblings {
                                EnvBadge(text: "_2, _3… (Hermes pool)", tint: theme.secondary)
                            }
                        }
                    }

                    Spacer()

                    HStack(spacing: 8) {
                        Button {
                            store.accountDraft = AccountDraft(providerID: provider.id, providerName: provider.name, existing: nil)
                        } label: {
                            Label("Add Key", systemImage: "plus")
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(theme.primary)
                        .help("Add a new API key or subscription account for \(provider.name)")

                        Button {
                            store.providerDraft = ProviderDraft(existing: provider)
                        } label: {
                            Image(systemName: "slider.horizontal.3")
                        }
                        .help("Edit provider name, environment variables, and auto-swap settings")

                        Button(role: .destructive) {
                            store.deleteProvider(id: provider.id)
                            store.selectedProviderID = store.manifest.providers.first?.id
                        } label: {
                            Image(systemName: "trash")
                        }
                        .help("Delete \(provider.name) and remove all of its stored keys from Keychain")
                    }
                }

                // Auto-swap / prompt cache banner for quota-enabled providers
                if provider.kind.supportsAutoSwap {
                    GroupBox {
                        HStack(alignment: .center, spacing: 12) {
                            Toggle(isOn: Binding(
                                get: { provider.autoSwapEnabled },
                                set: { newVal in
                                    var copy = provider
                                    copy.autoSwapEnabled = newVal
                                    store.updateProvider(copy)
                                }
                            )) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Auto-swap at \(provider.autoSwapThresholdPercent)% (Prompt-Cache Safe)")
                                        .font(.subheadline.weight(.medium))
                                    Text("Stays pinned to the active key until it reaches \(provider.autoSwapThresholdPercent)% or rate-limited. Never flaps back automatically, keeping prompt caches warm.")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .toggleStyle(.switch)

                            Spacer()

                            Stepper(
                                "\(provider.autoSwapThresholdPercent)%",
                                value: Binding(
                                    get: { provider.autoSwapThresholdPercent },
                                    set: { newVal in
                                        var copy = provider
                                        copy.autoSwapThresholdPercent = newVal
                                        store.updateProvider(copy)
                                    }
                                ),
                                in: 50...100
                            )
                            .fixedSize()
                        }
                        .padding(4)
                    }
                }

                // Keys / Accounts Section
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Keys & Accounts (\(provider.accounts.count))")
                            .font(.headline)
                        Spacer()
                        Button {
                            store.accountDraft = AccountDraft(providerID: provider.id, providerName: provider.name, existing: nil)
                        } label: {
                            Label("Add Another Key", systemImage: "plus.circle")
                                .font(.subheadline)
                        }
                        .buttonStyle(.borderless)
                        .help("Add another API key or subscription to \(provider.name)")
                    }

                    if provider.accounts.isEmpty {
                        GroupBox {
                            VStack(spacing: 8) {
                                Text("No keys configured for \(provider.name)")
                                    .font(.subheadline.weight(.medium))
                                Text("Add one or more API keys to track usage and export \(provider.primaryEnvVar) to ~/.zshenv and launchctl setenv.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .multilineTextAlignment(.center)
                                Button("Add Key") {
                                    store.accountDraft = AccountDraft(providerID: provider.id, providerName: provider.name, existing: nil)
                                }
                                .buttonStyle(.borderedProminent)
                                .help("Add your first API key for \(provider.name)")
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                        }
                    } else {
                        ForEach(provider.accounts) { account in
                            AccountCard(
                                store: store,
                                provider: provider,
                                account: account,
                                isActive: account.id == provider.activeAccount?.id,
                                onEdit: {
                                    store.accountDraft = AccountDraft(providerID: provider.id, providerName: provider.name, existing: account)
                                }
                            )
                        }
                    }
                }

                // Universal Sync & Shadowing Diagnostics
                syncAndDiagnosticsSection
            }
            .padding(20)
        }
    }

    private var syncAndDiagnosticsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            GroupBox("Universal Env Sync") {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Toggle("Auto-sync on key change or auto-swap", isOn: Binding(
                            get: { store.manifest.autoSyncEnv },
                            set: { newVal in
                                store.manifest.autoSyncEnv = newVal
                                store.persistAndSync()
                            }
                        ))
                        Spacer()
                        if let sync = store.lastSyncResult {
                            Text("Synced \(sync.exportedVariables.count) vars · \(sync.syncedAt.formatted(date: .omitted, time: .shortened)) · Auto-refresh 10m")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            Text("Auto-refresh every 10m")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Text("Active keys apply to new shells and apps. Restart running tools after switching keys. Sync backs up conflicting settings before updating them.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(4)
            }

            let skipped = store.shadowingWarnings.filter(\.inspectionSkipped)
            if !skipped.isEmpty {
                DisclosureGroup("Skipped \(skipped.count) app configuration \(skipped.count == 1 ? "file" : "files")") {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(skipped) { file in
                            Text(file.description)
                        }
                        Text("KeyDeck could not check these files for overrides.")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            let issues = store.shadowingWarnings.filter { !$0.inspectionSkipped }
            if !issues.isEmpty {
                GroupBox {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("Environment Sync Needs Attention", systemImage: "exclamationmark.triangle.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.orange)
                        ForEach(issues) { warning in
                            Text("• \(warning.description)")
                                .font(.caption)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(4)
                }
            }

            if !store.recentEvents.isEmpty {
                GroupBox("Recent Activity") {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(store.recentEvents.prefix(5), id: \.self) { line in
                            Text(line)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(4)
                }
            }
        }
    }
}

private struct AccountCard: View {
    @Bindable var store: AppStore
    let provider: ProviderConfig
    let account: AccountEntry
    let isActive: Bool
    let onEdit: () -> Void

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(account.label)
                                .font(.headline)
                            if isActive {
                                Text("ACTIVE")
                                    .font(.caption2.weight(.bold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(.green.opacity(0.2), in: Capsule())
                                    .foregroundStyle(.green)
                            }
                            if !account.enabled {
                                Text("DISABLED")
                                    .font(.caption2.weight(.bold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(.secondary.opacity(0.2), in: Capsule())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Text(account.keyHint)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    if !isActive && !account.isUsageOnly {
                        Button("Set Active") {
                            store.setActiveAccount(providerID: provider.id, accountID: account.id)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help("Make \(account.label) the active key exported to ~/.zshenv and launchctl setenv")
                    }

                    if !account.isUsageOnly {
                        Button {
                            if let secret = store.secret(for: account.id) {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(secret, forType: .string)
                            }
                        } label: {
                            Image(systemName: "doc.on.doc")
                        }
                        .buttonStyle(.borderless)
                        .help("Copy this API key to the clipboard")
                    }

                    Button {
                        onEdit()
                    } label: {
                        Image(systemName: "pencil")
                    }
                    .buttonStyle(.borderless)
                    .help("Edit this account's label, API key, or enabled state")

                    Button(role: .destructive) {
                        store.deleteAccount(providerID: provider.id, accountID: account.id)
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.borderless)
                    .help("Delete \(account.label) and remove its key from Keychain")
                }

                if let snap = store.snapshots[account.id] {
                    if let error = snap.errorMessage {
                        Label(error, systemImage: "exclamationmark.circle")
                            .font(.caption)
                            .foregroundStyle(.red)
                    } else if provider.isHuggingFace || provider.kind == .groq || snap.wallet != nil {
                        ProviderUsageView(store: store, provider: provider, snapshot: snap)
                    } else {
                        if let balance = snap.balanceDollars {
                            MoneyBalanceBar(balanceDollars: balance, compact: false)
                        }
                        if !snap.windows.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                ForEach(snap.windows) { window in
                                    QuotaBarRow(window: window, brandColor: ProviderTheme.forKind(provider.kind).primary)
                                }
                            }
                        }
                        if let summary = snap.creditsSummary {
                            Text(summary)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                } else {
                    Text("Click Refresh Usage to fetch live limits.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(4)
        }
    }
}

private struct EnvBadge: View {
    let text: String
    var tint: Color = .secondary
    var body: some View {
        if !text.isEmpty {
            Text(text)
                .font(.caption2.monospaced())
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 4))
                .overlay(
                    RoundedRectangle(cornerRadius: 4)
                        .strokeBorder(tint.opacity(0.28), lineWidth: 0.5)
                )
        }
    }
}
