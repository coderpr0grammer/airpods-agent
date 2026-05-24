import Foundation

struct ClaudeStopHook {
    static func appendEventMessage(to outputPath: String) throws {
        let input = FileHandle.standardInput.readDataToEndOfFile()
        let message = extractSpokenMessage(from: input)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if !message.isEmpty {
            let record = SpokenOutputRecord(message: message)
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

    private static func extractSpokenMessage(from data: Data) -> String {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return ""
        }
        let eventName = json["hook_event_name"] as? String ?? ""
        switch eventName {
        case "Stop", "SubagentStop":
            return json["last_assistant_message"] as? String ?? ""
        case "Notification":
            return json["message"] as? String ?? ""
        case "PreToolUse":
            return preToolUseMessage(json)
        case "PostToolUse":
            return postToolUseMessage(json)
        default:
            return ""
        }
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
}
