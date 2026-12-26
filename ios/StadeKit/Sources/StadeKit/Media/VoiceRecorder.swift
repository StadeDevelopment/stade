#if os(iOS)
import AVFoundation
import Foundation

@MainActor
@Observable
public final class VoiceRecorder {
    public private(set) var isRecording = false
    public private(set) var elapsed = 0

    private let engine = AVAudioEngine()
    private var capture: Capture?
    private var ticker: Task<Void, Never>?
    private var onLimit: (() -> Void)?

    public init() {}

    public static func requestPermission() async -> Bool { await AVAudioApplication.requestRecordPermission() }

    public func start(onLimit: @escaping () -> Void) throws {
        guard !isRecording else { return }
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothHFP])
            try session.setActive(true)
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0, let capture = Capture(from: format) else { throw VoiceFailure.unavailable }
            input.installTap(onBus: 0, bufferSize: 4096, format: format, block: capture.handler)
            self.capture = capture
            engine.prepare()
            try engine.start()
        } catch {
            stopEngine()
            throw VoiceFailure.unavailable
        }
        self.onLimit = onLimit
        isRecording = true
        elapsed = 0
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard let self, self.isRecording, let capture = self.capture else { return }
                self.elapsed = min(capture.count, OpusVoice.maximumSamples) * 1000 / OpusVoice.sampleRate
                if capture.count >= OpusVoice.maximumSamples {
                    self.onLimit?()
                    return
                }
            }
        }
    }

    public func finish() async throws -> VoiceNote {
        guard isRecording, let capture else { throw VoiceFailure.unavailable }
        stopEngine()
        let samples = capture.take()
        return try await Task.detached(priority: .userInitiated) { try VoiceNote(recording: samples) }.value
    }

    public func cancel() {
        let capture = capture
        stopEngine()
        _ = capture?.take()
    }

    private func stopEngine() {
        ticker?.cancel()
        ticker = nil
        onLimit = nil
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        capture = nil
        isRecording = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private final class Capture: @unchecked Sendable {
        private let lock = NSLock()
        private let converter: AVAudioConverter
        private let output: AVAudioFormat
        private var samples = [Int16]()

        init?(from format: AVAudioFormat) {
            guard let output = AVAudioFormat(
                commonFormat: .pcmFormatInt16, sampleRate: Double(OpusVoice.sampleRate), channels: 1, interleaved: true
            ), let converter = AVAudioConverter(from: format, to: output) else { return nil }
            self.output = output
            self.converter = converter
        }

        var handler: AVAudioNodeTapBlock { { [self] buffer, _ in append(buffer) } }
        var count: Int { lock.withLock { samples.count } }

        func take() -> [Int16] {
            lock.withLock {
                let taken = samples
                for index in samples.indices { samples[index] = 0 }
                samples = []
                return taken
            }
        }

        private func append(_ buffer: AVAudioPCMBuffer) {
            let ratio = output.sampleRate / buffer.format.sampleRate
            guard let converted = AVAudioPCMBuffer(
                pcmFormat: output, frameCapacity: AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32
            ) else { return }
            let feed = Feed(buffer)
            let status = converter.convert(to: converted, error: nil, withInputFrom: feed.next)
            guard status != .error, let channel = converted.int16ChannelData?[0] else { return }
            lock.withLock {
                guard samples.count < OpusVoice.maximumSamples else { return }
                samples += UnsafeBufferPointer(start: channel, count: Int(converted.frameLength))
            }
        }
    }

    private final class Feed: @unchecked Sendable {
        private var buffer: AVAudioPCMBuffer?

        init(_ buffer: AVAudioPCMBuffer) { self.buffer = buffer }

        func next(_ count: AVAudioPacketCount, _ status: UnsafeMutablePointer<AVAudioConverterInputStatus>) -> AVAudioBuffer? {
            defer { buffer = nil }
            status.pointee = buffer == nil ? .noDataNow : .haveData
            return buffer
        }
    }
}
#endif
