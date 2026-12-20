import AppKit
import CoreImage
import ScreenCaptureKit
import Vision
import ImageIO
import UniformTypeIdentifiers

struct WindowText {
    let text: String
    let time: Date
    var stamp: String { time.formatted(date:.omitted,time:.standard) }
}

struct WindowFrame {
    let session: UUID
    let observation: WindowText
    let jpeg: Data

    static func recognize(_ image:CGImage, level:VNRequestTextRecognitionLevel) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = level
        let supported = try request.supportedRecognitionLanguages()
        let languages = supported.filter { $0 == "en-US" || $0.hasPrefix("uk") }
        if !languages.isEmpty { request.recognitionLanguages = languages }
        request.automaticallyDetectsLanguage = false
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage:image).perform([request])
        let text = (request.results ?? []).prefix(160).compactMap { result -> String? in
            guard let first = result.topCandidates(1).first, first.confidence >= 0.35 else { return nil }
            let row = first.string.trimmed.withoutSecrets
            return ResearchText.sensitive(row) ? nil : row
        }.joined(separator:"\n")
        return String(text.prefix(5000))
    }
    static func preview(_ image:CGImage, session:UUID, time:Date) throws -> WindowFrame {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data,UTType.jpeg.identifier as CFString,1,nil) else {
            throw UIError("Не вдалося підготувати кадр.")
        }
        CGImageDestinationAddImage(dest,image,[kCGImageDestinationLossyCompressionQuality:0.82] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw UIError("Помилка кодування кадру.") }
        return WindowFrame(session:session,observation:WindowText(text:"",time:time),jpeg:data as Data)
    }
}

/// One system-selected window. No enumeration, desktop fallback, audio or recording output.
@MainActor
final class WindowSession: NSObject, SCContentSharingPickerObserver, SCStreamDelegate {
    let id = UUID()
    weak var model: Assistant?
    private var stream: SCStream?
    private var filter: SCContentFilter?
    private var observing = false
    private var changing = false
    private var output: WindowOutput?
    private var active: Bool { model?.windowSession === self }

    func present(for model:Assistant) {
        self.model = model
        let picker = SCContentSharingPicker.shared
        var settings = SCContentSharingPickerConfiguration()
        settings.allowedPickerModes = [.singleWindow]
        settings.allowsChangingSelectedContent = false
        settings.excludedBundleIDs = [Bundle.main.bundleIdentifier ?? "app.background-context.mac"]
        picker.defaultConfiguration = settings
        picker.maximumStreamCount = 1
        picker.add(self)
        observing = true
        picker.isActive = true
        picker.present(using:.window)
    }
    func close() {
        if observing {
            SCContentSharingPicker.shared.remove(self)
            SCContentSharingPicker.shared.isActive = false
            observing = false
        }
        let old = stream
        stream = nil
        filter = nil
        output?.finish()
        output = nil
        if let old { old.stopCapture { _ in } }
    }
    static func configuration(size:CGSize, scale:CGFloat, seconds:Int) -> SCStreamConfiguration {
        let config = SCStreamConfiguration()
        let factor = min(max(1,scale), 2048 / max(1,max(size.width,size.height)))
        config.width = max(2,Int((size.width * factor).rounded()))
        config.height = max(2,Int((size.height * factor).rounded()))
        config.minimumFrameInterval = CMTime(seconds:Double(min(60,max(1,seconds))),preferredTimescale:600)
        config.queueDepth = 3
        config.showsCursor = false
        config.capturesAudio = false
        config.captureMicrophone = false
        config.ignoreShadowsSingleWindow = true
        config.includeChildWindows = false
        config.pixelFormat = kCVPixelFormatType_32BGRA
        return config
    }
    private func configuration(_ filter:SCContentFilter, _ interval:Int) -> SCStreamConfiguration {
        Self.configuration(size:filter.contentRect.size,scale:CGFloat(filter.pointPixelScale),seconds:interval)
    }
    func updateInterval() {
        guard !changing, let stream, let filter, let model else { return }
        changing = true
        Task {
            defer { changing = false }
            var applied: Int
            repeat {
                applied = model.prefs.captureInterval
                do { try await stream.updateConfiguration(configuration(filter, applied)) }
                catch { fail("Не вдалося змінити інтервал. Виберіть вікно ще раз."); return }
            } while active && model.prefs.captureInterval != applied
        }
    }
    private func fail(_ reason:String) {
        guard active else { return }
        model?.stopWindow()
        model?.notice = reason
    }
    private func start(_ selected: SCContentFilter) async {
        guard active, stream == nil, let model else { return }
        guard selected.style == .window else { fail("Виберіть одне вікно."); return }
        var name = "Вибране вікно"
        if #available(macOS 15.2, *) {
            guard selected.includedWindows.count == 1, let window = selected.includedWindows.first,
                  window.owningApplication?.processID != getpid() else { fail("Виберіть вікно іншої програми."); return }
            name = [window.owningApplication?.applicationName, window.title].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator:" · ")
        }
        let seconds = model.prefs.captureInterval
        let source = SCStream(filter:selected,configuration:configuration(selected,seconds),delegate:self)
        let reader = WindowOutput(id:id,multilingual:model.prefs.multilingualOCR ?? true) { [weak self] frame in
            guard let self, self.active else { return }
            if let frame { self.model?.receiveFrame(frame) }
            else { self.fail("Не вдалося прочитати кадр. Виберіть вікно ще раз.") }
        }
        stream = source
        output = reader
        do {
            try source.addStreamOutput(reader,type:.screen,sampleHandlerQueue:reader.queue)
            try await source.startCapture()
            guard active else { try? await source.stopCapture(); return }
            filter = selected
            model.windowName = name.isEmpty ? "Вибране вікно" : name
            if model.prefs.captureInterval != seconds { updateInterval() }
        } catch { fail("Захоплення не почалося. Перевірте вибране вікно й дозвіл macOS.") }
    }
    nonisolated func contentSharingPicker(_ picker:SCContentSharingPicker, didCancelFor stream:SCStream?) {
        Task { @MainActor in if active && self.stream == nil { model?.stopWindow() } }
    }
    nonisolated func contentSharingPicker(_ picker:SCContentSharingPicker, didUpdateWith filter:SCContentFilter, for stream:SCStream?) {
        Task { @MainActor in await start(filter) }
    }
    nonisolated func contentSharingPickerStartDidFailWithError(_ error: Error) {
        Task { @MainActor in fail("macOS не відкрила вибір вікна. Перевірте доступ до екрана.") }
    }
    nonisolated func stream(_ stream:SCStream,didStopWithError error:Error) {
        Task { @MainActor in fail("Захоплення вікна зупинилося. Виберіть його знову.") }
    }
    nonisolated func streamDidBecomeInactive(_ stream:SCStream) {
        Task { @MainActor in fail("Вікно більше недоступне. Захоплення зупинено.") }
    }
}

final class WindowOutput: NSObject, SCStreamOutput {
    let queue = DispatchQueue(label:"app.background-context.window",qos:.utility)
    private let context = CIContext(options:[.cacheIntermediates:false])
    private let id: UUID
    private let deliver: @MainActor (WindowFrame?) -> Void
    private let pending: AsyncStream<WindowFrame>.Continuation
    private let refinement: Task<Void,Never>

    init(id:UUID, multilingual:Bool, deliver:@escaping @MainActor (WindowFrame?) -> Void) {
        self.id = id
        self.deliver = deliver
        // Vision can take time to prepare its multilingual model. Never block the next
        // preview or retain a queue of past frames while the model warms up.
        let (frames,continuation) = AsyncStream.makeStream(of:WindowFrame.self,bufferingPolicy:.bufferingNewest(1))
        pending = continuation
        refinement = Task.detached(priority:.utility) {
            for await frame in frames {
                guard !Task.isCancelled else { return }
                guard let source = CGImageSourceCreateWithData(frame.jpeg as CFData,nil),
                      let image = CGImageSourceCreateImageAtIndex(source,0,nil) else { continue }
                let levels: [VNRequestTextRecognitionLevel] = multilingual ? [.fast,.accurate] : [.fast]
                var previous = ""
                for level in levels {
                    guard !Task.isCancelled else { return }
                    guard let text = try? WindowFrame.recognize(image,level:level),
                          !text.isEmpty, text != previous, !Task.isCancelled else { continue }
                    previous = text
                    let observation = WindowText(text:text,time:frame.observation.time)
                    await deliver(WindowFrame(session:id,observation:observation,jpeg:frame.jpeg))
                }
            }
        }
    }
    func finish() { refinement.cancel(); pending.finish() }
    deinit { finish() }
    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid,
              let meta = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary:false) as? [[SCStreamFrameInfo:Any]],
              let raw = meta.first?[.status] as? Int, SCFrameStatus(rawValue:raw) == .complete,
              let pixels = sampleBuffer.imageBuffer else { return }
        let now = Date()
        let result:WindowFrame? = autoreleasepool {
            let ci = CIImage(cvPixelBuffer:pixels)
            guard let cg = context.createCGImage(ci,from:ci.extent) else { return nil }
            return try? WindowFrame.preview(cg,session:id,time:now)
        }
        Task { @MainActor [deliver,pending] in
            deliver(result)
            if let result { pending.yield(result) }
        }
    }
}

extension Assistant {
    var searchableFrames: [WindowText] {
        // A blank or still processing frame must not be attributed the previous slide's text.
        guard let current = lastFrame?.observation, current.time != windowHistory.last?.time else { return windowHistory }
        return windowHistory + [current]
    }
    func pickWindow() {
        guard !interfaceOnly, !busy, !locked, !pickingFiles else { return }
        stopWindow()
        notice = ""
        let session = WindowSession()
        windowSession = session
        session.present(for:self)
    }
    func receiveFrame(_ frame:WindowFrame) {
        guard windowSession?.id == frame.session else { return }
        if let last = lastFrame, last.observation.time > frame.observation.time {
            // An older refinement may update a search hit, never the visible image.
            if let i = windowHistory.firstIndex(where:{ $0.time == frame.observation.time }) {
                windowHistory[i] = frame.observation
            }
            return
        }
        lastFrame = frame
        guard !frame.observation.text.isEmpty else { return }
        if windowHistory.last?.time == frame.observation.time || windowHistory.last?.text == frame.observation.text {
            windowHistory.removeLast()
        }
        windowHistory.append(frame.observation)
        if windowHistory.count > 60 { windowHistory.removeFirst() }
    }
    func stopWindow() {
        let previous = windowSession
        windowSession = nil
        previous?.close()
        windowHistory.removeAll()
        lastFrame = nil
        frozenFrame = nil
        windowName = ""
        shareWindowText = false
        forget(.window)
    }
}
