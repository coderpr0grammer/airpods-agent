import Foundation

struct Config {
    var agent: AgentKind = findExecutable("codex") == nil ? .claude : .codex
    var workspace: String = FileManager.default.currentDirectoryPath
    var model: String?
    var transcriber: TranscriberKind = ProcessInfo.processInfo.environment["OPENAI_API_KEY"] == nil ? .apple : .openAI
    var audioDevice: String = "default"
    var voice: String?
    var speechRate: Int?
    var shouldListAudioDevices = false
    var debugMediaKeys = false
    var voiceActivated = false
    var injectTranscripts = false
    var injectTargetBundleID: String?
    var speakOutputFile: String?
    var claudeHookOutputFile: String?
    var autoStopSilenceSeconds: TimeInterval = 0
    var autoStopThresholdDB: Float = -42
    var initialSilenceTimeoutSeconds: TimeInterval = 8

    static func parse(_ arguments: [String]) throws -> Config {
        var config = Config()
        var index = 1
        var autoStopConfigured = false
        var initialSilenceConfigured = false

        while index < arguments.count {
            let arg = arguments[index]
            switch arg {
            case "--agent":
                index += 1
                guard index < arguments.count, let kind = AgentKind(rawValue: arguments[index]) else {
                    throw AirPodsAgentError.usage("Expected --agent codex|claude|echo")
                }
                config.agent = kind
            case "--workspace":
                index += 1
                guard index < arguments.count else {
                    throw AirPodsAgentError.usage("Expected path after --workspace")
                }
                config.workspace = NSString(string: arguments[index]).expandingTildeInPath
            case "--model":
                index += 1
                guard index < arguments.count else {
                    throw AirPodsAgentError.usage("Expected model after --model")
                }
                config.model = arguments[index]
            case "--transcriber":
                index += 1
                guard index < arguments.count, let kind = TranscriberKind(rawValue: arguments[index]) else {
                    throw AirPodsAgentError.usage("Expected --transcriber apple|openai")
                }
                config.transcriber = kind
            case "--audio-device":
                index += 1
                guard index < arguments.count else {
                    throw AirPodsAgentError.usage("Expected input selector after --audio-device")
                }
                config.audioDevice = arguments[index]
            case "--voice":
                index += 1
                guard index < arguments.count else {
                    throw AirPodsAgentError.usage("Expected macOS voice name after --voice")
                }
                config.voice = arguments[index]
            case "--speech-rate":
                index += 1
                guard index < arguments.count, let rate = Int(arguments[index]), rate > 0 else {
                    throw AirPodsAgentError.usage("Expected positive words-per-minute value after --speech-rate")
                }
                config.speechRate = rate
            case "--list-audio-devices":
                config.shouldListAudioDevices = true
            case "--debug-media-keys":
                config.debugMediaKeys = true
            case "--voice-activated", "--hands-free":
                config.voiceActivated = true
            case "--inject-transcripts":
                config.injectTranscripts = true
                config.voiceActivated = true
            case "--inject-target-bundle-id":
                index += 1
                guard index < arguments.count else {
                    throw AirPodsAgentError.usage("Expected bundle id after --inject-target-bundle-id")
                }
                config.injectTargetBundleID = arguments[index]
            case "--speak-output-file":
                index += 1
                guard index < arguments.count else {
                    throw AirPodsAgentError.usage("Expected path after --speak-output-file")
                }
                config.speakOutputFile = NSString(string: arguments[index]).expandingTildeInPath
                config.voiceActivated = true
            case "--claude-stop-hook", "--claude-hook":
                index += 1
                guard index < arguments.count else {
                    throw AirPodsAgentError.usage("Expected output path after --claude-stop-hook")
                }
                config.claudeHookOutputFile = NSString(string: arguments[index]).expandingTildeInPath
            case "--auto-stop-silence":
                index += 1
                guard index < arguments.count, let value = TimeInterval(arguments[index]) else {
                    throw AirPodsAgentError.usage("Expected seconds after --auto-stop-silence")
                }
                config.autoStopSilenceSeconds = value
                autoStopConfigured = true
            case "--auto-stop-threshold":
                index += 1
                guard index < arguments.count, let value = Float(arguments[index]) else {
                    throw AirPodsAgentError.usage("Expected dB value after --auto-stop-threshold")
                }
                config.autoStopThresholdDB = value
            case "--initial-silence-timeout":
                index += 1
                guard index < arguments.count, let value = TimeInterval(arguments[index]) else {
                    throw AirPodsAgentError.usage("Expected seconds after --initial-silence-timeout")
                }
                config.initialSilenceTimeoutSeconds = value
                initialSilenceConfigured = true
            case "--no-auto-stop":
                config.autoStopSilenceSeconds = 0
                autoStopConfigured = true
            case "--help", "-h":
                throw AirPodsAgentError.usage(Self.help)
            default:
                throw AirPodsAgentError.usage("Unknown argument: \(arg)\n\n\(Self.help)")
            }
            index += 1
        }

        if config.voiceActivated {
            if !autoStopConfigured {
                config.autoStopSilenceSeconds = 1.6
            }
            if !initialSilenceConfigured {
                config.initialSilenceTimeoutSeconds = 0
            }
        }

        return config
    }

    static let help = """
    Usage:
      airpods-agent [options]

    Options:
      --agent codex|claude|echo       Agent backend. Defaults to codex when installed.
      --workspace PATH                Workspace passed to the coding agent. Defaults to cwd.
      --model MODEL                   Optional model passed through to the agent CLI.
      --transcriber apple|openai      Apple Speech or OpenAI audio transcription.
      --audio-device DEVICE           Audio input selector. Native recording currently uses default.
      --list-audio-devices            Print CoreAudio input devices and exit.
      --debug-media-keys              Log every system media-key event the app receives.
      --voice-activated               Continuously listen, segment speech by silence, and send automatically.
      --inject-transcripts            Voice sidecar mode: paste transcripts into the foreground app.
      --inject-target-bundle-id ID    Only inject when this bundle id is frontmost. Use "frontmost" at launch.
      --speak-output-file PATH        Speak JSONL assistant messages appended to this file.
      --claude-hook PATH              Claude Code hook mode: append speakable hook event and exit.
      --claude-stop-hook PATH         Alias for --claude-hook.
      --auto-stop-silence SECONDS     Stop after this much silence. Default: off, 1.6 in voice mode.
      --auto-stop-threshold DB        Silence threshold in dB. Default: -42.
      --initial-silence-timeout SEC   Stop if no speech starts. Default: 8, off in voice mode.
      --no-auto-stop                  Disable voice-activity auto-stop.
      --voice NAME                    macOS say voice, for example Samantha.
      --speech-rate WPM               macOS say speech rate. Try 220, 260, or 300.

    Controls:
      AirPods stem / play-pause key   Toggle recording when media-key capture is permitted.
      Return                          Toggle recording from the terminal.
      t your message                  Send typed text without recording.
      q                               Quit.

    Notes:
      Set AirPods as the current macOS input and output device before starting.
      For AirPods stem control, grant Accessibility permission to your terminal app.
      For recording, grant Microphone permission to your terminal app.
    """
}
