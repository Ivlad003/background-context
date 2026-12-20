import Foundation

struct VoiceSourceChoice: Identifiable, Equatable, Hashable, Sendable {
    let id: String
    let name: String
}

enum VoiceSource: String, CaseIterable, Codable, Sendable {
    case microphone, application
}

struct VoiceSegment: Equatable, Sendable {
    let text: String
    let source: VoiceSource
    let time: Date
}

/// Separate VAD, bounded queue and cancellable worker per channel. There is no
/// combined audio buffer. An app clip cannot be relabelled as a microphone clip.
@MainActor
final class VoiceRecognition {
    private struct Clip: Sendable {
        let data: Data
        let time: Date
    }
    private struct Lane {
        let pipe: AsyncStream<Clip>.Continuation
        let task: Task<Void, Never>
        var detector = VoiceSegments()
        var active = false
        var lastActivity = Date.distantPast
        var lastPacket: Date?
    }
    private var lanes = [VoiceSource: Lane]()
    private let includeSystem: Bool
    private var includeMicrophone: Bool
    private var direct = false
    private var stopped = false
    var onSingleClip:((Data)->Void)?
    func unfinished()->Data? {
        guard var detector=lanes[.microphone]?.detector else {return nil}
        // Finalize through exactly the normal speech threshold. No network here.
        return detector.feed([Float](repeating:0,count:16000)).first
    }
    private let transcribe: (Data) async throws -> String
    private let onSegment: (VoiceSegment) -> Void
    private let onActivity: (VoiceSource, Bool) -> Void
    private let onError: (String) -> Void

    init(includeSystem: Bool, includeMicrophone: Bool = true, transcribe: @escaping (Data) async throws -> String,
         onSegment: @escaping (VoiceSegment) -> Void, onActivity: @escaping (VoiceSource, Bool) -> Void,
         onError: @escaping (String) -> Void) {
        self.includeSystem = includeSystem
        self.includeMicrophone = includeMicrophone
        self.transcribe = transcribe
        self.onSegment = onSegment
        self.onActivity = onActivity
        self.onError = onError
        launch()
    }

    deinit {
        for lane in lanes.values {
            lane.task.cancel()
            lane.pipe.finish()
        }
    }

    private func launch() {
        guard !stopped else { return }
        for source in VoiceSource.allCases where lanes[source] == nil {
            guard source == .microphone ? includeMicrophone : (includeSystem && !direct) else { continue }
            let (stream, pipe) = AsyncStream.makeStream(of: Clip.self, bufferingPolicy: .bufferingOldest(3))
            let task = Task { [weak self, transcribe, onSegment, onError] in
                for await clip in stream {
                    guard !Task.isCancelled else { return }
                    do {
                        let text = try await transcribe(clip.data)
                        guard !Task.isCancelled else { return }
                        if !text.isEmpty { onSegment(VoiceSegment(text: text, source: source, time: clip.time)) }
                        else if self?.onSingleClip != nil {onError("Не вдалося розпізнати запитання. Перевірте рівень і повторіть.")}
                    } catch {
                        if !Task.isCancelled { onError(error.localizedDescription) }
                        return
                    }
                }
            }
            lanes[source] = Lane(pipe: pipe, task: task)
        }
    }

    func feed(_ samples: [Float], source: VoiceSource, at time: Date) throws {
        guard var lane = lanes.removeValue(forKey: source) else { return }
        let power = samples.reduce(Float.zero) { $0 + $1 * $1 }
        if !samples.isEmpty && power > Float(samples.count) * 0.004 * 0.004 {
            lane.lastActivity = time
        }
        let active = time.timeIntervalSince(lane.lastActivity) < 0.4
        let changed = active != lane.active
        lane.active = active
        // A process tap may stop sending even zero-valued samples on pause.
        // End the last spoken phrase after the normal silence gap, exactly once.
        let utterances: [Data]
        if source == .application, samples.isEmpty, let last = lane.lastPacket, time.timeIntervalSince(last) >= 0.8 {
            utterances = lane.detector.feed([Float](repeating:0,count:12_800))
            lane.lastPacket = nil
        } else {
            if !samples.isEmpty { lane.lastPacket = time }
            utterances = lane.detector.feed(samples)
        }
        lanes[source] = lane
        if changed { onActivity(source, active) }
        for data in utterances {
            // Timestamp the beginning of the segment, before variable STT latency.
            let start = time.addingTimeInterval(-Double(data.count - 44) / 32_000)
            if case .dropped = lane.pipe.yield(Clip(data: data, time: start)) {
                throw VoiceIssue("Розпізнавання відстає. Виберіть швидшу модель або перевірте мережу.")
            }
            if let onSingleClip {lane.pipe.finish();onSingleClip(data);return}
        }
    }

    func discardPartial() {
        for source in VoiceSource.allCases where lanes[source] != nil {
            let wasActive = lanes[source]?.active == true
            lanes[source]?.detector = VoiceSegments()
            lanes[source]?.lastActivity = .distantPast
            lanes[source]?.lastPacket = nil
            lanes[source]?.active = false
            if wasActive { onActivity(source, false) }
        }
    }

    func setMicrophoneEnabled(_ enabled:Bool) {
        guard !stopped, includeSystem, includeMicrophone != enabled else { return }
        includeMicrophone = enabled
        if !enabled {
            direct = false
            if let lane = lanes.removeValue(forKey:.microphone) {
                lane.task.cancel()
                lane.pipe.finish()
                if lane.active { onActivity(.microphone,false) }
            }
        }
        launch() // Only absent lanes. An existing app worker continues unchanged.
    }

    func setDirect(_ enabled: Bool) {
        guard !stopped, includeMicrophone, direct != enabled else { return }
        direct = enabled
        cancelLanes()
        launch()
    }

    private func cancelLanes() {
        let pending = lanes
        lanes.removeAll()
        for (source, lane) in pending {
            lane.task.cancel()
            lane.pipe.finish()
            if lane.active { onActivity(source, false) }
        }
    }

    func stop() {
        stopped = true
        cancelLanes()
    }
}
