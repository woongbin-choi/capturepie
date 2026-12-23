import AppKit
import Carbon.HIToolbox
import UniformTypeIdentifiers

/// ⌥5 로 여는 이미지 합치기 창.
/// 칸 클릭 → 파일 선택 · 끌어다 놓기 · ⌘V 붙여넣기로 이미지를 넣고, Enter/더블클릭으로 합쳐서 복사한다.
final class CombineController: NSObject, NSWindowDelegate {
    let panel: NSPanel
    let canvas: CombineView
    var onClose: (() -> Void)?
    /// 합친 결과를 쓸 곳 / ⌘V 로 읽을 곳 (테스트에서 바꿔 끼운다)
    var outputPasteboard: NSPasteboard = .general
    var inputPasteboard: NSPasteboard = .general
    var history: CaptureHistory? = .shared
    /// 테스트에서는 알림·소리·파일 선택 창을 끈다
    var interactive = true
    private(set) var lastCopyDetail: String?
    private(set) var lastOutput: CGImage?

    override init() {
        let size = NSSize(width: 860, height: 560)
        panel = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                        styleMask: [.titled, .closable, .resizable, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        canvas = CombineView(frame: .zero)
        super.init()
        panel.title = "이미지 합치기"
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.isReleasedWhenClosed = false
        panel.contentMinSize = NSSize(width: 480, height: 320)
        panel.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        panel.delegate = self
        canvas.controller = self

        let content = NSView()
        canvas.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(canvas)
        let bar = makeBar()
        bar.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(bar)
        NSLayoutConstraint.activate([
            canvas.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            canvas.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            canvas.topAnchor.constraint(equalTo: content.topAnchor),
            canvas.bottomAnchor.constraint(equalTo: bar.topAnchor),
            bar.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            bar.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            bar.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -12),
            bar.heightAnchor.constraint(equalToConstant: 28),
        ])
        panel.contentView = content
    }

    private func makeBar() -> NSView {
        func button(_ title: String, _ action: Selector) -> NSButton {
            let b = NSButton(title: title, target: self, action: action)
            b.bezelStyle = .rounded
            b.refusesFirstResponder = true   // 키 입력은 계속 캔버스가 받게
            return b
        }
        let vLine = button("세로선 추가  V", #selector(addVertical))
        let hLine = button("가로선 추가  H", #selector(addHorizontal))
        let remove = button("칸 비우기·지우기  ⌫", #selector(deleteSelected))
        let hint = NSTextField(labelWithString: "칸 클릭=파일 선택 · 끌어다 놓기 · ⌘V 붙여넣기 · 선 드래그=크기 · ⌘Z 되돌리기")
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor
        hint.lineBreakMode = .byTruncatingTail
        hint.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let copy = button("합쳐서 복사  ↵", #selector(copyFromButton))
        copy.keyEquivalent = ""
        copy.bezelColor = .controlAccentColor
        let bar = NSStackView(views: [vLine, hLine, remove, hint, copy])
        bar.orientation = .horizontal
        bar.spacing = 8
        bar.setHuggingPriority(.defaultLow, for: .horizontal)
        hint.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return bar
    }

    @objc private func addVertical() { canvas.splitSelected(vertical: true) }
    @objc private func addHorizontal() { canvas.splitSelected(vertical: false) }
    @objc private func deleteSelected() { canvas.deleteSelected() }
    @objc private func copyFromButton() { copyCombined() }

    /// 마우스가 있는 화면 가운데에 띄우고 키 입력을 받게 한다
    func show() {
        if !panel.isVisible {
            let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main
            if let v = screen?.visibleFrame {
                panel.setFrameOrigin(NSPoint(x: v.midX - panel.frame.width / 2, y: v.midY - panel.frame.height / 2))
            }
        }
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(canvas)
    }

    /// 칸에 넣을 파일 고르기
    func chooseFile(for paneID: Int) {
        guard interactive else { return }
        let op = NSOpenPanel()
        op.allowedContentTypes = [.image]
        op.allowsMultipleSelection = true
        op.message = "넣을 이미지를 고르세요 (여러 장 고르면 빈 칸에 차례로 들어갑니다)"
        NSApp.activate(ignoringOtherApps: true)
        op.beginSheetModal(for: panel) { [weak self] resp in
            guard resp == .OK, let self else { return }
            self.canvas.insert(op.urls.compactMap(ImageLoader.load), startingAt: paneID)
            self.panel.makeFirstResponder(self.canvas)
        }
    }

    func paste() {
        let imgs = ImageLoader.images(from: inputPasteboard)
        if imgs.isEmpty { NSSound.beep(); return }
        canvas.insert(imgs, startingAt: canvas.selected)
    }

    /// 합쳐서 클립보드로 복사하고 창을 닫는다. 이미지가 하나도 없으면 경고음.
    func copyCombined() {
        let size = canvas.canvasRect.size
        let screenScale = panel.screen?.backingScaleFactor ?? 2
        let scale = CombineRenderer.outputScale(layout: canvas.layout, images: canvas.images, size: size, minScale: screenScale)
        guard let img = CombineRenderer.render(layout: canvas.layout, images: canvas.images, size: size, scale: scale) else {
            NSSound.beep()
            return
        }
        ClipboardWriter.write(img, pointScale: scale, to: outputPasteboard)
        lastOutput = img
        history?.add(img, scale: scale, title: ShapeKind.combine.title)
        lastCopyDetail = OverlayController.detail(title: ShapeKind.combine.title, image: img, scale: scale)
        let screen = panel.screen
        close()
        if interactive {
            NSSound(named: "Pop")?.play()
            CopyToast.show(detail: lastCopyDetail, on: screen)
        }
    }

    func close() {
        panel.orderOut(nil)
        onClose?()
        onClose = nil
    }

    func windowWillClose(_ notification: Notification) {
        onClose?()
        onClose = nil
    }
}

/// 칸·분할선을 그리고 마우스·키·드래그를 받는 캔버스
final class CombineView: NSView {
    weak var controller: CombineController?
    private(set) var layout = PaneLayout()
    private(set) var images: [Int: CGImage] = [:]
    private(set) var selected: Int = 1
    private var dropTarget: Int?
    private var dragging: PaneDivider?
    private var undoStack: [(PaneLayout, [Int: CGImage], Int)] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes(ImageLoader.readableTypes)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// 결과 이미지가 되는 흰 판. 창 크기를 바꾸면 비율도 바뀐다.
    var canvasRect: CGRect { bounds.insetBy(dx: 16, dy: 14).integral }

    private var resolved: (panes: [(id: Int, rect: CGRect)], dividers: [PaneDivider]) {
        layout.resolve(in: canvasRect)
    }

    func pane(at p: CGPoint) -> Int? { resolved.panes.first(where: { $0.rect.contains(p) })?.id }

    // MARK: 편집

    private func pushUndo() {
        undoStack.append((layout, images, selected))
        if undoStack.count > 100 { undoStack.removeFirst() }
    }

    private func changed() {
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
    }

    func splitSelected(vertical: Bool) {
        pushUndo()
        selected = layout.split(selected, vertical: vertical)   // 새로 생긴 빈 칸을 선택
        changed()
    }

    /// 선택 칸에 이미지가 있으면 비우고, 비어 있으면 칸을 지운다
    func deleteSelected() {
        if images[selected] != nil {
            pushUndo()
            images[selected] = nil
        } else {
            let ids = layout.leafIDs
            guard ids.count > 1, let i = ids.firstIndex(of: selected) else { NSSound.beep(); return }
            pushUndo()
            layout.remove(selected)
            let rest = layout.leafIDs
            selected = rest[min(max(i - 1, 0), rest.count - 1)]
        }
        changed()
    }

    /// 이미지 여러 장을 넣는다: 첫 장은 지정한 칸, 나머지는 빈 칸에 차례로.
    /// 넣은 뒤에는 다음 빈 칸을 선택해서 ⌘V 를 연달아 누르면 이어서 채워진다.
    func insert(_ imgs: [CGImage], startingAt id: Int) {
        guard !imgs.isEmpty else { return }
        pushUndo()
        let ids = layout.leafIDs
        var targets = [id] + ids.filter { $0 != id && images[$0] == nil }
        for img in imgs {
            guard !targets.isEmpty else { break }
            images[targets.removeFirst()] = img
        }
        if let nextEmpty = ids.first(where: { images[$0] == nil }) { selected = nextEmpty } else { selected = id }
        changed()
    }

    /// 기본 두 칸으로 되돌리고 이미지를 왼쪽부터 넣는다(⌥6 전/후). ⌘Z 로 이전 상태로 돌아갈 수 있다.
    func replaceAll(with imgs: [CGImage]) {
        pushUndo()
        layout = PaneLayout()
        images = [:]
        let ids = layout.leafIDs
        for (id, img) in zip(ids, imgs) { images[id] = img }
        selected = ids.first(where: { images[$0] == nil }) ?? ids[0]
        changed()
    }

    func undo() {
        guard let (l, i, s) = undoStack.popLast() else { NSSound.beep(); return }
        layout = l; images = i; selected = s
        changed()
    }

    func setRatio(_ d: PaneDivider, at p: CGPoint) {
        let span = d.vertical ? d.parent.width : d.parent.height
        guard span > 0 else { return }
        var r = d.vertical ? (p.x - d.parent.minX) / span : (d.parent.maxY - p.y) / span
        let minFrac = min(0.5, 40 / span)   // 칸이 40pt 보다 작아지지 않게
        r = min(max(r, minFrac), 1 - minFrac)
        layout.setRatio(path: d.path, r)
        changed()
    }

    // MARK: 그리기

    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        bounds.fill()
        let board = canvasRect
        NSGraphicsContext.saveGraphicsState()
        let sh = NSShadow()
        sh.shadowBlurRadius = 6
        sh.shadowColor = NSColor(white: 0, alpha: 0.18)
        sh.set()
        NSColor.white.setFill()
        board.fill()
        NSGraphicsContext.restoreGraphicsState()

        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let (panes, dividers) = resolved
        for (id, r) in panes {
            let inner = r.insetBy(dx: CombineRenderer.dividerWidth / 2, dy: CombineRenderer.dividerWidth / 2)
            if let img = images[id] {
                ctx.saveGState()
                ctx.clip(to: inner)
                ctx.interpolationQuality = .high
                ctx.draw(img, in: CombineRenderer.fitRect(CGSize(width: img.width, height: img.height), in: inner))
                ctx.restoreGState()
            } else {
                drawPlaceholder(in: inner.insetBy(dx: 8, dy: 8))
            }
            if id == dropTarget {
                NSColor.controlAccentColor.withAlphaComponent(0.18).setFill()
                inner.fill()
            }
            if id == selected {
                let p = NSBezierPath(rect: inner.insetBy(dx: 1.5, dy: 1.5))
                p.lineWidth = 3
                NSColor.controlAccentColor.setStroke()
                p.stroke()
            }
        }
        for d in dividers {
            (d == dragging ? NSColor.controlAccentColor : NSColor(cgColor: CombineRenderer.dividerColor)!).setFill()
            d.line.fill()
        }
    }

    private func drawPlaceholder(in r: CGRect) {
        guard r.width > 20, r.height > 20 else { return }
        let box = NSBezierPath(roundedRect: r, xRadius: 10, yRadius: 10)
        NSColor(white: 0.965, alpha: 1).setFill()
        box.fill()
        box.lineWidth = 1.5
        box.setLineDash([6, 4], count: 2, phase: 0)
        NSColor(white: 0.78, alpha: 1).setStroke()
        box.stroke()
        let para = NSMutableParagraphStyle()
        para.alignment = .center
        let text = NSAttributedString(string: "＋\n클릭해서 이미지 선택\n또는 끌어다 놓기 · ⌘V", attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .medium),
            .foregroundColor: NSColor(white: 0.5, alpha: 1),
            .paragraphStyle: para,
        ])
        let h = text.boundingRect(with: NSSize(width: r.width - 16, height: r.height), options: .usesLineFragmentOrigin).height
        text.draw(with: NSRect(x: r.minX + 8, y: r.midY - h / 2, width: r.width - 16, height: h), options: .usesLineFragmentOrigin)
    }

    override func resetCursorRects() {
        for d in resolved.dividers {
            addCursorRect(d.hitRect, cursor: d.vertical ? .resizeLeftRight : .resizeUpDown)
        }
    }

    // MARK: 마우스

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let p = convert(event.locationInWindow, from: nil)
        // 안쪽(나중에 만든) 선이 먼저 잡히도록 뒤에서부터
        if let d = resolved.dividers.reversed().first(where: { $0.hitRect.contains(p) }) {
            pushUndo()
            dragging = d
            needsDisplay = true
            return
        }
        guard let id = pane(at: p) else { return }
        selected = id
        needsDisplay = true
        if images[id] != nil {
            if event.clickCount >= 2 { controller?.copyCombined() }
        } else if event.clickCount == 1 {
            controller?.chooseFile(for: id)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let d = dragging else { return }
        setRatio(d, at: convert(event.locationInWindow, from: nil))
        // 비율이 바뀌면 선 위치도 바뀌므로 같은 경로의 선을 다시 찾아 강조 유지
        dragging = resolved.dividers.first(where: { $0.path == d.path })
    }

    override func mouseUp(with event: NSEvent) {
        if dragging != nil { dragging = nil; changed() }
    }

    // MARK: 키 (글자가 아니라 키 위치로 판별: 한글 입력 상태에서도 동작)

    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.contains(.command) { return }
        switch Int(event.keyCode) {
        case kVK_Return, kVK_ANSI_KeypadEnter: controller?.copyCombined()
        case kVK_Escape: controller?.close()
        case kVK_ANSI_V: splitSelected(vertical: true)
        case kVK_ANSI_H: splitSelected(vertical: false)
        case kVK_Delete, kVK_ForwardDelete: deleteSelected()
        case kVK_Tab:
            let ids = layout.leafIDs
            if let i = ids.firstIndex(of: selected) {
                selected = ids[(i + (event.modifierFlags.contains(.shift) ? ids.count - 1 : 1)) % ids.count]
                needsDisplay = true
            }
        default: super.keyDown(with: event)
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown, event.modifierFlags.contains(.command), window?.isKeyWindow == true || controller?.interactive == false else {
            return super.performKeyEquivalent(with: event)
        }
        switch Int(event.keyCode) {
        case kVK_ANSI_V: controller?.paste(); return true
        case kVK_ANSI_Z: undo(); return true
        case kVK_ANSI_O: controller?.chooseFile(for: selected); return true
        case kVK_ANSI_W: controller?.close(); return true
        case kVK_ANSI_C: controller?.copyCombined(); return true
        default: return super.performKeyEquivalent(with: event)
        }
    }

    // MARK: 끌어다 놓기

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let target = pane(at: convert(sender.draggingLocation, from: nil))
        if target != dropTarget { dropTarget = target; needsDisplay = true }
        return target == nil ? [] : .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        dropTarget = nil
        needsDisplay = true
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        defer { dropTarget = nil; needsDisplay = true }
        guard let id = pane(at: convert(sender.draggingLocation, from: nil)) else { return false }
        let imgs = ImageLoader.images(from: sender.draggingPasteboard)
        guard !imgs.isEmpty else { return false }
        insert(imgs, startingAt: id)
        controller?.show()
        return true
    }
}
