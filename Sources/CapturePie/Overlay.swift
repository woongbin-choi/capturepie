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
        if shape == .window { loadWindows() }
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

    /// 이번 캡처에만 워터마크를 넣거나 뺀다. 어느 화면을 고를지 모르니 모든 화면에 함께 적용한다.
    func setWatermark(_ on: Bool) { views.forEach { $0.watermarkOn = on } }

    /// 마지막 복사 결과 설명 (알림 부제·테스트 확인용)
    private(set) var lastCopyDetail: String?
    /// 테스트에서는 알림·소리를 끈다
    var showsToast = true

    func copy(from view: OverlayView) {
        guard view.image != nil else { pendingCopy = { [weak self, weak view] in if let view { self?.copy(from: view) } }; return }
        guard let (img, region) = render(view) else { close(); return }
        finishCopy(img, scale: view.scale, title: view.shape.title, region: region)
    }

    /// 지금 보이는 그대로의 결과 그림과, ⌥6 으로 다시 찍을 때 쓸 화면 자리
    private func render(_ view: OverlayView) -> (CGImage, CaptureRegion)? {
        view.commitText()
        view.applyCrop()
        guard let clip = view.selection, let picture = view.picture,
              let img = Cropper.render(screenImage: picture, screenSize: view.bounds.size, imageRect: view.turned?.rect, clip: clip,
                                       strokes: view.strokes, fillWhite: Settings.shared.fillWhite,
                                       watermark: view.watermarkOn ? view.watermark : nil) else { return nil }
        return (img, CaptureRegion(displayID: view.displayID, path: view.regionPath ?? clip, shape: view.shape))
    }

    /// 완료: 클립보드는 그대로 두고 PNG 파일로 저장한다(테스트에서는 폴더를 바꾼다)
    var saveFolder = ScreenRecorder.folder
    /// 저장이 끝난 뒤 불린다. 실패해서 클립보드에 대신 올렸으면 nil.
    var onSaved: ((URL?) -> Void)?

    func save(from view: OverlayView) {
        guard view.image != nil else { pendingCopy = { [weak self, weak view] in if let view { self?.save(from: view) } }; return }
        guard let (img, region) = render(view) else { close(); return }
        let scale = view.scale, folder = saveFolder, pb = pasteboard, done = onSaved
        history?.add(img, scale: scale, title: view.shape.title, region: region)
        let screen = view.window?.screen
        // 다시 캡처(⌥6)는 복사 알림을 끄지만, 저장은 합치기 창이 열리지 않으니 알려 준다
        let toast = showsToast || onCopied != nil
        // 처음 저장할 때 macOS 가 바탕화면 접근을 물어볼 수 있다. 그 창이 막에 가리지 않게 먼저 닫고, 답을 기다리는 동안 앱이 멈추지 않게 따로 쓴다.
        close()
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try CaptureFile.save(img, pointScale: scale, in: folder) }
            DispatchQueue.main.async {
                switch result {
                case .success(let url):
                    if toast {
                        NSSound(named: "Pop")?.play()
                        CopyToast.show(title: "바탕화면에 저장했습니다", detail: url.lastPathComponent, on: screen)
                    }
                    done?(url)
                case .failure:
                    // 찍은 것을 잃지 않게 클립보드에라도 올린다
                    ClipboardWriter.write(img, pointScale: scale, to: pb)
                    if toast {
                        CopyToast.show(title: "저장하지 못해 클립보드에 복사했습니다", detail: "시스템 설정 → 파일 및 폴더에서 바탕화면 접근을 확인해 주세요",
                                       on: screen, duration: 4, symbol: "exclamationmark.triangle")
                    }
                    done?(nil)
                }
            }
        }
    }

    func copyFullScreen(from view: OverlayView) {
        guard let image = view.image else {
            pendingCopy = { [weak self, weak view] in if let view { self?.copyFullScreen(from: view) } }
            return
        }
        finishCopy(view.watermarkOn ? view.watermark.stamped(image, scale: view.scale) : image, scale: view.scale, title: ShapeKind.fullscreen.title,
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
final class OverlayView: NSView {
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
    private(set) var strokes: [Stroke] = [] {
        didSet { linkHover = nil }   // 지우거나 되돌린 도형에 점이 남지 않게. 마우스가 움직이면 다시 찾는다.
    }
    /// 창 캡처: 이 화면 좌표로 옮긴 창 자리(맨 앞 것부터)와 마우스가 올라간 창
    var windowRects: [CGRect] = []
    private(set) var hoverWindow: CGRect?
    private var strokePoints: [CGPoint] = []
    /// 네모·화살표·모자이크 드래그 시작점과 ⇧(정사각형)
    private var dragStart = CGPoint.zero
    private var dragSquare = false
    /// 선·화살표를 클릭 두 번으로 그릴 때 먼저 누른 자리. 다음 클릭을 기다리는 중이 아니면 nil.
    private(set) var linkStart: CGPoint?
    /// 선·화살표 도구의 마우스 아래에 있어 붙을 수 있는 도형
    private(set) var linkHover: CGRect?
    /// 설정 창의 스타일 탭에서 고른 값. 캡처를 시작할 때 읽는다.
    private let arrowStyle = Settings.shared.arrowStyle
    private let mosaicBlock = CGFloat(Settings.shared.mosaicBlock)
    private let blurRadius = CGFloat(Settings.shared.blurRadius)
    /// 굵기와 선 종류는 도구마다 따로 정한 값
    private var strokeWidth: CGFloat { Settings.shared[weight: tool].points }
    var linePattern: LinePattern { Settings.shared[pattern: tool] }
    private let palette = Settings.shared.palette
    /// 설정 창에서 고른 툴바 구성. 뺀 도구는 단축키도 듣지 않는다.
    private let tools = Settings.shared.toolbarTools
    private let showsPattern = Settings.shared.toolbarPattern
    private var strokeColor: CGColor = Settings.shared.strokeColor
    let watermark = Settings.shared.watermark
    /// 이번 캡처에 워터마크를 넣을지. 끈 것은 저장하지 않아 다음 캡처에는 다시 들어간다.
    fileprivate(set) var watermarkOn = Settings.shared.watermark.active { didSet { needsDisplay = true } }
    private(set) var watermarkRect: CGRect?
    private(set) var tool: AnnotationTool = Settings.shared.annotationTool
    private var paletteRects: [(rect: CGRect, hex: String)] = []
    private var toolRects: [(rect: CGRect, tool: AnnotationTool)] = []
    private(set) var patternRect: CGRect?
    /// 글자 도구로 입력 중인 칸
    private(set) var textBox: TextBox?
    /// 입력 칸을 열기 직전의 강조들. 취소하면 이대로 되돌린다.
    private var textBackup: [Stroke] = []
    /// 고치는 중인 글자(원래 순서와 모양). 새로 쓰는 중이면 nil.
    private var editedText: (index: Int, stroke: Stroke)?
    private(set) var textStyle = Settings.shared.textStyle
    private(set) var textStyleRects: [(rect: CGRect, style: TextStyle)] = []
    /// 도구 막대 아래에 딸린 막대(글자 모양, 도형 목록, 스탬프 목록)
    private var subBarRect: CGRect?
    enum Pick: Equatable { case shape(AnnotationTool), fill(FillStyle), stamp(StampKind) }
    private(set) var pickRects: [(rect: CGRect, pick: Pick)] = []
    /// 막대 아이콘의 이름표를 띄울 마우스 자리. 그리는 중에는 nil.
    private var tipPoint: CGPoint?
    /// 지금 떠 있는 이름표
    private(set) var tipText: String?
    /// 되돌리기용 강조 목록 스냅샷 (추가·이동·삭제 직전 상태)
    private var undoStack: [Edit] = []
    private struct Edit { var strokes: [Stroke], selection: CGPath?, turned: Turned?, cropBase: CGPath? }
    /// 돌린 그림. 그린 것까지 합쳐 화면 가운데쯤(rect)에 놓는다. 화면보다 길어지면 보이는 크기만 줄고 픽셀은 그대로다.
    struct Turned {
        var image: CGImage
        var rect: CGRect
        /// 처음 화면 자리 → 지금 자리
        var map: CGAffineTransform
        /// 그림에 합쳐진 번호 중 가장 큰 것. 다음 번호가 이어지게.
        var lastNumber: Int
    }
    private(set) var turned: Turned?
    /// 지금 보고 자르는 그림과 그 자리
    var picture: CGImage? { turned?.image ?? image }
    private var pictureRect: CGRect { turned?.rect ?? bounds }
    /// 잡은 영역을 돌리기 전 화면 좌표로
    var regionPath: CGPath? {
        guard let selection, let turned else { return selection }
        var back = turned.map.inverted()
        return selection.copy(using: &back)
    }
    /// 자르는 중인 틀. limit 밖으로는 못 나간다.
    struct Crop { var rect: CGRect, limit: CGRect, base: CGPath, opened: CGRect }
    private(set) var crop: Crop?
    /// 자르기 전 모양. 다시 자르기를 열면 여기까지 되넓힐 수 있다.
    private var cropBase: CGPath?
    /// 끌고 있는 자리: x·y 가 -1/0/1 이면 왼쪽·가운데·오른쪽(아래·위), 둘 다 0 이면 틀 옮기기
    private var cropDrag: (x: Int, y: Int, from: CGPoint, rect: CGRect)?
    private(set) var actionRects: [(rect: CGRect, action: CaptureAction)] = []
    /// 손 도구로 고른 강조
    private(set) var selectedIndex: Int?
    /// 지우개 아래에 있어 누르면 지워질 강조
    private(set) var eraseIndex: Int?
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
        if let crop {
            addCursorRect(bounds, cursor: .arrow)
            addCursorRect(crop.rect, cursor: .openHand)
            for x in -1...1 {
                for y in -1...1 where x != 0 || y != 0 {
                    let p = Self.cropPoint(crop.rect, x, y), w = x == 0 ? max(crop.rect.width - 24, 0) : 20, h = y == 0 ? max(crop.rect.height - 24, 0) : 20
                    addCursorRect(CGRect(x: p.x - w / 2, y: p.y - h / 2, width: w, height: h), cursor: x == 0 ? .resizeUpDown : y == 0 ? .resizeLeftRight : .crosshair)
                }
            }
            return
        }
        if selection == nil { c = .crosshair }
        else if tool == .text { c = .iBeam }
        else if tool == .move { c = moveBase != nil ? .closedHand : .openHand }
        else if tool == .erase { c = .pointingHand }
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
        let p = convert(event.locationInWindow, from: nil)
        updateHover(at: p)
        updateErase(at: p)
        tipPoint = p
        if tip(at: p)?.text != tipText { needsDisplay = true }
        if linkStart != nil {
            current = p
            dragSquare = event.modifierFlags.contains(.shift)
            needsDisplay = true
        }
        updateLinkHover(at: p)
    }

    private func updateLinkHover(at p: CGPoint) {
        let next = tool.connects && selection != nil ? Annotations.linkTarget(at: p, in: strokes)?.rect : nil
        guard next != linkHover else { return }
        linkHover = next
        needsDisplay = true
    }

    /// 지우개로 누르면 지워질 강조를 미리 표시한다. p 가 없으면 지금 마우스 위치.
    private func updateErase(at p: CGPoint? = nil) {
        let point = p ?? window.map { convert($0.mouseLocationOutsideOfEventStream, from: nil) }
        let next = tool == .erase && phase == .annotating ? point.flatMap(hitIndex) : nil
        guard next != eraseIndex else { return }
        eraseIndex = next
        needsDisplay = true
    }

    /// p 에 있는 맨 위 강조 하나를 지운다. ⌘Z 로 되살릴 수 있다. 지운 게 없으면 false.
    @discardableResult
    private func eraseStroke(at p: CGPoint) -> Bool {
        guard let i = hitIndex(p) else { return false }
        pushUndo()
        strokes.remove(at: i)
        selectedIndex = nil
        eraseIndex = nil
        updateErase(at: p)
        needsDisplay = true
        return true
    }

    /// 창 캡처 모드에서 마우스 아래 창을 밝힌다. p 가 없으면 지금 마우스 위치.
    func updateHover(at p: CGPoint? = nil) {
        var next: CGRect?
        if shape == .window, phase == .idle {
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

    // MARK: 회전·자르기

    private func perform(_ action: CaptureAction) {
        if linkStart != nil { cancelLink() }
        lastUpWasTap = false
        switch action {
        case .rotate: rotate()
        case .crop: crop == nil ? beginCrop() : applyCrop()
        case .discard: controller?.close()
        case .done: controller?.save(from: self)
        }
    }

    /// 잡은 영역을 왼쪽으로 90° 돌린다. 그린 것도 그림에 합쳐져 함께 돌고, ⌘Z 로 되돌리면 따로 떨어진다.
    private func rotate() {
        commitText()
        applyCrop()
        guard phase == .annotating, let picture, let sel = selection else { return }
        let box = turned.map { Cropper.box(of: sel, image: picture, in: $0.rect) } ?? Cropper.box(of: sel, in: bounds.size)
        guard let flat = Cropper.render(screenImage: picture, screenSize: bounds.size, imageRect: turned?.rect, clip: CGPath(rect: box, transform: nil),
                                        strokes: strokes, fillWhite: false),
              let made = Cropper.rotatedLeft(flat) else { return }
        // 위쪽 막대를 가리지 않는 자리에, 넘치면 줄여서 놓는다
        let room = CGRect(x: 20, y: 20, width: max(bounds.width - 40, 1), height: max(bounds.height - 170, 1))
        let w = CGFloat(made.width) / scale, h = CGFloat(made.height) / scale, zoom = min(1, room.width / w, room.height / h)
        let r = CGRect(x: min(max(box.midX - w * zoom / 2, room.minX), room.maxX - w * zoom).rounded(),
                       y: min(max(box.midY - h * zoom / 2, room.minY), room.maxY - h * zoom).rounded(), width: w * zoom, height: h * zoom)
        var turn = CGAffineTransform(a: 0, b: r.height / box.width, c: -r.width / box.height, d: 0,
                                     tx: r.maxX + box.minY * r.width / box.height, ty: r.minY - box.minX * r.height / box.width)
        pushUndo()
        turned = Turned(image: made, rect: r, map: (turned?.map ?? .identity).concatenating(turn), lastNumber: nextNumber - 1)
        selection = sel.copy(using: &turn)
        cropBase = nil
        strokes = []
        selectedIndex = nil
        eraseIndex = nil
        window?.invalidateCursorRects(for: self)
        needsDisplay = true
    }

    private var nextNumber: Int { max(Annotations.nextNumber(in: strokes), (turned?.lastNumber ?? 0) + 1) }

    private func beginCrop() {
        commitText()
        guard phase == .annotating, let sel = selection else { return }
        let base = cropBase ?? sel, r = sel.boundingBoxOfPath.intersection(pictureRect)
        guard !r.isNull else { return }
        // 처음 캡처한 영역 밖으로는 넓히지 못한다. 넓어지면 자르기가 아니라 다시 캡처하는 것처럼 보인다.
        crop = Crop(rect: r, limit: base.boundingBoxOfPath.intersection(pictureRect), base: base, opened: r)
        selectedIndex = nil
        eraseIndex = nil
        linkHover = nil
        window?.invalidateCursorRects(for: self)
        needsDisplay = true
    }

    private var cropsShape: Bool { shape == .ellipse || shape == .freeform }

    private func path(of c: Crop) -> CGPath {
        let r = CGPath(rect: c.rect, transform: nil)
        return cropsShape ? c.base.intersection(r, using: .winding) : r
    }

    /// 자르는 중이면 틀대로 확정한다. 바꾼 게 없거나 남는 그림이 없으면 그대로 닫는다.
    func applyCrop() {
        guard let c = crop else { return }
        let cut = path(of: c), box = cut.boundingBoxOfPath
        if c.rect != c.opened, !cut.isEmpty, box.width >= 2, box.height >= 2 {
            pushUndo()
            selection = cut
            cropBase = c.base
        }
        cancelCrop()
    }

    private func cancelCrop() {
        crop = nil
        cropDrag = nil
        window?.invalidateCursorRects(for: self)
        needsDisplay = true
    }

    /// 틀의 모서리나 변 가운데 자리
    private static func cropPoint(_ r: CGRect, _ x: Int, _ y: Int) -> CGPoint {
        CGPoint(x: r.midX + CGFloat(x) * r.width / 2, y: r.midY + CGFloat(y) * r.height / 2)
    }

    /// p 를 누르면 끌릴 자리. 틀 바깥이면 nil.
    private func cropGrip(at p: CGPoint, _ r: CGRect) -> (Int, Int)? {
        let near: CGFloat = 10
        guard r.insetBy(dx: -near, dy: -near).contains(p) else { return nil }
        func side(_ v: CGFloat, _ lo: CGFloat, _ hi: CGFloat) -> Int {
            let a = abs(v - lo), b = abs(v - hi)
            return min(a, b) > near ? 0 : a < b ? -1 : 1
        }
        return (side(p.x, r.minX, r.maxX), side(p.y, r.minY, r.maxY))
    }

    private func dragCrop(to p: CGPoint) {
        guard var c = crop, let d = cropDrag else { return }
        let dx = p.x - d.from.x, dy = p.y - d.from.y, lim = c.limit, least: CGFloat = 10
        var (x0, x1, y0, y1) = (d.rect.minX, d.rect.maxX, d.rect.minY, d.rect.maxY)
        if d.x == 0, d.y == 0 {
            c.rect = d.rect.offsetBy(dx: min(max(dx, lim.minX - x0), lim.maxX - x1), dy: min(max(dy, lim.minY - y0), lim.maxY - y1))
        } else {
            if d.x < 0 { x0 = max(min(x0 + dx, x1 - least), lim.minX) }
            if d.x > 0 { x1 = min(max(x1 + dx, x0 + least), lim.maxX) }
            if d.y < 0 { y0 = max(min(y0 + dy, y1 - least), lim.minY) }
            if d.y > 0 { y1 = min(max(y1 + dy, y0 + least), lim.maxY) }
            c.rect = CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
        }
        crop = c
        needsDisplay = true
    }

    private func drawCrop(_ ctx: CGContext, _ r: CGRect) {
        ctx.saveGState()
        ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.45))
        ctx.setLineWidth(1)
        for i in 1...2 {
            let t = CGFloat(i) / 3
            ctx.move(to: CGPoint(x: r.minX + r.width * t, y: r.minY)); ctx.addLine(to: CGPoint(x: r.minX + r.width * t, y: r.maxY))
            ctx.move(to: CGPoint(x: r.minX, y: r.minY + r.height * t)); ctx.addLine(to: CGPoint(x: r.maxX, y: r.minY + r.height * t))
        }
        ctx.strokePath()
        strokeOutline(ctx, CGPath(rect: r, transform: nil))
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.setStrokeColor(CGColor(red: 0.2, green: 0.6, blue: 1, alpha: 1))
        ctx.setLineWidth(2)
        for x in -1...1 {
            for y in -1...1 where x != 0 || y != 0 {
                let p = Self.cropPoint(r, x, y), dot = CGRect(x: p.x - 5, y: p.y - 5, width: 10, height: 10)
                ctx.fillEllipse(in: dot)
                ctx.strokeEllipse(in: dot)
            }
        }
        ctx.restoreGState()
    }

    func setTool(_ t: AnnotationTool) {
        commitText()
        applyCrop()
        tool = t
        linkStart = nil
        linkHover = nil
        if t.draws { Settings.shared.annotationTool = t }
        if t.isShape { Settings.shared.shapeTool = t }
        if t != .move { selectedIndex = nil }
        updateErase()
        window?.invalidateCursorRects(for: self)
        needsDisplay = true
    }

    private func cancelLink() {
        linkStart = nil
        needsDisplay = true
    }

    /// 지금 도구의 선 종류를 실선 → 긴 점선 → 둥근 점선으로. 다음 캡처에도 이어진다.
    private func cyclePattern() {
        guard tool.usesPattern else { return }
        Settings.shared[pattern: tool] = linePattern.next
        needsDisplay = true
    }

    private var livePath: CGPath? {
        switch phase {
        case .selecting:
            return shape.shape.path(start: start, current: current, points: points, constrained: constrained)
        case .annotating, .stroking:
            return crop.map(path(of:)) ?? selection
        case .idle:
            return hoverWindow.map { CGPath(rect: $0, transform: nil) }
        }
    }

    /// 지금 드래그 중인 강조(아직 확정 전)
    private var pendingStroke: Stroke? {
        guard phase == .stroking || linkStart != nil else { return nil }
        switch tool {
        case .pen:
            guard strokePoints.count > 1 else { return nil }
            return Stroke(tool: .pen, path: smoothPath(strokePoints, closed: false), width: strokeWidth, color: strokeColor)
        case .box, .ellipse, .triangle, .diamond, .star, .bubble:
            let r = dragRect(dragStart, current, square: dragSquare)
            guard r.width >= 3 || r.height >= 3 else { return nil }
            return Annotations.shape(tool, dragStart, current, square: dragSquare, width: strokeWidth, color: strokeColor,
                                     pattern: linePattern, fill: Settings.shared.fillStyle)
        case .arrow, .line:
            guard hypot(current.x - dragStart.x, current.y - dragStart.y) >= 8 else { return nil }
            var link = Link(a: dragStart, b: current, pattern: linePattern, arrowStyle: arrowStyle)
            if dragSquare {
                link.b = Annotations.snapped(dragStart, current)   // ⇧ 는 각도를 맞추는 대신 도형에 붙지 않는다
            } else {
                let t = Annotations.linkTargets(dragStart, current, clicked: linkStart != nil, in: strokes)
                (link.from, link.to) = (t.from?.id, t.to?.id)
            }
            return Annotations.connector(tool, link, width: strokeWidth, color: strokeColor, in: strokes)
        case .highlighter:
            guard strokePoints.count > 1 else { return nil }
            return Annotations.highlighter(dragSquare ? Annotations.segment(dragStart, Annotations.snapped(dragStart, current))
                                                      : smoothPath(strokePoints, closed: false), width: strokeWidth, color: strokeColor)
        case .mosaic, .blur:
            let r = dragRect(dragStart, current, square: false)
            guard r.width >= 4, r.height >= 4 else { return nil }
            return cover(tool, dragStart, current)
        case .spotlight:
            let r = dragRect(dragStart, current, square: dragSquare)
            guard r.width >= 4, r.height >= 4 else { return nil }
            return Annotations.spotlight(dragStart, current, square: dragSquare, shape: Settings.shared.spotShape, dim: CGFloat(Settings.shared.spotDim))
        case .text, .move, .erase, .number, .stamp:
            return nil
        }
    }

    /// 화면에서 그 자리를 읽어 뭉개거나 흐린 것
    private func cover(_ tool: AnnotationTool, _ a: CGPoint, _ b: CGPoint) -> Stroke? {
        guard let picture else { return nil }
        let o = pictureRect.origin, size = pictureRect.size
        let p = CGPoint(x: a.x - o.x, y: a.y - o.y), q = CGPoint(x: b.x - o.x, y: b.y - o.y)
        let made = tool == .blur ? Annotations.blur(p, q, screenImage: picture, screenSize: size, radius: blurRadius)
            : Annotations.mosaic(p, q, screenImage: picture, screenSize: size, block: mosaicBlock)
        return turned == nil ? made : made?.moved(by: CGVector(dx: o.x, dy: o.y))
    }

    /// 손 도구로 잡힌 강조. 눈에 보이는 순서대로 맨 위 것을 고른다.
    func hitIndex(_ p: CGPoint) -> Int? {
        strokes.indices.filter { strokes[$0].hit(p) }.max { (strokes[$0].tool.layer, $0) < (strokes[$1].tool.layer, $1) }
    }

    /// 지금 강조 목록을 되돌리기용으로 저장
    private func pushUndo(_ snapshot: [Stroke]? = nil) {
        undoStack.append(Edit(strokes: snapshot ?? strokes, selection: selection, turned: turned, cropBase: cropBase))
        if undoStack.count > 200 { undoStack.removeFirst() }
    }

    /// base 를 d 만큼 옮긴 것. 모자이크와 흐림은 화면을 벗어나지 않게 막고, 새 자리의 화면으로 다시 만든다.
    private func move(_ base: Stroke, by d: CGVector) -> Stroke {
        guard base.tool.covers else { return base.moved(by: d) }
        var dx = d.dx, dy = d.dy
        dx = min(max(dx, pictureRect.minX - base.rect.minX), pictureRect.maxX - base.rect.maxX)
        dy = min(max(dy, pictureRect.minY - base.rect.minY), pictureRect.maxY - base.rect.maxY)
        let r = base.rect.offsetBy(dx: dx, dy: dy)
        guard var made = cover(base.tool, r.origin, CGPoint(x: r.maxX, y: r.maxY)) else { return base.moved(by: CGVector(dx: dx, dy: dy)) }
        made.id = base.id
        return made
    }

    // MARK: 그리기

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        if let image {
            ctx.draw(image, in: bounds)
            // 전체를 어둡게 한 뒤 선택 영역 안만 원본으로 다시 그린다.
            // 자르기(Cropper)와 같은 nonzero 규칙이라 선이 교차해도 구멍이 생기지 않고 결과와 똑같이 보인다.
            // 돌린 그림은 원래 자리에서 벗어나므로 뒤의 화면과 헷갈리지 않게 더 어둡게 한다
            ctx.setFillColor(CGColor(gray: 0, alpha: turned == nil && crop == nil ? 0.45 : 0.75))
            ctx.fill(bounds)
            if let crop, let picture {
                // 캡처한 그림에서 잘려 나갈 부분: 바깥 화면보다 밝게 남겨 그림 안에서 자르는 것이 보이게 한다
                ctx.saveGState()
                ctx.addPath(crop.base)
                ctx.clip()
                ctx.draw(picture, in: pictureRect)
                Annotations.draw(strokes, in: ctx)
                ctx.setFillColor(CGColor(gray: 0, alpha: 0.45))
                ctx.fill(bounds)
                ctx.restoreGState()
            }
        } else {
            // 아직 화면을 찍는 중(0.1초 남짓): 실제 화면 위에 막만 깔고 선택 영역은 뚫어 둔다
            ctx.clear(bounds)
            ctx.setFillColor(CGColor(gray: 0, alpha: 0.45))
            ctx.addRect(bounds)
            if let p = livePath { ctx.addPath(p) }
            ctx.fillPath(using: .evenOdd)
        }
        if let p = livePath, let picture {
            ctx.saveGState()
            ctx.addPath(p)
            ctx.clip()
            ctx.interpolationQuality = .high
            ctx.draw(picture, in: pictureRect)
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
        let shown = selection == nil ? nil : livePath
        if let sel = shown, !all.isEmpty {
            ctx.saveGState()
            ctx.addPath(sel)
            ctx.clip()
            Annotations.draw(all, in: ctx)
            ctx.restoreGState()
        }
        if watermarkOn, let sel = shown {
            watermark.draw(in: ctx, area: Cropper.box(of: sel, in: bounds.size), shape: sel, scale: scale)
        }
        if let crop { drawCrop(ctx, crop.rect) } else { drawAnchors(ctx) }
        if let i = tool == .move ? selectedIndex : eraseIndex, strokes.indices.contains(i) {
            let r = strokes[i].bounds.insetBy(dx: -5, dy: -5)
            ctx.saveGState()
            ctx.setLineWidth(1.5)
            ctx.setStrokeColor(CGColor(gray: 0, alpha: 0.8))
            ctx.stroke(r)
            ctx.setLineDash(phase: 0, lengths: [4, 3])
            ctx.setStrokeColor(tool == .erase ? CGColor(red: 1, green: 0.35, blue: 0.3, alpha: 1) : CGColor(red: 0.2, green: 0.6, blue: 1, alpha: 1))
            ctx.stroke(r)
            ctx.restoreGState()
        }

        if let box = textBox {
            strokeOutline(ctx, CGPath(rect: box.frame.insetBy(dx: -5, dy: -3), transform: nil))
            if box.string.isEmpty {
                NSAttributedString(string: "글자 입력", attributes: textStyle.attributes(color: strokeColor.copy(alpha: 0.45) ?? strokeColor))
                    .draw(with: box.frame, options: .usesLineFragmentOrigin)
            }
        }

        drawHint()
    }

    /// 선이 붙을 도형의 네 변 가운데에 점을 찍어 보여 준다.
    private func drawAnchors(_ ctx: CGContext) {
        guard tool.connects, !dragSquare || (phase == .annotating && linkStart == nil) else { return }
        var rects = [linkHover]
        if phase == .stroking || linkStart != nil {
            let t = Annotations.linkTargets(dragStart, current, clicked: linkStart != nil, in: strokes)
            rects = [t.from?.rect, t.to?.rect]
        }
        ctx.saveGState()
        ctx.setLineWidth(1.5)
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.setStrokeColor(CGColor(red: 0.2, green: 0.6, blue: 1, alpha: 1))
        for p in rects.compactMap({ $0 }).flatMap(Annotations.anchors) {
            let dot = CGRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8)
            ctx.fillEllipse(in: dot)
            ctx.strokeEllipse(in: dot)
        }
        ctx.restoreGState()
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

    // 안내 문구는 툴바에 있는 도구만 말한다
    private var moveHint: String? { tools.contains(.move) ? "V 이동" : nil }
    private var eraseHint: String { tools.contains(.erase) ? "X/우클릭 지우기" : "우클릭 지우기" }
    private var toolsHint: String? {
        tools.filter(\.draws).count > 1 ? "글자 키로 도구 바꾸기" : nil
    }

    private func toggleWatermark() {
        guard watermark.active else { return }
        controller?.setWatermark(!watermarkOn)
    }
    private var watermarkHint: String? { watermark.active ? (watermarkOn ? "U 워터마크 빼기" : "U 워터마크 넣기") : nil }

    private func drawHint() {
        var text: String
        switch phase {
        case .idle, .selecting:
            if shape == .window {
                text = "창 · 창을 클릭하면 그 창 · 드래그하면 사각형   1 전체 복사 · 2~4 모양 변경 · Space 누른 채 클릭=바로 복사 · ESC 취소"
            } else {
                text = "\(shape.title) · 드래그로 영역 지정   1 전체 복사 · 2~4·7 모양 변경 · ⇧ 비율 고정 · Space 누른 채 놓기=바로 복사 · ESC 취소"
            }
        case .annotating, .stroking:
            if crop != nil {
                text = "자르기 · 모서리나 변을 끌기 · 안쪽을 끌면 틀 옮기기 · Enter 자르기 · 더블클릭 잘라서 복사 · ESC 자르기 취소"
            } else if textBox != nil {
                text = "글자 입력 중 · ⇧Enter 줄바꿈 · Enter 확정 · 아래 막대에서 글꼴·굵기·크기·색 · ESC 입력 취소"
            } else if linkStart != nil {
                text = "\(tool.title) · 이을 곳을 클릭 · ⇧ 45° 맞춤 · ESC/우클릭 취소"
            } else if tool == .erase {
                text = ["지우개 · 그린 것을 눌러서 하나씩 지우기", moveHint, toolsHint, "Enter/더블클릭 복사 · ⌘Z 되살리기"]
                    .compactMap { $0 }.joined(separator: " · ")
            } else if tool == .move {
                text = (note.map { "\($0)   " } ?? "")
                    + ["이동 · 그린 것을 끌어서 옮기기", eraseHint, toolsHint, "Enter/더블클릭 복사 · ⌘Z 되돌리기"].compactMap { $0 }.joined(separator: " · ")
            } else {
                text = (note.map { "\($0)   " } ?? "")
                    + [tool.title, tool.hint, tool.usesPattern && showsPattern ? "F \(linePattern.title)" : nil,
                       moveHint, eraseHint, toolsHint, "1~4 색", "Enter/더블클릭 복사 · ⌘S 저장",
                       "⌘Z 되돌리기 · ESC 취소"].compactMap { $0 }.joined(separator: " · ")
            }
        }
        if phase == .idle, let watermarkHint { text += " · \(watermarkHint)" }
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
        patternRect = nil
        watermarkRect = nil
        textStyleRects = []
        subBarRect = nil
        pickRects = []
        actionRects = []
        if phase == .annotating || phase == .stroking { drawPalette(below: box) }
        drawTip()
    }

    /// 힌트 아래 막대: 왼쪽은 도구, 가운데는 선 종류(키 F), 오른쪽은 색 동그라미(키 1~4).
    private func drawPalette(below box: NSRect) {
        let presets = palette
        let d = ToolbarLayout.color
        let layout = ToolbarLayout(toolCount: tools.count, showsPattern: showsPattern, colorCount: presets.count,
                                   showsWatermark: watermark.active, showsActions: true)
        let bg = NSRect(x: (bounds.width - layout.width) / 2, y: box.minY - ToolbarLayout.height - 10,
                        width: layout.width, height: ToolbarLayout.height)
        NSColor(white: 0, alpha: 0.7).setFill()
        NSBezierPath(roundedRect: bg, xRadius: bg.height / 2, yRadius: bg.height / 2).fill()

        for (i, t) in tools.enumerated() {
            let r = NSRect(x: bg.minX + layout.toolX(i), y: bg.minY + 5, width: ToolbarLayout.tool.width, height: ToolbarLayout.tool.height)
            if t == tool.slot, crop == nil {
                NSColor(white: 1, alpha: 0.28).setFill()
                NSBezierPath(roundedRect: r, xRadius: 6, yRadius: 6).fill()
            }
            let cfg = NSImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
            if let img = NSImage(systemSymbolName: t.slotSymbol, accessibilityDescription: t.slotTitle)?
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
            drawKey(t.keyLabel, in: r)
            toolRects.append((r, t))
        }
        NSColor(white: 1, alpha: 0.25).setFill()
        for x in layout.separators { NSRect(x: bg.minX + x - 0.5, y: bg.minY + 8, width: 1, height: d).fill() }
        if showsPattern {
            // 선 종류: 지금 무늬를 그대로 보여 준다. 안 먹는 도구에서는 흐리게.
            let pr = NSRect(x: bg.minX + layout.patternX, y: bg.minY + 5, width: ToolbarLayout.pattern, height: ToolbarLayout.tool.height)
            let ink = CGColor(gray: 1, alpha: tool.usesPattern ? 1 : 0.35)
            if let ctx = NSGraphicsContext.current?.cgContext {
                Annotations.draw([Annotations.line(CGPoint(x: pr.minX + 4, y: pr.midY + 1), CGPoint(x: pr.maxX - 4, y: pr.midY + 1),
                                                   width: 2.5, color: ink, pattern: linePattern)], in: ctx)
            }
            drawKey("F", in: pr)
            patternRect = pr
        }

        if watermark.active {
            let r = NSRect(x: bg.minX + layout.watermarkX, y: bg.minY + 5, width: ToolbarLayout.tool.width, height: ToolbarLayout.tool.height)
            if watermarkOn {
                NSColor(white: 1, alpha: 0.28).setFill()
                NSBezierPath(roundedRect: r, xRadius: 6, yRadius: 6).fill()
            }
            Annotations.symbol("signature", size: 13, weight: .semibold, color: NSColor(white: 1, alpha: watermarkOn ? 1 : 0.4),
                               center: CGPoint(x: r.midX, y: r.midY + 1))
            drawKey("U", in: r)
            watermarkRect = r
        }

        for a in CaptureAction.allCases {
            let r = NSRect(x: bg.minX + layout.actionX(a), y: bg.minY + 5, width: a == .done ? ToolbarLayout.done : ToolbarLayout.tool.width,
                           height: ToolbarLayout.tool.height)
            if let symbol = a.symbol {
                if a == .crop, crop != nil {
                    NSColor(white: 1, alpha: 0.28).setFill()
                    NSBezierPath(roundedRect: r, xRadius: 6, yRadius: 6).fill()
                }
                Annotations.symbol(symbol, size: 14, weight: .semibold, color: .white, center: CGPoint(x: r.midX, y: r.midY + 1))
                if a != .discard { drawKey(a.keyLabel, in: r) }
            } else {
                NSColor(srgbRed: 0.07, green: 0.53, blue: 0.36, alpha: 1).setFill()
                NSBezierPath(roundedRect: r, xRadius: r.height / 2, yRadius: r.height / 2).fill()
                let label = NSAttributedString(string: "완료", attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: NSColor.white])
                label.draw(at: NSPoint(x: r.midX - label.size().width / 2, y: r.midY - label.size().height / 2))
            }
            actionRects.append((r, a))
        }

        if crop != nil {} else if let style = activeTextStyle { drawTextBar(below: bg, style: style) } else { drawPicks(below: bg) }

        let current = Settings.hex(from: NSColor(cgColor: strokeColor) ?? .red)
        for (i, hex) in presets.enumerated() {
            let r = NSRect(x: bg.minX + layout.colorX(i), y: bg.minY + 8, width: d, height: d)
            NSColor(cgColor: Settings.color(hex: hex))?.setFill()
            NSBezierPath(ovalIn: r).fill()
            let ring = NSBezierPath(ovalIn: r.insetBy(dx: -3, dy: -3))
            if hex == current {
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
            paletteRects.append((r.insetBy(dx: -4, dy: -4), hex))
        }
    }

    /// 막대 아이콘 오른쪽 아래의 작은 키 글자
    private func drawKey(_ label: String, in r: NSRect) {
        let key = NSAttributedString(string: label, attributes: [
            .font: NSFont.systemFont(ofSize: 8, weight: .bold),
            .foregroundColor: NSColor(white: 1, alpha: 0.75),
        ])
        key.draw(at: NSPoint(x: r.maxX - key.size().width - 2, y: r.minY + 1))
    }

    private func setStrokeColor(hex: String) {
        strokeColor = Settings.color(hex: hex)
        Settings.shared.strokeColorHex = hex
        textBox?.apply(textStyle, color: strokeColor)
        needsDisplay = true
    }

    // MARK: 글자 입력

    /// 입력 칸을 띄운다. old 를 주면 이미 쓴 글자를 그 자리에서 고친다.
    private func beginText(topLeft: CGPoint, editing old: (index: Int, stroke: Stroke)? = nil) {
        textBackup = strokes
        editedText = old
        if let old {
            strokes.remove(at: old.index)
            textStyle = old.stroke.textStyle
            strokeColor = old.stroke.color
        }
        let box = TextBox.make()
        box.frame.origin = topLeft
        box.string = old?.stroke.text ?? ""
        box.onCommit = { [weak self] in self?.commitText() }
        box.onCancel = { [weak self] in self?.cancelText() }
        box.onChange = { [weak self] in
            guard let self else { return }
            self.textBox?.fit(self.textStyle)
            self.needsDisplay = true
        }
        box.apply(textStyle, color: strokeColor)
        addSubview(box)
        textBox = box
        window?.makeFirstResponder(box)
        needsDisplay = true
    }

    /// 입력 중이던 글자를 강조로 확정한다. 새 글자가 비었으면 그냥 닫고, 고치던 글자를 비웠으면 지운다.
    func commitText() {
        guard let box = textBox else { return }
        var s = box.string
        while let c = s.last, c.isWhitespace { s.removeLast() }
        if let old = editedText?.stroke, old.text == s, old.textStyle == textStyle, old.color == strokeColor { cancelText(); return }
        if !s.isEmpty || editedText != nil { pushUndo(textBackup) }
        if !s.isEmpty {
            let made = Annotations.text(s, topLeft: CGPoint(x: box.frame.minX, y: box.frame.maxY), color: strokeColor, style: textStyle)
            strokes.insert(made, at: editedText?.index ?? strokes.count)
        }
        closeTextBox()
    }

    private func cancelText() {
        guard textBox != nil else { return }
        strokes = textBackup
        closeTextBox()
    }

    private func closeTextBox() {
        let box = textBox
        textBox = nil
        editedText = nil
        textBackup = []
        box?.removeFromSuperview()
        window?.makeFirstResponder(self)
        needsDisplay = true
    }

    // MARK: 글자 모양 막대

    /// 글자 막대가 바꿀 대상의 지금 모양. 글자를 다루는 중이 아니면 nil.
    private var activeTextStyle: TextStyle? {
        if tool == .text { return textStyle }
        if tool == .move, let i = selectedIndex, strokes.indices.contains(i), strokes[i].tool == .text { return strokes[i].textStyle }
        return nil
    }

    /// 입력 중인 글자, 손 도구로 고른 글자, 앞으로 쓸 글자에 새 모양을 입힌다.
    func setTextStyle(_ style: TextStyle) {
        guard let now = activeTextStyle, now != style else { return }
        if tool == .move, let i = selectedIndex {
            pushUndo()
            let s = strokes[i]
            strokes[i] = Annotations.text(s.text ?? "", topLeft: CGPoint(x: s.rect.minX, y: s.rect.maxY), color: s.color, style: style)
        }
        textStyle = style
        Settings.shared.textStyle = style
        textBox?.apply(style, color: strokeColor)
        needsDisplay = true
    }

    /// 도구 막대 아래 한 줄 더: 글꼴 | 굵기 | 크기. 칸마다 그 모양 그대로 보여 준다.
    private func drawTextBar(below bar: NSRect, style now: TextStyle) {
        var groups: [[(label: String, look: TextStyle, pick: TextStyle)]] = [[], [], []]
        for f in TextFace.available {
            var pick = now; pick.face = f
            groups[0].append((f.title, TextStyle(face: f, weight: f == .gothic ? .bold : .regular, size: 14), pick))
        }
        for w in TextWeight.allCases {
            var pick = now; pick.weight = w
            groups[1].append(("가", TextStyle(face: now.face, weight: w, size: 17), pick))
        }
        for (i, size) in TextStyle.sizes.enumerated() {
            var pick = now; pick.size = size
            groups[2].append(("가", TextStyle(face: .gothic, weight: .regular, size: [10, 13, 17, 21][i]), pick))
        }
        func cellWidth(_ c: (label: String, look: TextStyle, pick: TextStyle)) -> CGFloat { max(30, c.look.measure(c.label).width + 16) }
        let gap: CGFloat = 4, sep: CGFloat = 22, h: CGFloat = 28
        let widths = groups.map { $0.map(cellWidth).reduce(0, +) + gap * CGFloat($0.count - 1) }
        let total = widths.reduce(0, +) + sep * CGFloat(groups.count - 1)
        let bg = NSRect(x: (bounds.width - total) / 2 - 12, y: bar.minY - h - 18, width: total + 24, height: h + 10)
        NSColor(white: 0, alpha: 0.7).setFill()
        NSBezierPath(roundedRect: bg, xRadius: bg.height / 2, yRadius: bg.height / 2).fill()
        subBarRect = bg
        var x = bg.minX + 12
        for (g, cells) in groups.enumerated() {
            if g > 0 {
                NSColor(white: 1, alpha: 0.25).setFill()
                NSRect(x: x + sep / 2 - gap / 2 - 0.5, y: bg.minY + 8, width: 1, height: bg.height - 16).fill()
                x += sep - gap
            }
            for c in cells {
                let r = NSRect(x: x, y: bg.minY + 5, width: cellWidth(c), height: h)
                if c.pick == now {
                    NSColor(white: 1, alpha: 0.28).setFill()
                    NSBezierPath(roundedRect: r, xRadius: 6, yRadius: 6).fill()
                }
                let size = c.look.measure(c.label)
                NSAttributedString(string: c.label, attributes: c.look.attributes(color: CGColor(gray: 1, alpha: 1)))
                    .draw(with: NSRect(x: r.midX - size.width / 2, y: r.midY - size.height / 2, width: size.width + 20, height: size.height),
                          options: .usesLineFragmentOrigin)
                textStyleRects.append((r, c.pick))
                x = r.maxX + gap
            }
        }
    }

    /// 도형 도구면 도형과 채우기, 스탬프 도구면 그림 종류를 도구 막대 아래에 늘어놓는다.
    private func drawPicks(below bar: NSRect) {
        let groups: [[(pick: Pick, on: Bool)]]
        if tool.isShape {
            groups = [AnnotationTool.shapes.map { (.shape($0), $0 == tool) }, FillStyle.allCases.map { (.fill($0), $0 == Settings.shared.fillStyle) }]
        } else if tool == .stamp {
            groups = [StampKind.allCases.map { (.stamp($0), $0 == Settings.shared.stampKind) }]
        } else { return }
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let cell = ToolbarLayout.tool, gap = ToolbarLayout.toolGap, sep = ToolbarLayout.sep
        let total = groups.map { CGFloat($0.count) * (cell.width + gap) - gap }.reduce(0, +) + sep * CGFloat(groups.count - 1)
        let bg = NSRect(x: (bounds.width - total) / 2 - 12, y: bar.minY - cell.height - 18, width: total + 24, height: cell.height + 10)
        NSColor(white: 0, alpha: 0.7).setFill()
        NSBezierPath(roundedRect: bg, xRadius: bg.height / 2, yRadius: bg.height / 2).fill()
        subBarRect = bg
        var x = bg.minX + 12
        for (g, cells) in groups.enumerated() {
            if g > 0 {
                NSColor(white: 1, alpha: 0.25).setFill()
                NSRect(x: x + (sep - gap) / 2 - gap / 2 - 0.5, y: bg.minY + 8, width: 1, height: bg.height - 16).fill()
                x += sep - gap
            }
            for c in cells {
                let r = NSRect(x: x, y: bg.minY + 5, width: cell.width, height: cell.height), center = CGPoint(x: r.midX, y: r.midY)
                if c.on {
                    NSColor(white: 1, alpha: 0.28).setFill()
                    NSBezierPath(roundedRect: r, xRadius: 6, yRadius: 6).fill()
                }
                switch c.pick {
                case .shape(let t): Annotations.symbol(t.symbol, size: 14, weight: .semibold, color: .white, center: center)
                case .stamp(let k): Annotations.symbol(k.symbol, size: 14, weight: .bold, color: .white, center: center)
                case .fill(let f):
                    Annotations.draw([Annotations.shape(.box, CGPoint(x: r.midX - 8, y: r.midY - 6), CGPoint(x: r.midX + 8, y: r.midY + 6), square: false,
                                                        width: 1.5, color: CGColor(gray: 1, alpha: 1), fill: f)], in: ctx)
                }
                pickRects.append((r, c.pick))
                x = r.maxX + gap
            }
        }
    }

    /// p 에 있는 막대 아이콘의 이름(키)과 자리. 글자 모양 막대는 칸이 곧 견본이라 이름표가 없다.
    private func tip(at p: CGPoint) -> (text: String, rect: CGRect)? {
        guard phase == .annotating else { return nil }
        func named(_ title: String, _ key: String) -> String { key.isEmpty ? title : "\(title) (\(key))" }
        if let t = toolRects.first(where: { $0.rect.contains(p) }) { return (named(t.tool.slotTitle, t.tool.keyLabel), t.rect) }
        if let r = patternRect, r.contains(p) { return (named("선 종류", "F"), r) }
        if let r = watermarkRect, r.contains(p) { return (named(watermarkOn ? "워터마크 빼기" : "워터마크 넣기", "U"), r) }
        if let i = paletteRects.firstIndex(where: { $0.rect.contains(p) }) { return (named("색", "\(i + 1)"), paletteRects[i].rect) }
        if let a = actionRects.first(where: { $0.rect.contains(p) }) {
            return (named(a.action == .crop && crop != nil ? "자르기 적용" : a.action.title, a.action.keyLabel), a.rect)
        }
        guard let hit = pickRects.first(where: { $0.rect.contains(p) }) else { return nil }
        switch hit.pick {
        case .shape(let t): return (named(t.title, t.keyLabel), hit.rect)
        case .fill(let f): return ("채우기 \(f.title)", hit.rect)
        case .stamp(let k): return (k.title, hit.rect)
        }
    }

    /// 마우스가 올라간 아이콘 바로 아래에 이름을 띄운다.
    private func drawTip() {
        let tip = tipPoint.flatMap(tip(at:))
        tipText = tip?.text
        guard let tip else { return }
        let str = NSAttributedString(string: tip.text, attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: NSColor.black])
        let size = str.size()
        let box = NSRect(x: tip.rect.midX - size.width / 2 - 8, y: tip.rect.minY - size.height - 14, width: size.width + 16, height: size.height + 6)
        NSColor(white: 1, alpha: 0.95).setFill()
        NSBezierPath(roundedRect: box, xRadius: 6, yRadius: 6).fill()
        str.draw(at: NSPoint(x: box.minX + 8, y: box.minY + 3))
    }

    private func choose(_ pick: Pick) {
        switch pick {
        case .shape(let t): setTool(t)
        case .fill(let f): Settings.shared.fillStyle = f
        case .stamp(let k): Settings.shared.stampKind = k
        }
        needsDisplay = true
    }

    /// 테스트용: 막대에서 도구 아이콘 위치(마지막으로 그린 기준)
    func toolRect(_ t: AnnotationTool) -> CGRect? { toolRects.first { $0.tool == t }?.rect }

    func actionRect(_ a: CaptureAction) -> CGRect? { actionRects.first { $0.action == a }?.rect }

    /// 테스트용: 입력 칸에 글자를 넣은 것처럼
    func typeForTesting(_ s: String) { textBox?.string = s; textBox?.onChange() }

    // MARK: 마우스

    override func mouseDown(with event: NSEvent) {
        noteModifiers(event.modifierFlags)
        let p = convert(event.locationInWindow, from: nil)
        switch phase {
        case .annotating:
            if let hit = actionRects.first(where: { $0.rect.contains(p) }) {
                perform(hit.action)
                return
            }
            if let hit = paletteRects.first(where: { $0.rect.contains(p) }) {
                setStrokeColor(hex: hit.hex)
                return
            }
            if let hit = toolRects.first(where: { $0.rect.contains(p) }) {
                // 도형 칸은 마지막에 쓴 도형으로
                setTool(hit.tool == .box ? Settings.shared.shapeTool : hit.tool)
                return
            }
            if subBarRect?.contains(p) == true {
                if let hit = pickRects.first(where: { $0.rect.contains(p) }) { choose(hit.pick) }
                if let hit = textStyleRects.first(where: { $0.rect.contains(p) }) { setTextStyle(hit.style) }
                return
            }
            if patternRect?.contains(p) == true {
                cyclePattern()
                return
            }
            if watermarkRect?.contains(p) == true {
                toggleWatermark()
                return
            }
            if let crop {
                // 자르는 중에도 더블클릭 = 복사. 틀은 복사하면서 확정된다. 틀을 끈 직후의 클릭은 치지 않는다.
                if event.clickCount >= 2 && lastUpWasTap {
                    controller?.copy(from: self)
                    return
                }
                lastUpWasTap = true
                if let g = cropGrip(at: p, crop.rect) { cropDrag = (g.0, g.1, p, crop.rect) }
                return
            }
            // 더블클릭 = 복사. 강조선을 그린 뒤에도 동작한다.
            // 단, 선을 그은 직후 같은 자리를 누른 경우는 더블클릭으로 보지 않는다.
            if event.clickCount >= 2 && lastUpWasTap {
                commitText()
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
            if tool == .erase {
                lastUpWasTap = !eraseStroke(at: p)   // 지운 건 더블클릭 복사로 치지 않는다
                return
            }
            if tool == .number || tool == .stamp {
                // 누를 때마다 다음 번호나 고른 스탬프를 그 자리에 찍는다.
                // 같은 자리 더블클릭은 복사: 첫 클릭에 찍힌 것은 원한 게 아니므로 빼고 복사한다.
                if event.clickCount >= 2, let last = strokes.last, last.tool == tool, last.rect.contains(p) {
                    undo()
                    controller?.copy(from: self)
                    return
                }
                pushUndo()
                let size = Settings.shared[markSize: tool]
                strokes.append(tool == .stamp ? Annotations.stamp(Settings.shared.stampKind, at: p, color: strokeColor, size: size)
                    : Annotations.number(nextNumber, at: p, color: strokeColor, size: size))
                selectedIndex = nil
                lastUpWasTap = false
                needsDisplay = true
                return
            }
            if tool == .text {
                // 입력 중에 다른 곳을 누르면 확정하고, 그 자리에서 새로 시작
                let wasEditing = textBox != nil
                commitText()
                if let i = hitIndex(p), strokes[i].tool == .text {
                    lastUpWasTap = false   // 글자를 누른 건 더블클릭 복사로 치지 않는다
                    let s = strokes[i]
                    beginText(topLeft: CGPoint(x: s.rect.minX, y: s.rect.maxY), editing: (i, s))
                    return
                }
                lastUpWasTap = true
                if !wasEditing { beginText(topLeft: CGPoint(x: p.x, y: p.y + textStyle.lineHeight / 2)) }
                return
            }
            strokePoints = [p]
            dragStart = linkStart ?? p   // 한 곳을 먼저 눌러 뒀으면 거기서부터 잇는다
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

    /// 어떤 도구를 쓰는 중이든 그린 것을 우클릭하면 그것만 지운다.
    override func rightMouseDown(with event: NSEvent) {
        guard phase == .annotating, crop == nil else { return }
        commitText()
        if linkStart != nil { cancelLink(); return }
        eraseStroke(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseDragged(with event: NSEvent) {
        tipPoint = nil
        let p = convert(event.locationInWindow, from: nil)
        switch phase {
        case .selecting:
            current = p
            constrained = shiftConstrains(event)
            if let last = points.last, hypot(p.x - last.x, p.y - last.y) > 2 { points.append(p) }
        case .annotating where cropDrag != nil:
            dragCrop(to: p)
        case .stroking where tool == .move:
            guard let base = moveBase, let i = selectedIndex, strokes.indices.contains(i) else { return }
            if !movePushed { pushUndo(); movePushed = true }
            strokes[i] = move(base, by: CGVector(dx: p.x - moveStart.x, dy: p.y - moveStart.y))
            Annotations.relink(&strokes, to: base.id)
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
            let clickedWindow = shape == .window && (box.width < 5 || box.height < 5)
                ? WindowFinder.topmost(at: start, in: windowRects)?.intersection(bounds) : nil
            if let r = clickedWindow, !r.isNull, r.width >= 5, r.height >= 5 {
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
        case .annotating where cropDrag != nil:
            lastUpWasTap = crop?.rect == cropDrag?.rect
            cropDrag = nil
            window?.invalidateCursorRects(for: self)
        case .stroking where tool == .move:
            moveBase = nil
            phase = .annotating
            window?.invalidateCursorRects(for: self)
        case .stroking:
            let made = pendingStroke
            lastUpWasTap = made == nil
            // 선·화살표로 그냥 누르기만 했으면 그 자리를 시작점으로 잡아 둔다. 이미 잡아 뒀으면 이번 클릭으로 끝.
            linkStart = made == nil && tool.connects && linkStart == nil ? dragStart : nil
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
        } else if phase == .stroking || linkStart != nil {
            dragSquare = event.modifierFlags.contains(.shift)
            needsDisplay = true
        }
    }

    override func keyDown(with event: NSEvent) {
        let cmd = event.modifierFlags.contains(.command)
        switch event.keyCode {
        case 53: // ESC
            if textBox != nil { cancelText(); return }
            if crop != nil { cancelCrop(); return }
            if linkStart != nil { cancelLink(); return }
            controller?.close()
            return
        case 36, 76: // Enter
            if textBox != nil { commitText(); return }
            if crop != nil { applyCrop(); return }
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
        if cmd {
            if event.keyCode == UInt16(kVK_ANSI_S) { saveByKey() }
            return
        }
        if phase == .annotating, event.keyCode == UInt16(kVK_ANSI_L) { perform(.rotate); return }
        if phase == .annotating, event.keyCode == UInt16(kVK_ANSI_K) { perform(.crop); return }
        if phase == .annotating, let t = AnnotationTool.from(keyCode: event.keyCode), tools.contains(t.slot) {
            setTool(t)
            return
        }
        if phase == .annotating, showsPattern, event.keyCode == UInt16(kVK_ANSI_F) {
            cyclePattern()
            return
        }
        if event.keyCode == UInt16(kVK_ANSI_U) {
            toggleWatermark()   // 영역을 잡기 전에도: 1 전체 복사나 Space 바로 복사에서 빼려고
            return
        }
        if let d = OverlayView.digitKeyCodes[event.keyCode] {
            switch phase {
            case .idle, .selecting:
                // 영역 지정 전: 1 전체 복사, 2~4 모양 바꾸기
                if let kind = ShapeKind.fromDigit(d) { controller?.setShape(kind) }
            case .annotating, .stroking:
                // 영역 지정 후: 1~4 내 색
                if palette.indices.contains(d - 1) { setStrokeColor(hex: palette[d - 1]) }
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
        if event.type == .keyDown, event.modifierFlags.contains(.command), event.keyCode == UInt16(kVK_ANSI_S) {
            saveByKey()   // 글자를 쓰던 중이면 쓴 것까지 넣어 저장한다
            return true
        }
        if textBox != nil { return super.performKeyEquivalent(with: event) }
        if event.type == .keyDown, event.modifierFlags.contains(.command), event.keyCode == UInt16(kVK_ANSI_Z) {
            undo()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    private func saveByKey() { if phase == .annotating { perform(.done) } }

    override func keyUp(with event: NSEvent) {
        if event.keyCode == 49 { spaceHeld = false }
    }

    /// 강조가 있으면 마지막 것을, 없으면 영역 선택 자체를 취소한다.
    private func undo() {
        if textBox != nil { cancelText(); return }
        if crop != nil { cancelCrop(); return }
        if linkStart != nil { cancelLink(); return }
        selectedIndex = nil
        eraseIndex = nil
        if let prev = undoStack.popLast() {
            strokes = prev.strokes
            (selection, turned, cropBase) = (prev.selection, prev.turned, prev.cropBase)
            window?.invalidateCursorRects(for: self)
            updateErase()
        } else if !strokes.isEmpty {
            strokes.removeLast()
        } else if selection != nil {
            selection = nil
            turned = nil
            cropBase = nil
            phase = .idle
            window?.invalidateCursorRects(for: self)
            updateHover()
        }
        needsDisplay = true
    }
}
