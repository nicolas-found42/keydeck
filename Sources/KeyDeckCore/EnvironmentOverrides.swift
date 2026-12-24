import Foundation

extension EnvSyncEngine {
    var hermesFiles: [String] {
        let profiles = homeDirectory.appendingPathComponent(".hermes/profiles")
        let children = (try? FileManager.default.contentsOfDirectory(atPath: profiles.path)) ?? []
        return [".hermes/.env"] + children.sorted().map { ".hermes/profiles/\($0)/.env" }
    }

    /// Consume complete records so a line inside someone else's quoted value is never edited.
    struct Assignment {
        let name: String
        let rawValue: String
        let range: NSRange

        static func parse(_ content: String, strict: Bool = false) throws -> [Self] {
            let pattern = #"(?m)^[\t ]*(?:export[\t ]+)?(?:'([A-Za-z_][A-Za-z_0-9]*)'|([A-Za-z_][A-Za-z_0-9]*))[\t ]*=[\t ]*('(?:\\.|[^'\\])*'|"(?:\\.|[^"\\])*"|[^\s'"][^\r\n]*|)[\t ]*(?:#[^\r\n]*)?(?:\r?\n|\z)"#
            let text = content as NSString
            let regex = try NSRegularExpression(pattern: pattern)
            let matches = regex.matches(in: content, range: NSRange(location: 0, length: text.length))
            if strict {
                // A partial match inside a malformed quoted record could destroy unrelated data.
                let remaining = NSMutableString(string: content)
                for match in matches.reversed() { remaining.deleteCharacters(in: match.range) }
                for line in (remaining as String).components(separatedBy: .newlines) {
                    let trimmed = line.trimmingCharacters(in: .whitespaces)
                    guard trimmed.isEmpty || trimmed.hasPrefix("#") else { throw CocoaError(.fileReadCorruptFile) }
                }
            }
            return matches.map { match in
                let key = match.range(at: 1).location == NSNotFound ? 2 : 1
                return Self(name: text.substring(with: match.range(at: key)),
                            rawValue: text.substring(with: match.range(at: 3)), range: match.range)
            }
        }
    }

    func reconcileOverrides(names: Set<String>, providers: [ProviderConfig], apply: Bool) -> [ShadowingWarning] {
        guard !names.isEmpty else { return [] }
        var warnings: [ShadowingWarning] = []
        let opencode = ".config/opencode/opencode.json"
        let fish = ".config/fish/config.fish"
        let usesFish = FileManager.default.fileExists(atPath: homeDirectory.appendingPathComponent(".config/fish").path)
        for path in applicationFiles + shellFiles + (usesFish ? [fish] : []) {
            let url = homeDirectory.appendingPathComponent(path)
            let exists = FileManager.default.fileExists(atPath: url.path)
            let needsHook = [fish, ".bashrc", ".profile", ".bash_profile", ".bash_login"].contains(path)
            guard exists || path == fish || path == ".bashrc" || path == ".profile" else { continue }
            var conflicts = Set<String>()
            let original: String
            do {
                original = exists ? try configurationText(path) : ""
            } catch {
                // Discovery is speculative. A protected file provides no evidence of an override.
                let optional = !shellFiles.contains(path) && path != fish && path != opencode && !hermesFiles.contains(path)
                warnings.append(ShadowingWarning(sourcePath: url.path, variableName: "configuration",
                    description: "Could not read ~/\(path).", inspectionSkipped: optional))
                continue
            }
            do {
                if !needsHook && path != opencode && !names.contains(where: { original.contains($0) }) { continue }
                var updated = original
                if path == opencode {
                    updated = try openCodeOverrides(original, providers: providers, names: names, conflicts: &conflicts)
                } else if path.hasSuffix(".json") {
                    updated = try applicationOverrides(original, path: path, names: names, conflicts: &conflicts)
                } else if shellFiles.contains(path) || path == fish {
                    // Leave shell code intact. Only re-source after a later assignment.
                    let block = path == fish ? Self.fishBlock : (needsHook ? Self.posixBlock : Self.sourceBlock)
                    let tail = original.components(separatedBy: block).last ?? original
                    if needsHook && (!original.contains(block) || !tail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) { conflicts.insert("shell exports") }
                    let regex = try NSRegularExpression(pattern: #"(?m)^[ \t]*(?:(?:export|typeset|unset)[ \t]+(?:-[a-zA-Z]+[ \t]+)*)?([A-Za-z_][A-Za-z_0-9]*)(?:=|[ \t]*$)"#)
                    for match in regex.matches(in: tail, range: NSRange(tail.startIndex..., in: tail)) {
                        let name = (tail as NSString).substring(with: match.range(at: 1))
                        if names.contains(name) { conflicts.insert(name) }
                    }
                    if !conflicts.isEmpty {
                        if needsHook { updated = original.replacingOccurrences(of: block + "\n", with: "") }
                        updated += "\n" + block + "\n"
                    }
                } else {
                    let records = try Assignment.parse(original, strict: true)
                    let text = NSMutableString(string: original)
                    for record in records.reversed() where names.contains(record.name) {
                        conflicts.insert(record.name)
                        text.deleteCharacters(in: record.range)
                    }
                    updated = text as String
                }
                guard !conflicts.isEmpty else { continue }
                if apply {
                    if exists {
                        try replaceOverride(url, original: original, updated: updated)
                    } else {
                        guard path != fish || url.deletingLastPathComponent().resolvingSymlinksInPath().path ==
                                homeDirectory.resolvingSymlinksInPath().appendingPathComponent(".config/fish").path
                        else { throw CocoaError(.fileWriteUnknown) }
                        try Self.writePrivate(updated, to: url)
                    }
                    continue
                }
            } catch {
                if conflicts.isEmpty {
                    warnings.append(ShadowingWarning(sourcePath: url.path, variableName: "configuration",
                        description: "Could not parse ~/\(path) safely. The file was left unchanged."))
                    continue
                }
            }
            for key in conflicts.sorted() {
                warnings.append(ShadowingWarning(sourcePath: url.path, variableName: key,
                    description: "Check ~/\(path) for \(key). KeyDeck could not ensure precedence."))
            }
        }
        return warnings
    }

    /// Prefer an explicit provider env declaration. Never infer a custom endpoint from a display name.
    private func openCodeOverrides(_ text: String, providers: [ProviderConfig], names: Set<String>,
                                   conflicts: inout Set<String>) throws -> String {
        guard var root = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { return text }
        for (section, field) in [("provider", "options"), ("providers", "settings")] {
            guard var entries = root[section] as? [String: Any] else { continue }
            for (id, entry) in entries {
                guard var provider = entry as? [String: Any],
                      var options = provider[field] as? [String: Any],
                      let apiKey = options["apiKey"] as? String else { continue }
                let declared = (provider["env"] as? [String])?.filter(names.contains)
                let configured = providers.first { $0.kind != .custom && $0.kind.rawValue == id }?.primaryEnvVar
                let fallback = id == "opencode-go" ? "OPENCODE_API_KEY" : nil
                let variable = declared.map { $0.count == 1 ? $0.first : nil } ?? configured ?? fallback
                guard let variable, names.contains(variable), apiKey != "{env:\(variable)}" else { continue }
                conflicts.insert(variable)
                options["apiKey"] = "{env:\(variable)}"
                provider[field] = options
                entries[id] = provider
            }
            root[section] = entries
        }
        if var mcp = root["mcp"] as? [String: Any] {
            var servers = mcp["servers"] as? [String: Any] ?? mcp
            for (id, entry) in servers {
                guard var server = entry as? [String: Any],
                      var environment = server["environment"] as? [String: Any] else { continue }
                for name in names where environment[name] is String {
                    let reference = "{env:\(name)}"
                    guard environment[name] as? String != reference else { continue }
                    conflicts.insert(name)
                    environment[name] = reference
                }
                server["environment"] = environment
                servers[id] = server
            }
            if mcp["servers"] is [String: Any] {
                mcp["servers"] = servers
                root["mcp"] = mcp
            } else {
                root["mcp"] = servers
            }
        }
        guard !conflicts.isEmpty else { return text }
        let data = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        return String(decoding: data, as: UTF8.self) + "\n"
    }

    /// Back up the exact previous revision privately before changing any user-owned file.
    func replaceOverride(_ url: URL, original: String, updated: String) throws {
        let fm = FileManager.default
        let attributes = try fm.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              url.resolvingSymlinksInPath() == homeDirectory.resolvingSymlinksInPath()
                .appendingPathComponent(String(url.path.dropFirst(homeDirectory.path.count + 1))),
              (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
              try Data(contentsOf: url) == Data(original.utf8) else { throw CocoaError(.fileWriteUnknown) }

        let directory = configDirectory.appendingPathComponent("backups")
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard directory.resolvingSymlinksInPath() == homeDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(".config/keydeck/backups") else { throw CocoaError(.fileWriteUnknown) }
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        let backup = directory.appendingPathComponent("\(url.deletingLastPathComponent().lastPathComponent)-\(url.lastPathComponent)-\(UUID().uuidString)")
        let temp = url.deletingLastPathComponent().appendingPathComponent(".keydeck-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: temp) }
        try Self.writePrivate(original, to: backup)
        try Self.writePrivate(updated, to: temp)
        guard try Data(contentsOf: url) == Data(original.utf8) else { throw CocoaError(.fileWriteUnknown) }
        _ = try fm.replaceItemAt(url, withItemAt: temp, options: .usingNewMetadataOnly)
    }

    static func writePrivate(_ text: String, to url: URL) throws {
        let descriptor = open(url.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard descriptor >= 0 else { throw CocoaError(.fileWriteUnknown) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        try handle.write(contentsOf: Data(text.utf8))
        try handle.close()
    }
}
