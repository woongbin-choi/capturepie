import AppKit
import AVFoundation

/// 저장 폴더에 있는 CapturePie 녹화 파일
enum RecordedClips {
    static let limit = 30
    /// 우리가 붙인 파일 이름의 앞부분. 0.4.20 까지는 앱 이름이 LassoCap 이었다.
    static let prefixes = ["CapturePie ", "LassoCap "]

    /// 최근 것부터. 다른 파일은 건드리지 않게 우리가 붙인 이름(CapturePie ….mp4, 예전 LassoCap ….mp4)만 고른다.
    static func list(in folder: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey],
                                                    options: [.skipsHiddenFiles])
            .filter { u in prefixes.contains { u.lastPathComponent.hasPrefix($0) } && u.pathExtension.lowercased() == "mp4" }
            .map { ($0, (try? $0.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast) }
            .sorted { $0.1 > $1.1 }
            .prefix(limit).map(\.0)
    }
}

/// 녹화 목록: 썸네일을 가로로 늘어놓는다.
final class ClipListView: NSView {
    static let height: CGFloat = 84

    private let folder: URL
    private let pasteboard: NSPasteboard
    private let scroll = NSScrollView()
    private let row = NSView()
    private let message = NSTextField(labelWithString: "")
    private(set) var thumbs: [ClipThumbView] = []
    private var generation = 0
    /// 목록에서 다른 앱으로 끌기 시작/끝
    var onDragging: ((Bool) -> Void)?
    /// 영상을 열었을 때(녹화 창이 영상을 가리지 않게 닫는 데 쓴다)
    var onOpened: (() -> Void)?
    var showsToast = true

    init(folder: URL, pasteboard: NSPasteboard) {
        self.folder = folder
        self.pasteboard = pasteboard
        super.init(frame: .zero)
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        scroll.verticalScrollElasticity = .none
        scroll.documentView = row
        message.textColor = NSColor(white: 0.55, alpha: 1)
        message.font = .systemFont(ofSize: 12)
        message.alignment = .center
        addSubview(scroll)
        addSubview(message)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        scroll.frame = bounds
        message.frame = CGRect(x: 10, y: (bounds.height - 18) / 2, width: max(0, bounds.width - 20), height: 18)
        layoutRow()
    }

    private func layoutRow() {
        let gap: CGFloat = 6, w: CGFloat = 104, h = Self.height - 16
        for (i, t) in thumbs.enumerated() { t.frame = CGRect(x: 8 + CGFloat(i) * (w + gap), y: 8, width: w, height: h) }
        row.frame = CGRect(x: 0, y: 0, width: max(scroll.contentSize.width, 10 + CGFloat(thumbs.count) * (w + gap)), height: Self.height)
    }

    /// 폴더를 다시 읽는다. 바탕화면은 처음에 macOS 가 접근 허용을 물으며 멈춰 있을 수 있어 뒤에서 읽는다.
    func reload() {
        generation += 1
        let gen = generation, folder = folder
        DispatchQueue.global(qos: .userInitiated).async {
            let found = Result { try RecordedClips.list(in: folder) }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == gen else { return }
                self.apply(found)
            }
        }
    }

    func apply(_ found: Result<[URL], Error>) {
        let urls = (try? found.get()) ?? []
        if case .failure = found {
            message.stringValue = "바탕화면을 읽을 수 없습니다 · 시스템 설정 › 개인정보 보호 및 보안 › 파일 및 폴더에서 허용"
        } else {
            message.stringValue = urls.isEmpty ? "녹화하면 여기에 쌓입니다" : ""
        }
        let old = Dictionary(thumbs.map { ($0.url, $0) }, uniquingKeysWith: { a, _ in a })
        thumbs.forEach { $0.removeFromSuperview() }
        thumbs = urls.map { old[$0] ?? ClipThumbView(url: $0) }
        for t in thumbs {
            t.list = self
            row.addSubview(t)
        }
        layoutRow()
        row.scroll(.zero)
    }

    // MARK: 썸네일 동작

    func copy(_ url: URL) {
        pasteboard.clearContents()
        pasteboard.writeObjects([url as NSURL])
        guard showsToast else { return }
        NSSound(named: "Pop")?.play()
        CopyToast.show(title: "녹화가 복사되었습니다", detail: url.lastPathComponent, symbol: "video.fill")
    }

    func open(_ url: URL) {
        NSWorkspace.shared.open(url)
        onOpened?()
    }

    func reveal(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
        onOpened?()
    }

    /// 휴지통으로 보낸다(되돌릴 수 있게 바로 지우지 않는다)
    func trash(_ url: URL) {
        do {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
        } catch {
            CopyToast.show(title: "휴지통으로 보내지 못했습니다", detail: error.localizedDescription, duration: 2.4,
                           symbol: "exclamationmark.triangle")
        }
        reload()
    }
}

/// 썸네일 하나. 클릭 복사 · 더블클릭 열기 · 끌어서 다른 앱에 놓기 · 우클릭 메뉴.
final class ClipThumbView: NSView, NSDraggingSource {
    let url: URL
    weak var list: ClipListView?
    private(set) var image: NSImage?
    private var duration = ""
    private var downAt: CGPoint?
    private var hovering = false { didSet { needsDisplay = true } }

    init(url: URL) {
        self.url = url
        super.init(frame: .zero)
        toolTip = "\(url.lastPathComponent)\n클릭 복사 · 더블클릭 열기 · 끌어서 첨부"
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(url.lastPathComponent)
        Task { @MainActor [weak self] in
            let asset = AVURLAsset(url: url)
            let gen = AVAssetImageGenerator(asset: asset)
            gen.appliesPreferredTrackTransform = true
            gen.maximumSize = CGSize(width: 320, height: 320)
            let img = try? await gen.image(at: .zero).image
            let length = try? await asset.load(.duration)
            guard let self else { return }
            if let img { self.image = NSImage(cgImage: img, size: NSSize(width: img.width, height: img.height)) }
            if let length { self.duration = RecordGeometry.clock(CMTimeGetSeconds(length).rounded()) }
            self.needsDisplay = true
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func draw(_ dirtyRect: NSRect) {
        let box = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 5, yRadius: 5)
        NSColor(white: 0.18, alpha: 1).setFill()
        box.fill()
        NSGraphicsContext.saveGraphicsState()
        box.addClip()
        if let image {
            // 칸을 꽉 채우고 넘치는 쪽은 자른다
            let k = max(bounds.width / image.size.width, bounds.height / image.size.height)
            let s = CGSize(width: image.size.width * k, height: image.size.height * k)
            image.draw(in: CGRect(x: bounds.midX - s.width / 2, y: bounds.midY - s.height / 2, width: s.width, height: s.height))
        }
        if !duration.isEmpty {
            let t = NSAttributedString(string: duration, attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold), .foregroundColor: NSColor.white,
            ])
            let s = t.size()
            let pill = CGRect(x: bounds.maxX - s.width - 13, y: 5, width: s.width + 8, height: s.height + 2)
            NSColor(white: 0, alpha: 0.7).setFill()
            NSBezierPath(roundedRect: pill, xRadius: 3, yRadius: 3).fill()
            t.draw(at: CGPoint(x: pill.minX + 4, y: pill.minY + 1))
        }
        NSGraphicsContext.restoreGraphicsState()
        if hovering {
            NSColor(srgbRed: 0.2, green: 0.9, blue: 0.6, alpha: 1).setStroke()
            box.lineWidth = 2
            box.stroke()
        }
    }

    override func mouseDown(with event: NSEvent) { downAt = event.locationInWindow }

    override func mouseDragged(with event: NSEvent) {
        guard let d = downAt, hypot(event.locationInWindow.x - d.x, event.locationInWindow.y - d.y) > 4 else { return }
        downAt = nil
        let item = NSDraggingItem(pasteboardWriter: url as NSURL)
        item.setDraggingFrame(bounds, contents: image ?? NSWorkspace.shared.icon(forFile: url.path))
        beginDraggingSession(with: [item], event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        guard downAt != nil else { return }
        downAt = nil
        if event.clickCount >= 2 { list?.open(url) } else { list?.copy(url) }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let m = NSMenu()
        for (title, action) in [("복사", #selector(copyClip)), ("열기", #selector(openClip)), ("Finder에서 보기", #selector(revealClip)),
                                ("휴지통으로 보내기", #selector(trashClip))] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            m.addItem(item)
        }
        m.insertItem(.separator(), at: 3)
        return m
    }

    @objc private func copyClip() { list?.copy(url) }
    @objc private func openClip() { list?.open(url) }
    @objc private func revealClip() { list?.reveal(url) }
    @objc private func trashClip() { list?.trash(url) }

    // MARK: NSDraggingSource

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? .copy : []   // 옮기기가 아니라 복사: 바탕화면 원본이 사라지지 않게
    }
    func draggingSession(_ session: NSDraggingSession, willBeginAt screenPoint: NSPoint) { list?.onDragging?(true) }
    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        list?.onDragging?(false)
    }
}
