import AVFoundation
import Foundation

public enum VoiceFailure: Error, Equatable, Sendable {
    case tooShort
    case unreadable
    case unavailable
}

public enum OpusVoice {
    public static let sampleRate = 16_000
    public static let minimumSamples = sampleRate
    public static let maximumSamples = 300 * sampleRate
    static let frameSamples = 320
    private static let maximumPacket = 1276
    private static let maximumPackets = 2 * maximumSamples / frameSamples
    private static let bitRate = 20_000

    static func encode(_ samples: [Int16]) throws -> Data {
        guard !samples.isEmpty else { return Data() }
        let (opus, pcm) = try formats()
        guard let converter = AVAudioConverter(from: pcm, to: opus),
              let input = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = input.int16ChannelData?[0]
        else { throw VoiceFailure.unavailable }
        converter.bitRate = bitRate
        input.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: $0.count) }
        let supply = Supply([input])
        var stream = Data()
        while true {
            let output = AVAudioCompressedBuffer(
                format: opus, packetCapacity: 64, maximumPacketSize: max(converter.maximumOutputPacketSize, maximumPacket)
            )
            let status = converter.convert(to: output, error: nil, withInputFrom: supply.next)
            guard status != .error, let descriptions = output.packetDescriptions else { throw VoiceFailure.unavailable }
            for packet in UnsafeBufferPointer(start: descriptions, count: Int(output.packetCount)) {
                let bytes = Data(bytes: output.data + Int(packet.mStartOffset), count: Int(packet.mDataByteSize))
                guard frameCount(of: bytes) == frameSamples, bytes.count <= maximumPacket else { throw VoiceFailure.unavailable }
                stream += UInt16(bytes.count).bigEndianData + bytes
            }
            if status == .endOfStream { return stream }
        }
    }

    static func decode(_ stream: Data) throws -> [Int16] {
        let packets = try packets(in: stream)
        guard !packets.isEmpty else { return [] }
        let (opus, pcm) = try formats()
        guard let converter = AVAudioConverter(from: opus, to: pcm) else { throw VoiceFailure.unavailable }
        converter.primeMethod = .none
        let supply = Supply(packets.map { packet in
            let buffer = AVAudioCompressedBuffer(format: opus, packetCapacity: 1, maximumPacketSize: packet.count)
            packet.copyBytes(to: buffer.data.assumingMemoryBound(to: UInt8.self), count: packet.count)
            buffer.byteLength = UInt32(packet.count)
            buffer.packetCount = 1
            buffer.packetDescriptions?[0] = AudioStreamPacketDescription(
                mStartOffset: 0, mVariableFramesInPacket: 0, mDataByteSize: UInt32(packet.count)
            )
            return buffer
        })
        let expected = packets.count * frameSamples
        var samples = [Int16]()
        samples.reserveCapacity(expected)
        while samples.count < expected {
            guard let output = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: 3200) else { throw VoiceFailure.unavailable }
            let status = converter.convert(to: output, error: nil, withInputFrom: supply.next)
            guard status != .error, let channel = output.int16ChannelData?[0] else { throw VoiceFailure.unreadable }
            samples += UnsafeBufferPointer(start: channel, count: Int(output.frameLength))
            if status != .haveData { break }
        }
        samples = Array(samples.prefix(expected))
        return samples + [Int16](repeating: 0, count: expected - samples.count)
    }

    static func packets(in stream: Data) throws -> [Data] {
        var reader = ByteReader(stream)
        var packets = [Data]()
        while let length = reader.unsignedInteger(length: 2) {
            guard (1...maximumPacket).contains(length) else { throw VoiceFailure.unreadable }
            guard let packet = reader.take(length) else { break }
            guard packets.count < maximumPackets, frameCount(of: packet) == frameSamples else { throw VoiceFailure.unreadable }
            packets.append(packet)
        }
        return packets
    }

    private static func frameCount(of packet: Data) -> Int? {
        guard let header = packet.first else { return nil }
        let configuration = Int(header >> 3)
        let samples: Int = switch configuration {
        case 0..<12: [160, 320, 640, 960][configuration & 3]
        case 12..<16: [160, 320][configuration & 1]
        default: [40, 80, 160, 320][configuration & 3]
        }
        switch header & 3 {
        case 0: return samples
        case 3: return packet.count > 1 ? samples * Int(packet[packet.startIndex + 1] & 63) : nil
        default: return samples * 2
        }
    }

    private static func formats() throws -> (opus: AVAudioFormat, pcm: AVAudioFormat) {
        var description = AudioStreamBasicDescription(
            mSampleRate: Double(sampleRate), mFormatID: kAudioFormatOpus, mFormatFlags: 0, mBytesPerPacket: 0,
            mFramesPerPacket: UInt32(frameSamples), mBytesPerFrame: 0, mChannelsPerFrame: 1, mBitsPerChannel: 0, mReserved: 0
        )
        guard let opus = AVAudioFormat(streamDescription: &description),
              let pcm = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Double(sampleRate), channels: 1, interleaved: true)
        else { throw VoiceFailure.unavailable }
        return (opus, pcm)
    }

    private final class Supply: @unchecked Sendable {
        private var buffers: ArraySlice<AVAudioBuffer>

        init(_ buffers: [AVAudioBuffer]) { self.buffers = buffers[...] }

        func next(_ count: AVAudioPacketCount, _ status: UnsafeMutablePointer<AVAudioConverterInputStatus>) -> AVAudioBuffer? {
            let buffer = buffers.popFirst()
            status.pointee = buffer == nil ? .endOfStream : .haveData
            return buffer
        }
    }
}
