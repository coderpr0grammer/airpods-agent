import Foundation

final class Speaker {
    private static let playerQueue = DispatchQueue(label: "airpods-agent.sound-players")
    private static var activePlayers: [Process] = []

    private let speechQueue = DispatchQueue(label: "airpods-agent.speech")
    private var activeSpeechProcess: Process?
    let voice: String?
    let speechRate: Int?

    init(voice: String?, speechRate: Int?) {
        self.voice = voice
        self.speechRate = speechRate
    }

    func notify(title: String, body: String) {
        let script = "display notification \(body.appleScriptQuoted) with title \(title.appleScriptQuoted)"
        _ = try? runTextProcess(
            executable: "/usr/bin/osascript",
            arguments: ["-e", script],
            stdin: nil,
            timeout: 5
        )
    }

    func beep(_ name: String, volume: Double = 1.0) {
        let path = "/System/Library/Sounds/\(name).aiff"
        guard FileManager.default.fileExists(atPath: path) else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/afplay")
        process.arguments = ["-v", String(volume), path]
        process.terminationHandler = { finished in
            Self.playerQueue.async {
                Self.activePlayers.removeAll { $0 === finished }
            }
        }
        Self.playerQueue.async {
            Self.activePlayers.append(process)
        }
        try? process.run()
    }

    func speak(_ text: String) {
        _ = speakBlocking(text)
    }

    func speakBlocking(_ text: String) -> Bool {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("airpods-agent-speech-\(UUID().uuidString).txt")
        try? text.write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }

        var args: [String] = []
        if let voice {
            args += ["-v", voice]
        }
        if let speechRate {
            args += ["-r", String(speechRate)]
        }
        args += ["-f", file.path]

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        process.arguments = args
        process.standardOutput = Pipe()
        process.standardError = Pipe()

        do {
            try process.run()
        } catch {
            return false
        }

        speechQueue.sync {
            activeSpeechProcess = process
        }
        process.waitUntilExit()
        speechQueue.sync {
            if activeSpeechProcess === process {
                activeSpeechProcess = nil
            }
        }
        return process.terminationStatus == 0
    }

    func cancelSpeaking() {
        speechQueue.sync {
            if let activeSpeechProcess, activeSpeechProcess.isRunning {
                activeSpeechProcess.terminate()
            }
            activeSpeechProcess = nil
        }
    }
}

private extension String {
    var appleScriptQuoted: String {
        "\"" + replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}
