import Foundation

enum AgentKind: String {
    case codex
    case claude
    case echo
}

struct AgentClient {
    let kind: AgentKind
    let workspace: String
    let model: String?

    func ask(_ userText: String, transcript: [ConversationTurn]) throws -> String {
        switch kind {
        case .codex:
            return try askCodex(userText, transcript: transcript)
        case .claude:
            return try askClaude(userText, transcript: transcript)
        case .echo:
            return "Heard: \(userText)"
        }
    }

    private func voicePrompt(_ userText: String, transcript: [ConversationTurn]) -> String {
        let recent = transcript.suffix(8).map { turn in
            "\(turn.role): \(turn.text)"
        }.joined(separator: "\n\n")

        return """
        You are being controlled through an AirPods voice companion.
        Keep the final response concise, concrete, and easy to understand when spoken aloud.
        If you changed files or ran commands, summarize only the useful outcome.

        Recent conversation:
        \(recent.isEmpty ? "(none yet)" : recent)

        New user message:
        \(userText)
        """
    }

    private func askCodex(_ userText: String, transcript: [ConversationTurn]) throws -> String {
        var args = [
            "exec",
            "--cd", workspace,
            "--skip-git-repo-check",
            "--sandbox", "workspace-write",
            "--color", "never"
        ]
        if let model {
            args += ["--model", model]
        }
        args.append("-")

        return try runTextProcess(
            executable: findExecutable("codex") ?? "/opt/homebrew/bin/codex",
            arguments: args,
            stdin: voicePrompt(userText, transcript: transcript),
            timeout: 600
        )
    }

    private func askClaude(_ userText: String, transcript: [ConversationTurn]) throws -> String {
        var args = [
            "--print",
            "--permission-mode", "dontAsk",
            "--output-format", "text",
            "--add-dir", workspace
        ]
        if let model {
            args += ["--model", model]
        }
        args.append(voicePrompt(userText, transcript: transcript))

        return try runTextProcess(
            executable: findExecutable("claude") ?? "\(NSHomeDirectory())/.local/bin/claude",
            arguments: args,
            stdin: nil,
            timeout: 600
        )
    }
}

struct ConversationTurn {
    let role: String
    let text: String
}
