import AppKit
import ScreenCaptureKit

/// 스크롤 캡처 중 화면 쪽 상태(메인 스레드로 알린다)
struct ScrollProgress {
    var outcome: ScrollStitcher.Outcome
    var pixelHeight: Int
    /// 놓쳐서 빠진 곳 수
    var gaps: Int
    var thumbnail: CGImage?
}

/// 틀 영역만 계속 찍어(SCStream) 잇기 엔진에 넘긴다. 우리 앱 창(틀·막대·미리보기)과 마우스 화살표는 빼고 찍는다.
/// 처리가 밀리면 가장 최근 장 하나만 남기고 버린다(겹친 부분이 넉넉하면 몇 장 건너뛰어도 이어진다).
final class ScrollGrabber: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    /// 스트림 콜백 큐
    private let queue = DispatchQueue(label: "capturepie.scroll.capture")
    /// 잇기 큐(무거운 계산)
    private let work = DispatchQueue(label: "capturepie.scroll.stitch")
    private let lock = NSLock()
    /// 잇는 동안 쌓아 둘 장 수. 넘치면 마지막 장만 새 것으로 바꾼다
    static let queueLimit = 6
    private var pending: [ScrollFrame] = []
    private var busy = false
    private var stitcher: ScrollChain?
    private var stream: SCStream?
    private var stopped = false

    var onProgress: ((ScrollProgress) -> Void)?
    var onError: ((Error) -> Void)?

    /// rect: 그 화면 안의 영역(point, 좌하단 원점)
    @MainActor
    func start(displayID: CGDirectDisplayID, rect: CGRect, screenSize: CGSize, scale: CGFloat, maxPoints: CGFloat,
               excludeSelf: Bool = true) async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else { throw RecordError.noDisplay }
        let me = excludeSelf ? content.applications.first { $0.processID == getpid() } : nil
        let filter = me.map { SCContentFilter(display: display, excludingApplications: [$0], exceptingWindows: []) }
            ?? SCContentFilter(display: display, excludingWindows: [])
        let source = RecordGeometry.sourceRect(rect, displaySize: screenSize)
        guard source.width >= 40, source.height >= 40 else { throw RecordError.tooSmall }
        let w = Int(source.width * scale), h = Int(source.height * scale)
        let cfg = SCStreamConfiguration()
        cfg.sourceRect = source
        cfg.width = w
        cfg.height = h
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: 20)
        cfg.showsCursor = false
        cfg.pixelFormat = kCVPixelFormatType_32BGRA
        cfg.colorSpaceName = CGColorSpace.sRGB
        cfg.queueDepth = 4
        lock.withLock {
            stitcher = ScrollChain(width: w, height: h, maxHeight: Int(maxPoints * scale), gapHeight: Int(24 * scale))
            pending = []
            busy = false
            stopped = false
        }
        let stream = SCStream(filter: filter, configuration: cfg, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await stream.startCapture()
        self.stream = stream
    }

    /// 찍기를 멈추고, 남은 장까지 이은 뒤 한 장으로 돌려준다.
    /// gaps: 너무 빨라 빠진 곳 수(결과 그 자리에 표시돼 있다).
    @MainActor
    func finish() async -> (image: CGImage?, gaps: Int) {
        let s = stream
        stream = nil
        try? await s?.stopCapture()
        return await withCheckedContinuation { cont in
            work.async {
                self.lock.lock()
                self.stopped = true
                let last = self.pending
                self.pending = []
                let st = self.stitcher
                self.stitcher = nil
                self.lock.unlock()
                for f in last { st?.add(f) }
                let gaps = st?.gaps ?? 0
                cont.resume(returning: (st?.finish(), gaps))
            }
        }
    }

    @MainActor
    func cancel() {
        let s = stream
        stream = nil
        lock.withLock { stopped = true; stitcher = nil; pending = [] }
        Task { try? await s?.stopCapture() }
    }

    // MARK: SCStreamOutput

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sb.isValid,
              let atts = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = atts.first?[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
              let pb = CMSampleBufferGetImageBuffer(sb) else { return }
        guard let frame = Self.copy(pb) else { return }
        lock.lock()
        if stopped { lock.unlock(); return }
        if pending.count < Self.queueLimit { pending.append(frame) } else { pending[pending.count - 1] = frame }
        let start = !busy
        if start { busy = true }
        lock.unlock()
        if start { work.async { self.drain() } }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        DispatchQueue.main.async { self.onError?(error) }
    }

    private func drain() {
        while true {
            lock.lock()
            guard !stopped, let st = stitcher, !pending.isEmpty else { busy = false; lock.unlock(); return }
            let f = pending.removeFirst()
            lock.unlock()
            let o = st.add(f)
            let p = ScrollProgress(outcome: o, pixelHeight: st.rows, gaps: st.gaps, thumbnail: st.thumbnail())
            DispatchQueue.main.async { self.onProgress?(p) }
        }
    }

    /// 픽셀 버퍼(줄 끝에 여백이 있을 수 있다)를 빈틈없는 BGRA 로 옮긴다.
    static func copy(_ pb: CVPixelBuffer) -> ScrollFrame? {
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pb) else { return nil }
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb), bpr = CVPixelBufferGetBytesPerRow(pb)
        var out = [UInt8](repeating: 0, count: w * h * 4)
        out.withUnsafeMutableBytes { dst in
            for r in 0..<h { memcpy(dst.baseAddress! + r * w * 4, base + r * bpr, w * 4) }
        }
        return ScrollFrame(width: w, height: h, pixels: out)
    }
}

/// 스크롤 캡처 창: 녹화와 같은 초록 틀 + 아래 버튼 막대 + 옆 미리보기.
/// 찍는 동안 틀은 마우스를 통과시켜, 틀 안을 그대로 휠·트랙패드로 굴릴 수 있다.
@MainActor
final class ScrollCaptureController {
    enum Phase { case framing, starting, capturing, finishing }

    /// 결과 최대 높이(point)
    static let maxPoints: CGFloat = 20_000
    static let previewWidth: CGFloat = 112
    private static let frameKey = "scrollFrame"

    let glass = RecorderPanel()
    let control = RecorderPanel()
    let preview = RecorderPanel()
    let glassView = RecorderGlassView()
    let bar = ScrollBarView()
    private let previewView = ScrollPreviewView()
    private let grabber = ScrollGrabber()
    let auto = AutoScroller()
    private(set) var phase = Phase.framing
    private var scale: CGFloat = 2
    private var screen: NSScreen?

    var isVisible: Bool { glass.isVisible }
    var isCapturing: Bool { phase != .framing }
    /// 다 이었을 때(이미지, 찍은 화면, 빠진 곳 수). 이미지가 nil 이면 실패.
    var onFinished: ((CGImage?, NSScreen?, Int) -> Void)?
    var onError: ((Error) -> Void)?
    /// 자동 스크롤을 눌렀는데 권한이 없거나 모자랄 때. 틀은 이미 닫혀 있다.
    var onNeedsPermission: (@MainActor (ScrollTarget?) -> Void)?

    init() {
        glass.contentView = glassView
        control.level = NSWindow.Level(rawValue: glass.level.rawValue + 1)
        preview.level = control.level
        let root = NSView()
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor(white: 0.07, alpha: 0.97).cgColor
        root.layer?.cornerRadius = 8
        root.addSubview(bar)
        control.contentView = root
        preview.contentView = previewView

        glassView.recordingTint = NSColor(srgbRed: 0.2, green: 0.6, blue: 1, alpha: 1)
        glassView.onDrag = { [weak self] start, edges, d in
            let f = edges.isEmpty ? start.offsetBy(dx: d.width, dy: d.height) : RecorderLayout.resize(start, edges: edges, by: d)
            self?.setGlassFrame(f)
        }
        bar.onDrag = { [weak self] start, d in
            guard let self, self.phase == .framing else { return }
            self.setGlassFrame(start.offsetBy(dx: d.width, dy: d.height))
        }
        bar.glassFrame = { [weak self] in self?.glass.frame ?? .zero }
        bar.onMain = { [weak self] in self?.mainAction() }
        bar.onClose = { [weak self] in self?.cancel() }
        bar.onAuto = { [weak self] in self?.toggleAuto() }
        auto.onState = { [weak self] in self?.bar.auto = $0 }
        auto.canScroll = { [weak self] in
            guard let self else { return false }
            let p = NSEvent.mouseLocation
            return self.glass.frame.contains(p) && !self.control.frame.contains(p) && !self.preview.frame.contains(p)
        }
        auto.onStop = { [weak self] v in
            guard let self, self.phase == .capturing else { return }
            if v == .ended { self.finish() } else { self.bar.autoRefused = true }
        }
        glassView.onClose = { [weak self] in self?.cancel() }
        for p in [glass, control, preview] {
            p.onEscape = { [weak self] in self?.cancel() }
            p.onReturn = { [weak self] in self?.mainAction() }
        }
        grabber.onProgress = { [weak self] p in self?.progress(p) }
        grabber.onError = { [weak self] e in
            guard let self, self.phase == .capturing else { return }
            self.cancel(force: true)
            self.onError?(e)
        }
    }

    /// 틀을 띄운다. 마우스 아래 창이 있으면 그 창에 맞추고, 없으면 지난번 자리.
    func show() {
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main else { return }
        let visible = screen.visibleFrame
        let h = RecorderController.barHeight
        var frame: CGRect
        if let win = WindowFinder.topmost(at: mouse, in: WindowFinder.visibleWindows()) {
            frame = win.intersection(visible)
        } else {
            let saved = UserDefaults.standard.string(forKey: Self.frameKey).map(NSRectFromString)
            frame = RecorderLayout.initialFrame(saved: saved, visible: visible, controlHeight: h)
        }
        if frame.isNull || frame.width < RecorderLayout.minGlass.width || frame.height < RecorderLayout.minGlass.height {
            frame = RecorderLayout.initialFrame(saved: nil, visible: visible, controlHeight: h)
        }
        phase = .framing
        setLocked(false)
        bar.state = .framing(hotkey: Settings.shared.hotkeysPaused ? nil : Settings.shared.hotkeys[.scroll]?.display)
        bar.offerWatermark(Settings.shared.watermark.active)
        preview.orderOut(nil)
        setGlassFrame(frame)
        glass.orderFrontRegardless()
        control.orderFrontRegardless()
        control.makeKey()
    }

    /// 버튼·Enter·단축키: 맞추는 중이면 시작, 찍는 중이면 끝내기
    func mainAction() {
        switch phase {
        case .framing: start()
        case .capturing: finish()
        case .starting, .finishing: break
        }
    }

    /// 자동 버튼: 맞추는 중이면 자동으로 굴리며 시작하고, 찍는 중이면 자동을 켜고 끈다. 끈 뒤에는 직접 굴려 이어 갈 수 있다.
    func toggleAuto() {
        guard phase == .framing || phase == .capturing else { return }
        if auto.state != .off { auto.stop(); return }
        let target = ScrollTarget.at(CGPoint(x: glass.frame.midX, y: glass.frame.midY))
        guard auto.aim(at: target, level: ScrollPermission.level(for: target), point: glassCenter) else {
            cancel()   // 틀이 권한 창을 가리지 않게
            onNeedsPermission?(target)
            return
        }
        if phase == .framing { start(auto: true) } else { startAuto() }
    }

    /// 틀 가운데(CoreGraphics 전역 좌표)
    private var glassCenter: CGPoint {
        CGPoint(x: glass.frame.midX, y: (NSScreen.screens.first?.frame.maxY ?? 0) - glass.frame.midY)
    }

    private func startAuto() {
        bar.autoRefused = false
        // 휠 신호는 마우스 아래 창으로 간다. 버튼을 누르느라 틀 밖에 있는 마우스를 틀 가운데로 옮긴다.
        if !auto.canScroll() { CGWarpMouseCursorPosition(glassCenter) }
        auto.start(height: glass.frame.height)
    }

    func cancel(force: Bool = false) {
        if phase == .finishing && !force { return }
        if phase == .capturing || phase == .starting { grabber.cancel() }
        close()
    }

    private func close() {
        auto.stop()
        bar.autoRefused = false
        if phase == .framing { UserDefaults.standard.set(NSStringFromRect(glass.frame), forKey: Self.frameKey) }
        phase = .framing
        setLocked(false)
        glass.orderOut(nil)
        control.orderOut(nil)
        preview.orderOut(nil)
        previewView.image = nil
    }

    private func start(auto: Bool = false) {
        let screens = NSScreen.screens
        guard let i = RecorderLayout.screenIndex(for: glass.frame, screens: screens.map(\.frame)) else { return }
        let s = screens[i]
        let rect = glass.frame.intersection(s.frame).offsetBy(dx: -s.frame.minX, dy: -s.frame.minY)
        UserDefaults.standard.set(NSStringFromRect(glass.frame), forKey: Self.frameKey)
        screen = s
        scale = s.backingScaleFactor
        phase = .starting
        setLocked(true)
        bar.state = .capturing(points: 0, gaps: 0, lost: false)
        previewView.image = nil
        layoutPreview()
        preview.orderFrontRegardless()
        Task { @MainActor in
            do {
                try await grabber.start(displayID: s.displayID, rect: rect, screenSize: s.frame.size, scale: s.backingScaleFactor,
                                        maxPoints: Self.maxPoints)
                guard phase == .starting else { grabber.cancel(); return }
                phase = .capturing
                if auto { startAuto() }
            } catch {
                guard phase == .starting else { return }
                close()
                onError?(error)
            }
        }
    }

    private func finish() {
        auto.stop()
        phase = .finishing
        bar.state = .finishing
        Task { @MainActor in
            let result = await grabber.finish()
            let s = screen, mark = bar.watermarkOn ? Settings.shared.watermark : nil
            close()
            onFinished?(result.image.map { mark?.stamped($0, scale: scale) ?? $0 }, s, result.gaps)
        }
    }

    private func progress(_ p: ScrollProgress) {
        guard phase == .capturing || phase == .starting else { return }
        auto.saw(p.outcome)
        if case .appended = p.outcome { bar.autoRefused = false }
        let points = Int((CGFloat(p.pixelHeight) / scale).rounded())
        let lost = p.outcome == .lost
        bar.state = .capturing(points: points, gaps: p.gaps, lost: lost)
        glassView.recordingTint = lost ? NSColor(srgbRed: 1, green: 0.6, blue: 0.1, alpha: 1)
            : NSColor(srgbRed: 0.2, green: 0.6, blue: 1, alpha: 1)
        if let t = p.thumbnail { previewView.image = t }
        if p.outcome == .full { finish() }
    }

    // MARK: 배치

    private func setLocked(_ on: Bool) {
        glassView.recording = on
        glass.ignoresMouseEvents = on
        if !on { glassView.recordingTint = NSColor(srgbRed: 0.2, green: 0.6, blue: 1, alpha: 1) }
    }

    func setGlassFrame(_ f: CGRect) {
        glass.setFrame(f.integral, display: true)
        let screens = NSScreen.screens
        let i = RecorderLayout.screenIndex(for: glass.frame, screens: screens.map(\.frame)) ?? 0
        guard screens.indices.contains(i) else { return }
        let visible = screens[i].visibleFrame
        let h = RecorderController.barHeight
        control.setFrame(RecorderLayout.controlFrame(glass: glass.frame, height: h, visible: visible), display: true)
        bar.frame = CGRect(origin: .zero, size: control.frame.size)
        layoutPreview()
    }

    /// 미리보기는 틀 오른쪽 바깥. 자리가 없으면 왼쪽, 그래도 없으면 틀 안 오른쪽 위(찍히지는 않는다).
    private func layoutPreview() {
        let screens = NSScreen.screens
        let i = RecorderLayout.screenIndex(for: glass.frame, screens: screens.map(\.frame)) ?? 0
        guard screens.indices.contains(i) else { return }
        preview.setFrame(ScrollLayout.previewFrame(glass: glass.frame, width: Self.previewWidth,
                                                   visible: screens[i].visibleFrame), display: true)
    }
}

enum ScrollLayout {
    static func previewFrame(glass g: CGRect, width w: CGFloat, visible v: CGRect, gap: CGFloat = 8) -> CGRect {
        let h = min(g.height, v.height)
        let y = min(max(g.maxY - h, v.minY), v.maxY - h)
        if g.maxX + gap + w <= v.maxX { return CGRect(x: g.maxX + gap, y: y, width: w, height: h).integral }
        if g.minX - gap - w >= v.minX { return CGRect(x: g.minX - gap - w, y: y, width: w, height: h).integral }
        return CGRect(x: min(g.maxX, v.maxX) - w - 12, y: y + 12, width: w, height: max(80, h - 60)).integral
    }

    /// "1,240pt" 처럼
    static func height(_ points: Int) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        return f.string(from: NSNumber(value: points)) ?? "\(points)"
    }
}

/// 이어지는 결과를 위에서부터 작게 보여 준다. 길어지면 아래쪽(방금 붙은 곳)을 보여 준다.
final class ScrollPreviewView: NSView {
    var image: CGImage? { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.clear.setFill()
        bounds.fill(using: .copy)
        let box = NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8)
        NSColor(white: 0.07, alpha: 0.95).setFill()
        box.fill()
        guard let image, let ctx = NSGraphicsContext.current?.cgContext else {
            let t = NSAttributedString(string: "굴리면\n여기에\n이어져요", attributes: [
                .font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor(white: 0.6, alpha: 1),
            ])
            let s = t.boundingRect(with: bounds.size, options: .usesLineFragmentOrigin)
            t.draw(with: CGRect(x: (bounds.width - s.width) / 2, y: (bounds.height - s.height) / 2, width: s.width, height: s.height),
                   options: .usesLineFragmentOrigin)
            return
        }
        let inner = bounds.insetBy(dx: 6, dy: 6)
        let k = inner.width / CGFloat(image.width)
        let fullH = CGFloat(image.height) * k
        ctx.saveGState()
        NSBezierPath(roundedRect: inner, xRadius: 4, yRadius: 4).addClip()
        // 넘치면 아래쪽을 맞춘다
        let y = fullH <= inner.height ? inner.maxY - fullH : inner.minY
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: inner.minX, y: y, width: inner.width, height: fullH))
        ctx.restoreGState()
    }
}

/// 막대: 왼쪽 닫기, 시작/완료, 자동 스크롤, 오른쪽 안내·높이. 빈 곳을 끌면 틀이 움직인다.
final class ScrollBarView: NSView {
    enum State: Equatable {
        case framing(hotkey: String?)
        case capturing(points: Int, gaps: Int, lost: Bool)
        case finishing
    }

    var onMain: (() -> Void)?
    var onClose: (() -> Void)?
    var onAuto: (() -> Void)?
    var onDrag: ((CGRect, CGSize) -> Void)?
    var glassFrame: (() -> CGRect)?
    var state = State.framing(hotkey: nil) { didSet { if state != oldValue { refresh() } } }
    let closeButton = RecorderCloseButton(badge: false)
    let mainButton = ScrollMainButton()
    let autoButton = ScrollMainButton()
    var auto = AutoScroller.State.off { didSet { if auto != oldValue { refresh() } } }
    /// 자동으로 굴려 봤지만 움직이지 않았는지
    var autoRefused = false { didSet { if autoRefused != oldValue { refresh() } } }
    /// 워터마크를 자동으로 넣는 동안에만 보인다. 끄면 이번 스크롤 캡처에만 빠진다.
    let watermarkBox = ScrollCheckBox(checkboxWithTitle: "", target: nil, action: nil)
    var watermarkOn: Bool { !watermarkBox.isHidden && watermarkBox.state == .on }
    private let label = NSTextField(labelWithString: "")
    private var dragStart: (mouse: CGPoint, frame: CGRect)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        closeButton.target = self
        closeButton.action = #selector(closeTapped)
        mainButton.target = self
        mainButton.action = #selector(mainTapped)
        autoButton.target = self
        autoButton.action = #selector(autoTapped)
        autoButton.quiet = true
        autoButton.toolTip = "페이지 끝까지 자동으로 굴리고 복사합니다"
        label.lineBreakMode = .byTruncatingTail
        watermarkBox.attributedTitle = NSAttributedString(string: "워터마크", attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.white])
        watermarkBox.appearance = NSAppearance(named: .darkAqua)
        watermarkBox.isHidden = true
        [closeButton, mainButton, autoButton, watermarkBox, label].forEach(addSubview)
        refresh()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    @objc private func closeTapped() { onClose?() }
    @objc private func mainTapped() { onMain?() }
    @objc private func autoTapped() { onAuto?() }

    func offerWatermark(_ on: Bool) {
        watermarkBox.isHidden = !on
        watermarkBox.state = on ? .on : .off
        needsLayout = true
    }

    private func refresh() {
        label.font = .systemFont(ofSize: 12)
        switch state {
        case .framing(let hotkey):
            mainButton.title = "시작"
            mainButton.isEnabled = true
            label.stringValue = "틀을 맞추고 시작 · Enter\(hotkey.map { " · \($0)" } ?? "")"
            label.textColor = NSColor(white: 0.65, alpha: 1)
        case .capturing(let points, let gaps, let lost):
            mainButton.title = "완료"
            mainButton.isEnabled = true
            if auto == .waiting {
                label.stringValue = "마우스를 틀 안에 두면 계속 굴러가요"
                label.textColor = NSColor(srgbRed: 1, green: 0.7, blue: 0.3, alpha: 1)
            } else if autoRefused {
                label.stringValue = "자동으로 안 굴러가요 · 직접 굴려 주세요"
                label.textColor = NSColor(srgbRed: 1, green: 0.7, blue: 0.3, alpha: 1)
            } else if auto == .running {
                label.stringValue = "\(ScrollLayout.height(points))pt · 끝까지 가면 복사돼요"
                label.textColor = .white
            } else if lost {
                label.stringValue = "일부 빠짐 · 위로 되돌리면 채워져요"
                label.textColor = NSColor(srgbRed: 1, green: 0.7, blue: 0.3, alpha: 1)
            } else if gaps > 0 {
                label.stringValue = "\(ScrollLayout.height(points))pt 이어짐 · \(gaps)곳 빠짐"
                label.textColor = .white
            } else {
                label.stringValue = points == 0 ? "틀 안을 아래로 천천히 굴리세요" : "\(ScrollLayout.height(points))pt 이어짐 · Enter 로 완료"
                label.textColor = .white
            }
        case .finishing:
            mainButton.title = "잇는 중"
            mainButton.isEnabled = false
            label.stringValue = ""
        }
        autoButton.isHidden = state == .finishing
        mainButton.needsDisplay = true
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let h = bounds.height
        closeButton.frame = CGRect(x: 10, y: (h - 26) / 2, width: 26, height: 26)
        mainButton.frame = CGRect(x: 46, y: (h - 28) / 2, width: 76, height: 28)
        // 좁으면 짧은 이름으로
        let wide = bounds.width >= 520
        autoButton.title = auto != .off ? (wide ? "자동 멈춤" : "멈춤") : (wide ? "자동 스크롤" : "자동")
        autoButton.frame = CGRect(x: 128, y: (h - 28) / 2, width: wide ? 92 : 56, height: 28)
        autoButton.needsDisplay = true
        let lx = autoButton.frame.maxX + 12
        let lh = label.intrinsicContentSize.height, box = watermarkBox.intrinsicContentSize
        watermarkBox.frame = CGRect(x: bounds.width - box.width - 12, y: (h - box.height) / 2, width: box.width, height: box.height)
        label.frame = CGRect(x: lx, y: (h - lh) / 2, width: max(0, bounds.width - lx - 12 - (watermarkBox.isHidden ? 0 : box.width + 12)), height: lh)
    }

    override func mouseDown(with event: NSEvent) { dragStart = (NSEvent.mouseLocation, glassFrame?() ?? .zero) }
    override func mouseDragged(with event: NSEvent) {
        guard let s = dragStart else { return }
        let m = NSEvent.mouseLocation
        onDrag?(s.frame, CGSize(width: m.x - s.mouse.x, height: m.y - s.mouse.y))
    }
    override func mouseUp(with event: NSEvent) { dragStart = nil }
}

/// 굴리느라 다른 앱이 앞에 있을 때도 첫 클릭에 눌리는 체크 상자
final class ScrollCheckBox: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// 알약 버튼. 시작·완료는 파란색, 자동은 회색(quiet).
final class ScrollMainButton: NSButton {
    var quiet = false
    override init(frame: NSRect) {
        super.init(frame: frame)
        isBordered = false
    }

    required init?(coder: NSCoder) { fatalError() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 1, dy: 1)
        let fill = quiet ? NSColor(white: isHighlighted ? 0.2 : 0.3, alpha: 1) : isEnabled ? NSColor(srgbRed: 0.2, green: 0.55, blue: 1, alpha: isHighlighted ? 0.7 : 1) : NSColor(white: 0.3, alpha: 1)
        fill.setFill()
        NSBezierPath(roundedRect: r, xRadius: r.height / 2, yRadius: r.height / 2).fill()
        let t = NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: NSColor.white,
        ])
        let s = t.size()
        t.draw(at: CGPoint(x: r.midX - s.width / 2, y: r.midY - s.height / 2))
    }
}
