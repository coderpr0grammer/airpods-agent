import Foundation

do {
    let config = try Config.parse(CommandLine.arguments)
    if let outputPath = config.claudeHookOutputFile {
        try ClaudeStopHook.appendEventMessage(to: outputPath)
        exit(0)
    }
    if config.shouldListAudioDevices {
        print(try AudioRecorder.listDevices())
        exit(0)
    }
    let app = AirPodsAgent(config: config)
    try app.start()
    RunLoop.main.run()
} catch let error as AirPodsAgentError {
    print(error.description)
    if case .usage = error {
        exit(0)
    }
    exit(1)
} catch {
    print("Error: \(error.localizedDescription)")
    exit(1)
}

final class AirPodsAgent {
    private let startRecordingSound = "Ping"
    private let stopRecordingSound = "Pop"
    private let listeningReadySound = "Glass"
    private let config: Config
    private let recorder: AudioRecorder
    private let transcriber: Transcriber
    private let agent: AgentClient
    private let speaker: Speaker
    private let injectionTargetBundleID: String?
    private var monitor: MediaKeyMonitor?
    private var remoteCommandReceiver: RemoteCommandReceiver?
    private var transcript: [ConversationTurn] = []
    private let queue = DispatchQueue(label: "airpods-agent.actions")
    private var isBusy = false
    private var lastToggleAt = Date.distantPast
    private var autoStopTimer: DispatchSourceTimer?
    private var recordingStartedAt: Date?
    private var heardSpeech = false
    private var voiceStartedAt: Date?
    private var silenceStartedAt: Date?
    private var isSpeaking = false
    private var speechStartedAt: Date?
    private var speechChunks: [String] = []
    private var currentSpeechChunkIndex = 0
    private var interruptedSpeechChunks: [String]?
    private var interruptedSpeechResumeIndex = 0
    private var outputWatchTimer: DispatchSourceTimer?
    private var outputWatchOffset: UInt64 = 0
    private var outputWatchBuffer = ""
    private var awaitingPromptSelection = false
    private var promptSelectionStartedAt: Date?
    private let promptSelectionTimeout: TimeInterval = 60

    init(config: Config) {
        self.config = config
        recorder = AudioRecorder(device: config.audioDevice)
        transcriber = TranscriberFactory.make(config.transcriber)
        agent = AgentClient(kind: config.agent, workspace: config.workspace, model: config.model)
        speaker = Speaker(voice: config.voice, speechRate: config.speechRate)
        if config.injectTargetBundleID == "frontmost" {
            injectionTargetBundleID = TranscriptInjector.frontmostBundleIdentifier()
        } else {
            injectionTargetBundleID = config.injectTargetBundleID
        }
    }

    func start() throws {
        printBanner()

        let remoteCommandReceiver = RemoteCommandReceiver(debug: config.debugMediaKeys) { [weak self] command in
            self?.toggleRecordingFromAnyThread(source: "remote command \(command)")
        }
        self.remoteCommandReceiver = remoteCommandReceiver
        let remoteStatus = remoteCommandReceiver.start()
        print("Remote command center: ready (\(remoteStatus)).")

        let monitor = MediaKeyMonitor(debug: config.debugMediaKeys) { [weak self] in
            self?.toggleRecordingFromAnyThread(source: "media key")
        }
        self.monitor = monitor
        if monitor.start() {
            print("Media-key event tap: ready as fallback.")
        } else {
            print("Media-key event tap: unavailable. Grant Accessibility permission, then restart.")
        }

        startStdinLoop()
        if let speakOutputFile = config.speakOutputFile {
            startOutputWatcher(path: speakOutputFile)
        }
        if config.voiceActivated {
            queue.async { [weak self] in
                print("Voice-activated listening is on. Start talking; pause to send.")
                self?.startRecording(playCue: false)
            }
        }
    }

    private func printBanner() {
        print("""

        AirPods Agent
        -------------
        Agent: \(config.agent.rawValue)
        Workspace: \(config.workspace)
        Transcriber: \(config.transcriber.rawValue)
        Audio input: \(config.audioDevice)
        Start sound: \(startRecordingSound)
        Stop sound: \(stopRecordingSound)
        Auto-stop: \(config.autoStopSilenceSeconds > 0 ? "\(config.autoStopSilenceSeconds)s silence" : "off")
        Voice activated: \(config.voiceActivated ? "on" : "off")
        Inject transcripts: \(config.injectTranscripts ? "on" : "off")
        Inject target: \(injectionTargetBundleID ?? "any frontmost app")
        Speak output file: \(config.speakOutputFile ?? "off")

        Connect AirPods and select them as macOS input/output.
        Press AirPods stem/play-pause or Return to start recording; press again to stop.
        Type "t your message" to send text, "q" to quit.

        """)
    }

    private func startStdinLoop() {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            while let line = readLine() {
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed == "q" {
                    print("Bye.")
                    exit(0)
                } else if trimmed.hasPrefix("t ") {
                    let text = String(trimmed.dropFirst(2))
                    self?.submitText(text)
                } else {
                    self?.toggleRecordingFromAnyThread(source: "Return key")
                }
            }
        }
    }

    private func toggleRecordingFromAnyThread(source: String) {
        queue.async { [weak self] in
            guard let self else { return }
            let now = Date()
            guard now.timeIntervalSince(self.lastToggleAt) > 0.45 else {
                print("Ignored duplicate \(source) press.")
                return
            }
            self.lastToggleAt = now

            print("Trigger received: \(source)")
            if self.isBusy {
                print("Busy with the agent. Hold that thought for a moment.")
                return
            }

            if self.recorder.hasRecordingSession {
                self.stopRecordingAndSubmit(playCue: true)
            } else {
                self.startRecording(playCue: true)
            }
        }
    }

    private func startRecording(playCue: Bool = true) {
        do {
            let url = try recorder.start()
            remoteCommandReceiver?.reassertNowPlaying(reason: "recording started")
            if playCue {
                speaker.beep(startRecordingSound, volume: 1.8)
            }
            print("Recording to \(url.path)")
            if config.autoStopSilenceSeconds > 0 {
                startAutoStopTimer()
                print("Pause for \(config.autoStopSilenceSeconds)s to stop and transcribe.")
            } else {
                print("Press again to stop and transcribe.")
            }
        } catch {
            print("Could not start recording: \(error)")
        }
    }

    private func stopRecordingAndSubmit(playCue: Bool = true) {
        stopAutoStopTimer()
        do {
            let recording = try recorder.stop()
            remoteCommandReceiver?.reassertNowPlaying(reason: "recording stopped")
            if playCue {
                speaker.beep(stopRecordingSound, volume: 1.8)
            }
            print(String(format: "Recorded %.1fs, %lld bytes", recording.duration, recording.bytes))
            print("Transcribing with \(config.transcriber.rawValue)...")
            isBusy = true

            Task {
                do {
                    let text = try await transcriber.transcribe(recording.url)
                    try? FileManager.default.removeItem(at: recording.url)
                    print("Transcript: \(text)")
                    queue.async { [weak self] in
                        self?.handleTranscript(text)
                    }
                } catch {
                    queue.async { [weak self] in
                        guard let self else { return }
                        self.isBusy = false
                        print("Transcription failed: \(error)")
                        if self.config.voiceActivated {
                            self.startRecordingIfNeededForVoiceMode()
                        } else {
                            self.speaker.notify(title: "AirPods Agent", body: "Transcription failed.")
                        }
                    }
                }
            }
        } catch {
            print("Could not stop recording: \(error)")
            if config.voiceActivated {
                startRecordingIfNeededForVoiceMode()
            }
        }
    }

    private func startAutoStopTimer() {
        stopAutoStopTimer()
        recordingStartedAt = Date()
        heardSpeech = false
        voiceStartedAt = nil
        silenceStartedAt = nil

        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 0.4, repeating: 0.15)
        timer.setEventHandler { [weak self] in
            self?.checkAutoStop()
        }
        timer.resume()
        autoStopTimer = timer
    }

    private func stopAutoStopTimer() {
        autoStopTimer?.cancel()
        autoStopTimer = nil
        recordingStartedAt = nil
        heardSpeech = false
        voiceStartedAt = nil
        silenceStartedAt = nil
    }

    private func checkAutoStop() {
        guard recorder.hasRecordingSession,
              config.autoStopSilenceSeconds > 0,
              let recordingStartedAt else {
            return
        }

        let now = Date()
        let elapsed = now.timeIntervalSince(recordingStartedAt)
        guard elapsed > 0.7, let power = recorder.averagePower() else {
            return
        }

        let hasVoice = power > config.autoStopThresholdDB
        if hasVoice {
            if isSpeaking && canBargeIn(now: now) {
                interruptSpeechForBargeIn()
            }
            if voiceStartedAt == nil {
                voiceStartedAt = now
            }
            if let voiceStartedAt, now.timeIntervalSince(voiceStartedAt) >= 0.35 {
                heardSpeech = true
            }
            silenceStartedAt = nil
            return
        }

        voiceStartedAt = nil

        if heardSpeech {
            if silenceStartedAt == nil {
                silenceStartedAt = now
            }
            if let silenceStartedAt,
               now.timeIntervalSince(silenceStartedAt) >= config.autoStopSilenceSeconds {
                print("Auto-stop: detected \(config.autoStopSilenceSeconds)s of silence.")
                stopRecordingAndSubmit(playCue: false)
            }
        } else if config.initialSilenceTimeoutSeconds > 0 && elapsed >= config.initialSilenceTimeoutSeconds {
            print("Auto-stop: no speech detected after \(config.initialSilenceTimeoutSeconds)s.")
            stopRecordingAndSubmit(playCue: false)
        }
    }

    private func interruptSpeechForBargeIn() {
        guard isSpeaking else { return }
        print("Barge-in detected. Stopping speech.")
        interruptedSpeechChunks = speechChunks
        interruptedSpeechResumeIndex = currentSpeechChunkIndex
        isSpeaking = false
        speaker.cancelSpeaking()
    }

    private func submitText(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            queue.async { [weak self] in
                guard let self else { return }
                self.isBusy = false
                print("No speech detected.")
                if self.config.voiceActivated {
                    self.startRecordingIfNeededForVoiceMode()
                }
            }
            return
        }

        queue.async { [weak self] in
            guard let self else { return }
            self.isBusy = true
            self.transcript.append(ConversationTurn(role: "User", text: trimmed))
            print("You: \(trimmed)")
            print("Agent is working...")

            do {
                let response = try self.agent.ask(trimmed, transcript: self.transcript)
                self.transcript.append(ConversationTurn(role: "Agent", text: response))
                self.isBusy = false
                print("\nAgent: \(response)\n")
                self.speaker.notify(title: "AirPods Agent", body: "Agent finished.")
                if self.config.voiceActivated {
                    self.speakResponseWithBargeIn(response)
                } else {
                    self.speaker.speak(response)
                    print("Ready.")
                }
            } catch {
                self.isBusy = false
                print("Agent failed: \(error)")
                self.speaker.notify(title: "AirPods Agent", body: "Agent failed.")
                if self.config.voiceActivated {
                    self.startRecordingIfNeededForVoiceMode()
                }
            }
        }
    }

    private func handleTranscript(_ text: String) {
        isBusy = false
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if config.injectTranscripts {
            if handlePromptSelectionIfNeeded(trimmed) {
                startRecordingIfNeededForVoiceMode()
                return
            }
            do {
                try TranscriptInjector.inject(trimmed, targetBundleID: injectionTargetBundleID)
                print("Injected transcript.")
            } catch {
                print("Transcript injection failed: \(error)")
            }
            startRecordingIfNeededForVoiceMode()
            return
        }

        if isContinueCommand(trimmed), let interruptedSpeechChunks {
            print("Continuing previous response.")
            speakChunksWithBargeIn(interruptedSpeechChunks, from: interruptedSpeechResumeIndex)
            return
        }

        interruptedSpeechChunks = nil
        interruptedSpeechResumeIndex = 0
        submitText(trimmed)
    }

    /// While an on-screen menu (e.g. a Claude Code permission prompt) is
    /// waiting, turn the spoken transcript into a single menu keystroke instead
    /// of pasting it as text. Returns true when the input was consumed as a
    /// selection; false to let it fall through to normal injection.
    private func handlePromptSelectionIfNeeded(_ text: String) -> Bool {
        guard awaitingPromptSelection else { return false }

        if let startedAt = promptSelectionStartedAt,
           Date().timeIntervalSince(startedAt) > promptSelectionTimeout {
            awaitingPromptSelection = false
            promptSelectionStartedAt = nil
            return false
        }

        guard let option = Self.parsePromptSelection(text) else {
            // Not a recognizable choice; let the user dictate a custom answer.
            return false
        }

        do {
            try TranscriptInjector.selectOption(option, targetBundleID: injectionTargetBundleID)
            awaitingPromptSelection = false
            promptSelectionStartedAt = nil
            print("Selected prompt option \(option).")
            let word = Self.optionWord(option)
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                self?.speaker.speak("Okay, option \(word).")
            }
            return true
        } catch {
            print("Prompt option selection failed: \(error)")
            return false
        }
    }

    /// Map a spoken phrase to a menu option number (1, 2, or 3), accepting both
    /// explicit numbers/ordinals and the natural-language answers people give to
    /// the standard "allow / allow and remember / decline" permission prompt.
    private static func parsePromptSelection(_ text: String) -> Int? {
        let normalized = text.lowercased()
        guard !normalized.isEmpty else { return nil }

        if matches(normalized, ["three", "third", "option 3", "number 3", "3"]) { return 3 }
        if matches(normalized, ["two", "second", "option 2", "number 2", "2"]) { return 2 }
        if matches(normalized, ["one", "first", "option 1", "number 1", "1"]) { return 1 }

        if matches(normalized, ["don't ask", "dont ask", "always", "remember", "allow all", "yes and"]) { return 2 }
        if matches(normalized, ["no", "nope", "deny", "reject", "cancel", "decline", "do not", "stop"]) { return 3 }
        if matches(normalized, ["yes", "yeah", "yep", "sure", "approve", "allow", "okay", "ok", "proceed", "go ahead", "do it", "accept", "confirm"]) { return 1 }

        return nil
    }

    /// Whole-word match for single tokens (so "no" does not match "now"), and
    /// substring match for multi-word phrases like "don't ask".
    private static func matches(_ text: String, _ needles: [String]) -> Bool {
        let words = Set(text.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
        for needle in needles {
            if needle.contains(" ") {
                if text.contains(needle) { return true }
            } else if words.contains(needle) {
                return true
            }
        }
        return false
    }

    private static func optionWord(_ number: Int) -> String {
        switch number {
        case 1: return "one"
        case 2: return "two"
        case 3: return "three"
        default: return "\(number)"
        }
    }

    private func isContinueCommand(_ text: String) -> Bool {
        let normalized = text
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        return normalized == "continue" ||
            normalized == "go on" ||
            normalized == "keep going" ||
            normalized == "resume"
    }

    private func speakResponseWithBargeIn(_ response: String) {
        interruptedSpeechChunks = nil
        interruptedSpeechResumeIndex = 0
        speakChunksWithBargeIn(splitForSpeech(response), from: 0)
    }

    private func speakChunksWithBargeIn(_ chunks: [String], from startIndex: Int) {
        guard !chunks.isEmpty else {
            print("Listening again.")
            startRecordingIfNeededForVoiceMode()
            return
        }

        startRecordingIfNeededForVoiceMode()

        speechChunks = chunks
        currentSpeechChunkIndex = min(startIndex, chunks.count - 1)
        isSpeaking = true
        speechStartedAt = Date()

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            var completed = true
            var index = max(0, startIndex)

            while index < chunks.count {
                self.queue.sync {
                    self.currentSpeechChunkIndex = index
                }

                let didFinishChunk = self.speaker.speakBlocking(chunks[index])
                if !didFinishChunk {
                    completed = false
                    break
                }
                index += 1
            }

            self.queue.async { [weak self] in
                guard let self else { return }
                if completed {
                    self.isSpeaking = false
                    self.speechStartedAt = nil
                    self.speechChunks = []
                    self.currentSpeechChunkIndex = 0
                    self.interruptedSpeechChunks = nil
                    self.interruptedSpeechResumeIndex = 0
                    print("Listening again.")
                    self.startRecordingIfNeededForVoiceMode()
                    if self.config.voiceActivated {
                        self.speaker.beep(self.listeningReadySound, volume: 1.4)
                    }
                } else if self.interruptedSpeechChunks == nil {
                    self.interruptedSpeechChunks = chunks
                    self.interruptedSpeechResumeIndex = min(index, chunks.count - 1)
                    self.isSpeaking = false
                    self.speechStartedAt = nil
                }
            }
        }
    }

    private func canBargeIn(now: Date) -> Bool {
        guard let speechStartedAt else { return true }
        return now.timeIntervalSince(speechStartedAt) >= 1.25
    }

    private func startRecordingIfNeededForVoiceMode() {
        guard config.voiceActivated, !recorder.hasRecordingSession, !isBusy else { return }
        startRecording(playCue: false)
    }

    private func splitForSpeech(_ text: String) -> [String] {
        [text.trimmingCharacters(in: .whitespacesAndNewlines)].filter { !$0.isEmpty }
    }

    private func startOutputWatcher(path: String) {
        let url = URL(fileURLWithPath: path)
        FileManager.default.createFile(atPath: url.path, contents: nil)
        outputWatchOffset = fileSize(url)

        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 0.5, repeating: 0.5)
        timer.setEventHandler { [weak self] in
            self?.readNewSpokenOutput(from: url)
        }
        timer.resume()
        outputWatchTimer = timer
    }

    private func readNewSpokenOutput(from url: URL) {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? handle.close() }

        do {
            // If the file shrank (e.g. it was truncated or rotated), our saved
            // offset is now past the end and we'd read nothing forever. Re-sync.
            let currentSize = fileSize(url)
            if currentSize < outputWatchOffset {
                outputWatchOffset = 0
                outputWatchBuffer = ""
            }

            try handle.seek(toOffset: outputWatchOffset)
            let data = handle.readDataToEndOfFile()
            outputWatchOffset += UInt64(data.count)
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }

            outputWatchBuffer += text
            let lines = outputWatchBuffer.split(separator: "\n", omittingEmptySubsequences: false)
            if outputWatchBuffer.hasSuffix("\n") {
                outputWatchBuffer = ""
                for line in lines where !line.isEmpty {
                    speakOutputRecord(String(line))
                }
            } else {
                outputWatchBuffer = lines.last.map(String.init) ?? ""
                for line in lines.dropLast() where !line.isEmpty {
                    speakOutputRecord(String(line))
                }
            }
        } catch {
            return
        }
    }

    private func speakOutputRecord(_ line: String) {
        guard let data = line.data(using: .utf8),
              let record = try? JSONDecoder().decode(SpokenOutputRecord.self, from: data),
              !record.message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return
        }

        if record.isPrompt {
            awaitingPromptSelection = true
            promptSelectionStartedAt = Date()
            print("Awaiting voice selection for on-screen prompt.")
        } else {
            // Any other event means an earlier prompt is no longer waiting.
            awaitingPromptSelection = false
            promptSelectionStartedAt = nil
        }

        print("Speaking Claude output.")
        speakResponseWithBargeIn(record.message)
    }

    private func fileSize(_ url: URL) -> UInt64 {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return attributes?[.size] as? UInt64 ?? 0
    }
}
