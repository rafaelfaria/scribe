import AVFoundation

/// Conversions between the app's working format (16 kHz mono Float32 samples)
/// and files, WAV data and engine-specific buffers.
enum AudioFiles {
    static let sampleRate: Double = 16_000

    static var workingFormat: AVAudioFormat {
        AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false)!
    }

    /// 16-bit PCM WAV, as servers expect.
    static func wavData(_ samples: [Float]) -> Data {
        let rate = UInt32(sampleRate)
        var data = Data(capacity: 44 + samples.count * 2)
        func put<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        data.append(contentsOf: Array("RIFF".utf8)); put(UInt32(36 + samples.count * 2))
        data.append(contentsOf: Array("WAVEfmt ".utf8)); put(UInt32(16)); put(UInt16(1)); put(UInt16(1))
        put(rate); put(rate * 2); put(UInt16(2)); put(UInt16(16))
        data.append(contentsOf: Array("data".utf8)); put(UInt32(samples.count * 2))
        for sample in samples { put(Int16(max(-1, min(1, sample)) * Float(Int16.max))) }
        return data
    }

    static func writeWAV(_ samples: [Float], to url: URL) throws {
        try wavData(samples).write(to: url, options: .atomic)
    }

    /// Decodes any audio file AVFoundation can read into working-format samples.
    static func loadSamples(from url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let source = file.processingFormat
        guard let converter = AVAudioConverter(from: source, to: workingFormat) else {
            throw EngineError.conversionFailed
        }
        var output: [Float] = []
        output.reserveCapacity(Int(Double(file.length) * sampleRate / source.sampleRate))
        let chunk: AVAudioFrameCount = 32_768
        var finished = false

        while !finished {
            let capacity = AVAudioFrameCount(Double(chunk) * sampleRate / source.sampleRate) + 256
            guard let out = AVAudioPCMBuffer(pcmFormat: workingFormat, frameCapacity: capacity) else { break }
            var error: NSError?
            let status = converter.convert(to: out, error: &error) { _, inputStatus in
                guard let buffer = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: chunk),
                      (try? file.read(into: buffer, frameCount: chunk)) != nil, buffer.frameLength > 0
                else {
                    inputStatus.pointee = .endOfStream
                    return nil
                }
                inputStatus.pointee = .haveData
                return buffer
            }
            if let error { throw error }
            if let channel = out.floatChannelData?[0], out.frameLength > 0 {
                output.append(contentsOf: UnsafeBufferPointer(start: channel, count: Int(out.frameLength)))
            }
            if status == .endOfStream || status == .error || out.frameLength == 0 { finished = true }
        }
        return output
    }

    /// Wraps samples in a buffer and converts them to `format`.
    static func buffer(from samples: [Float], convertedTo format: AVAudioFormat) throws -> AVAudioPCMBuffer {
        guard let source = AVAudioPCMBuffer(pcmFormat: workingFormat, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = source.floatChannelData?[0]
        else { throw EngineError.conversionFailed }
        samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: samples.count) }
        source.frameLength = AVAudioFrameCount(samples.count)
        if format == workingFormat { return source }

        let capacity = AVAudioFrameCount(Double(samples.count) * format.sampleRate / sampleRate) + 1024
        guard let converter = AVAudioConverter(from: workingFormat, to: format),
              let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity)
        else { throw EngineError.conversionFailed }
        var fed = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if fed {
                status.pointee = .endOfStream
                return nil
            }
            fed = true
            status.pointee = .haveData
            return source
        }
        if error != nil || out.frameLength == 0 { throw EngineError.conversionFailed }
        return out
    }

    /// Raises very quiet recordings (far-away or low-gain mics) so the model
    /// hears them; gain is capped so noise isn't blown up.
    static func normalizeIfQuiet(_ samples: [Float]) -> [Float] {
        let peak = samples.reduce(0) { max($0, abs($1)) }
        guard peak > 0.0005, peak < 0.15 else { return samples }
        let gain = min(0.5 / peak, 12)
        return samples.map { $0 * gain }
    }
}
