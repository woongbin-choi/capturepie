import AppKit

/// 녹화 창의 자리·크기 계산 (화면 없이 검증할 수 있게 따로 둔다). 모두 전역 Cocoa 좌표.
enum RecorderLayout {
    struct Edges: OptionSet {
        let rawValue: Int
        static let left = Edges(rawValue: 1), right = Edges(rawValue: 2)
        static let bottom = Edges(rawValue: 4), top = Edges(rawValue: 8)
    }

    static let minGlass = CGSize(width: 120, height: 80)
    static let minControlWidth: CGFloat = 380
    /// 이 안쪽까지는 끌면 크기 조절
    static let grip: CGFloat = 12

    /// 틀 안의 점이 어느 가장자리에 걸리는지. 비어 있으면 가운데(옮기기).
    static func edges(at p: CGPoint, in size: CGSize) -> Edges {
        var e: Edges = []
        if p.x < grip { e.insert(.left) } else if p.x > size.width - grip { e.insert(.right) }
        if p.y < grip { e.insert(.bottom) } else if p.y > size.height - grip { e.insert(.top) }
        return e
    }

    /// 잡은 가장자리만 움직인다. 반대쪽은 그대로 두고, 최소 크기보다 작아지지 않는다.
    static func resize(_ f: CGRect, edges: Edges, by d: CGSize) -> CGRect {
        var x0 = f.minX, x1 = f.maxX, y0 = f.minY, y1 = f.maxY
        if edges.contains(.left) { x0 = min(x0 + d.width, x1 - minGlass.width) }
        if edges.contains(.right) { x1 = max(x1 + d.width, x0 + minGlass.width) }
        if edges.contains(.bottom) { y0 = min(y0 + d.height, y1 - minGlass.height) }
        if edges.contains(.top) { y1 = max(y1 + d.height, y0 + minGlass.height) }
        return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    /// 틀이 가장 많이 걸친 화면. 어디에도 안 걸치면 nil.
    static func screenIndex(for glass: CGRect, screens: [CGRect]) -> Int? {
        func area(_ r: CGRect) -> CGFloat { r.isNull ? 0 : r.width * r.height }
        let areas = screens.map { area($0.intersection(glass)) }
        guard let best = areas.indices.max(by: { areas[$0] < areas[$1] }), areas[best] > 0 else { return nil }
        return best
    }

    /// 틀 아래에 버튼 막대를 둘 자리가 없는지
    static func overlaps(glass: CGRect, height: CGFloat, visible: CGRect) -> Bool { glass.minY - height < visible.minY }

    /// 버튼 막대는 틀 바로 아래. 자리가 없으면 화면 안쪽, 틀 위에 겹쳐 둔다(영상에는 안 찍힌다).
    /// 겹칠 때는 좁혀서 틀의 크기 표시와 모서리 손잡이를 가리지 않는다.
    static func controlFrame(glass: CGRect, height: CGFloat, visible: CGRect) -> CGRect {
        let wanted = overlaps(glass: glass, height: height, visible: visible) ? min(glass.width - 260, 560) : glass.width
        let w = min(max(wanted, minControlWidth), visible.width)
        let x = min(max(glass.midX - w / 2, visible.minX), visible.maxX - w)
        let y = min(max(glass.minY - height, visible.minY), visible.maxY - height)
        return CGRect(x: x, y: y, width: w, height: height).integral
    }

    /// 처음 뜨는 자리: 지난번 자리가 이 화면이면 그대로, 아니면 지난번 크기로 이 화면 가운데.
    static func initialFrame(saved: CGRect?, visible: CGRect, controlHeight: CGFloat) -> CGRect {
        if let saved, saved.width >= minGlass.width, saved.height >= minGlass.height {
            let seen = saved.intersection(visible)
            if !seen.isNull, seen.width >= minGlass.width, seen.height >= minGlass.height { return saved }
        }
        let w = min(saved?.width ?? 720, visible.width - 40)
        let h = min(saved?.height ?? 440, visible.height - controlHeight - 40)
        return CGRect(x: visible.midX - w / 2, y: visible.midY - h / 2 + controlHeight / 2, width: w, height: h).integral
    }
}

/// 녹화 창 패널. OverlayWindow 를 이어받아 캡처·녹화 어디에도 찍히지 않는다.
final class RecorderPanel: OverlayWindow {
    var onEscape: (() -> Void)?
    /// Enter(스크롤 캡처의 시작·완료)
    var onReturn: (() -> Void)?

    convenience init() {
        self.init(contentRect: CGRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.borderless, .nonactivatingPanel],
                  backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        isReleasedWhenClosed = false
        animationBehavior = .none
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onEscape?() }
        else if event.keyCode == 36 || event.keyCode == 76, let onReturn { onReturn() }
        else { super.keyDown(with: event) }
    }
}

/// 녹화 창: 안이 비치는 틀(녹화 영역) + 그 아래 버튼 막대와 녹화 목록.
/// 녹화 중에는 틀이 마우스를 통과시켜 아래 앱을 그대로 쓸 수 있어야 해서 창을 둘로 나눈다.
final class RecorderController {
    static let barHeight: CGFloat = 44
    private static let frameKey = "recorderFrame"

    let glass = RecorderPanel()
    let control = RecorderPanel()
    let glassView = RecorderGlassView()
    let bar = RecorderBarView()
    let list: ClipListView
    /// 빨간 버튼을 눌렀을 때(녹화 중이면 멈춤)
    var onRecordButton: (() -> Void)?
    private let defaults: UserDefaults?
    private(set) var isRecording = false
    var isVisible: Bool { glass.isVisible }

    /// 테스트에서는 defaults 를 nil 로, 폴더·페이스트보드를 따로 준다.
    init(folder: URL = ScreenRecorder.folder, pasteboard: NSPasteboard = .general, defaults: UserDefaults? = .standard) {
        self.defaults = defaults
        list = ClipListView(folder: folder, pasteboard: pasteboard)
        glass.contentView = glassView
        // 틀을 누르면 틀이 앞으로 나온다. 겹쳐도 버튼이 가려지지 않게 한 단계 위에 둔다.
        control.level = NSWindow.Level(rawValue: glass.level.rawValue + 1)
        let root = NSView()
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor(white: 0.07, alpha: 0.97).cgColor
        root.layer?.cornerRadius = 8
        root.layer?.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        root.addSubview(bar)
        root.addSubview(list)
        control.contentView = root

        glassView.onDrag = { [weak self] start, edges, d in
            let f = edges.isEmpty ? start.offsetBy(dx: d.width, dy: d.height) : RecorderLayout.resize(start, edges: edges, by: d)
            self?.setGlassFrame(f)
        }
        bar.onDrag = { [weak self] start, d in
            guard let self, !self.isRecording else { return }
            self.setGlassFrame(start.offsetBy(dx: d.width, dy: d.height))
        }
        bar.glassFrame = { [weak self] in self?.glass.frame ?? .zero }
        bar.onRecord = { [weak self] in self?.onRecordButton?() }
        bar.onClose = { [weak self] in self?.close() }
        glassView.onClose = { [weak self] in self?.close() }
        for p in [glass, control] { p.onEscape = { [weak self] in self?.close() } }
        // 목록에서 끌어 다른 앱에 놓는 동안 틀이 그 앱을 가리면 놓을 수 없다
        list.onDragging = { [weak self] on in
            guard let self, !self.isRecording else { return }
            self.glass.alphaValue = on ? 0 : 1
            self.glass.ignoresMouseEvents = on
        }
        list.onOpened = { [weak self] in self?.close() }
    }

    var controlHeight: CGFloat { isRecording ? Self.barHeight : Self.barHeight + ClipListView.height }

    func show() {
        if !isVisible {
            let mouse = NSEvent.mouseLocation
            guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main else { return }
            let saved = defaults?.string(forKey: Self.frameKey).map(NSRectFromString)
            setGlassFrame(RecorderLayout.initialFrame(saved: saved, visible: screen.visibleFrame, controlHeight: controlHeight))
        }
        bar.hotkey = Settings.shared.hotkeysPaused ? nil : Settings.shared.hotkeys[.record]?.display
        list.reload()
        glass.orderFrontRegardless()
        control.orderFrontRegardless()
        control.makeKey()   // ESC 를 받게. 쓰던 앱은 활성 상태로 남는다.
    }

    /// 녹화 중에는 닫지 않는다(먼저 멈춰야 한다)
    func close() {
        guard !isRecording else { return }
        defaults?.set(NSStringFromRect(glass.frame), forKey: Self.frameKey)
        glass.orderOut(nil)
        control.orderOut(nil)
    }

    func setGlassFrame(_ f: CGRect) {
        glass.setFrame(f.integral, display: true)
        layoutControl()
    }

    private func layoutControl() {
        let screens = NSScreen.screens
        let i = RecorderLayout.screenIndex(for: glass.frame, screens: screens.map(\.frame)) ?? 0
        guard screens.indices.contains(i) else { return }
        let visible = screens[i].visibleFrame
        control.setFrame(RecorderLayout.controlFrame(glass: glass.frame, height: controlHeight, visible: visible), display: true)
        // 틀에 붙어 있으면 아래만, 틀 위에 떠 있으면 네 모서리 모두 둥글게
        let bottom: CACornerMask = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        control.contentView?.layer?.maskedCorners = RecorderLayout.overlaps(glass: glass.frame, height: controlHeight, visible: visible)
            ? bottom.union([.layerMinXMaxYCorner, .layerMaxXMaxYCorner]) : bottom
        let size = control.frame.size
        bar.frame = CGRect(x: 0, y: size.height - Self.barHeight, width: size.width, height: Self.barHeight)
        list.frame = CGRect(x: 0, y: 0, width: size.width, height: ClipListView.height)
        list.isHidden = isRecording
    }

    /// 지금 틀이 가리키는 녹화 영역: 화면과 그 화면 안 좌표(좌하단 원점). 화면 밖으로 나간 부분은 뺀다.
    func region() -> (screen: NSScreen, rect: CGRect)? {
        let screens = NSScreen.screens
        guard let i = RecorderLayout.screenIndex(for: glass.frame, screens: screens.map(\.frame)) else { return nil }
        let s = screens[i]
        return (s, glass.frame.intersection(s.frame).offsetBy(dx: -s.frame.minX, dy: -s.frame.minY))
    }

    func setRecording(_ on: Bool) {
        isRecording = on
        glassView.recording = on
        glass.ignoresMouseEvents = on
        glass.alphaValue = 1
        bar.recording = on
        bar.clock = RecordGeometry.clock(0)
        layoutControl()
        if !on { list.reload() }
    }

    func setClock(_ text: String) { bar.clock = text }
}

/// 녹화 영역 틀. 평소엔 초록빛, 녹화 중엔 투명한 채 빨간 테두리만.
final class RecorderGlassView: NSView {
    /// 끌기 시작할 때의 틀 자리, 잡은 가장자리, 움직인 거리
    var onDrag: ((CGRect, RecorderLayout.Edges, CGSize) -> Void)?
    var onClose: (() -> Void)?
    var recording = false {
        didSet { closeButton.isHidden = recording; needsDisplay = true; window?.invalidateCursorRects(for: self) }
    }
    /// 찍는 중 테두리 색(nil 이면 녹화의 빨강). 스크롤 캡처가 파랑·주황으로 쓴다.
    var recordingTint: NSColor? { didSet { needsDisplay = true } }
    let closeButton = RecorderCloseButton(badge: true)
    private var dragStart: (mouse: CGPoint, frame: CGRect, edges: RecorderLayout.Edges)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        closeButton.target = self
        closeButton.action = #selector(closeTapped)
        addSubview(closeButton)
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func closeTapped() { onClose?() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func setFrameSize(_ s: NSSize) {
        super.setFrameSize(s)
        // 오른쪽 위. 크기 조절 손잡이(grip)를 가리지 않게 안쪽에 둔다.
        let d: CGFloat = 28, m = RecorderLayout.grip
        closeButton.frame = CGRect(x: s.width - m - d, y: s.height - m - d, width: d, height: d)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.clear.setFill()
        bounds.fill(using: .copy)
        let line = NSBezierPath(rect: bounds.insetBy(dx: 1, dy: 1))
        line.lineWidth = 2
        if recording {
            (recordingTint ?? NSColor(srgbRed: 1, green: 0.23, blue: 0.2, alpha: 1)).setStroke()
            if recordingTint != nil { line.lineWidth = 3 }
            line.stroke()
            return
        }
        NSColor(srgbRed: 0.05, green: 0.65, blue: 0.42, alpha: 0.38).setFill()
        bounds.fill()
        NSColor(srgbRed: 0.2, green: 0.9, blue: 0.6, alpha: 1).setStroke()
        line.stroke()

        let shadow = NSShadow()
        shadow.shadowColor = NSColor(white: 0, alpha: 0.6)
        shadow.shadowBlurRadius = 3
        let label = NSAttributedString(string: "\(Int(bounds.width)) x \(Int(bounds.height))", attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 14, weight: .semibold), .foregroundColor: NSColor.white, .shadow: shadow,
        ])
        let s = label.size()
        label.draw(at: CGPoint(x: bounds.maxX - s.width - 22, y: 12))
        // 오른쪽 아래 크기 조절 손잡이
        let g = NSBezierPath()
        for d in [6, 11, 16] as [CGFloat] {
            g.move(to: CGPoint(x: bounds.maxX - d, y: 4))
            g.line(to: CGPoint(x: bounds.maxX - 4, y: d))
        }
        g.lineWidth = 1.5
        NSColor.white.setStroke()
        g.stroke()
    }

    override func resetCursorRects() {
        guard !recording else { return }
        let g = RecorderLayout.grip, b = bounds
        // 닫기 버튼 자리는 빼고 손 모양
        let x = closeButton.frame
        addCursorRect(CGRect(x: g, y: g, width: b.width - 2 * g, height: x.minY - g), cursor: .openHand)
        addCursorRect(CGRect(x: g, y: x.minY, width: x.minX - g, height: x.height), cursor: .openHand)
        addCursorRect(x, cursor: .pointingHand)
        for r in [CGRect(x: 0, y: g, width: g, height: b.height - 2 * g), CGRect(x: b.maxX - g, y: g, width: g, height: b.height - 2 * g)] {
            addCursorRect(r, cursor: .resizeLeftRight)
        }
        for r in [CGRect(x: g, y: 0, width: b.width - 2 * g, height: g), CGRect(x: g, y: b.maxY - g, width: b.width - 2 * g, height: g)] {
            addCursorRect(r, cursor: .resizeUpDown)
        }
        if #available(macOS 15.0, *) {
            let corners: [(CGFloat, CGFloat, NSCursor.FrameResizePosition)] = [
                (0, 0, .bottomLeft), (b.maxX - g, 0, .bottomRight), (0, b.maxY - g, .topLeft), (b.maxX - g, b.maxY - g, .topRight),
            ]
            for (x, y, pos) in corners {
                addCursorRect(CGRect(x: x, y: y, width: g, height: g), cursor: .frameResize(position: pos, directions: .all))
            }
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard !recording, let window else { return }
        dragStart = (NSEvent.mouseLocation, window.frame,
                     RecorderLayout.edges(at: convert(event.locationInWindow, from: nil), in: bounds.size))
    }

    override func mouseDragged(with event: NSEvent) {
        guard let s = dragStart else { return }
        let m = NSEvent.mouseLocation
        onDrag?(s.frame, s.edges, CGSize(width: m.x - s.mouse.x, height: m.y - s.mouse.y))
    }

    override func mouseUp(with event: NSEvent) { dragStart = nil }
}

/// 버튼 막대: 왼쪽 닫기, 가운데 녹화/멈춤, 오른쪽 단축키 안내 또는 경과 시간. 빈 곳을 끌면 틀이 움직인다.
final class RecorderBarView: NSView {
    var onRecord: (() -> Void)?
    var onClose: (() -> Void)?
    var onDrag: ((CGRect, CGSize) -> Void)?
    var glassFrame: (() -> CGRect)?
    var recording = false { didSet { refresh() } }
    var clock = "0:00" { didSet { refresh() } }
    var hotkey: String? { didSet { refresh() } }
    let recordButton = RecordButton()
    let closeButton = RecorderCloseButton(badge: false)
    private let label = NSTextField(labelWithString: "")
    private var dragStart: (mouse: CGPoint, frame: CGRect)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        closeButton.target = self
        closeButton.action = #selector(closeTapped)
        recordButton.target = self
        recordButton.action = #selector(recordTapped)
        label.alignment = .right
        label.lineBreakMode = .byTruncatingHead
        [closeButton, recordButton, label].forEach(addSubview)
        refresh()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    @objc private func closeTapped() { onClose?() }
    @objc private func recordTapped() { onRecord?() }

    private func refresh() {
        closeButton.isHidden = recording
        recordButton.recording = recording
        recordButton.toolTip = recording ? "녹화 멈추고 복사" : "녹화 시작"
        recordButton.setAccessibilityLabel(recording ? "녹화 멈추기" : "녹화 시작")
        if recording {
            label.stringValue = clock
            label.font = .monospacedDigitSystemFont(ofSize: 15, weight: .semibold)
            label.textColor = .white
        } else {
            label.stringValue = hotkey.map { "\($0) 시작 · 멈춤" } ?? ""
            label.font = .systemFont(ofSize: 11)
            label.textColor = NSColor(white: 0.6, alpha: 1)
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let h = bounds.height
        closeButton.frame = CGRect(x: 10, y: (h - 26) / 2, width: 26, height: 26)
        recordButton.frame = CGRect(x: bounds.midX - 18, y: (h - 36) / 2, width: 36, height: 36)
        let lh = label.intrinsicContentSize.height
        label.frame = CGRect(x: bounds.midX + 26, y: (h - lh) / 2, width: max(0, bounds.maxX - 14 - bounds.midX - 26), height: lh)
    }

    override func mouseDown(with event: NSEvent) { dragStart = (NSEvent.mouseLocation, glassFrame?() ?? .zero) }
    override func mouseDragged(with event: NSEvent) {
        guard let s = dragStart else { return }
        let m = NSEvent.mouseLocation
        onDrag?(s.frame, CGSize(width: m.x - s.mouse.x, height: m.y - s.mouse.y))
    }
    override func mouseUp(with event: NSEvent) { dragStart = nil }
}

/// 닫기(X). badge 면 어떤 화면 위에서도 보이게 어두운 동그라미를 깐다.
final class RecorderCloseButton: NSButton {
    private let badge: Bool

    init(badge: Bool) {
        self.badge = badge
        super.init(frame: .zero)
        isBordered = false
        title = ""
        toolTip = "닫기 (ESC)"
        setAccessibilityLabel("닫기")
    }

    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        if badge {
            let r = bounds.insetBy(dx: 1, dy: 1)
            NSColor(white: isHighlighted ? 0.3 : 0.07, alpha: 0.9).setFill()
            NSBezierPath(ovalIn: r).fill()
            let ring = NSBezierPath(ovalIn: r)
            ring.lineWidth = 1.5
            NSColor.white.setStroke()
            ring.stroke()
        }
        let x = NSBezierPath(), k: CGFloat = 4.5, cx = bounds.midX, cy = bounds.midY
        x.move(to: CGPoint(x: cx - k, y: cy - k)); x.line(to: CGPoint(x: cx + k, y: cy + k))
        x.move(to: CGPoint(x: cx - k, y: cy + k)); x.line(to: CGPoint(x: cx + k, y: cy - k))
        x.lineWidth = 2
        x.lineCapStyle = .round
        NSColor(white: 1, alpha: isHighlighted ? 0.6 : 1).setStroke()
        x.stroke()
    }
}

/// 흰 테두리 안의 빨간 동그라미(녹화) / 빨간 네모(멈춤)
final class RecordButton: NSButton {
    var recording = false { didSet { needsDisplay = true } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        isBordered = false
        title = ""
    }

    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 4, dy: 4)
        NSColor.white.setStroke()
        let ring = NSBezierPath(ovalIn: r)
        ring.lineWidth = 2.5
        ring.stroke()
        NSColor(srgbRed: 1, green: 0.27, blue: 0.25, alpha: isHighlighted ? 0.6 : 1).setFill()
        if recording {
            NSBezierPath(roundedRect: r.insetBy(dx: 8, dy: 8), xRadius: 2, yRadius: 2).fill()
        } else {
            NSBezierPath(ovalIn: r.insetBy(dx: 4, dy: 4)).fill()
        }
    }
}
