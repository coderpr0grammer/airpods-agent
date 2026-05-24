import AVFoundation
import CoreAudio
import Foundation

final class AudioRecorder {
    private var recorder: AVAudioRecorder?
    private var startedAt: Date?
    private(set) var currentURL: URL?
    private let device: String

    init(device: String = "default") {
        self.device = device
    }

    static func listDevices() throws -> String {
        let devices = try CoreAudioDevices.inputDevices()
        guard !devices.isEmpty else {
            return "No CoreAudio input devices were reported. Check macOS microphone/privacy settings and whether this process is running in a sandbox."
        }

        return devices.map { device in
            let marker = device.isDefault ? "*" : " "
            let uid = device.uid.isEmpty ? "unknown-uid" : device.uid
            return "\(marker) \(device.id): \(device.name) [\(uid)]"
        }.joined(separator: "\n")
    }

    var isRecording: Bool {
        recorder?.isRecording == true
    }

    var hasRecordingSession: Bool {
        recorder != nil
    }

    func averagePower() -> Float? {
        guard let recorder, recorder.isRecording else { return nil }
        recorder.updateMeters()
        return recorder.averagePower(forChannel: 0)
    }

    func start() throws -> URL {
        guard recorder == nil else {
            throw AirPodsAgentError.invalidState("Already recording.")
        }
        guard device == "default" || device.isEmpty else {
            throw AirPodsAgentError.runtime("Native recording uses the current macOS default input. Set AirPods as the system input device, or run with --audio-device default.")
        }

        try Self.ensureMicrophoneAccess()

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("airpods-agent-\(UUID().uuidString).wav")

        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 16_000.0,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsFloatKey: false
        ]

        let recorder = try AVAudioRecorder(url: url, settings: settings)
        recorder.isMeteringEnabled = true
        recorder.prepareToRecord()

        guard recorder.record() else {
            throw AirPodsAgentError.runtime("AVAudioRecorder could not start. Check the current macOS input device and Microphone permission for your terminal.")
        }

        self.recorder = recorder
        self.startedAt = Date()
        currentURL = url
        return url
    }

    func stop() throws -> Recording {
        guard let recorder, let currentURL else {
            throw AirPodsAgentError.invalidState("Not recording.")
        }

        let duration = max(recorder.currentTime, startedAt.map { Date().timeIntervalSince($0) } ?? 0)
        recorder.stop()
        clearState()

        guard FileManager.default.fileExists(atPath: currentURL.path) else {
            throw AirPodsAgentError.runtime("Recording failed. Check macOS Microphone permission and the current input device.")
        }

        let bytes = (try? FileManager.default.attributesOfItem(atPath: currentURL.path)[.size] as? Int64) ?? 0
        guard bytes > 1024 else {
            throw AirPodsAgentError.runtime("Recording file is empty or too small (\(bytes) bytes). The selected microphone may not be producing audio.")
        }

        return Recording(url: currentURL, bytes: bytes, duration: duration)
    }

    private static func ensureMicrophoneAccess() throws {
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        switch status {
        case .authorized:
            return
        case .notDetermined:
            let semaphore = DispatchSemaphore(value: 0)
            var granted = false
            AVCaptureDevice.requestAccess(for: .audio) { allowed in
                granted = allowed
                semaphore.signal()
            }
            semaphore.wait()
            if granted { return }
            throw AirPodsAgentError.runtime("Microphone access was denied.")
        case .denied, .restricted:
            throw AirPodsAgentError.runtime("Microphone access is \(status == .denied ? "denied" : "restricted"). Enable it for your terminal in System Settings -> Privacy & Security -> Microphone.")
        @unknown default:
            throw AirPodsAgentError.runtime("Unknown microphone permission state.")
        }
    }

    private func clearState() {
        recorder = nil
        startedAt = nil
        currentURL = nil
    }
}

struct Recording {
    let url: URL
    let bytes: Int64
    let duration: TimeInterval
}

private struct CoreAudioDevice {
    let id: AudioDeviceID
    let name: String
    let uid: String
    let isDefault: Bool
}

private enum CoreAudioDevices {
    static func inputDevices() throws -> [CoreAudioDevice] {
        let ids = try allDeviceIDs()
        let defaultID = defaultInputDeviceID()
        return ids.compactMap { id in
            guard hasInputStreams(id) else { return nil }
            return CoreAudioDevice(
                id: id,
                name: deviceString(id, selector: kAudioObjectPropertyName) ?? "Unknown input",
                uid: deviceString(id, selector: kAudioDevicePropertyDeviceUID) ?? "",
                isDefault: id == defaultID
            )
        }
    }

    private static func allDeviceIDs() throws -> [AudioDeviceID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        var status = AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size)
        guard status == noErr else {
            throw AirPodsAgentError.runtime("CoreAudio could not list devices: \(status)")
        }

        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var ids = [AudioDeviceID](repeating: 0, count: count)
        status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids)
        guard status == noErr else {
            throw AirPodsAgentError.runtime("CoreAudio could not read devices: \(status)")
        }
        return ids
    }

    private static func defaultInputDeviceID() -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id)
        return status == noErr ? id : nil
    }

    private static func hasInputStreams(_ id: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        let status = AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size)
        return status == noErr && size > 0
    }

    private static func deviceString(_ id: AudioDeviceID, selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: CFString?
        var size = UInt32(MemoryLayout<CFString?>.size)
        let status = withUnsafeMutablePointer(to: &value) { pointer in
            AudioObjectGetPropertyData(id, &address, 0, nil, &size, pointer)
        }
        guard status == noErr else { return nil }
        return value as String?
    }
}
