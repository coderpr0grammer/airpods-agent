import Foundation

struct ClaudeStopHook {
    static func appendEventMessage(to outputPath: String) throws {
        let input = FileHandle.standardInput.readDataToEndOfFile()

        if let record = spokenRecord(from: input) {
            let data = try JSONEncoder().encode(record)
            let url = URL(fileURLWithPath: NSString(string: outputPath).expandingTildeInPath)
            if !FileManager.default.fileExists(atPath: url.path) {
                FileManager.default.createFile(atPath: url.path, contents: nil)
            }
            let handle = try FileHandle(forWritingTo: url)
            try handle.seekToEnd()
            handle.write(data)
            handle.write(Data("\n".utf8))
            try handle.close()
        }

        print(#"{"suppressOutput":true}"#)
    }

    private static func spokenRecord(from data: Data) -> SpokenOutputRecord? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        let eventName = json["hook_event_name"] as? String ?? ""
        switch eventName {
        case "Stop", "SubagentStop":
            return speech(json["last_assistant_message"] as? String ?? "")
        case "Notification":
            return notificationRecord(json["message"] as? String ?? "")
        case "PreToolUse":
            return speech(preToolUseMessage(json))
        case "PostToolUse":
            return speech(postToolUseMessage(json))
        default:
            return nil
        }
    }

    private static func speech(_ text: String) -> SpokenOutputRecord? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return SpokenOutputRecord(message: trimmed)
    }

    /// Claude Code fires a Notification hook when it needs permission to use a
    /// tool. That event carries the message ("Claude needs your permission to
    /// use Bash") but not the numbered options, which are drawn only in the
    /// TUI. We append a spoken guide for the standard permission menu and tag
    /// the record so the sidecar knows the next voice input is a menu choice.
    private static func notificationRecord(_ message: String) -> SpokenOutputRecord? {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.localizedCaseInsensitiveContains("permission") {
            let spoken = "\(trimmed). Say one to allow, two to allow and not ask again, or three to decline."
            return SpokenOutputRecord(message: spoken, kind: "prompt")
        }
        return SpokenOutputRecord(message: trimmed)
    }

    private static func preToolUseMessage(_ json: [String: Any]) -> String {
        let toolName = json["tool_name"] as? String ?? "tool"
        let input = json["tool_input"] as? [String: Any] ?? [:]

        switch toolName {
        case "Bash":
            let description = input["description"] as? String
            let command = input["command"] as? String ?? ""
            if let description, !description.isEmpty {
                return "Claude wants to run a shell command: \(description)."
            }
            return "Claude wants to run: \(shorten(command, limit: 180))."
        case "Read":
            return "Claude is reading \(basename(input["file_path"] as? String))."
        case "Write":
            return "Claude wants to write \(basename(input["file_path"] as? String))."
        case "Edit", "MultiEdit":
            return "Claude wants to edit \(basename(input["file_path"] as? String))."
        case "Grep":
            return "Claude is searching the codebase."
        case "Glob":
            return "Claude is listing matching files."
        default:
            return "Claude wants to use \(toolName)."
        }
    }

    private static func postToolUseMessage(_ json: [String: Any]) -> String {
        let toolName = json["tool_name"] as? String ?? "tool"
        let response = json["tool_response"]

        if toolName == "Bash" {
            let text = stringify(response)
            if text.localizedCaseInsensitiveContains("Waiting") {
                return "The shell command is waiting."
            }
            if text.localizedCaseInsensitiveContains("error") || text.localizedCaseInsensitiveContains("failed") {
                return "The shell command finished with an error."
            }
            return "The shell command finished."
        }

        if ["Read", "Grep", "Glob"].contains(toolName) {
            return ""
        }
        return "\(toolName) finished."
    }

    private static func basename(_ path: String?) -> String {
        guard let path, !path.isEmpty else { return "a file" }
        return URL(fileURLWithPath: path).lastPathComponent
    }

    private static func shorten(_ text: String, limit: Int) -> String {
        guard text.count > limit else { return text }
        return String(text.prefix(limit)) + "..."
    }

    private static func stringify(_ value: Any?) -> String {
        guard let value else { return "" }
        if let string = value as? String {
            return string
        }
        if JSONSerialization.isValidJSONObject(value),
           let data = try? JSONSerialization.data(withJSONObject: value),
           let string = String(data: data, encoding: .utf8) {
            return string
        }
        return "\(value)"
    }
}

struct SpokenOutputRecord: Codable {
    let message: String
    /// "prompt" for an on-screen menu awaiting a selection; nil/"speech" otherwise.
    var kind: String? = nil

    var isPrompt: Bool { kind == "prompt" }
}
