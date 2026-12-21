import SwiftUI
import AppKit

/// Selectable only on explicit interaction. Incoming lines must never make the overlay key.
final class CaptionTextView: NSTextView {
    var follow: ((URL) -> Void)?
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event:NSEvent?) -> Bool { true }
    override func mouseDown(with event:NSEvent) {
        if let panel = window as? FloatingPanel, panel.layout == .text, !panel.ignoresMouseEvents {
            panel.requestedFocus = true
            panel.makeKey()
            panel.makeFirstResponder(self)
        }
        let position = characterIndexForInsertion(at:convert(event.locationInWindow,from:nil))
        super.mouseDown(with:event)
        // Make a single click useful for short phrases and identifiers. Drag selection stays intact.
        if event.clickCount == 1, selectedRange().length == 0, position < (string as NSString).length,
           textStorage?.attribute(.link,at:position,effectiveRange:nil) == nil {
            let word = selectionRange(forProposedRange:NSRange(location:position,length:0),granularity:.selectByWord)
            if word.length > 0, word.location != NSNotFound { setSelectedRange(word) }
        }
    }
    override func writeSelection(to board:NSPasteboard,type:NSPasteboard.PasteboardType) -> Bool {
        guard type == .string else { return super.writeSelection(to:board,type:type) }
        let range = selectedRange()
        guard range.length > 0, range.location != NSNotFound, NSMaxRange(range) <= (string as NSString).length else { return false }
        return board.setString((string as NSString).substring(with:range),forType:.string)
    }
    override func copy(_ sender:Any?) {
        guard selectedRange().length > 0 else { return }
        let board = NSPasteboard.general
        board.clearContents()
        _ = writeSelection(to:board,type:.string)
    }
    override func clicked(onLink link:Any, at charIndex:Int) {
        guard let url = link as? URL, Self.allowed(url) else { return }
        follow?(url)
    }
    static func allowed(_ url:URL) -> Bool {
        url.scheme?.lowercased() == "https" && url.host?.isEmpty == false && url.user == nil && url.password == nil
            && (url.port == nil || url.port == 443) && url.absoluteString.utf8.count <= 2048
    }
}

struct CaptionText: NSViewRepresentable {
    struct Line:Equatable {
        let prefix:String
        let text:String
        var peer = false
        var code = false
    }
    let lines:[Line]
    let online:Bool
    final class Coordinator {
        var rendered:[Line] = []
        var online = false
    }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context:Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.scrollerKnobStyle = .light
        let view = CaptionTextView(frame:scroll.contentView.bounds)
        view.drawsBackground = false
        view.isEditable = false
        view.isSelectable = true
        view.isRichText = true
        view.isAutomaticLinkDetectionEnabled = false
        view.isAutomaticDataDetectionEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        view.isHorizontallyResizable = false
        view.isVerticallyResizable = true
        view.autoresizingMask = [.width]
        view.minSize = .zero
        view.maxSize = NSSize(width:CGFloat.greatestFiniteMagnitude,height:CGFloat.greatestFiniteMagnitude)
        view.textContainer?.widthTracksTextView = true
        view.textContainer?.lineFragmentPadding = 0
        view.textContainerInset = .zero
        view.linkTextAttributes = [.foregroundColor:NSColor(red:0.47,green:0.88,blue:1,alpha:1),
                                   .underlineStyle:NSUnderlineStyle.single.rawValue]
        view.selectedTextAttributes = [.backgroundColor:NSColor(red:0.13,green:0.44,blue:0.65,alpha:1),.foregroundColor:NSColor.white]
        scroll.documentView = view
        return scroll
    }
    func updateNSView(_ scroll:NSScrollView,context:Context) {
        let state = context.coordinator
        guard state.rendered != lines || state.online != online, let view = scroll.documentView as? CaptionTextView else { return }
        state.rendered = lines
        state.online = online
        view.setAccessibilityLabel(lines.first?.code == true ? "Уривок джерела" : "Останні репліки та підказка")
        view.setAccessibilityHelp("Клацніть слово або виділіть текст і натисніть ⌘C, щоб скопіювати.")
        view.follow = online ? { url in NSWorkspace.shared.open(url) } : nil
        let text = Self.render(lines,online:online)
        view.textStorage?.setAttributedString(text)
        view.setSelectedRange(NSRange(location:0,length:0))
        view.scrollToBeginningOfDocument(nil)
    }
    private static let detector = try? NSDataDetector(types:NSTextCheckingResult.CheckingType.link.rawValue)
    private static let codeRegex = try? NSRegularExpression(pattern:#"(?s)\x60{3}.*?\x60{3}|\x60[^\x60\n]+\x60"#)
    static func render(_ lines:[Line],online:Bool) -> NSAttributedString {
        let body = NSMutableAttributedString()
        let mint = NSColor(red:0.45,green:1,blue:0.87,alpha:1)
        let gold = NSColor(red:1,green:0.86,blue:0.49,alpha:1)
        let mono = NSFont.monospacedSystemFont(ofSize:15,weight:.medium)
        let paragraph = NSMutableParagraphStyle()
        paragraph.paragraphSpacing = 7
        paragraph.lineSpacing = 1
        for line in lines {
            if body.length > 0 { body.append(NSAttributedString(string:"\n")) }
            body.append(NSAttributedString(string:line.prefix,attributes:[
                .font:NSFont.boldSystemFont(ofSize:16), .foregroundColor:line.peer ? gold : mint]))
            let content = NSMutableAttributedString(string:line.text,attributes:[
                .font:line.code ? mono : NSFont.systemFont(ofSize:16,weight:.medium), .foregroundColor:NSColor.white])
            let range = NSRange(location:0,length:content.length)
            for m in codeRegex?.matches(in:line.text,range:range) ?? [] {
                content.addAttributes([.font:mono,.foregroundColor:mint],range:m.range)
            }
            if online {
                for m in detector?.matches(in:line.text,range:range) ?? [] {
                    guard let url = m.url, CaptionTextView.allowed(url),
                          (line.text as NSString).substring(with:m.range).lowercased().hasPrefix("https://") else { continue }
                    content.addAttribute(.link,value:url,range:m.range)
                    content.addAttribute(.toolTip,value:"Відкрити посилання в браузері.",range:m.range)
                }
            }
            body.append(content)
        }
        body.addAttribute(.paragraphStyle,value:paragraph,range:NSRange(location:0,length:body.length))
        return body
    }
}

/// Keep the source controls responsive while an AppKit text selection owns the first responder.
struct CaptionAction:NSViewRepresentable {
    let title:String
    var icon:String? = nil
    var tip:String? = nil
    let action:() -> Void
    final class Control:NSButton {
        var handler:(() -> Void)?
        override func acceptsFirstMouse(for event:NSEvent?) -> Bool { true }
        override var mouseDownCanMoveWindow:Bool { false }
        @objc func activate() { handler?() }
    }
    func makeNSView(context:Context) -> Control {
        let button = Control(frame:.zero)
        button.isBordered = false
        button.focusRingType = .none
        button.alignment = .left
        button.imagePosition = .imageLeading
        button.target = button
        button.action = #selector(Control.activate)
        button.sendAction(on:.leftMouseDown)
        button.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        button.cell?.lineBreakMode = .byTruncatingMiddle
        return button
    }
    func updateNSView(_ button:Control,context:Context) {
        button.handler = action
        let mint = NSColor(red:0.45,green:1,blue:0.87,alpha:1)
        button.contentTintColor = mint
        button.attributedTitle = NSAttributedString(string:title,attributes:[.foregroundColor:mint,.font:NSFont.systemFont(ofSize:13,weight:.semibold)])
        button.image = icon.flatMap { NSImage(systemSymbolName:$0,accessibilityDescription:nil) }
        button.setAccessibilityLabel(title)
        button.toolTip = tip ?? title
        button.setAccessibilityHelp(tip)
    }
}
