import AppKit
import Carbon.HIToolbox

/// 글자 도구의 글꼴. 한글이 나오는 글꼴만 두고, 이 맥에 없는 것은 목록에서 뺀다.
enum TextFace: String, CaseIterable {
    case gothic, myungjo, round, pen

    var title: String {
        switch self {
        case .gothic: return "고딕"
        case .myungjo: return "명조"
        case .round: return "둥근"
        case .pen: return "손글씨"
        }
    }

    /// 앞에서부터 있는 것을 쓴다. 고딕은 시스템 글꼴.
    private var families: [String] {
        switch self {
        case .gothic: return []
        case .myungjo: return ["Nanum Myeongjo", "AppleMyungjo"]
        case .round: return ["BM Jua"]
        case .pen: return ["Nanum Pen Script"]
        }
    }

    private static let installed = Set(NSFontManager.shared.availableFontFamilies)
    var family: String? { families.first(where: Self.installed.contains) }
    static let available = allCases.filter { $0 == .gothic || $0.family != nil }
}

enum TextWeight: String, CaseIterable {
    case regular, bold, heavy

    var title: String {
        switch self {
        case .regular: return "보통"
        case .bold: return "굵게"
        case .heavy: return "아주 굵게"
        }
    }
}

/// 글자 모양 한 벌
struct TextStyle: Equatable {
    static let sizes: [CGFloat] = [14, 20, 28, 40]

    var face: TextFace = .gothic
    var weight: TextWeight = .bold
    var size: CGFloat = 20

    var lineHeight: CGFloat { ceil(size * 1.35) }

    func attributes(color: CGColor) -> [NSAttributedString.Key: Any] {
        // 입력 칸과 결과 그림의 줄 간격이 어긋나지 않게 높이를 못 박는다
        let para = NSMutableParagraphStyle()
        para.minimumLineHeight = lineHeight
        para.maximumLineHeight = lineHeight
        var attrs: [NSAttributedString.Key: Any] = [.foregroundColor: NSColor(cgColor: color) ?? .red, .paragraphStyle: para]
        guard let family = face.family else {
            let w: NSFont.Weight = weight == .regular ? .regular : weight == .bold ? .bold : .black
            attrs[.font] = NSFont.systemFont(ofSize: size, weight: w)
            return attrs
        }
        // 굵기가 여럿인 글꼴이면 그 굵기를, 하나뿐이면 테두리를 덧그어 굵게 한다
        let want = weight == .regular ? 5 : weight == .bold ? 9 : 10
        let manager = NSFontManager.shared
        let font = manager.font(withFamily: family, traits: [], weight: want, size: size) ?? .systemFont(ofSize: size)
        attrs[.font] = font
        if weight != .regular, manager.weight(of: font) < 8 { attrs[.strokeWidth] = weight == .bold ? -3 : -6 }
        return attrs
    }

    func measure(_ s: String, color: CGColor = CGColor(gray: 0, alpha: 1)) -> CGSize {
        let width = NSAttributedString(string: s, attributes: attributes(color: color)).size().width
        return CGSize(width: ceil(width), height: CGFloat(s.components(separatedBy: "\n").count) * lineHeight)
    }
}

/// 캡처 화면 위의 글자 입력 칸. Enter 확정, ⇧Enter(⌥Enter) 줄바꿈, ESC 취소.
/// 메뉴가 없는 앱이라 ⌘V 같은 편집 단축키도 여기서 직접 받는다.
final class TextBox: NSTextView, NSTextViewDelegate {
    var onCommit: () -> Void = {}
    var onCancel: () -> Void = {}
    var onChange: () -> Void = {}
    private var shiftHeld = false

    static func make() -> TextBox {
        let box = TextBox(frame: .zero)
        box.drawsBackground = false
        box.isRichText = false
        box.allowsUndo = true
        box.textContainerInset = .zero
        box.textContainer?.lineFragmentPadding = 0
        box.textContainer?.widthTracksTextView = false
        box.textContainer?.size = CGSize(width: 100_000, height: 100_000)
        box.isAutomaticQuoteSubstitutionEnabled = false
        box.isAutomaticDashSubstitutionEnabled = false
        box.isAutomaticTextReplacementEnabled = false
        box.isAutomaticSpellingCorrectionEnabled = false
        box.isContinuousSpellCheckingEnabled = false
        box.delegate = box
        return box
    }

    /// 글자 전체를 이 모양으로 바꾸고, 왼쪽 위는 그대로 둔 채 크기를 맞춘다.
    func apply(_ style: TextStyle, color: CGColor) {
        let attrs = style.attributes(color: color)
        textStorage?.setAttributes(attrs, range: NSRange(location: 0, length: (string as NSString).length))
        typingAttributes = attrs
        insertionPointColor = NSColor(cgColor: color) ?? .red
        fit(style)
    }

    func fit(_ style: TextStyle) {
        let s = style.measure(string.isEmpty ? "글자 입력" : string)
        let top = frame.maxY
        frame = CGRect(x: frame.minX, y: top - s.height, width: s.width + style.size, height: s.height)
    }

    override func keyDown(with event: NSEvent) {
        shiftHeld = event.modifierFlags.contains(.shift)
        super.keyDown(with: event)
    }

    func textView(_ textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        switch sel {
        case #selector(NSResponder.insertNewline(_:)):
            if shiftHeld { insertText("\n", replacementRange: selectedRange()) } else { onCommit() }
            return true
        case #selector(NSResponder.cancelOperation(_:)), #selector(NSTextView.complete(_:)):
            onCancel()
            return true
        default:
            return false
        }
    }

    func textDidChange(_ notification: Notification) { onChange() }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown, event.modifierFlags.contains(.command) else { return super.performKeyEquivalent(with: event) }
        switch Int(event.keyCode) {
        case kVK_ANSI_A: selectAll(nil)
        case kVK_ANSI_C: copy(nil)
        case kVK_ANSI_X: cut(nil)
        case kVK_ANSI_V: pasteAsPlainText(nil)
        case kVK_ANSI_Z: event.modifierFlags.contains(.shift) ? undoManager?.redo() : undoManager?.undo()
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }
}
