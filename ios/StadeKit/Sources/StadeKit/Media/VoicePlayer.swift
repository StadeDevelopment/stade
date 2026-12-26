import AVFoundation
import Foundation

@MainActor
@Observable
public final class VoicePlayer: NSObject, AVAudioPlayerDelegate {
    public private(set) var playing: String?
    public private(set) var isPaused = false
    public private(set) var progress = 0.0

    private var player: AVAudioPlayer?
    private var ticker: Task<Void, Never>?
    private var request = 0

    public override init() { super.init() }

    public func isPlaying(_ id: String) -> Bool { playing == id && !isPaused }

    public func toggle(_ note: VoiceNote, id: String) async throws {
        if playing == id, let player {
            if isPaused { player.play() } else { player.pause() }
            isPaused.toggle()
            return
        }
        stop()
        request += 1
        let current = request
        let audio = try await Task.detached(priority: .userInitiated) { WaveFile.encode(try note.samples()) }.value
        guard current == request else { return }
        guard let player = try? AVAudioPlayer(data: audio), player.duration > 0 else { throw VoiceFailure.unreadable }
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setCategory(.playback)
        try? AVAudioSession.sharedInstance().setActive(true)
        #endif
        player.delegate = self
        guard player.play() else { throw VoiceFailure.unavailable }
        self.player = player
        playing = id
        ticker = Task { [weak self] in
            while !Task.isCancelled, let self, let player = self.player {
                self.progress = min(1, player.currentTime / player.duration)
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }

    public func stop() {
        request += 1
        ticker?.cancel()
        ticker = nil
        player?.stop()
        player = nil
        guard playing != nil else { return }
        playing = nil
        isPaused = false
        progress = 0
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
    }

    public nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let finished = ObjectIdentifier(player)
        Task { @MainActor in
            if let current = self.player, ObjectIdentifier(current) == finished { self.stop() }
        }
    }
}

enum WaveFile {
    static func encode(_ samples: [Int16]) -> Data {
        let length = samples.count * 2
        func little(_ value: Int, _ bytes: Int) -> Data { Data((0..<bytes).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }) }
        var file = Data("RIFF".utf8) + little(36 + length, 4) + Data("WAVEfmt ".utf8) + little(16, 4)
        file += little(1, 2) + little(1, 2) + little(OpusVoice.sampleRate, 4) + little(OpusVoice.sampleRate * 2, 4)
        file += little(2, 2) + little(16, 2) + Data("data".utf8) + little(length, 4)
        file += samples.map(\.littleEndian).withUnsafeBytes { Data($0) }
        return file
    }
}
