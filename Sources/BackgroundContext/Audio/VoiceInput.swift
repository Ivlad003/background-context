import Foundation

/// Injecting a synthetic source never constructs an AVAudioEngine or a process tap.
protocol VoiceInput: AnyObject {
    func start(settings: AudioSettings, includeSystem: Bool) throws
    func read() throws -> ([Float], [Float])
    func setDirect(_ enabled: Bool)
    func setMicrophoneEnabled(_ enabled: Bool, uid: String?) throws -> String?
    func stop()
}

extension VoiceInput {
    func setMicrophoneEnabled(_ enabled: Bool, uid: String?) throws -> String? {
        throw VoiceIssue.applicationUnavailable
    }
}

extension VoiceCapture: VoiceInput {}

/// Open, drain, reconfigure and close on the engine's serial I/O queue. A slow
/// HAL launch cannot block the panel. A replacement always starts after teardown.
final class VoiceInputSession: @unchecked Sendable {
    private let queue: DispatchQueue
    private let makeInput: () -> any VoiceInput
    private var input: (any VoiceInput)? // queue confined
    private let lock = NSLock()
    private var closed = false
    private var hasTap=false
    private var microphoneEnabled = false
    private var openedLabel:String?
    var label:String? {lock.withLock { openedLabel }}
    private var opening: CheckedContinuation<Void, Error>?
    private var isClosed: Bool { lock.withLock { closed } }

    init(queue: DispatchQueue, makeInput: @escaping () -> any VoiceInput) {
        self.queue = queue
        self.makeInput = makeInput
    }

    private func settle(_ outcome: Result<Void, Error>) {
        let waiter = lock.withLock {
            defer { opening = nil }
            return opening
        }
        waiter?.resume(with: outcome)
    }

    func start(settings: AudioSettings, includeSystem: Bool) async throws {
        guard includeSystem || settings.microphoneOff != true else { throw VoiceIssue.noAudioSource }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (result: CheckedContinuation<Void, Error>) in
                let accepted = lock.withLock {
                    guard !closed, opening == nil else { return false }
                    opening = result
                    return true
                }
                guard accepted else { result.resume(throwing: CancellationError()); return }
                queue.async { [self] in
                    do {
                        guard !isClosed else { throw CancellationError() }
                        let source = makeInput()
                        input = source
                        guard !isClosed else { throw CancellationError() }
                        try source.start(settings: settings, includeSystem: includeSystem)
                        guard !isClosed else { throw CancellationError() }
                        hasTap=includeSystem
                        microphoneEnabled = settings.microphoneOff != true
                        lock.withLock { openedLabel=(source as? RoomInput)?.label ?? (source as? VoiceCapture)?.deviceLabel }
                        settle(.success(()))
                    } catch {
                        input?.stop()
                        input = nil
                        settle(.failure(isClosed ? CancellationError() : error))
                    }
                }
            }
        } onCancel: {
            self.stop()
        }
    }

    /// A disabled input cannot be reopened by a UID change or direct address.
    /// The caller requests mic permission only for an explicit enable action.
    func setMicrophoneEnabled(_ enabled: Bool, uid: String?) async throws -> String? {
        // Cancellation never prevents a safety mute, including rollback after
        // a slow microphone open which completed after its caller was cancelled.
        if enabled { try Task.checkCancellation() }
        return try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                do {
                    guard !isClosed, let input else { throw CancellationError() }
                    guard hasTap else { throw VoiceIssue.applicationUnavailable }
                    if microphoneEnabled != enabled {
                        let name = try input.setMicrophoneEnabled(enabled, uid: uid)
                        guard !isClosed else { throw CancellationError() }
                        microphoneEnabled = enabled
                        lock.withLock { openedLabel = enabled ? name : nil }
                    }
                    continuation.resume(returning: label)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// The serial queue orders reads, switches and shutdown. A candidate never
    /// requests app audio and cannot replace a stopped session.
    func changeMicrophone(to uid:String?) async throws -> String? {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                guard !isClosed,let current=input else {continuation.resume(throwing:CancellationError());return}
                guard microphoneEnabled else {continuation.resume(throwing:VoiceIssue.microphoneUnavailable);return}
                let next=makeInput()
                guard next !== current else {continuation.resume(throwing:VoiceIssue.microphoneUnavailable);return}
                do {
                    var settings=AudioSettings()
                    settings.micUID=uid
                    try next.start(settings:settings,includeSystem:false)
                    guard !isClosed else {throw CancellationError()}
                    let label=(next as? RoomInput)?.label ?? (next as? VoiceCapture)?.deviceLabel
                    if let original=current as? VoiceCapture,let replacement=next as? VoiceCapture {
                        original.adoptMicrophone(from:replacement)
                    } else {
                        guard !hasTap else {throw VoiceIssue.applicationUnavailable}
                        input=next
                        current.stop()
                    }
                    lock.withLock{openedLabel=label}
                    continuation.resume(returning:label)
                } catch {
                    next.stop()
                    continuation.resume(throwing:error)
                }
            }
        }
    }

    func read() async throws -> ([Float], [Float]) {
        try await withCheckedThrowingContinuation { result in
            queue.async { [self] in
                guard !isClosed, let input else { result.resume(throwing: CancellationError()); return }
                result.resume(with: Result {
                    let samples = try input.read()
                    return (microphoneEnabled ? samples.0 : [], samples.1)
                })
            }
        }
    }

    func setDirect(_ enabled: Bool) {
        queue.async { [self] in
            if !isClosed, microphoneEnabled { input?.setDirect(enabled) }
        }
    }

    func stop() {
        let close = lock.withLock {
            guard !closed else { return false }
            closed = true
            return true
        }
        guard close else { return }
        // The caller can leave immediately even if the HAL is waiting on macOS.
        // The serial queue still owns the source until the actual close finishes.
        settle(.failure(CancellationError()))
        queue.async { [self] in
            input?.stop()
            input = nil
        }
    }
}
