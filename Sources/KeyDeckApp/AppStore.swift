import Foundation
import KeyDeckCore
import Observation
import os

@Observable
final class AccountDraft {
    var providerID: UUID
    var providerName: String
    var existing: AccountEntry?
    var label: String
    var apiKey: String = ""
    var enabled: Bool

    init(providerID: UUID, providerName: String, existing: AccountEntry?) {
        self.providerID = providerID
        self.providerName = providerName
        self.existing = existing
        self.label = existing?.label ?? ""
        self.enabled = existing?.enabled ?? true
    }
}

@Observable
final class ProviderDraft {
    var existing: ProviderConfig?
    var kind: ProviderKind
    var name: String
    var primaryEnvVar: String
    var secondaryEnvVarsText: String
    var exportNumberedSiblings: Bool
    var autoSwapEnabled: Bool
    var threshold: Int

    init(existing: ProviderConfig?) {
        self.existing = existing
        self.kind = existing?.kind ?? .custom
        self.name = existing?.name ?? ""
        self.primaryEnvVar = existing?.primaryEnvVar ?? ""
        self.secondaryEnvVarsText = (existing?.secondaryEnvVars ?? []).joined(separator: ", ")
        self.exportNumberedSiblings = existing?.exportNumberedSiblings ?? false
        self.autoSwapEnabled = existing?.autoSwapEnabled ?? false
        self.threshold = existing?.autoSwapThresholdPercent ?? 99
    }
}

@Observable
final class ImportDraft {
    var discovered: [DiscoveredEnvKey]
    var selectedIDs: Set<String>

    init(discovered: [DiscoveredEnvKey]) {
        self.discovered = discovered
        self.selectedIDs = []
    }
}

@Observable
final class AppStore {
    private static let logger = Logger(subsystem: "com.keydeck.app", category: "store")

    var manifest: AppManifest
    var snapshots: [UUID: UsageSnapshot] = [:]
    var groqSelection: [UUID: String] = [:]
    var groqSamples: [UUID: UsageSnapshot] = [:]
    var invalidGroqHeaders: Set<UUID> = []
    var lastSyncResult: EnvSyncResult?
    var shadowingWarnings: [ShadowingWarning] = []
    var recentEvents: [String] = []
    var isRefreshing = false
    var statusError: String?

    // UI selection & sheet drafts (held here so zero @State macros are needed)
    var selectedProviderID: UUID?
    var providerDraft: ProviderDraft?
    var accountDraft: AccountDraft?
    var importDraft: ImportDraft?

    private let vault: any SecretVault
    private let syncEngine: EnvSyncEngine
    private let swapEngine: QuotaSwapEngine
    private let fetcher: UsageFetcher
    private var refreshTask: Task<Void, Never>?

    init(
        vault: any SecretVault = KeychainVault(),
        syncEngine: EnvSyncEngine = EnvSyncEngine(),
        swapEngine: QuotaSwapEngine = QuotaSwapEngine(),
        fetcher: UsageFetcher = UsageFetcher()
    ) {
        self.vault = vault
        self.syncEngine = syncEngine
        self.swapEngine = swapEngine
        self.fetcher = fetcher
        self.manifest = syncEngine.loadManifest()
        refreshShadowingWarnings()
    }

    func startBackgroundRefresh() {
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            guard let self else { return }
            // Re-apply launchctl setenv on launch so GUI apps have keys after reboot
            if self.manifest.autoSyncEnv && self.hasAnyAccount {
                self.syncNow()
            }
            await self.refreshAllUsage(includeInactiveGroq: false)
            while !Task.isCancelled {
                let interval = max(30, self.manifest.refreshIntervalSeconds)
                try? await Task.sleep(for: .seconds(interval))
                guard !Task.isCancelled else { break }
                if self.manifest.autoSyncEnv, let last = self.lastSyncResult {
                    let warnings = self.syncEngine.detectShadowingWarnings(
                        managedEnvVars: Set(last.exportedVariables), providers: self.manifest.providers
                    )
                    if !warnings.isEmpty { self.syncNow() }
                }
                await self.refreshAllUsage(includeInactiveGroq: false)
            }
        }
    }

    var hasAnyAccount: Bool {
        manifest.providers.contains(where: { !$0.accounts.isEmpty })
    }

    // MARK: - Provider & Account CRUD

    func addProvider(
        kind: ProviderKind,
        name: String,
        primaryEnvVar: String,
        secondaryEnvVars: [String],
        exportNumberedSiblings: Bool,
        autoSwapEnabled: Bool,
        autoSwapThresholdPercent: Int = 99
    ) -> ProviderConfig {
        let provider = ProviderConfig(
            kind: kind,
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            primaryEnvVar: primaryEnvVar.trimmingCharacters(in: .whitespacesAndNewlines),
            secondaryEnvVars: secondaryEnvVars
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty },
            exportNumberedSiblings: exportNumberedSiblings,
            autoSwapEnabled: autoSwapEnabled,
            autoSwapThresholdPercent: autoSwapThresholdPercent
        )
        manifest.providers.append(provider)
        persistAndSync()
        return provider
    }

    func updateProvider(_ updated: ProviderConfig) {
        guard let idx = manifest.providers.firstIndex(where: { $0.id == updated.id }) else { return }
        manifest.providers[idx] = updated
        persistAndSync()
    }

    func deleteProvider(id: UUID) {
        guard let idx = manifest.providers.firstIndex(where: { $0.id == id }) else { return }
        let removed = manifest.providers.remove(at: idx)
        for account in removed.accounts {
            try? vault.deleteSecret(for: account.id)
            clearUsage(account.id)
        }
        persistAndSync()
    }

    func addAccount(to providerID: UUID, label: String, apiKey: String) {
        guard let idx = manifest.providers.firstIndex(where: { $0.id == providerID }) else { return }
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else { return }

        let usageOnly = manifest.providers[idx].kind == .metaMuse && trimmedKey.hasPrefix("dca:")
        let account = AccountEntry(
            label: label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "Account \(manifest.providers[idx].accounts.count + 1)"
                : label.trimmingCharacters(in: .whitespacesAndNewlines),
            keyHint: usageOnly ? "Meta device session" : AccountEntry.makeHint(from: trimmedKey),
            usageOnly: usageOnly ? true : nil
        )

        do {
            try vault.setSecret(trimmedKey, for: account.id)
            manifest.providers[idx].accounts.append(account)
            if manifest.providers[idx].activeAccountID == nil && !usageOnly {
                manifest.providers[idx].activeAccountID = account.id
            }
            recordEvent("Added \(account.label) to \(manifest.providers[idx].name)")
            persistAndSync()
            let provider = manifest.providers[idx]
            Task { await refreshUsage(for: provider, account: account) }
        } catch {
            statusError = error.localizedDescription
        }
    }

    func updateAccount(
        providerID: UUID,
        accountID: UUID,
        label: String,
        newAPIKey: String?,
        enabled: Bool
    ) {
        guard let pIdx = manifest.providers.firstIndex(where: { $0.id == providerID }),
              let aIdx = manifest.providers[pIdx].accounts.firstIndex(where: { $0.id == accountID })
        else { return }

        manifest.providers[pIdx].accounts[aIdx].label = label.trimmingCharacters(in: .whitespacesAndNewlines)
        manifest.providers[pIdx].accounts[aIdx].enabled = enabled

        if let newAPIKey {
            let trimmed = newAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                do {
                    try vault.setSecret(trimmed, for: accountID)
                    clearUsage(accountID)
                    let usageOnly = manifest.providers[pIdx].kind == .metaMuse && trimmed.hasPrefix("dca:")
                    manifest.providers[pIdx].accounts[aIdx].keyHint = usageOnly ? "Meta device session" : AccountEntry.makeHint(from: trimmed)
                    manifest.providers[pIdx].accounts[aIdx].usageOnly = usageOnly ? true : nil
                } catch {
                    statusError = error.localizedDescription
                    return
                }
            }
        }

        // Move the active slot to the next eligible API key if this entry can no longer export.
        let accountCanExport = enabled && !manifest.providers[pIdx].accounts[aIdx].isUsageOnly
        if manifest.providers[pIdx].activeAccountID == accountID && !accountCanExport {
            manifest.providers[pIdx].activeAccountID = manifest.providers[pIdx].accounts.first {
                $0.enabled && !$0.isUsageOnly
            }?.id
        }

        persistAndSync()
        let provider = manifest.providers[pIdx]
        let account = manifest.providers[pIdx].accounts[aIdx]
        Task { await refreshUsage(for: provider, account: account) }
    }

    func deleteAccount(providerID: UUID, accountID: UUID) {
        guard let pIdx = manifest.providers.firstIndex(where: { $0.id == providerID }) else { return }
        manifest.providers[pIdx].accounts.removeAll { $0.id == accountID }
        try? vault.deleteSecret(for: accountID)
        clearUsage(accountID)
        if manifest.providers[pIdx].activeAccountID == accountID {
            manifest.providers[pIdx].activeAccountID = manifest.providers[pIdx].accounts.first {
                $0.enabled && !$0.isUsageOnly
            }?.id
        }
        persistAndSync()
    }

    func setActiveAccount(providerID: UUID, accountID: UUID, reason: String? = nil) {
        guard let pIdx = manifest.providers.firstIndex(where: { $0.id == providerID }),
              let account = manifest.providers[pIdx].accounts.first(where: { $0.id == accountID }),
              !account.isUsageOnly
        else { return }

        manifest.providers[pIdx].activeAccountID = accountID
        manifest.providers[pIdx].accounts = manifest.providers[pIdx].accounts.map { item in
            var copy = item
            if copy.id == accountID { copy.enabled = true }
            return copy
        }
        recordEvent(reason ?? "Switched \(manifest.providers[pIdx].name) active key to \(account.label)")
        persistAndSync()
    }

    func secret(for accountID: UUID) -> String? {
        try? vault.secret(for: accountID)
    }

    // MARK: - Import

    func discoverKeys() -> [DiscoveredEnvKey] {
        guard let lastSyncResult, let secrets = try? vault.allSecrets() else { return syncEngine.discoverKeys() }
        return syncEngine.discoverKeys(recovering: Set(lastSyncResult.exportedVariables), excluding: Set(secrets.values))
    }

    func importMuseAllowanceFromStdin() {
        let data = FileHandle.standardInput.readDataToEndOfFile()
        guard let token = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              token.hasPrefix("dca:"), token.count > 4,
              let provider = manifest.providers.first(where: { $0.kind == .metaMuse }) else {
            recordEvent("Muse subscription import requires a Meta provider and a device token")
            return
        }
        do {
            let secrets = try vault.allSecrets()
            if provider.accounts.contains(where: { $0.isUsageOnly && secrets[$0.id] == token }) { return }
            addAccount(to: provider.id, label: "Muse Code subscription", apiKey: token)
        } catch {
            recordEvent("Could not open Keychain for the Muse subscription import")
        }
    }

    func importServiceKeysFromEnvironment() {
        let environment = ProcessInfo.processInfo.environment
        let keys = [ProviderKind.tinyFish, .keenable].compactMap { kind -> DiscoveredEnvKey? in
            let variable = kind.defaultPrimaryEnvVar
            guard let value = environment[variable]?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !value.isEmpty else { return nil }
            return DiscoveredEnvKey(envVar: variable, value: value, suggestedKind: kind, suggestedName: kind.displayName)
        }
        guard !keys.isEmpty else {
            recordEvent("No TinyFish or Keenable keys were supplied for import")
            return
        }

        let importable = keys.filter { item in
            let providers = manifest.providers.filter { $0.kind == item.suggestedKind }
            return providers.isEmpty || providers.contains {
                $0.primaryEnvVar == item.envVar || $0.secondaryEnvVars.contains(item.envVar)
            }
        }
        importDiscoveredKeys(importable)

        do {
            let exports = Dictionary(uniqueKeysWithValues: syncEngine.buildExports(
                providers: manifest.providers, secrets: try vault.allSecrets()
            ))
            for key in keys where exports[key.envVar] != key.value {
                recordEvent("\(key.envVar) does not match an active KeyDeck export")
            }
        } catch {
            recordEvent("Could not verify the imported Keychain keys")
        }
    }

    func importDiscoveredKeys(_ keys: [DiscoveredEnvKey]) {
        for item in keys {
            let envMatch = manifest.providers.firstIndex(where: {
                $0.primaryEnvVar.caseInsensitiveCompare(item.envVar) == .orderedSame
                    || $0.secondaryEnvVars.contains(where: { $0.caseInsensitiveCompare(item.envVar) == .orderedSame })
            })
            let kindMatch = manifest.providers.firstIndex {
                $0.kind == item.suggestedKind && item.suggestedKind != .custom
            }
            if let existingIdx = envMatch ?? kindMatch {
                let providerID = manifest.providers[existingIdx].id
                let existingSecrets = manifest.providers[existingIdx].accounts.compactMap { try? vault.secret(for: $0.id) }
                if !existingSecrets.contains(item.value) {
                    let label = manifest.providers[existingIdx].accounts.isEmpty ? "Primary" : "Imported (\(item.envVar))"
                    addAccount(to: providerID, label: label, apiKey: item.value)
                }
                if envMatch == nil, !manifest.providers[existingIdx].secondaryEnvVars.contains(item.envVar),
                   manifest.providers[existingIdx].accounts.contains(where: { (try? vault.secret(for: $0.id)) == item.value }) {
                    manifest.providers[existingIdx].secondaryEnvVars.append(item.envVar)
                    persistAndSync()
                }
            } else {
                let created = addProvider(
                    kind: item.suggestedKind,
                    name: item.suggestedName,
                    primaryEnvVar: item.envVar,
                    secondaryEnvVars: [],
                    exportNumberedSiblings: false,
                    autoSwapEnabled: false
                )
                addAccount(to: created.id, label: "Primary", apiKey: item.value)
            }
        }
    }

    // MARK: - Usage Refresh & 99% Sticky Auto-Swap

    private func clearUsage(_ id: UUID) {
        snapshots[id] = nil
        groqSelection[id] = nil
        groqSamples[id] = nil
        invalidGroqHeaders.remove(id)
        UserDefaults.standard.removeObject(forKey: "walletPeak.\(id)")
    }

    private func storeUsage(_ snapshot: UsageSnapshot, for account: AccountEntry) {
        guard manifest.providers.contains(where: { $0.accounts.contains(account) }) else { return }
        var updated = snapshot
        if var wallet = updated.wallet {
            let defaults = UserDefaults.standard
            let key = "walletPeak.\(account.id)"
            let previous = defaults.dictionary(forKey: key)
            if previous?["currency"] as? String == wallet.currency {
                wallet.peak = max(wallet.peak, previous?["amount"] as? Double ?? 0)
            }
            defaults.set(["amount": wallet.peak, "currency": wallet.currency], forKey: key)
            updated.wallet = wallet
        }
        snapshots[account.id] = updated
    }

    func refreshAllUsage(includeInactiveGroq: Bool = true) async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }

        let allSecrets: [UUID: String]
        do {
            allSecrets = try vault.allSecrets()
        } catch {
            statusError = error.localizedDescription
            return
        }

        let jobs: [(ProviderConfig, AccountEntry, String)] = manifest.providers.flatMap { provider in
            provider.accounts.compactMap { account in
                if !account.enabled && (account.isUsageOnly || provider.isHuggingFace) { return nil }
                if provider.kind == .groq,
                   !account.enabled || (!includeInactiveGroq && account.id != provider.activeAccount?.id) {
                    return nil
                }
                guard let key = allSecrets[account.id] else { return nil }
                return (provider, account, key)
            }
        }

        let results: [UsageSnapshot] = await withTaskGroup(of: UsageSnapshot.self) { group in
            for (provider, account, key) in jobs {
                group.addTask { [fetcher] in
                    await fetcher.fetchUsage(provider: provider, account: account, apiKey: key)
                }
            }
            var collected: [UsageSnapshot] = []
            for await snap in group {
                collected.append(snap)
            }
            return collected
        }

        for snap in results {
            if let job = jobs.first(where: { $0.1.id == snap.accountID }) {
                storeUsage(snap, for: job.1)
            }
        }

        evaluateAutoSwaps()
    }

    func refreshUsage(for provider: ProviderConfig, account: AccountEntry) async {
        if !account.enabled && (provider.kind == .groq || provider.isHuggingFace || account.isUsageOnly) { return }
        guard let key = try? vault.secret(for: account.id) else { return }
        let snap = await fetcher.fetchUsage(provider: provider, account: account, apiKey: key)
        storeUsage(snap, for: account)
        evaluateAutoSwaps()
    }

    private func evaluateAutoSwaps() {
        var didSwap = false
        for idx in manifest.providers.indices {
            let provider = manifest.providers[idx]
            if let decision = swapEngine.evaluate(provider: provider, snapshots: snapshots) {
                manifest.providers[idx].activeAccountID = decision.toAccountID
                recordEvent("Auto-swap (99%): \(decision.reason)")
                Self.logger.notice("Auto-swap triggered: \(decision.reason, privacy: .public)")
                didSwap = true
            }
        }
        if didSwap {
            persistAndSync()
        }
    }

    // MARK: - Persistence & Env Sync

    func persistAndSync() {
        do {
            try syncEngine.saveManifest(manifest)
            if manifest.autoSyncEnv {
                syncNow()
            } else {
                refreshShadowingWarnings()
            }
        } catch {
            statusError = error.localizedDescription
        }
    }

    func syncNow() {
        do {
            let secrets = try vault.allSecrets()
            let updated = syncEngine.matchingAliases(providers: manifest.providers, secrets: secrets)
            if updated != manifest.providers {
                manifest.providers = updated
                try syncEngine.saveManifest(manifest)
            }
            let result = try syncEngine.sync(
                providers: manifest.providers,
                secrets: secrets,
                updateLaunchctl: true
            )
            lastSyncResult = result
            statusError = result.launchctlUpdatedCount == result.exportedVariables.count
                ? nil : "Some GUI exports failed. Try Sync Env again."
            shadowingWarnings = result.shadowingWarnings
        } catch {
            statusError = error.localizedDescription
        }
    }

    func refreshShadowingWarnings() {
        var vars = Set<String>()
        for p in manifest.providers where p.activeAccount?.enabled == true {
            if !p.primaryEnvVar.isEmpty { vars.insert(p.primaryEnvVar) }
            for s in p.secondaryEnvVars where !s.isEmpty { vars.insert(s) }
        }
        shadowingWarnings = syncEngine.detectShadowingWarnings(managedEnvVars: vars, providers: manifest.providers)
    }

    private func recordEvent(_ message: String) {
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        let entry = "[\(formatter.string(from: Date()))] \(message)"
        recentEvents.insert(entry, at: 0)
        if recentEvents.count > 20 {
            recentEvents.removeLast(recentEvents.count - 20)
        }
    }
}
