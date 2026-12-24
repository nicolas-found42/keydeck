import Foundation
@testable import KeyDeckCore
import Testing

struct EnvironmentTests {
    private let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var engine: EnvSyncEngine { EnvSyncEngine(homeDirectory: home) }
    private let active = AccountEntry(label: "Active", keyHint: "masked")
    private let reserve = AccountEntry(label: "Reserve", keyHint: "masked")
    private var custom: ProviderConfig {
        ProviderConfig(kind: .custom, primaryEnvVar: "NOVA", secondaryEnvVars: ["ALT_TOKEN"],
                       exportNumberedSiblings: true, accounts: [active, reserve])
    }

    @discardableResult private func write(_ path: String, _ text: String) throws -> URL {
        let url = home.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    @Test func allExportsWinOnRepeatSyncAndRotation() throws {
        let fm = FileManager.default
        defer { try? fm.removeItem(at: home) }
        let untouched = "# NOVA=comment\r\nOTHER=\"start\r\nNOVA=keep\r\nend\"\r\nUNMANAGED=other\r\n"
        let original = untouched + "export NOVA = old\r\nNOVA=\r\n'ALT_TOKEN'=\"a\r\nb\"\r\nALT_TOKEN_2=stale"
        let env = try write(".hermes/.env", original)
        let profile = try write(".hermes/profiles/new/.env", "NOVA=stale\n")
        let keys = [active.id: "one", reserve.id: "two"]
        let result = try engine.sync(providers: [custom], secrets: keys, updateLaunchctl: false)
        #expect(result.shadowingWarnings.isEmpty)
        #expect(try Data(contentsOf: env) == Data(untouched.utf8))
        #expect(try Data(contentsOf: profile).isEmpty)
        let directory = engine.configDirectory.appendingPathComponent("backups")
        let backups = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        #expect(backups.count == 2)
        #expect(try backups.contains { try Data(contentsOf: $0) == Data(original.utf8) })
        for file in backups + [env, profile] {
            let mode = try fm.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
            #expect(mode == 0o600)
        }
        var rotated = custom
        rotated.activeAccountID = reserve.id
        _ = try engine.sync(providers: [rotated], secrets: keys, updateLaunchctl: false)
        #expect(try fm.contentsOfDirectory(atPath: directory.path).count == 2)
        #expect(try String(contentsOf: engine.envFileURL, encoding: .utf8).contains("export ALT_TOKEN='two'"))
        try "ALT_TOKEN_2=returned\n".write(to: profile, atomically: true, encoding: .utf8)
        _ = try engine.sync(providers: [rotated], secrets: keys, updateLaunchctl: false)
        #expect(try Data(contentsOf: profile).isEmpty)
    }

    @Test func unavailableDisabledAndUsageCredentialsDoNotClaimKeys() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let original = "NOVA=mine\nMETA_API_KEY=private\n"
        let file = try write(".hermes/.env", original)
        var disabled = custom
        disabled.accounts[0].enabled = false
        let meta = ProviderConfig(kind: .metaMuse, accounts: [reserve])
        _ = try engine.sync(providers: [custom], secrets: [:], updateLaunchctl: false)
        let result = try engine.sync(providers: [disabled, meta], secrets: [active.id: "off", reserve.id: "dca:x"], updateLaunchctl: false)
        #expect(result.exportedVariables.isEmpty)
        #expect(try String(contentsOf: file, encoding: .utf8) == original)
    }

    @Test func zshRestoresExportsAfterStartupOverrides() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        try write(".zshenv", EnvSyncEngine.sourceBlock + "\nexport NOVA=late\n")
        try write(".zshrc", "export ALT_TOKEN=old\n")
        try write(".zlogin", "unset ALT_TOKEN_2\n")
        let result = try engine.sync(providers: [custom], secrets: [active.id: "one", reserve.id: "two"], updateLaunchctl: false)
        #expect(result.shadowingWarnings.isEmpty)
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/zsh")
        shell.environment = ["HOME": home.path, "ZDOTDIR": home.path, "SHELL_SESSIONS_DISABLE": "1"]
        shell.arguments = ["-lic", #"[[ $NOVA = one && $ALT_TOKEN = one && $ALT_TOKEN_2 = two ]]"#]
        try shell.run()
        shell.waitUntilExit()
        #expect(shell.terminationStatus == 0)
        #expect(engine.detectShadowingWarnings(managedEnvVars: Set(result.exportedVariables)).isEmpty)
    }

    @Test func openCodeUsesExplicitCustomAndLegacyVariables() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let config = try write(".config/opencode/opencode.json", """
        {"mcp":{"tool":{"environment":{"ALT_TOKEN":"literal","OTHER":"keep"}}},"provider":{"third":{"env":["NOVA"],"options":{"apiKey":"literal","keep":5}},
        "unknown":{"options":{"apiKey":"unrelated"}}},
        "providers":{"opencode-go":{"settings":{"apiKey":"{env:WRONG}"}}}}
        """)
        let go = ProviderConfig(kind: .opencodeGo, accounts: [active])
        let result = try engine.sync(providers: [custom, go], secrets: [active.id: "private"], updateLaunchctl: false)
        #expect(result.shadowingWarnings.isEmpty)
        let text = try String(contentsOf: config, encoding: .utf8)
        for expected in ["{env:NOVA}", "{env:ALT_TOKEN}", "{env:OPENCODE_API_KEY}", "unrelated", "keep"] {
            #expect(text.contains(expected))
        }
        #expect(!text.contains("private"))
        #expect(engine.detectShadowingWarnings(managedEnvVars: Set(result.exportedVariables)).isEmpty)
    }

    @Test func symlinkTargetsStayUntouchedAndConflictsRemainVisible() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let target = try write(".hermes/external", "NOVA=local\n")
        try FileManager.default.createSymbolicLink(at: home.appendingPathComponent(".hermes/.env"), withDestinationURL: target)
        let result = try engine.sync(providers: [custom], secrets: [active.id: "one"], updateLaunchctl: false)
        #expect(result.shadowingWarnings.map(\.variableName) == ["configuration"])
        #expect(try String(contentsOf: target, encoding: .utf8) == "NOVA=local\n")
    }

    @Test func discoverFutureCredentialsWithoutExecutingCommands() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        try write(".zshenv", "export HF_TOKEN='one'\nexport COPY_KEY=$HF_TOKEN\n")
        try write(".zshrc", "FUTURE_KEY_2=two\nEXEC_KEY=$(whoami)\n")
        try write(".hermes/.env", "export HF_TOKEN=other\nGLM_API_KEY=three\nOTHER=ignore\n")
        let keys = engine.discoverKeys()
        #expect(keys.map(\.envVar) == ["HF_TOKEN", "FUTURE_KEY_2", "HF_TOKEN", "GLM_API_KEY"])
        #expect(Set(keys.map(\.id)).count == keys.count)
        #expect(keys.last?.suggestedKind == .zai)
        #expect(keys.last?.source == "~/.hermes/.env")
    }

    @Test func existingProvidersAdoptVerifiedAliasesOnly() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        try write(".hermes/.env", "GLM_API_KEY=one\nOLLAMA_API_KEY=other\n")
        let zai = ProviderConfig(kind: .zai, secondaryEnvVars: [], accounts: [active])
        let ollama = ProviderConfig(kind: .ollamaCloud, secondaryEnvVars: [], accounts: [reserve])
        let updated = engine.matchingAliases(providers: [zai, ollama], secrets: [active.id: "one", reserve.id: "two"])
        #expect(updated[0].secondaryEnvVars == ["GLM_API_KEY"])
        #expect(updated[1].secondaryEnvVars.isEmpty)
        let owner = ProviderConfig(kind: .custom, primaryEnvVar: "GLM_API_KEY")
        #expect(engine.matchingAliases(providers: [owner, zai], secrets: [active.id: "one"])[1] == zai)
    }

    @Test func displacedCredentialsCanBeRecoveredWithoutOfferingUnrelatedBackupValues() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let file = try write(".hermes/.env", "ALT_TOKEN=previous\nALT_TOKEN=one\nUNRELATED_TOKEN=other\n")
        _ = try engine.sync(providers: [custom], secrets: [active.id: "one"], updateLaunchctl: false)
        try FileManager.default.removeItem(at: file)
        let recovered = engine.discoverKeys(recovering: ["ALT_TOKEN"], excluding: ["one"])
        #expect(recovered.map(\.value) == ["previous"])
        #expect(recovered.first?.source == "KeyDeck backup")
    }

    @Test func malformedQuotedRecordsCannotEraseAnotherValue() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let broken = "OTHER= 'never closed\nNOVA=literal\n"
        let env = try write(".hermes/.env", broken)
        let result = try engine.sync(providers: [custom], secrets: [active.id: "one"], updateLaunchctl: false)
        #expect(!result.shadowingWarnings.isEmpty)
        #expect(try String(contentsOf: env, encoding: .utf8) == broken)
    }

    @Test func loginAndInteractiveShellsAndLauncherOverrideAStaleParent() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        try write(".profile", "export NOVA=stale\n")
        try write(".bash_profile", "export NOVA=stale\n")
        try write(".bashrc", "export ALT_TOKEN=stale\n")
        let fish = try write(".config/fish/config.fish", "set -gx NOVA stale\n")
        let value = "a'b \"literal\" $HOME"
        let result = try engine.sync(providers: [custom], secrets: [active.id: value], updateLaunchctl: false)
        #expect(result.shadowingWarnings.isEmpty)
        #expect(try String(contentsOf: fish, encoding: .utf8).hasSuffix(EnvSyncEngine.fishBlock + "\n"))
        let launcher = engine.configDirectory.appendingPathComponent("run").path
        let condition = #"test "$NOVA" = "$EXPECTED" && test "$ALT_TOKEN" = "$EXPECTED""#
        var commands = [["/bin/bash", "-lc", condition], ["/bin/bash", "-ic", condition],
                        ["/bin/sh", "-lc", condition], [launcher, "/bin/sh", "-c", condition]]
        if let fishPath = ProcessInfo.processInfo.environment["KEYDECK_TEST_FISH"] {
            commands.append([fishPath, "-c", condition])
        }
        for command in commands {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: command[0])
            process.arguments = Array(command.dropFirst())
            process.environment = ["HOME": home.path, "XDG_CONFIG_HOME": home.appendingPathComponent(".config").path,
                                   "NOVA": "bad", "ALT_TOKEN": "bad", "EXPECTED": value,
                                   "PATH": "/usr/bin:/bin", "SHELL_SESSIONS_DISABLE": "1"]
            try process.run()
            process.waitUntilExit()
            #expect(process.terminationStatus == 0, "Failed \(command[0]) \(command[1])")
        }
        #expect(engine.detectShadowingWarnings(managedEnvVars: Set(result.exportedVariables)).isEmpty)
    }

    @Test func unlistedAppsAndSelectedProjectsFollowEveryExport() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let dotenv = try write(".config/future/.env", "NOVA=old\nALT_TOKEN_2=old\nUNOWNED_KEY=keep\n")
        let file = try write("Library/Application Support/Future/settings.json",
                             #"{"env":{"NOVA":null,"ALT_TOKEN":"old","EXTRA_KEY":"extra"},"other":{"ALT_TOKEN":"keep"}}"#)
        let optedIn = try write("Projects/selected/.env.local", "NOVA=old\n")
        let privateFile = try write("Projects/private/.env", "NOVA=keep\n")
        try write(".config/keydeck/sources", "Projects/selected/.env.local\n../elsewhere/.env\n")
        let names = engine.discoverKeys().map(\.envVar)
        #expect(names.contains("EXTRA_KEY") && names.contains("UNOWNED_KEY"))
        let result = try engine.sync(providers: [custom], secrets: [active.id: "active", reserve.id: "two"], updateLaunchctl: false)
        #expect(result.shadowingWarnings.isEmpty)
        #expect(try String(contentsOf: dotenv, encoding: .utf8) == "UNOWNED_KEY=keep\n")
        #expect(try Data(contentsOf: optedIn).isEmpty)
        #expect(try String(contentsOf: privateFile, encoding: .utf8) == "NOVA=keep\n")
        let json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: [String: String]])
        #expect(json["env"] == ["EXTRA_KEY": "extra"])
        #expect(json["other"] == ["ALT_TOKEN": "keep"])
        #expect(engine.discoverKeys(recovering: ["ALT_TOKEN"]).contains { $0.value == "old" })
    }

    @Test func mcpBindingsAreDynamicAndDoNotReplaceExistingCommands() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let content = #"{"mcpServers":{"tool":{"env":{"NOVA":"old","OTHER":"keep"}}}}"#
        let cursor = try write(".cursor/mcp.json", content)
        let claude = try write(".claude.json", content)
        let omp = try write(".omp/agent/mcp.json", #"{"env":{"NOVA":"!printenv $NOVA"}}"#)
        let code = try write(".config/opencode/opencode.json", #"{"mcp":{"servers":{"tool":{"environment":{"NOVA":"old"}}}}}"#)
        let result = try engine.sync(providers: [custom], secrets: [active.id: "sensitive"], updateLaunchctl: false)
        #expect(result.shadowingWarnings.isEmpty)
        for (url, expected) in [(cursor, "${env:NOVA}"), (claude, "${NOVA}"),
                                (omp, "!printenv $NOVA"), (code, "{env:NOVA}")] {
            let data = try String(contentsOf: url, encoding: .utf8)
            #expect(data.contains(expected))
            #expect(!data.contains("sensitive"))
        }
        #expect(engine.detectShadowingWarnings(managedEnvVars: Set(result.exportedVariables)).isEmpty)
    }

    @Test func unreadableOptionalSettingsDoNotImplyConflictingKeys() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let file = try write("Library/Application Support/Example/settings.json", "")
        try Data([0xff, 0xff]).write(to: file)
        let result = try engine.sync(providers: [custom], secrets: [active.id: "one"], updateLaunchctl: false)
        #expect(result.shadowingWarnings.count == 1)
        #expect(result.shadowingWarnings.first?.inspectionSkipped == true)
        #expect(try Data(contentsOf: file) == Data([0xff, 0xff]))
        try #"{"env":{"NOVA":"old"}"#.write(to: file, atomically: true, encoding: .utf8)
        let warnings = engine.detectShadowingWarnings(managedEnvVars: ["NOVA"])
        #expect(warnings.first?.inspectionSkipped == false)
        #expect(warnings.first?.description.contains("parse") == true)
    }
}
