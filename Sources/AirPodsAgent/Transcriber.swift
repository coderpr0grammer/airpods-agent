import Foundation
@preconcurrency import Speech

enum TranscriberKind: String {
    case apple
    case openAI = "openai"
}

protocol Transcriber {
    func transcribe(_ audioURL: URL) async throws -> String
}

struct TranscriberFactory {
    static func make(_ kind: TranscriberKind) -> Transcriber {
        switch kind {
        case .apple:
            return AppleSpeechTranscriber()
        case .openAI:
            return OpenAITranscriber()
        }
    }
}

struct AppleSpeechTranscriber: Transcriber {
    func transcribe(_ audioURL: URL) async throws -> String {
        let status = await requestSpeechAuthorization()
        guard status == .authorized else {
            throw AirPodsAgentError.runtime("Speech recognition is not authorized. Grant Speech Recognition permission or run with --transcriber openai and OPENAI_API_KEY.")
        }

        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US")), recognizer.isAvailable else {
            throw AirPodsAgentError.runtime("Apple Speech recognizer is unavailable right now.")
        }

        return try await withCheckedThrowingContinuation { continuation in
            let request = SFSpeechURLRecognitionRequest(url: audioURL)
            request.shouldReportPartialResults = false

            var didResume = false
            let task = recognizer.recognitionTask(with: request) { result, error in
                if let result, result.isFinal, !didResume {
                    didResume = true
                    continuation.resume(returning: result.bestTranscription.formattedString)
                } else if let error, !didResume {
                    didResume = true
                    continuation.resume(throwing: error)
                }
            }

            DispatchQueue.global().asyncAfter(deadline: .now() + 45) {
                if !didResume {
                    didResume = true
                    task.cancel()
                    continuation.resume(throwing: AirPodsAgentError.runtime("Transcription timed out."))
                }
            }
        }
    }

    private func requestSpeechAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status)
            }
        }
    }
}

struct OpenAITranscriber: Transcriber {
    func transcribe(_ audioURL: URL) async throws -> String {
        guard ProcessInfo.processInfo.environment["OPENAI_API_KEY"] != nil else {
            throw AirPodsAgentError.runtime("OPENAI_API_KEY is not set.")
        }

        let output = try runTextProcess(
            executable: findExecutable("curl") ?? "/usr/bin/curl",
            arguments: [
                "-sS",
                "https://api.openai.com/v1/audio/transcriptions",
                "-H", "Authorization: Bearer \(ProcessInfo.processInfo.environment["OPENAI_API_KEY"] ?? "")",
                "-F", "model=whisper-1",
                "-F", "file=@\(audioURL.path)",
                "-F", "response_format=json"
            ],
            stdin: nil,
            timeout: 120
        )

        let data = Data(output.utf8)
        if let response = try? JSONDecoder().decode(OpenAITranscriptionResponse.self, from: data) {
            return response.text
        }
        throw AirPodsAgentError.runtime("Could not parse OpenAI transcription response: \(output)")
    }
}

private struct OpenAITranscriptionResponse: Decodable {
    let text: String
}
