import AudioToolbox
import AVFoundation

enum RecorderError: LocalizedError {
    case noInput
    var errorDescription: String? { "No microphone input available." }
}

/// Captures a microphone as 16 kHz mono float samples in memory. Also used
/// without keeping samples as a live level meter for the settings screen.
final class Recorder {
    /// Called on the audio thread with the RMS level of each chunk.
    var onLevel: ((Float) -> Void)?
    /// Called on the audio thread with each converted 16 kHz chunk.
    var onSamples: (([Float]) -> Void)?

    private let engine = AVAudioEngine()
    private var converter: AVAudioConverter?
    private let target = AudioFiles.workingFormat
    private var samples: [Float] = []
    private var keepSamples = true
    private let lock = NSLock()

    private(set) var isRunning = false

    /// `deviceUID` nil (or unknown) uses the system default input.
    func start(deviceUID: String?, keepSamples: Bool = true) throws {
        if isRunning { _ = stop() }
        lock.lock(); samples.removeAll(keepingCapacity: true); lock.unlock()
        self.keepSamples = keepSamples

        let input = engine.inputNode
        if let uid = deviceUID, let device = AudioDevices.device(uid: uid), let unit = input.audioUnit {
            var id = device.id
            AudioUnitSetProperty(
                unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                &id, UInt32(MemoryLayout<AudioDeviceID>.size))
        }
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw RecorderError.noInput }
        converter = AVAudioConverter(from: format, to: target)
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            self?.process(buffer)
        }
        engine.prepare()
        try engine.start()
        isRunning = true
    }

    func stop() -> [Float] {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        // Reset so a different device can be picked next time.
        engine.reset()
        isRunning = false
        lock.lock(); defer { lock.unlock() }
        return samples
    }

    private func process(_ buffer: AVAudioPCMBuffer) {
        guard let converter else { return }
        let ratio = target.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32
        guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }

        var fed = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if fed {
                status.pointee = .noDataNow
                return nil
            }
            fed = true
            status.pointee = .haveData
            return buffer
        }
        guard error == nil, let channel = out.floatChannelData?[0] else { return }

        let count = Int(out.frameLength)
        guard count > 0 else { return }
        let chunk = UnsafeBufferPointer(start: channel, count: count)
        let rms = sqrt(chunk.reduce(0) { $0 + $1 * $1 } / Float(count))
        if keepSamples {
            lock.lock(); samples.append(contentsOf: chunk); lock.unlock()
        }
        onSamples?(Array(chunk))
        onLevel?(rms)
    }
}
