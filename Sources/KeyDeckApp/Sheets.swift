import KeyDeckCore
import SwiftUI

struct AccountEditorSheet: View {
    @Bindable var draft: AccountDraft
    let onSave: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(draft.existing == nil ? "Add Key to \(draft.providerName)" : "Edit Key — \(draft.providerName)")
                .font(.title3.weight(.semibold))

            Form {
                TextField("Label (e.g. Sub 1, Personal, Work)", text: $draft.label)
                SecureField(
                    draft.existing == nil ? "API Key" : "New API Key (leave blank to keep current)",
                    text: $draft.apiKey
                )
                if draft.existing != nil {
                    Toggle("Enabled for rotation & sync", isOn: $draft.enabled)
                }
            }
            .formStyle(.grouped)

            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                    .help("Discard changes and close")
                Button("Save", action: onSave)
                    .buttonStyle(.borderedProminent)
                    .disabled(draft.existing == nil && draft.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .keyboardShortcut(.defaultAction)
                    .help("Save this key to macOS Keychain and sync environment variables")
            }
        }
        .padding(18)
        .frame(width: 440)
    }
}

struct ProviderEditorSheet: View {
    @Bindable var draft: ProviderDraft
    let onSave: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(draft.existing == nil ? "Add Provider" : "Edit Provider")
                .font(.title3.weight(.semibold))

            Form {
                Picker("Type", selection: $draft.kind) {
                    ForEach(ProviderKind.allCases) { item in
                        Text(item.displayName).tag(item)
                    }
                }
                .onChange(of: draft.kind) { _, newKind in
                    if draft.existing == nil && newKind != .custom {
                        if draft.name.isEmpty { draft.name = newKind.displayName }
                        if draft.primaryEnvVar.isEmpty { draft.primaryEnvVar = newKind.defaultPrimaryEnvVar }
                        if draft.secondaryEnvVarsText.isEmpty {
                            draft.secondaryEnvVarsText = newKind.defaultSecondaryEnvVars.joined(separator: ", ")
                        }
                    }
                }

                TextField("Display Name", text: $draft.name)
                TextField("Primary Env Var (e.g. GROQ_API_KEY)", text: $draft.primaryEnvVar)
                TextField("Secondary Env Vars (comma-separated, optional)", text: $draft.secondaryEnvVarsText)
                Toggle("Export numbered siblings (_2, _3… for Hermes pools)", isOn: $draft.exportNumberedSiblings)
                if draft.kind.supportsAutoSwap {
                    Toggle("Enable auto-swap at \(draft.threshold)% (sticky)", isOn: $draft.autoSwapEnabled)
                    Stepper("Swap threshold: \(draft.threshold)%", value: $draft.threshold, in: 50...100)
                }
            }
            .formStyle(.grouped)

            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                    .help("Discard changes and close")
                Button("Save", action: onSave)
                    .buttonStyle(.borderedProminent)
                    .disabled(draft.primaryEnvVar.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .keyboardShortcut(.defaultAction)
                    .help("Save provider configuration and update environment exports")
            }
        }
        .padding(18)
        .frame(width: 480)
    }
}

struct ImportKeysSheet: View {
    @Bindable var draft: ImportDraft
    let onImport: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Import Keys")
                .font(.title3.weight(.semibold))
            Text("Select keys to save in Keychain and share with shells and apps. Sync backs up affected files before updating shell and app overrides.")
                .font(.caption)
                .foregroundStyle(.secondary)

            if draft.discovered.isEmpty {
                ContentUnavailableView(
                    "No Importable Keys Found",
                    systemImage: "doc.text.magnifyingglass",
                    description: Text("No literal credentials were found in shell or app configuration.")
                )
                .frame(height: 200)
            } else {
                List(draft.discovered) { item in
                    Toggle(isOn: Binding(
                        get: { draft.selectedIDs.contains(item.id) },
                        set: { checked in
                            if checked { draft.selectedIDs.insert(item.id) }
                            else { draft.selectedIDs.remove(item.id) }
                        }
                    )) {
                        HStack {
                            VStack(alignment: .leading) {
                                Text(item.suggestedName)
                                    .font(.body.weight(.medium))
                                Text(item.envVar)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                                Text(item.source)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(AccountEntry.makeHint(from: item.value))
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .frame(height: 240)
            }

            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                    .help("Close without importing")
                Button("Import Selected (\(draft.selectedIDs.count))", action: onImport)
                    .buttonStyle(.borderedProminent)
                    .disabled(draft.selectedIDs.isEmpty)
                    .keyboardShortcut(.defaultAction)
                    .help("Import checked API keys into macOS Keychain and manage them in KeyDeck")
            }
        }
        .padding(18)
        .frame(width: 500)
    }
}
