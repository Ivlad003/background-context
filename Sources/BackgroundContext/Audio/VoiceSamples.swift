import Foundation

/// A short, bounded mono ring. The callback only copies into allocated storage.
/// Rate conversion and speech segmentation happen outside the audio callback.
final class VoiceRing: @unchecked Sendable {
    private let lock = NSLock()
    private var samples: [Float]
    private var used = 0
    private var resampler: VoiceResampler
    private var enabled = true
    private let rate: Double

    private let presenceOnly: Bool
    init(rate: Double, presenceOnly: Bool = false) {
        self.presenceOnly=presenceOnly
        self.rate = rate
        samples = Array(repeating: 0, count: presenceOnly ? 0 : Int(rate * 3))
        resampler = VoiceResampler(rate: rate)
    }

    func append(_ buffer: UnsafePointer<Float>, count: Int, stride: Int) {
        guard stride > 0, lock.try() else { return }
        defer { lock.unlock() }
        guard enabled else { return }
        if presenceOnly { if count > 0 {used=1}; return }
        for index in 0..<min(count, samples.count - used) {
            samples[used] = buffer[index * stride]
            used += 1
        }
    }

    /// Called by the same consumer as drain(). Reset fractional history too,
    /// so even a partial sample cannot cross the direct-address boundary.
    func reset(enabled: Bool) {
        lock.withLock {
            self.enabled = enabled
            used = 0
        }
        resampler = VoiceResampler(rate: rate)
    }

    func drain() -> [Float] {
        let batch = lock.withLock {
            defer { used = 0 }
            if presenceOnly {return used > 0 ? [Float.zero] : []}
            return Array(samples.prefix(used))
        }
        return presenceOnly ? batch : resampler.convert(batch)
    }
}

/// Integrate over each 16 kHz sample interval, keeping fractional state across packets.
struct VoiceResampler {
    private let ratio: Double
    private var position: Double = 0
    private var sum: Double = 0
    init(rate: Double) { ratio = rate / 16_000 }

    mutating func convert(_ samples: [Float]) -> [Float] {
        guard ratio > 0 else { return [] }
        var output = [Float]()
        output.reserveCapacity(Int(Double(samples.count) / ratio) + 1)
        for sample in samples {
            var remaining = 1.0
            while remaining > 0 {
                let step = min(remaining, ratio - position)
                sum += Double(sample.isFinite ? sample : 0) * step
                position += step
                remaining -= step
                if position >= ratio - 1e-10 {
                    output.append(Float(sum / ratio))
                    position = 0
                    sum = 0
                }
            }
        }
        return output
    }
}

/// Split at a natural pause, with a short lead-in. Discard silent and isolated clicks.
struct VoiceSegments {
    private static let frame = 320 // 20 ms
    private var partial: [Float] = []
    private var current: [Float] = []
    private var voiced = 0
    private var gap = 0
    private var noise: Float = 0.001

    mutating func feed(_ samples: [Float]) -> [Data] {
        var utterances = [Data]()
        partial.append(contentsOf: samples)
        var cursor = 0
        while cursor + Self.frame <= partial.count {
            let frame = partial[cursor..<(cursor + Self.frame)]
            cursor += Self.frame
            let rms = sqrt(frame.reduce(Float.zero) { $0 + $1 * $1 } / Float(Self.frame))
            let active = rms > max(0.004, noise * 3)
            if !active {
                noise = min(0.008, noise * 0.98 + rms * 0.02)
            }
            current.append(contentsOf: frame)
            if active {
                voiced += 1
                gap = 0
            } else if voiced > 0 {
                gap += 1
            } else if current.count > 12 * Self.frame {
                current.removeFirst(Self.frame)
            }
            if gap >= 36 || current.count >= 160_000 {
                if voiced >= 12 { utterances.append(Self.wav(current)) }
                current.removeAll(keepingCapacity: true)
                voiced = 0
                gap = 0
            }
        }
        partial.removeFirst(cursor)
        return utterances
    }

    static func wav(_ samples: [Float]) -> Data {
        var output = Data()
        output.reserveCapacity(44 + samples.count * 2)
        func put<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { output.append(contentsOf: $0) }
        }
        let bytes = UInt32(samples.count * 2)
        output.append(contentsOf: "RIFF".utf8)
        put(36 + bytes)
        output.append(contentsOf: "WAVEfmt ".utf8)
        put(UInt32(16))
        put(UInt16(1))
        put(UInt16(1))
        put(UInt32(16_000))
        put(UInt32(32_000))
        put(UInt16(2))
        put(UInt16(16))
        output.append(contentsOf: "data".utf8)
        put(bytes)
        let pcm = samples.map { Int16(max(-1, min(1, $0.isFinite ? $0 : 0)) * 32_767).littleEndian }
        pcm.withUnsafeBytes { output.append(contentsOf: $0) }
        return output
    }
}
