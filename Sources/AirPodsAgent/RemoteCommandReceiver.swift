import AVFoundation
import Foundation
import MediaPlayer

final class RemoteCommandReceiver {
    private var commandTokens: [Any] = []
    private var silentPlayer: AVAudioPlayer?
    private var silentURL: URL?
    private var reassertTimer: DispatchSourceTimer?
    private let debug: Bool
    private let onCommand: (String) -> Void

    init(debug: Bool, onCommand: @escaping (String) -> Void) {
        self.debug = debug
        self.onCommand = onCommand
    }

    func start() -> String {
        var notes: [String] = []
        do {
            try startSilentNowPlayingAudio()
            notes.append("silent Now Playing audio active")
        } catch {
            notes.append("silent Now Playing audio unavailable: \(error)")
        }
        configureNowPlayingInfo()
        configureRemoteCommands()
        startReassertTimer()
        return notes.joined(separator: "; ")
    }

    func stop() {
        reassertTimer?.cancel()
        reassertTimer = nil
        let center = MPRemoteCommandCenter.shared()
        for token in commandTokens {
            center.playCommand.removeTarget(token)
            center.pauseCommand.removeTarget(token)
            center.togglePlayPauseCommand.removeTarget(token)
            center.stopCommand.removeTarget(token)
            center.nextTrackCommand.removeTarget(token)
            center.previousTrackCommand.removeTarget(token)
        }
        commandTokens.removeAll()
        silentPlayer?.stop()
        silentPlayer = nil
        MPNowPlayingInfoCenter.default().playbackState = .stopped
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        if let silentURL {
            try? FileManager.default.removeItem(at: silentURL)
        }
        silentURL = nil
    }

    func reassertNowPlaying(reason: String) {
        if debug && reason != "periodic" {
            print("Remote command center reassert: \(reason)")
        }
        if let silentPlayer, !silentPlayer.isPlaying {
            _ = silentPlayer.play()
        }
        configureNowPlayingInfo()
    }

    private func configureRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()

        center.playCommand.isEnabled = true
        center.pauseCommand.isEnabled = true
        center.togglePlayPauseCommand.isEnabled = true
        center.stopCommand.isEnabled = true
        center.nextTrackCommand.isEnabled = true
        center.previousTrackCommand.isEnabled = true

        commandTokens.append(center.playCommand.addTarget { [weak self] _ in
            self?.handle("play")
            return .success
        })
        commandTokens.append(center.pauseCommand.addTarget { [weak self] _ in
            self?.handle("pause")
            return .success
        })
        commandTokens.append(center.togglePlayPauseCommand.addTarget { [weak self] _ in
            self?.handle("togglePlayPause")
            return .success
        })
        commandTokens.append(center.stopCommand.addTarget { [weak self] _ in
            self?.handle("stop")
            return .success
        })
        commandTokens.append(center.nextTrackCommand.addTarget { [weak self] _ in
            self?.handle("nextTrack")
            return .success
        })
        commandTokens.append(center.previousTrackCommand.addTarget { [weak self] _ in
            self?.handle("previousTrack")
            return .success
        })
    }

    private func handle(_ command: String) {
        if debug {
            print("Remote command received: \(command)")
        }
        reassertNowPlaying(reason: "handled \(command)")
        onCommand(command)
    }

    private func configureNowPlayingInfo() {
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: "AirPods Agent",
            MPMediaItemPropertyArtist: "Voice control for Codex",
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPNowPlayingInfoPropertyIsLiveStream: true,
            MPMediaItemPropertyPlaybackDuration: 86_400,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: 0,
            MPNowPlayingInfoPropertyPlaybackRate: 1.0
        ]
        MPNowPlayingInfoCenter.default().playbackState = .playing
    }

    private func startReassertTimer() {
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        timer.schedule(deadline: .now() + 2, repeating: 2)
        timer.setEventHandler { [weak self] in
            self?.reassertNowPlaying(reason: "periodic")
        }
        timer.resume()
        reassertTimer = timer
    }

    private func startSilentNowPlayingAudio() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("airpods-agent-silent-\(UUID().uuidString).wav")
        try Self.writeSilentWAV(to: url)

        let player = try AVAudioPlayer(contentsOf: url)
        player.numberOfLoops = -1
        player.volume = 0.001
        player.prepareToPlay()
        guard player.play() else {
            throw AirPodsAgentError.runtime("Could not start silent Now Playing audio.")
        }

        silentURL = url
        silentPlayer = player
    }

    private static func writeSilentWAV(to url: URL) throws {
        let sampleRate = 8_000
        let channels = 1
        let bitsPerSample = 16
        let seconds = 1
        let byteRate = sampleRate * channels * bitsPerSample / 8
        let blockAlign = channels * bitsPerSample / 8
        let dataSize = sampleRate * seconds * blockAlign
        let riffSize = 36 + dataSize

        var data = Data()
        data.appendASCII("RIFF")
        data.appendUInt32LE(UInt32(riffSize))
        data.appendASCII("WAVE")
        data.appendASCII("fmt ")
        data.appendUInt32LE(16)
        data.appendUInt16LE(1)
        data.appendUInt16LE(UInt16(channels))
        data.appendUInt32LE(UInt32(sampleRate))
        data.appendUInt32LE(UInt32(byteRate))
        data.appendUInt16LE(UInt16(blockAlign))
        data.appendUInt16LE(UInt16(bitsPerSample))
        data.appendASCII("data")
        data.appendUInt32LE(UInt32(dataSize))
        data.append(Data(repeating: 0, count: dataSize))
        try data.write(to: url, options: .atomic)
    }
}

private extension Data {
    mutating func appendASCII(_ text: String) {
        append(contentsOf: text.utf8)
    }

    mutating func appendUInt16LE(_ value: UInt16) {
        append(UInt8(value & 0x00FF))
        append(UInt8((value & 0xFF00) >> 8))
    }

    mutating func appendUInt32LE(_ value: UInt32) {
        append(UInt8(value & 0x000000FF))
        append(UInt8((value & 0x0000FF00) >> 8))
        append(UInt8((value & 0x00FF0000) >> 16))
        append(UInt8((value & 0xFF000000) >> 24))
    }
}
