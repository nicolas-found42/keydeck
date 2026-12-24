import Foundation

extension EnvSyncEngine {
    var shellFiles: [String] {
        [".zshenv", ".zprofile", ".zshrc", ".zlogin", ".profile", ".bashrc", ".bash_profile", ".bash_login"]
    }

    // Check conventional user configuration locations only. Never walk a project tree,
    // application cache, history, Keychain, or database looking for credentials.
    var applicationFiles: [String] {
        let fm = FileManager.default
        var files = Set(hermesFiles + [".env", ".env.local", ".claude.json", ".mcp.json",
                                       ".config/opencode/opencode.json", ".config/.env"])
        let candidates = [".env", ".env.local", "settings.json", "config.json", "mcp.json",
                          "claude_desktop_config.json", "agent/.env", "agent/mcp.json",
                          "User/settings.json", "User/mcp.json"]
        for root in ["", ".config/", "Library/Application Support/"] {
            let directory = homeDirectory.appendingPathComponent(root)
            let entries = (try? fm.contentsOfDirectory(atPath: directory.path)) ?? []
            for app in entries where root.isEmpty ? app.hasPrefix(".") : !app.hasPrefix(".") {
                guard ![".config", ".ssh", ".gnupg", ".git", ".cache", "keydeck"].contains(app) else { continue }
                let base = root + app
                let url = homeDirectory.appendingPathComponent(base)
                guard (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
                      url.resolvingSymlinksInPath().path == homeDirectory.resolvingSymlinksInPath().appendingPathComponent(base).path
                else { continue }
                for filename in candidates {
                    let path = base + "/" + filename
                    if fm.fileExists(atPath: homeDirectory.appendingPathComponent(path).path) { files.insert(path) }
                }
            }
        }
        // Additional per-user paths opt in workspaces or non-standard app locations.
        if let content = try? configurationText(".config/keydeck/sources") {
            for line in content.components(separatedBy: .newlines) {
                let path = line.trimmingCharacters(in: .whitespaces)
                guard !path.isEmpty, !path.hasPrefix("#"), !path.hasPrefix("/"),
                      !path.split(separator: "/").contains(".."), !path.hasPrefix(".config/keydeck/"),
                      path.hasSuffix(".json") || path.hasSuffix(".env") || path.contains("/.env.") else { continue }
                files.insert(path)
            }
        }
        return files.sorted()
    }

    func configurationText(_ path: String) throws -> String {
        let url = homeDirectory.appendingPathComponent(path)
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              url.resolvingSymlinksInPath().path == homeDirectory.resolvingSymlinksInPath().appendingPathComponent(path).path,
              (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
              (attributes[.size] as? NSNumber)?.intValue ?? Int.max <= 8 * 1024 * 1024
        else { throw CocoaError(.fileReadNoPermission) }
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// Visit only environment dictionaries. Other keys such as headers, command
    /// arguments, URLs and arbitrary "apiKey" fields have no universal binding.
    static func mapEnvironment(_ node: Any, transform: (String, String) -> String?) -> Any {
        if let list = node as? [Any] {
            return list.map { mapEnvironment($0, transform: transform) }
        }
        guard var object = node as? [String: Any] else { return node }
        for (key, child) in object {
            if ["env", "environment", "EnvironmentVariables", "terminal.integrated.env.osx"].contains(key),
               var values = child as? [String: Any] {
                for (name, value) in values {
                    if let literal = value as? String {
                        values[name] = transform(name, literal)
                    } else if value is NSNull {
                        // Editors can explicitly remove an inherited variable with null.
                        let replacement = transform(name, "")
                        if replacement != "" { values[name] = replacement }
                    }
                }
                object[key] = values
            } else {
                object[key] = mapEnvironment(child, transform: transform)
            }
        }
        return object
    }

    func applicationOverrides(_ text: String, path: String, names: Set<String>,
                              conflicts: inout Set<String>) throws -> String {
        let root = try JSONSerialization.jsonObject(with: Data(text.utf8))
        let updated = Self.mapEnvironment(root) { name, value in
            guard names.contains(name) else { return value }
            if path.hasPrefix(".omp/") && (value == name || (value.hasPrefix("!") && value.contains("$" + name))) {
                return value
            }
            let reference: String?
            if path.hasPrefix(".cursor/") || path.hasSuffix("/User/mcp.json") || path.hasSuffix("/User/settings.json") {
                reference = "${env:\(name)}"
            } else if path.hasPrefix(".omp/") {
                reference = name
            } else if path == ".claude.json" || path.hasSuffix("/.mcp.json") || path == ".mcp.json"
                        || path.hasPrefix(".gemini/") {
                reference = "${\(name)}"
            } else {
                // Keep existing pass-through references. Otherwise inherit from the parent.
                if ["${env:\(name)}", "${\(name)}", "$\(name)", "{env:\(name)}"].contains(value) {
                    return value
                }
                reference = nil
            }
            if value == reference { return value }
            conflicts.insert(name)
            return reference
        }
        guard !conflicts.isEmpty else { return text }
        let data = try JSONSerialization.data(withJSONObject: updated, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        return String(decoding: data, as: UTF8.self) + "\n"
    }

    static let posixBlock = """
    \(beginMarker)
    if [ -r "$HOME/.config/keydeck/env.zsh" ]; then
        . "$HOME/.config/keydeck/env.zsh"
    fi
    \(endMarker)
    """

    /// Fish cannot source POSIX syntax. Read only the exported names, without
    /// duplicating secrets on disk or evaluating a value as Fish code.
    static let fishBlock = """
    \(beginMarker)
    if test -r "$HOME/.config/keydeck/env.zsh"
        set -l keydeck_names (string match -rg '^export ([A-Za-z_][A-Za-z_0-9]*)=' < "$HOME/.config/keydeck/env.zsh")
        for keydeck_pair in (/bin/sh -c '. "$HOME/.config/keydeck/env.zsh"; /usr/bin/env -0' | string split0)
            set -l keydeck_parts (string split -m 1 = -- "$keydeck_pair")
            if contains -- "$keydeck_parts[1]" $keydeck_names
                set -gx $keydeck_parts[1] "$keydeck_parts[2]"
            end
        end
    end
    \(endMarker)
    """

    /// An explicit launch boundary for scripts, virtual environments and task runners
    /// that skip shell startup files or inherit a stale parent environment.
    func installLauncher() throws {
        let url = configDirectory.appendingPathComponent("run")
        let body = """
        #!/bin/sh
        # Generated by KeyDeck
        set -e
        . "$HOME/.config/keydeck/env.zsh"
        exec "$@"

        """
        if FileManager.default.fileExists(atPath: url.path) {
            guard try configurationText(".config/keydeck/run") == body else { throw CocoaError(.fileWriteFileExists) }
        } else {
            try Self.writePrivate(body, to: url)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    }
}
