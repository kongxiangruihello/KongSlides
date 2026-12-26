import AppKit
import SwiftUI

enum CanvasTextSmartCommand {
    case emptyListReturn(Int)
    case listBackspace(Int)
    case indent([Range<Int>], Bool)
}

private final class ListTextView: NSTextView {
    var markers: [(offset: Int, text: String, x: CGFloat, attributes: [NSAttributedString.Key: Any])] = []
    var boxInsets = SlideTextLayout.Insets()
    var verticalAnchor: String?
    private var verticalOffset: CGFloat = 0
    var onSelectionMouseUp: (() -> Void)?
    var onSelectionAnchor: ((CGRect?) -> Void)?
    var onCopyRichFragment: ((Range<Int>) -> Data?)?
    var onPasteRichFragment: ((Data, Range<Int>) -> Bool)?

    override var textContainerOrigin: NSPoint {
        NSPoint(x: CGFloat(boxInsets.left), y: CGFloat(boxInsets.top) + verticalOffset)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        syncContainerGeometry()
    }

    override func didChangeText() {
        super.didChangeText()
        refreshVerticalAnchor()
        onSelectionAnchor?(nil)
    }

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        onSelectionMouseUp?()
        onSelectionAnchor?(selectionBoundingRect())
    }

    override func copy(_ sender: Any?) {
        let sel = selectedRange()
        super.copy(sender)
        if sel.length > 0, let data = onCopyRichFragment?(sel.location..<NSMaxRange(sel)) {
            NSPasteboard.general.setData(data, forType: NSPasteboard.PasteboardType(RichTextClipboardFragment.pasteboardTypeName))
        }
    }

    override func cut(_ sender: Any?) {
        let sel = selectedRange()
        let richData = sel.length > 0 ? onCopyRichFragment?(sel.location..<NSMaxRange(sel)) : nil
        super.cut(sender)
        if let richData {
            NSPasteboard.general.setData(richData, forType: NSPasteboard.PasteboardType(RichTextClipboardFragment.pasteboardTypeName))
        }
        onSelectionAnchor?(nil)
    }

    override func paste(_ sender: Any?) {
        let pb = NSPasteboard.general
        let richType = NSPasteboard.PasteboardType(RichTextClipboardFragment.pasteboardTypeName)
        if let data = pb.data(forType: richType),
           let plain = pb.string(forType: .string),
           let decoded = try? JSONDecoder().decode(RichTextClipboardFragment.self, from: data),
           decoded.text == plain {
            let sel = selectedRange()
            if onPasteRichFragment?(data, sel.location..<NSMaxRange(sel)) == true {
                onSelectionAnchor?(nil)
                return
            }
        }
        super.pasteAsPlainText(sender)
        onSelectionAnchor?(nil)
    }

    override func pasteAsPlainText(_ sender: Any?) {
        super.pasteAsPlainText(sender)
        onSelectionAnchor?(nil)
    }

    func selectionBoundingRect() -> CGRect? {
        let sel = selectedRange()
        guard sel.length > 0,
              let layoutManager, let textContainer, let textStorage,
              NSMaxRange(sel) <= textStorage.length else { return nil }
        layoutManager.ensureLayout(for: textContainer)
        let glyphRange = layoutManager.glyphRange(forCharacterRange: sel, actualCharacterRange: nil)
        guard glyphRange.length > 0 else { return nil }
        let rect = layoutManager.boundingRect(forGlyphRange: glyphRange, in: textContainer)
        guard !rect.isNull, !rect.isEmpty else { return nil }
        let origin = textContainerOrigin
        return rect.offsetBy(dx: origin.x, dy: origin.y)
    }

    func syncContainerGeometry() {
        let contentWidth = max(1, bounds.width - CGFloat(boxInsets.left + boxInsets.right))
        if let textContainer, abs(textContainer.containerSize.width - contentWidth) > 0.25 {
            textContainer.containerSize = NSSize(width: contentWidth, height: .greatestFiniteMagnitude)
        }
        refreshVerticalAnchor()
    }

    func refreshVerticalAnchor() {
        let nextOffset: CGFloat
        if let anchor = verticalAnchor, (anchor == "ctr" || anchor == "b"),
           let layoutManager, let textContainer {
            layoutManager.ensureLayout(for: textContainer)
            var usedHeight = layoutManager.usedRect(for: textContainer).height
            if (textStorage?.length ?? 0) == 0 || textStorage?.string.hasSuffix("\n") == true {
                usedHeight += layoutManager.extraLineFragmentRect.height
            }
            let available = max(0, bounds.height - CGFloat(boxInsets.top + boxInsets.bottom))
            let gap = max(0, available - ceil(usedHeight))
            nextOffset = anchor == "b" ? gap : gap / 2
        } else {
            nextOffset = 0
        }
        if abs(nextOffset - verticalOffset) > 0.25 {
            verticalOffset = nextOffset
            invalidateTextContainerOrigin()
            needsDisplay = true
        }
    }

    func characterIndex(at viewPoint: CGPoint) -> Int {
        guard let layoutManager, let textContainer, let textStorage, textStorage.length > 0 else { return 0 }
        layoutManager.ensureLayout(for: textContainer)
        refreshVerticalAnchor()
        let origin = textContainerOrigin
        let local = NSPoint(x: max(0, viewPoint.x - origin.x), y: max(0, viewPoint.y - origin.y))
        var fraction: CGFloat = 0
        let index = layoutManager.characterIndex(for: local, in: textContainer,
                                                 fractionOfDistanceBetweenInsertionPoints: &fraction)
        let source = textStorage.string as NSString
        guard index < source.length else { return source.length }
        if fraction >= 0.5 && source.character(at: index) != 10 {
            let composed = source.rangeOfComposedCharacterSequence(at: index)
            return min(source.length, NSMaxRange(composed))
        }
        return index
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard !markers.isEmpty, let layoutManager, let textContainer else { return }
        layoutManager.ensureLayout(for: textContainer)
        let origin = textContainerOrigin
        for marker in markers {
            let baseline: CGFloat
            if marker.offset < (textStorage?.length ?? 0) {
                let glyph = layoutManager.glyphIndexForCharacter(at: marker.offset)
                let line = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                baseline = line.minY + layoutManager.location(forGlyphAt: glyph).y
            } else {
                let line = layoutManager.extraLineFragmentRect
                let font = marker.attributes[.font] as? NSFont
                baseline = line.minY + (font?.ascender ?? 0)
            }
            let font = marker.attributes[.font] as? NSFont
            let point = NSPoint(x: origin.x + marker.x, y: origin.y + baseline - (font?.ascender ?? 0))
            (marker.text as NSString).draw(at: point, withAttributes: marker.attributes)
        }
    }
}

struct CanvasTextEditor: NSViewRepresentable {
    let object: SlideObject
    let scale: CGFloat
    let selectAll: Bool
    var initialClick: CGPoint? = nil
    var placeCaretAtEnd: Bool = false
    var initialSelection: Range<Int>? = nil
    var requestedCaret: Int? = nil
    var requestedSelection: Range<Int>? = nil
    var typingStyle: SlideTextRun? = nil
    let edit: (String, Int) -> Void
    let select: ([Range<Int>]) -> Void
    var smartCommand: (CanvasTextSmartCommand) -> Bool = { _ in false }
    var selectionMouseUp: () -> Void = {}
    var selectionAnchorChanged: (CGRect?) -> Void = { _ in }
    var tableTabNavigation: ((Bool) -> Bool)? = nil
    var copyRichFragment: ((Range<Int>) -> Data?)? = nil
    var pasteRichFragment: ((Data, Range<Int>) -> Bool)? = nil
    let finish: () -> Void
    var cancel: (() -> Void)? = nil

    final class Coordinator: NSObject, NSTextViewDelegate {
        var editor: CanvasTextEditor
        var updating = false
        var rendered: SlideObject?
        var scale: CGFloat?
        var appliedCaretRequest: Int?
        var appliedSelectionRequest: Range<Int>?
        var renderedTypingStyle: SlideTextRun?

        init(_ editor: CanvasTextEditor) { self.editor = editor }

        func currentRanges(_ view: NSTextView) -> [Range<Int>] {
            view.selectedRanges.map(\.rangeValue)
                .map { $0.location..<NSMaxRange($0) }
                .sorted { $0.lowerBound < $1.lowerBound }
        }

        func textDidChange(_ notification: Notification) {
            guard !updating, let view = notification.object as? NSTextView else { return }
            editor.edit(view.string, view.selectedRange().location)
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard !updating, let view = notification.object as? NSTextView else { return }
            let ranges = currentRanges(view)
            if ranges.count == 1, let caret = ranges.first, caret.isEmpty, editor.typingStyle == nil {
                let style = editor.object.caretTextStyle(at: caret.lowerBound)
                view.typingAttributes = SlideText.editorAttributes(style, fallback: editor.object, scale: editor.scale)
            }
            if ranges.allSatisfy(\.isEmpty) {
                editor.selectionAnchorChanged(nil)
            }
            editor.select(ranges)
        }

        func textDidEndEditing(_ notification: Notification) {
            guard !updating else { return }
            editor.selectionAnchorChanged(nil)
            editor.finish()
        }

        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.cancelOperation(_:)):
                editor.selectionAnchorChanged(nil)
                (editor.cancel ?? editor.finish)()
                return true
            case #selector(NSResponder.insertLineBreak(_:)):
                textView.insertText("\u{2028}", replacementRange: textView.selectedRange())
                return true
            case #selector(NSResponder.insertNewline(_:)):
                if NSEvent.modifierFlags.contains(.shift) {
                    textView.insertText("\u{2028}", replacementRange: textView.selectedRange())
                    return true
                }
                let selected = textView.selectedRange()
                if selected.length == 0, editor.smartCommand(.emptyListReturn(selected.location)) {
                    return true
                }
                return false
            case #selector(NSResponder.deleteBackward(_:)):
                let selected = textView.selectedRange()
                if selected.length == 0, editor.smartCommand(.listBackspace(selected.location)) {
                    return true
                }
                return false
            case #selector(NSResponder.insertTab(_:)):
                if let navigate = editor.tableTabNavigation, navigate(true) {
                    return true
                }
                let ranges = currentRanges(textView)
                let selected = textView.selectedRange()
                let object = editor.object
                let paragraphs = object.paragraphStyles
                let inList = object.paragraphIndices(in: ranges).contains {
                    paragraphs.indices.contains($0) && paragraphs[$0].bullet != nil
                }
                let atLineStart = selected.length == 0 &&
                    object.paragraphLineRanges().contains { $0.range.lowerBound == selected.location }
                let hasSelection = ranges.contains { !$0.isEmpty }
                if inList || atLineStart || hasSelection {
                    return editor.smartCommand(.indent(ranges, true))
                }
                return false
            case #selector(NSResponder.insertBacktab(_:)):
                if let navigate = editor.tableTabNavigation, navigate(false) {
                    return true
                }
                return editor.smartCommand(.indent(currentRanges(textView), false))
            default:
                return false
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        let view = ListTextView(frame: scroll.bounds)
        view.isHorizontallyResizable = false
        view.isVerticallyResizable = true
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.autoresizingMask = [.width]
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = false
        scroll.documentView = view
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        view.drawsBackground = false
        view.isRichText = false
        view.allowsUndo = false
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.delegate = context.coordinator
        view.onSelectionMouseUp = { context.coordinator.editor.selectionMouseUp() }
        view.onSelectionAnchor = { context.coordinator.editor.selectionAnchorChanged($0) }
        view.onCopyRichFragment = { context.coordinator.editor.copyRichFragment?($0) }
        view.onPasteRichFragment = { context.coordinator.editor.pasteRichFragment?($0, $1) ?? false }
        view.setAccessibilityLabel("编辑幻灯片文本")
        updateNSView(scroll, context: context)
        let clickPoint = initialClick
        let shouldSelectAll = selectAll
        let caretAtEnd = placeCaretAtEnd
        let targetSelection = initialSelection
        DispatchQueue.main.async { [weak view, weak coordinator = context.coordinator] in
            guard let view, let window = view.window else { return }
            view.syncContainerGeometry()
            window.makeFirstResponder(view)
            let length = view.textStorage?.length ?? 0
            if let targetSelection {
                let lower = min(max(0, targetSelection.lowerBound), length)
                let upper = min(max(lower, targetSelection.upperBound), length)
                let nsRange = NSRange(location: lower, length: upper - lower)
                view.setSelectedRange(nsRange)
                view.scrollRangeToVisible(nsRange)
            } else if shouldSelectAll {
                view.selectAll(nil)
            } else if let clickPoint {
                let target = view.characterIndex(at: clickPoint)
                view.setSelectedRange(NSRange(location: target, length: 0))
            } else if caretAtEnd {
                view.setSelectedRange(NSRange(location: length, length: 0))
            }
            if let coordinator {
                coordinator.editor.select(coordinator.currentRanges(view))
            }
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.editor = self
        guard let view = scroll.documentView as? ListTextView, let storage = view.textStorage, !view.hasMarkedText() else { return }
        view.onSelectionMouseUp = { coordinator.editor.selectionMouseUp() }
        view.onSelectionAnchor = { coordinator.editor.selectionAnchorChanged($0) }
        view.onCopyRichFragment = { coordinator.editor.copyRichFragment?($0) }
        view.onPasteRichFragment = { coordinator.editor.pasteRichFragment?($0, $1) ?? false }
        if coordinator.renderedTypingStyle != typingStyle {
            coordinator.renderedTypingStyle = typingStyle
            let activeStyle = typingStyle ?? object.caretTextStyle(at: view.selectedRange().location)
            view.typingAttributes = SlideText.editorAttributes(activeStyle, fallback: object, scale: scale)
        }
        let needsCaretSync = requestedCaret != nil && coordinator.appliedCaretRequest != requestedCaret
        let needsSelectionSync = requestedSelection != nil && coordinator.appliedSelectionRequest != requestedSelection
        guard coordinator.rendered != object || coordinator.scale != scale || needsCaretSync || needsSelectionSync else { return }
        coordinator.updating = true
        defer { coordinator.updating = false }
        coordinator.rendered = object
        coordinator.scale = scale
        let inset = object.textLayout?.insets ?? .init()
        view.boxInsets = SlideTextLayout.Insets(left: inset.left * Double(scale), top: inset.top * Double(scale),
                                                right: inset.right * Double(scale), bottom: inset.bottom * Double(scale))
        view.verticalAnchor = object.textLayout?.anchor
        view.textContainer?.lineFragmentPadding = 0
        view.syncContainerGeometry()
        let previous = view.selectedRanges
        let styled = SlideText.editableText(object, scale: scale)
        let lines = object.paragraphLineRanges()
        view.markers = zip(lines, object.paragraphStyles).compactMap { line, paragraph in
            guard let bullet = paragraph.bullet else { return nil }
            let style = line.range.isEmpty
                ? object.caretTextStyle(at: line.range.lowerBound)
                : (object.textSegments(in: line.range).first?.1 ?? object.baseTextStyle)
            let runAttributes = SlideText.editorAttributes(style, fallback: object, scale: scale)
            let font = (runAttributes[.font] as? NSFont) ?? NSFont.systemFont(ofSize: CGFloat(style.size ?? object.fontSize) * scale)
            let markerAttributes: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: Palette.color(style.color)
            ]
            return (line.range.lowerBound, bullet.marker, SlideText.listMarkerInset(paragraph, scale: scale), markerAttributes)
        }
        view.needsDisplay = true
        if view.string == object.text {
            storage.beginEditing()
            styled.enumerateAttributes(in: NSRange(location: 0, length: styled.length)) { attributes, range, _ in
                storage.setAttributes(attributes, range: range)
            }
            storage.endEditing()
        } else {
            storage.setAttributedString(styled)
        }
        view.refreshVerticalAnchor()
        let selections: [NSValue]
        if let requestedSelection {
            coordinator.appliedSelectionRequest = requestedSelection
            coordinator.appliedCaretRequest = nil
            let lower = min(max(0, requestedSelection.lowerBound), storage.length)
            let upper = min(max(lower, requestedSelection.upperBound), storage.length)
            selections = [NSValue(range: NSRange(location: lower, length: upper - lower))]
        } else if let requestedCaret {
            coordinator.appliedCaretRequest = requestedCaret
            coordinator.appliedSelectionRequest = nil
            let clamped = min(max(0, requestedCaret), storage.length)
            selections = [NSValue(range: NSRange(location: clamped, length: 0))]
        } else {
            coordinator.appliedCaretRequest = nil
            coordinator.appliedSelectionRequest = nil
            let clamped = previous.map { value -> NSValue in
                let r = value.rangeValue
                let loc = min(max(0, r.location), storage.length)
                let len = min(max(0, r.length), storage.length - loc)
                return NSValue(range: NSRange(location: loc, length: len))
            }
            selections = clamped.isEmpty ? [NSValue(range: NSRange(location: 0, length: 0))] : clamped
        }
        view.selectedRanges = selections
        let activeCaret = selections.first?.rangeValue.location ?? 0
        let activeStyle = typingStyle ?? object.caretTextStyle(at: activeCaret)
        view.typingAttributes = SlideText.editorAttributes(activeStyle, fallback: object, scale: scale)
    }
}
