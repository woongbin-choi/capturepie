import AppKit
import Carbon.HIToolbox

/// 다른 앱을 활성 상태로 둔 채로도 키 입력(ESC·Enter·숫자·색 키)을 받는 패널.
/// macOS 14+ 에서는 앱 활성화가 거절될 수 있어 일반 창이면 키가 안 먹는다.
class OverlayWindow: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// 캡처 한 번 동안 모든 디스플레이 위에 뜨는 오버레이 묶음.
final class OverlayController {
    private var windows: [OverlayWindow] = []
    private var views: [OverlayView] = []
    private let previousApp: NSRunningApplication?
    var onClose: (() -> Void)?
    /// 복사 대상(테스트에서는 전용 페이스트보드로 바꾼다)
    var pasteboard: NSPasteboard = .general
    /// 복사한 결과를 남길 기록(테스트에서는 따로 만든 것을 쓴다)
    var history: CaptureHistory? = .shared
    /// 복사가 끝나고 오버레이가 닫힌 뒤 불린다 (⌥6 전/후 비교에서 합치기 창을 열 때)
    var onCopied: ((CGImage) -> Void)?
    /// 녹화 모드(⌥8)에서 영역을 고르면 불린다: 화면 id, 그 화면 안의 영역(point, 좌하단 원점), 화면
    var onRecordRegion: ((CGDirectDisplayID, CGRect, NSScreen?) -> Void)?
    /// 테스트용: 화면 없이 뷰를 직접 붙일 때
    func attachForTesting(_ view: OverlayView) { views.append(view); view.controller = self }
    var viewsForTesting: [OverlayView] { views }

    convenience init(shots: [ScreenShot], shape: ShapeKind, previousApp: NSRunningApplication?) {
        self.init(screens: shots.map(\.screen), shape: shape, previousApp: previousApp)
        fill(shots)
    }

    /// 화면을 찍기 전에 오버레이부터 만든다. 찍은 화면은 fill 로 나중에 채운다.
    init(screens: [NSScreen], shape: ShapeKind, previousApp: NSRunningApplication?) {
        self.previousApp = previousApp
        for screen in screens {
            let shot = (screen: screen, image: nil as CGImage?)
            let win = OverlayWindow(contentRect: shot.screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                                    backing: .buffered, defer: false)
            win.becomesKeyOnlyIfNeeded = false
            win.hidesOnDeactivate = false
            win.setFrame(shot.screen.frame, display: false)
            win.level = .screenSaver
            win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            win.isOpaque = false
            win.backgroundColor = .clear
            win.hasShadow = false
            win.animationBehavior = .none   // 나타날 때 페이드 없이 바로
            win.acceptsMouseMovedEvents = true
            win.isReleasedWhenClosed = false
            let view = OverlayView(frame: NSRect(origin: .zero, size: shot.screen.frame.size),
                                   image: shot.image, scale: shot.screen.backingScaleFactor, shape: shape)
            view.controller = self
            view.displayID = shot.screen.displayID
            win.contentView = view
            windows.append(win)
            views.append(view)
        }
        if shape.picksWindows { loadWindows() }
    }

    /// 창 캡처용 창 자리를 읽어 각 화면 뷰의 좌표로 나눠 준다. 우리 오버레이는 빠진다.
    private var windowsLoaded = false
    func loadWindows() {
        windowsLoaded = true
        let all = WindowFinder.visibleWindows()
        for (win, view) in zip(windows, views) {
            view.windowRects = all.map { $0.offsetBy(dx: -win.frame.minX, dy: -win.frame.minY) }
            view.updateHover()
        }
    }

    /// 화면을 다 채웠는지. 채우기 전에는 지금 화면 위에 어두운 막만 보인다.
    var isFilled: Bool { !views.isEmpty && views.allSatisfy { $0.image != nil } }
    /// 화면을 채우기 전에 복사를 누르면 채운 뒤 이어서 복사한다
    private var pendingCopy: (() -> Void)?

    /// 찍은 화면을 채운다. 못 찍은 모니터의 오버레이는 닫는다.
    func fill(_ shots: [ScreenShot]) {
        guard !windows.isEmpty else { return }   // 그사이 ESC 로 닫혔으면 무시
        for (win, view) in zip(windows, views) {
            if let shot = shots.first(where: { $0.screen.displayID == view.displayID }) {
                view.image = shot.image
                view.needsDisplay = true
            } else {
                win.orderOut(nil)
            }
        }
        let keep = views.indices.filter { views[$0].image != nil }
        windows = keep.map { windows[$0] }
        views = keep.map { views[$0] }
        if windows.isEmpty { close(); return }
        if let job = pendingCopy { pendingCopy = nil; job() }
    }

    /// activate: 앱을 앞으로 가져와 키 입력을 받는다. 화면을 찍기 전에는 false 로 띄워야
    /// 쓰던 앱이 비활성(회색) 모습으로 찍히지 않는다.
    func show(activate: Bool = true) {
        for win in windows { win.orderFrontRegardless() }
        NSCursor.crosshair.set()
        if activate { becomeActive() }
    }

    /// 앱을 활성화하고 마우스가 있는 화면의 오버레이에 키 입력을 준다.
    func becomeActive() {
        guard !windows.isEmpty else { return }
        views.forEach { $0.noteModifiers(NSEvent.modifierFlags) }
        NSApp.activate(ignoringOtherApps: true)
        let mouse = NSEvent.mouseLocation
        for (win, view) in zip(windows, views) {
            win.orderFrontRegardless()
            if win.frame.contains(mouse) {
                win.makeKey()
                win.makeFirstResponder(view)
            }
        }
        if !windows.contains(where: { $0.isKeyWindow }), let first = windows.first {
            first.makeKey()
            first.makeFirstResponder(first.contentView)
        }
        NSCursor.crosshair.set()
    }

    /// 지난번 영역을 미리 잡아 둔 상태로 시작한다(⌥6). 그 화면이 없으면 false.
    @discardableResult
    func preselect(_ region: CaptureRegion, note: String? = nil) -> Bool {
        guard let idx = views.firstIndex(where: { $0.displayID == region.displayID }) else { return false }
        let view = views[idx]
        view.preselect(region.path, shape: region.shape, note: note)
        if idx < windows.count {
            windows[idx].makeKey()
            windows[idx].makeFirstResponder(view)
        }
        return true
    }

    func setShape(_ kind: ShapeKind) {
        guard kind.isCaptureShape else { return }
        if kind == .fullscreen {
            // 오버레이가 떠 있을 때 전체 화면을 고르면 마우스가 있는 화면을 그대로 복사한다
            let mouse = NSEvent.mouseLocation
            if let view = views.first(where: { $0.window?.frame.contains(mouse) == true }) ?? views.first {
                copyFullScreen(from: view)
            }
            return
        }
        if kind == .window && !windowsLoaded { loadWindows() }
        views.forEach { $0.setShape(kind) }
    }

    /// 녹화 모드: 영역이 정해지면 오버레이를 닫고 녹화를 넘긴다
    func startRecording(from view: OverlayView, rect: CGRect) {
        let r = rect.intersection(view.bounds).integral
        guard !r.isNull, r.width >= 16, r.height >= 16 else { return }
        let screen = view.window?.screen
        let callback = onRecordRegion
        close()
        callback?(view.displayID, r, screen)
    }

    /// 마지막 복사 결과 설명 (알림 부제·테스트 확인용)
    private(set) var lastCopyDetail: String?
    /// 테스트에서는 알림·소리를 끈다
    var showsToast = true

    func copy(from view: OverlayView) {
        guard view.image != nil else { pendingCopy = { [weak self, weak view] in if let view { self?.copy(from: view) } }; return }
        view.commitText()
        guard let clip = view.selection,
              let screenImage = view.image,
              let img = Cropper.render(screenImage: screenImage, screenSize: view.bounds.size, clip: clip,
                                       strokes: view.strokes, fillWhite: Settings.shared.fillWhite)
        else { close(); return }
        finishCopy(img, scale: view.scale, title: view.shape.title,
                   region: CaptureRegion(displayID: view.displayID, path: clip, shape: view.shape))
    }

    func copyFullScreen(from view: OverlayView) {
        guard let image = view.image else {
            pendingCopy = { [weak self, weak view] in if let view { self?.copyFullScreen(from: view) } }
            return
        }
        finishCopy(image, scale: view.scale, title: ShapeKind.fullscreen.title,
                   region: CaptureRegion(displayID: view.displayID, path: CGPath(rect: view.bounds, transform: nil),
                                         shape: .rectangle))
    }

    private func finishCopy(_ img: CGImage, scale: CGFloat, title: String, region: CaptureRegion?) {
        ClipboardWriter.write(img, pointScale: scale, to: pasteboard)
        history?.add(img, scale: scale, title: title, region: region)
        lastCopyDetail = OverlayController.detail(title: title, image: img, scale: scale)
        let screen = views.first(where: { $0.window?.frame.contains(NSEvent.mouseLocation) == true })?.window?.screen
        let copied = onCopied
        close()
        if showsToast {
            NSSound(named: "Pop")?.play()
            CopyToast.show(detail: lastCopyDetail, on: screen)
        }
        copied?(img)
    }

    /// "사각형 · 640 × 320" — 크기는 화면 point 기준
    static func detail(title: String, image: CGImage, scale: CGFloat) -> String {
        "\(title) · \(Int((CGFloat(image.width) / scale).rounded())) × \(Int((CGFloat(image.height) / scale).rounded()))"
    }

    func close() {
        pendingCopy = nil
        windows.forEach { $0.orderOut(nil) }
        windows.removeAll()
        views.removeAll()
        previousApp?.activate()
        onClose?()
    }
}

/// 고정된 화면 이미지를 보여 주고 영역 지정 → 강조 → 복사를 처리한다.
final class OverlayView: NSView, NSTextFieldDelegate {
    /// 고정된 화면. 찍기 전(nil)에는 실제 화면 위에 어두운 막만 그린다.
    var image: CGImage?
    let scale: CGFloat
    weak var controller: OverlayController?
    var displayID: CGDirectDisplayID = 0
    /// 힌트 앞에 붙는 안내 (⌥6 전/후 비교 등)
    private(set) var note: String?

    private enum Phase { case idle, selecting, annotating, stroking }
    private var phase = Phase.idle
    private(set) var shape: ShapeKind
    /// 테스트용 현재 단계 이름
    var phaseName: String { "\(phase)" }
    var currentStrokeHex: String { Settings.hex(from: NSColor(cgColor: strokeColor) ?? .red) }

    private var start = CGPoint.zero
    private var current = CGPoint.zero
    private var points: [CGPoint] = []
    private var constrained = false
    private var spaceHeld = false
    /// ⇧ 가 든 캡처 단축키(사용자 지정 ⇧1 등)를 누른 손이 아직 ⇧ 를 떼지 않았으면 비율 고정으로 오인하지 않는다.
    var shiftReleasedSinceOpen = !NSEvent.modifierFlags.contains(.shift)
    /// 직전 클릭이 선을 긋지 않은 '그냥 클릭'이었는지 (더블클릭 판정용)
    private var lastUpWasTap = false

    private(set) var selection: CGPath?
    private(set) var strokes: [Stroke] = []
    /// 창 캡처: 이 화면 좌표로 옮긴 창 자리(맨 앞 것부터)와 마우스가 올라간 창
    var windowRects: [CGRect] = []
    private(set) var hoverWindow: CGRect?
    private var strokePoints: [CGPoint] = []
    /// 네모·화살표·모자이크 드래그 시작점과 ⇧(정사각형)
    private var dragStart = CGPoint.zero
    private var dragSquare = false
    /// 강조선 굵기 (고정)
    private let strokeWidth: CGFloat = 4
    private var strokeColor: CGColor = Settings.shared.strokeColor
    private(set) var tool: AnnotationTool = Settings.shared.annotationTool
    private var paletteRects: [(rect: CGRect, hex: String)] = []
    private var toolRects: [(rect: CGRect, tool: AnnotationTool)] = []
    /// 글자 도구로 입력 중인 칸
    private(set) var textField: NSTextField?
    /// 되돌리기용 강조 목록 스냅샷 (추가·이동·삭제 직전 상태)
    private var undoStack: [[Stroke]] = []
    /// 손 도구로 고른 강조
    private(set) var selectedIndex: Int?
    private var moveStart = CGPoint.zero
    private var moveBase: Stroke?
    private var movePushed = false

    init(frame: NSRect, image: CGImage?, scale: CGFloat, shape: ShapeKind) {
        self.image = image
        self.scale = scale
        self.shape = shape
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() {
        let c: NSCursor
        if selection == nil { c = .crosshair }
        else if tool == .text { c = .iBeam }
        else if tool == .move { c = moveBase != nil ? .closedHand : .openHand }
        else { c = .crosshair }
        addCursorRect(bounds, cursor: c)
    }

    func setShape(_ kind: ShapeKind) {
        guard kind.isCaptureShape else { return }
        guard phase == .idle || phase == .selecting else { return }
        shape = kind
        updateHover()
        needsDisplay = true
    }

    // MARK: 창 캡처

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        // 키 창이 아닌 다른 모니터의 오버레이도 마우스 움직임을 받도록
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseMoved(with event: NSEvent) {
        updateHover(at: convert(event.locationInWindow, from: nil))
    }

    /// 창 캡처 모드에서 마우스 아래 창을 밝힌다. p 가 없으면 지금 마우스 위치.
    func updateHover(at p: CGPoint? = nil) {
        var next: CGRect?
        if shape.picksWindows, phase == .idle {
            let point = p ?? window.map { convert($0.mouseLocationOutsideOfEventStream, from: nil) }
            if let point, bounds.contains(point) {
                next = WindowFinder.topmost(at: point, in: windowRects)?.intersection(bounds)
                if let r = next, r.isNull || r.width < 5 || r.height < 5 { next = nil }
            }
        }
        if next != hoverWindow {
            hoverWindow = next
            needsDisplay = true
        }
    }

    /// 영역을 이미 잡은 상태로 만든다 (강조 단계부터 시작)
    func preselect(_ path: CGPath, shape: ShapeKind, note: String? = nil) {
        self.shape = shape
        self.note = note
        selection = path
        phase = .annotating
        lastUpWasTap = false
        window?.invalidateCursorRects(for: self)
        needsDisplay = true
    }

    func setTool(_ t: AnnotationTool) {
        commitText()
        tool = t
        if t != .move { Settings.shared.annotationTool = t; selectedIndex = nil }
        window?.invalidateCursorRects(for: self)
        needsDisplay = true
    }

    private var livePath: CGPath? {
        switch phase {
        case .selecting:
            return shape.shape.path(start: start, current: current, points: points, constrained: constrained)
        case .annotating, .stroking:
            return selection
        case .idle:
            return hoverWindow.map { CGPath(rect: $0, transform: nil) }
        }
    }

    /// 지금 드래그 중인 강조(아직 확정 전)
    private var pendingStroke: Stroke? {
        guard phase == .stroking else { return nil }
        switch tool {
        case .pen:
            guard strokePoints.count > 1 else { return nil }
            return Stroke(tool: .pen, path: smoothPath(strokePoints, closed: false), width: strokeWidth, color: strokeColor)
        case .box:
            let r = dragRect(dragStart, current, square: dragSquare)
            guard r.width >= 3 || r.height >= 3 else { return nil }
            return Annotations.box(dragStart, current, square: dragSquare, width: strokeWidth, color: strokeColor)
        case .arrow:
            guard hypot(current.x - dragStart.x, current.y - dragStart.y) >= 8 else { return nil }
            return Annotations.arrow(dragStart, current, width: strokeWidth, color: strokeColor)
        case .mosaic:
            let r = dragRect(dragStart, current, square: false)
            guard r.width >= 4, r.height >= 4 else { return nil }
            guard let image else { return nil }
            return Annotations.mosaic(dragStart, current, screenImage: image, screenSize: bounds.size)
        case .text, .move, .number:
            return nil
        }
    }

    /// 손 도구로 잡힌 강조. 모자이크는 늘 아래에 깔리므로 선·글자를 먼저 찾는다.
    func hitIndex(_ p: CGPoint) -> Int? {
        if let i = strokes.indices.reversed().first(where: { strokes[$0].tool != .mosaic && strokes[$0].hit(p) }) { return i }
        return strokes.indices.reversed().first(where: { strokes[$0].tool == .mosaic && strokes[$0].hit(p) })
    }

    /// 지금 강조 목록을 되돌리기용으로 저장
    private func pushUndo() {
        undoStack.append(strokes)
        if undoStack.count > 200 { undoStack.removeFirst() }
    }

    /// base 를 d 만큼 옮긴 것. 모자이크는 화면을 벗어나지 않게 막고, 새 자리의 화면으로 다시 뭉갠다.
    private func move(_ base: Stroke, by d: CGVector) -> Stroke {
        guard base.tool == .mosaic else { return base.moved(by: d) }
        var dx = d.dx, dy = d.dy
        dx = min(max(dx, -base.rect.minX), bounds.width - base.rect.maxX)
        dy = min(max(dy, -base.rect.minY), bounds.height - base.rect.maxY)
        let r = base.rect.offsetBy(dx: dx, dy: dy)
        guard let image else { return base.moved(by: CGVector(dx: dx, dy: dy)) }
        return Annotations.mosaic(r.origin, CGPoint(x: r.maxX, y: r.maxY), screenImage: image, screenSize: bounds.size)
            ?? base.moved(by: CGVector(dx: dx, dy: dy))
    }

    // MARK: 그리기

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        if let image {
            ctx.draw(image, in: bounds)
            // 전체를 어둡게 한 뒤 선택 영역 안만 원본으로 다시 그린다.
            // 자르기(Cropper)와 같은 nonzero 규칙이라 선이 교차해도 구멍이 생기지 않고 결과와 똑같이 보인다.
            ctx.setFillColor(CGColor(gray: 0, alpha: 0.45))
            ctx.fill(bounds)
        } else {
            // 아직 화면을 찍는 중(0.1초 남짓): 실제 화면 위에 막만 깔고 선택 영역은 뚫어 둔다
            ctx.clear(bounds)
            ctx.setFillColor(CGColor(gray: 0, alpha: 0.45))
            ctx.addRect(bounds)
            if let p = livePath { ctx.addPath(p) }
            ctx.fillPath(using: .evenOdd)
        }
        if let p = livePath, let image {
            ctx.saveGState()
            ctx.addPath(p)
            ctx.clip()
            ctx.draw(image, in: bounds)
            ctx.restoreGState()
        }

        // 테두리: 자유형을 그리는 중에는 닫힌 모양 대신 지나온 선만 보여 준다
        let drawingFreeform = phase == .selecting && shape == .freeform
        let outline: CGPath? = drawingFreeform ? smoothPath(points + [current], closed: false) : livePath
        if let p = outline {
            strokeOutline(ctx, p)
        }
        if drawingFreeform, let first = points.first, points.count > 2 {
            ctx.saveGState()
            if FreeformShape.isNearStart(points + [current]) {
                // 자석 표시: 여기서 놓으면 매끈하게 닫힌다
                ctx.setFillColor(CGColor(red: 0.2, green: 0.85, blue: 0.4, alpha: 0.9))
                ctx.fillEllipse(in: CGRect(x: first.x - 7, y: first.y - 7, width: 14, height: 14))
            } else {
                // 놓으면 이 직선으로 닫힌다는 흐린 안내선
                ctx.setLineWidth(1)
                ctx.setLineDash(phase: 0, lengths: [3, 5])
                ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.45))
                ctx.move(to: current)
                ctx.addLine(to: first)
                ctx.strokePath()
                ctx.setFillColor(CGColor(gray: 1, alpha: 0.8))
                ctx.fillEllipse(in: CGRect(x: first.x - 4, y: first.y - 4, width: 8, height: 8))
            }
            ctx.restoreGState()
        }

        // 강조는 선택 영역 안에만 보이게 (결과 이미지와 같은 함수로 그린다)
        let all = strokes + [pendingStroke].compactMap { $0 }
        if let sel = selection, !all.isEmpty {
            ctx.saveGState()
            ctx.addPath(sel)
            ctx.clip()
            Annotations.draw(all, in: ctx)
            ctx.restoreGState()
        }
        if tool == .move, let i = selectedIndex, strokes.indices.contains(i) {
            let r = strokes[i].bounds.insetBy(dx: -5, dy: -5)
            ctx.saveGState()
            ctx.setLineWidth(1.5)
            ctx.setStrokeColor(CGColor(gray: 0, alpha: 0.8))
            ctx.stroke(r)
            ctx.setLineDash(phase: 0, lengths: [4, 3])
            ctx.setStrokeColor(CGColor(red: 0.2, green: 0.6, blue: 1, alpha: 1))
            ctx.stroke(r)
            ctx.restoreGState()
        }

        drawHint()
    }

    private func strokeOutline(_ ctx: CGContext, _ p: CGPath) {
        ctx.saveGState()
        ctx.setLineWidth(1.5)
        ctx.setLineJoin(.round)
        ctx.addPath(p)
        ctx.setStrokeColor(CGColor(gray: 0, alpha: 0.8))
        ctx.strokePath()
        ctx.setLineDash(phase: 0, lengths: [6, 4])
        ctx.addPath(p)
        ctx.setStrokeColor(CGColor(gray: 1, alpha: 1))
        ctx.strokePath()
        ctx.restoreGState()
    }

    private func drawHint() {
        let text: String
        switch phase {
        case .idle, .selecting:
            if shape == .record {
                let key = Settings.shared.hotkeys[.record]?.display ?? ""
                text = "화면 녹화 · 창을 클릭하거나 드래그로 영역 지정 · Enter 이 화면 전체 · ESC 취소   녹화 중 다시 \(key) 또는 메뉴에서 멈춤"
            } else if shape == .window {
                text = "창 · 창을 클릭하면 그 창 · 드래그하면 사각형   1 전체 복사 · 2~4 모양 변경 · Space 누른 채 클릭=바로 복사 · ESC 취소"
            } else {
                text = "\(shape.title) · 드래그로 영역 지정   1 전체 복사 · 2~4·7 모양 변경 · ⇧ 비율 고정 · Space 누른 채 놓기=바로 복사 · ESC 취소"
            }
        case .annotating, .stroking:
            if textField != nil {
                text = "글자 입력 중 · Enter 확정 · ESC 입력 취소"
            } else if tool == .move {
                text = (note.map { "\($0)   " } ?? "")
                    + "이동 · 그린 것을 끌어서 옮기기 · Delete 고른 것 지우기 · V Q~Y 도구 · Enter/더블클릭 복사 · ⌘Z 되돌리기"
            } else {
                text = (note.map { "\($0)   " } ?? "")
                    + (tool == .number ? "번호 · 누를 때마다 다음 번호 · V 이동 · Q~Y 도구 · 1~8 색 · Enter 복사 · ⌘Z 되돌리기 · ESC 취소"
                       : "\(tool.title) · V 이동 · Q~Y 도구 · 1~8 색 · ⇧ 정사각형 · Enter/더블클릭 복사 · ⌘Z 되돌리기 · ESC 취소")
            }
        }
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .medium),
            .foregroundColor: NSColor.white,
        ]
        let str = NSAttributedString(string: text, attributes: attrs)
        let size = str.size()
        let box = NSRect(x: (bounds.width - size.width) / 2 - 14, y: bounds.height - size.height - 60,
                         width: size.width + 28, height: size.height + 12)
        NSColor(white: 0, alpha: 0.7).setFill()
        NSBezierPath(roundedRect: box, xRadius: 8, yRadius: 8).fill()
        str.draw(at: NSPoint(x: box.minX + 14, y: box.minY + 6))

        paletteRects = []
        toolRects = []
        if phase == .annotating || phase == .stroking { drawPalette(below: box) }
    }

    /// 힌트 아래 막대: 왼쪽은 도구(키 V, Q~Y), 오른쪽은 색 동그라미(키 1~8).
    private func drawPalette(below box: NSRect) {
        let presets = Settings.presetColors
        let tools = AnnotationTool.allCases
        let d: CGFloat = 22, gap: CGFloat = 10, tw: CGFloat = 30, sep: CGFloat = 22
        let toolsWidth = CGFloat(tools.count) * tw + CGFloat(tools.count - 1) * 4
        let colorsWidth = CGFloat(presets.count) * d + CGFloat(presets.count - 1) * gap
        let total = toolsWidth + sep + colorsWidth
        let bg = NSRect(x: (bounds.width - total) / 2 - 12, y: box.minY - d - 26, width: total + 24, height: d + 16)
        NSColor(white: 0, alpha: 0.7).setFill()
        NSBezierPath(roundedRect: bg, xRadius: bg.height / 2, yRadius: bg.height / 2).fill()

        for (i, t) in tools.enumerated() {
            let r = NSRect(x: bg.minX + 12 + CGFloat(i) * (tw + 4), y: bg.minY + 5, width: tw, height: d + 6)
            if t == tool {
                NSColor(white: 1, alpha: 0.28).setFill()
                NSBezierPath(roundedRect: r, xRadius: 6, yRadius: 6).fill()
            }
            let cfg = NSImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
            if let img = NSImage(systemSymbolName: t.symbol, accessibilityDescription: t.title)?
                .withSymbolConfiguration(cfg) {
                let tinted = NSImage(size: img.size, flipped: false) { rect in
                    img.draw(in: rect)
                    NSColor.white.set()
                    rect.fill(using: .sourceAtop)
                    return true
                }
                tinted.draw(in: NSRect(x: r.midX - img.size.width / 2, y: r.midY - img.size.height / 2 + 1,
                                       width: img.size.width, height: img.size.height))
            }
            let key = NSAttributedString(string: t.keyLabel, attributes: [
                .font: NSFont.systemFont(ofSize: 8, weight: .bold),
                .foregroundColor: NSColor(white: 1, alpha: 0.75),
            ])
            key.draw(at: NSPoint(x: r.maxX - key.size().width - 2, y: r.minY + 1))
            toolRects.append((r, t))
        }
        let divX = bg.minX + 12 + toolsWidth + sep / 2
        NSColor(white: 1, alpha: 0.25).setFill()
        NSRect(x: divX - 0.5, y: bg.minY + 8, width: 1, height: d).fill()

        let current = Settings.hex(from: NSColor(cgColor: strokeColor) ?? .red)
        let colorsX = bg.minX + 12 + toolsWidth + sep
        for (i, preset) in presets.enumerated() {
            let r = NSRect(x: colorsX + CGFloat(i) * (d + gap), y: bg.minY + 8, width: d, height: d)
            NSColor(cgColor: Settings.color(hex: preset.hex))?.setFill()
            NSBezierPath(ovalIn: r).fill()
            let ring = NSBezierPath(ovalIn: r.insetBy(dx: -3, dy: -3))
            if preset.hex == current {
                ring.lineWidth = 2.5
                NSColor.white.setStroke()
            } else {
                ring.lineWidth = 1
                NSColor(white: 1, alpha: 0.3).setStroke()
            }
            ring.stroke()
            // 왼쪽 위에 작은 숫자 (숫자 키로 고를 때 보는 번호)
            let num = NSAttributedString(string: "\(i + 1)", attributes: [
                .font: NSFont.systemFont(ofSize: 9, weight: .bold),
                .foregroundColor: NSColor(white: 1, alpha: 0.9),
            ])
            let ns = num.size()
            let badge = NSRect(x: r.minX - 6, y: r.maxY - ns.height + 2, width: max(ns.width + 5, ns.height + 1), height: ns.height + 1)
            NSColor(white: 0, alpha: 0.85).setFill()
            NSBezierPath(roundedRect: badge, xRadius: badge.height / 2, yRadius: badge.height / 2).fill()
            num.draw(at: NSPoint(x: badge.midX - ns.width / 2, y: badge.minY + 0.5))
            paletteRects.append((r.insetBy(dx: -4, dy: -4), preset.hex))
        }
    }

    private func setStrokeColor(hex: String) {
        strokeColor = Settings.color(hex: hex)
        Settings.shared.strokeColorHex = hex
        textField?.textColor = NSColor(cgColor: strokeColor)
        needsDisplay = true
    }

    // MARK: 글자 입력

    /// 클릭한 자리(글자 세로 가운데)에 입력 칸을 띄운다. 한글 조합 입력은 NSTextField 가 처리한다.
    private func beginText(at p: CGPoint) {
        let font = Annotations.font(Annotations.fontSize)
        let h = ceil(font.ascender - font.descender + font.leading) + 4
        let f = NSTextField(frame: NSRect(x: p.x - 2, y: p.y - h / 2, width: 260, height: h))
        f.isBordered = false
        f.drawsBackground = true
        f.backgroundColor = NSColor(white: 0, alpha: 0.35)
        f.focusRingType = .none
        f.font = font
        f.textColor = NSColor(cgColor: strokeColor)
        f.placeholderString = "글자 입력"
        f.cell?.usesSingleLineMode = true
        f.cell?.isScrollable = true
        f.delegate = self
        addSubview(f)
        textField = f
        window?.makeFirstResponder(f)
        needsDisplay = true
    }

    /// 입력 중이던 글자를 강조로 확정한다(빈 칸이면 그냥 닫음).
    func commitText() {
        guard let f = textField else { return }
        let s = f.stringValue.trimmingCharacters(in: .whitespaces)
        if !s.isEmpty {
            pushUndo()
            // 입력 칸 안쪽 여백만큼 보정해 화면에서 보던 자리 그대로 놓는다
            let origin = CGPoint(x: f.frame.minX + 2, y: f.frame.minY + 2)
            strokes.append(Annotations.text(s, at: origin, color: strokeColor))
        }
        cancelText()
    }

    private func cancelText() {
        guard let f = textField else { return }
        textField = nil
        f.delegate = nil
        f.removeFromSuperview()
        window?.makeFirstResponder(self)
        needsDisplay = true
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        if sel == #selector(NSResponder.insertNewline(_:)) { commitText(); return true }
        if sel == #selector(NSResponder.cancelOperation(_:)) { cancelText(); return true }
        return false
    }

    func controlTextDidChange(_ obj: Notification) {
        guard let f = textField else { return }
        let w = (f.attributedStringValue.size().width + 24).rounded()
        f.frame.size.width = max(260, w)
    }

    /// 테스트용: 막대에서 도구 아이콘 위치(마지막으로 그린 기준)
    func toolRect(_ t: AnnotationTool) -> CGRect? { toolRects.first { $0.tool == t }?.rect }

    /// 테스트용: 입력 칸에 글자를 넣은 것처럼
    func typeForTesting(_ s: String) { textField?.stringValue = s }

    // MARK: 마우스

    override func mouseDown(with event: NSEvent) {
        noteModifiers(event.modifierFlags)
        let p = convert(event.locationInWindow, from: nil)
        switch phase {
        case .annotating:
            if let hit = paletteRects.first(where: { $0.rect.contains(p) }) {
                setStrokeColor(hex: hit.hex)
                return
            }
            if let hit = toolRects.first(where: { $0.rect.contains(p) }) {
                setTool(hit.tool)
                return
            }
            // 더블클릭 = 복사. 강조선을 그린 뒤에도 동작한다.
            // 단, 선을 그은 직후 같은 자리를 누른 경우는 더블클릭으로 보지 않는다.
            if event.clickCount >= 2 && lastUpWasTap {
                if let f = textField, f.stringValue.isEmpty { cancelText() }
                controller?.copy(from: self)
                return
            }
            if tool == .move {
                if let i = hitIndex(p) {
                    selectedIndex = i
                    moveStart = p
                    moveBase = strokes[i]
                    movePushed = false
                    lastUpWasTap = false   // 강조를 누른 건 더블클릭 복사로 치지 않는다
                    phase = .stroking
                    window?.invalidateCursorRects(for: self)
                } else {
                    selectedIndex = nil
                    lastUpWasTap = true
                }
                needsDisplay = true
                return
            }
            if tool == .number {
                // 누를 때마다 다음 번호를 그 자리에 찍는다. 빠르게 두 번 눌러도 복사가 아니라 두 개가 찍힌다.
                pushUndo()
                strokes.append(Annotations.number(Annotations.nextNumber(in: strokes), at: p, color: strokeColor))
                selectedIndex = nil
                lastUpWasTap = false
                needsDisplay = true
                return
            }
            if tool == .text {
                // 입력 중에 다른 곳을 누르면 확정하고, 그 자리에서 새로 시작
                let wasEditing = textField != nil
                commitText()
                lastUpWasTap = true
                if !wasEditing { beginText(at: p) }
                return
            }
            strokePoints = [p]
            dragStart = p
            current = p
            dragSquare = event.modifierFlags.contains(.shift)
            phase = .stroking
        case .idle, .selecting:
            start = p
            current = p
            points = [p]
            constrained = shiftConstrains(event)
            phase = .selecting
            hoverWindow = nil
        case .stroking:
            break
        }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        switch phase {
        case .selecting:
            current = p
            constrained = shiftConstrains(event)
            if let last = points.last, hypot(p.x - last.x, p.y - last.y) > 2 { points.append(p) }
        case .stroking where tool == .move:
            guard let base = moveBase, let i = selectedIndex, strokes.indices.contains(i) else { return }
            if !movePushed { pushUndo(); movePushed = true }
            strokes[i] = move(base, by: CGVector(dx: p.x - moveStart.x, dy: p.y - moveStart.y))
        case .stroking:
            current = p
            dragSquare = event.modifierFlags.contains(.shift)
            if let last = strokePoints.last, hypot(p.x - last.x, p.y - last.y) > 1.5 { strokePoints.append(p) }
        default:
            return
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        switch phase {
        case .selecting:
            guard let path = livePath else { return }
            let box = path.boundingBoxOfPath
            // 창 캡처에서 그냥 클릭하면 누른 자리의 창을 잡는다
            let clickedWindow = shape.picksWindows && (box.width < 5 || box.height < 5)
                ? WindowFinder.topmost(at: start, in: windowRects)?.intersection(bounds) : nil
            if shape == .record, !(box.width < 5 || box.height < 5) || clickedWindow != nil {
                // 녹화: 강조 단계 없이 고른 영역으로 바로 녹화
                let r = clickedWindow ?? box
                if !r.isNull, r.width >= 16, r.height >= 16 {
                    controller?.startRecording(from: self, rect: r)
                    return
                }
                phase = .idle
                updateHover()
            } else if let r = clickedWindow, !r.isNull, r.width >= 5, r.height >= 5 {
                hoverWindow = nil
                selection = CGPath(rect: r, transform: nil)
                phase = .annotating
                lastUpWasTap = false
                window?.invalidateCursorRects(for: self)
                if spaceHeld { controller?.copy(from: self); return }
            } else if box.width < 5 || box.height < 5 {
                phase = .idle   // 클릭이나 아주 작은 드래그는 무시
                updateHover()
            } else {
                selection = path
                phase = .annotating
                lastUpWasTap = false
                window?.invalidateCursorRects(for: self)
                if spaceHeld { controller?.copy(from: self); return }
            }
        case .stroking where tool == .move:
            moveBase = nil
            phase = .annotating
            window?.invalidateCursorRects(for: self)
        case .stroking:
            let made = pendingStroke
            lastUpWasTap = made == nil
            if let made { pushUndo(); strokes.append(made); selectedIndex = nil }
            strokePoints = []
            phase = .annotating
        default:
            break
        }
        needsDisplay = true
    }

    // MARK: 키보드

    private func shiftConstrains(_ event: NSEvent) -> Bool {
        noteModifiers(event.modifierFlags)
        return shiftReleasedSinceOpen && event.modifierFlags.contains(.shift)
    }

    /// ⇧ 를 뗐는지는 flagsChanged 로 알지만, 오버레이가 키 입력을 받기 전(화면을 찍는 0.1초 남짓)에 떼면
    /// 그 이벤트는 쓰던 앱으로 간다. 그래서 마우스 이벤트·활성화 시점의 수정키 상태로도 뗀 것을 알아챈다.
    func noteModifiers(_ flags: NSEvent.ModifierFlags) {
        if !flags.contains(.shift) { shiftReleasedSinceOpen = true }
    }

    override func flagsChanged(with event: NSEvent) {
        if !event.modifierFlags.contains(.shift) { shiftReleasedSinceOpen = true }
        if phase == .selecting {
            constrained = shiftConstrains(event)
            needsDisplay = true
        } else if phase == .stroking {
            dragSquare = event.modifierFlags.contains(.shift)
            needsDisplay = true
        }
    }

    override func keyDown(with event: NSEvent) {
        let cmd = event.modifierFlags.contains(.command)
        switch event.keyCode {
        case 53: // ESC
            if textField != nil { cancelText(); return }
            controller?.close()
            return
        case 36, 76: // Enter
            if textField != nil { commitText(); return }
            if shape == .record, selection == nil { controller?.startRecording(from: self, rect: bounds); return }
            if selection != nil { controller?.copy(from: self) }
            return
        case 49: // Space
            spaceHeld = true
            return
        default:
            break
        }
        // 글자가 아니라 키 위치(keyCode)로 판별한다. 한글 입력 상태에서는 z 가 "ㅋ", g 가 "ㅎ" 로 들어오기 때문.
        if !cmd, tool == .move, let i = selectedIndex, strokes.indices.contains(i),
           event.keyCode == UInt16(kVK_Delete) || event.keyCode == UInt16(kVK_ForwardDelete) {
            pushUndo()
            strokes.remove(at: i)
            selectedIndex = nil
            needsDisplay = true
            return
        }
        if (cmd && event.keyCode == UInt16(kVK_ANSI_Z)) || event.keyCode == UInt16(kVK_Delete) {
            undo()
            return
        }
        if cmd { return }
        if phase == .annotating, let t = AnnotationTool.from(keyCode: event.keyCode) {
            setTool(t)
            return
        }
        if let d = OverlayView.digitKeyCodes[event.keyCode] {
            switch phase {
            case .idle, .selecting:
                // 영역 지정 전: 1 전체 복사, 2~4 모양 바꾸기 (녹화 모드에서는 바꾸지 않는다)
                if shape != .record, let kind = ShapeKind.fromDigit(d) { controller?.setShape(kind) }
            case .annotating, .stroking:
                // 영역 지정 후: 1~8 강조 색
                let presets = Settings.presetColors
                if d >= 1 && d <= presets.count { setStrokeColor(hex: presets[d - 1].hex) }
            }
        }
    }

    /// 숫자 키 위치 → 숫자 (윗줄 숫자키와 숫자 패드)
    static let digitKeyCodes: [UInt16: Int] = [
        UInt16(kVK_ANSI_1): 1, UInt16(kVK_ANSI_2): 2, UInt16(kVK_ANSI_3): 3, UInt16(kVK_ANSI_4): 4,
        UInt16(kVK_ANSI_5): 5, UInt16(kVK_ANSI_6): 6, UInt16(kVK_ANSI_7): 7, UInt16(kVK_ANSI_8): 8,
        UInt16(kVK_ANSI_Keypad1): 1, UInt16(kVK_ANSI_Keypad2): 2, UInt16(kVK_ANSI_Keypad3): 3, UInt16(kVK_ANSI_Keypad4): 4,
        UInt16(kVK_ANSI_Keypad5): 5, UInt16(kVK_ANSI_Keypad6): 6, UInt16(kVK_ANSI_Keypad7): 7, UInt16(kVK_ANSI_Keypad8): 8,
    ]

    /// ⌘ 조합은 AppKit 이 keyDown 전에 여기로 먼저 보낸다. 메뉴가 없는 앱이라 여기서 직접 받아야 확실하다.
    /// 글자 입력 중에는 ⌘Z·⌘V 등을 입력 칸이 쓰도록 넘긴다.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if textField != nil { return super.performKeyEquivalent(with: event) }
        if event.type == .keyDown, event.modifierFlags.contains(.command), event.keyCode == UInt16(kVK_ANSI_Z) {
            undo()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyUp(with event: NSEvent) {
        if event.keyCode == 49 { spaceHeld = false }
    }

    /// 강조가 있으면 마지막 것을, 없으면 영역 선택 자체를 취소한다.
    private func undo() {
        if textField != nil { cancelText(); return }
        selectedIndex = nil
        if let prev = undoStack.popLast() {
            strokes = prev
        } else if !strokes.isEmpty {
            strokes.removeLast()
        } else if selection != nil {
            selection = nil
            phase = .idle
            window?.invalidateCursorRects(for: self)
            updateHover()
        }
        needsDisplay = true
    }
}
