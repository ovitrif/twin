import Foundation

/// Agent permission settings in Twin's `config.toml` (`agent_ui` and `agent_input`)
public enum AgentUI {
    /// On unless a top-level `agent_ui` key says `false`; comments, CRLF
    /// line ends and spacing as TOML allows them
    public static func allowed(config text: String) -> Bool {
        flag("agent_ui", in: text)
    }

    /// On unless a top-level `agent_input` key says `false`
    public static func inputAllowed(config text: String) -> Bool {
        flag("agent_input", in: text)
    }

    /// Reads Twin's `config.toml` on disk (honoring `XDG_CONFIG_HOME`) for `agent_input`
    public static func inputAllowedOnDisk(env: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        let base: URL
        if let xdg = env["XDG_CONFIG_HOME"], !xdg.isEmpty {
            base = URL(fileURLWithPath: xdg, isDirectory: true)
        } else {
            base = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config", isDirectory: true)
        }
        let path = base.appendingPathComponent("twin/config.toml")
        guard let text = try? String(contentsOf: path, encoding: .utf8) else { return true }
        return inputAllowed(config: text)
    }

    private static func flag(_ key: String, in text: String) -> Bool {
        for raw in text.split(whereSeparator: \.isNewline) {
            var line = Substring(raw)
            if let hash = line.firstIndex(of: "#") { line = line[..<hash] }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            // Keys after a [table] header are not top-level settings
            if trimmed.hasPrefix("[") { return true }
            let parts = trimmed.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2, parts[0] == key { return parts[1] != "false" }
        }
        return true
    }
}
