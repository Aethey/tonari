import Foundation

enum CodexHookInstaller {
    private typealias Object = [String: Any]
    private static let events = ["UserPromptSubmit", "PreModelRequest"]

    enum Issue: Error { case conflict, resource }

    // Only create our own files. Never follow a redirected installation directory.
    private static func exists(_ url: URL, as type: FileAttributeType) throws -> Bool {
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            guard attributes[.type] as? FileAttributeType == type else { throw Issue.conflict }
            return true
        } catch CocoaError.fileReadNoSuchFile { return false }
        catch CocoaError.fileNoSuchFile { return false }
    }

    static func install(in root: URL) throws {
        guard let resource = Bundle.main.url(forResource: "tonari_hook.py", withExtension: "txt") else {
            throw Issue.resource
        }
        let script = try Data(contentsOf: resource)
        let directory = root.appending(path: "tonari", directoryHint: .isDirectory)
        let target = directory.appending(path: "tonari_hook.py")
        let config = root.appending(path: "hooks.json")
        let inline = root.appending(path: "config.toml")
        if FileManager.default.fileExists(atPath: inline.path),
           try String(contentsOf: inline, encoding: .utf8).contains("tonari_hook.py") {
            throw Issue.conflict
        }
        let quoted = target.path.replacingOccurrences(of: "'", with: "'\\''")
        let command = "/usr/bin/python3 -I '\(quoted)'"
        let original = try exists(config, as: .typeRegular) ? Data(contentsOf: config) : nil
        var document = Object()
        if let original {
            guard let parsed = try JSONSerialization.jsonObject(with: original) as? Object else {
                throw Issue.conflict
            }
            document = parsed
        }
        guard var hooks = (document["hooks"] ?? Object()) as? Object else { throw Issue.conflict }
        var changed = false
        for event in events {
            guard var groups = (hooks[event] ?? [Object]()) as? [Object] else { throw Issue.conflict }
            var registered = false
            for group in groups {
                guard let handlers = group["hooks"] as? [Object] else { throw Issue.conflict }
                for handler in handlers {
                    guard let existing = handler["command"] as? String,
                          existing.contains("tonari_hook.py") else { continue }
                    guard existing == command, handler["type"] as? String == "command" else {
                        throw Issue.conflict
                    }
                    registered = true
                }
            }
            if !registered {
                let handler: Object = ["type": "command", "command": command, "timeout": 2]
                groups.append(["hooks": [handler]])
                hooks[event] = groups
                changed = true
            }
        }
        document["hooks"] = hooks
        let data = try JSONSerialization.data(withJSONObject: document, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        if try !exists(directory, as: .typeDirectory) {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
        }
        if try exists(target, as: .typeRegular) {
            guard try Data(contentsOf: target) == script else { throw Issue.conflict }
        } else {
            try script.write(to: target, options: .withoutOverwriting)
        }
        guard changed else { return }
        if let original {
            guard try Data(contentsOf: config) == original else { throw Issue.conflict }
            try data.write(to: config, options: .atomic)
        } else {
            try data.write(to: config, options: .withoutOverwriting)
        }
    }
}
