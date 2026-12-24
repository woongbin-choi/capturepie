import AppKit
import ImageIO
import SwiftUI

@MainActor
final class HistoryModel: ObservableObject {
    @Published private(set) var items: [CaptureRecord] = []
    @Published private(set) var selected = 0
    /// 고른 캡처의 원래 크기 그림
    @Published private(set) var picture: NSImage?
    private(set) var thumbs: [UUID: NSImage] = [:]
    let history: CaptureHistory

    init(history: CaptureHistory) {
        self.history = history
        items = history.items
        for r in items { thumbs[r.id] = Self.thumb(r) }
        select(0)
    }

    var current: CaptureRecord? { items.indices.contains(selected) ? items[selected] : nil }

    func select(_ i: Int) {
        guard items.indices.contains(i) else { return }
        selected = i
        picture = NSImage(data: items[i].png)
    }

    func clear() {
        history.clear()
        (items, thumbs, picture) = ([], [:], nil)
    }

    private static func thumb(_ r: CaptureRecord) -> NSImage? {
        guard let src = CGImageSourceCreateWithData(r.png as CFData, nil),
              let img = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 256,
              ] as CFDictionary) else { return nil }
        return NSImage(cgImage: img, size: .zero)
    }
}

enum HistoryAction { case copy, save, combine, clear, close }

struct HistoryFace: View {
    @ObservedObject var model: HistoryModel
    let act: (HistoryAction) -> Void

    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: ShapeKind.recent.symbol).foregroundStyle(Theme.accent)
                Text("최근 캡처").font(.system(size: 15, weight: .semibold))
                Text("앱을 끄면 사라집니다").font(.system(size: 12)).foregroundStyle(Theme.dim)
                Spacer()
                if !model.items.isEmpty {
                    Button("기록 지우기") { act(.clear) }.buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(Theme.dim)
                }
                Button { act(.close) } label: {
                    Image(systemName: "xmark").font(.system(size: 12, weight: .semibold)).frame(width: 26, height: 26)
                        .background(Circle().fill(.white.opacity(0.12))).contentShape(Circle())
                }
                .buttonStyle(.plain).accessibilityLabel("닫기")
            }
            preview
            if let r = model.current {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(r.detail).font(.system(size: 13, weight: .semibold))
                        Text(CaptureHistory.timeLabel(r.date)).font(.system(size: 12)).foregroundStyle(Theme.dim)
                    }
                    .lineLimit(1)
                    Spacer()
                    SoftButton("합치기 창에 넣기") { act(.combine) }.fixedSize()
                    SoftButton("바탕화면에 저장") { act(.save) }.fixedSize()
                    SoftButton("복사  ↩", primary: true) { act(.copy) }.fixedSize()
                }
                HStack(spacing: 8) {
                    ForEach(Array(model.items.enumerated()), id: \.element.id) { i, r in thumb(i, r) }
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(18)
        .frame(width: HistoryController.size.width, height: HistoryController.size.height)
        .background(RoundedRectangle(cornerRadius: 16).fill(Theme.base))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Theme.line, lineWidth: 1))
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
    }

    private var preview: some View {
        GeometryReader { g in
            ZStack {
                RoundedRectangle(cornerRadius: 10).fill(Theme.well)
                if let r = model.current, let p = model.picture {
                    let w = r.pixelSize.width / r.scale, h = r.pixelSize.height / r.scale
                    let box = CGSize(width: g.size.width - 20, height: g.size.height - 20)
                    if h > w * 2, h > box.height {
                        // 스크롤 캡처처럼 긴 그림은 줄여서 실처럼 보이지 않게 굴려 본다
                        let k = min(1, min(box.width, 520) / w)
                        ScrollView { Image(nsImage: p).resizable().interpolation(.high).frame(width: w * k, height: h * k).frame(maxWidth: .infinity) }
                            .padding(10)
                            .id(r.id)
                    } else {
                        let k = min(1, box.width / w, box.height / h)
                        Image(nsImage: p).resizable().interpolation(.high).frame(width: w * k, height: h * k)
                            .onTapGesture(count: 2) { act(.copy) }
                    }
                } else {
                    VStack(spacing: 6) {
                        Text("아직 캡처가 없습니다").font(.system(size: 15, weight: .semibold))
                        Text("캡처하면 최근 \(CaptureHistory.limit)장까지 여기에 모입니다").font(.system(size: 12)).foregroundStyle(Theme.dim)
                    }
                }
            }
        }
    }

    private func thumb(_ i: Int, _ r: CaptureRecord) -> some View {
        let on = model.selected == i
        return Button { model.select(i) } label: {
            ZStack {
                RoundedRectangle(cornerRadius: 8).fill(Theme.well)
                if let t = model.thumbs[r.id] {
                    Image(nsImage: t).resizable().scaledToFit().padding(4)
                }
            }
            .frame(width: 65, height: 52)
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(on ? Theme.accent : Theme.line, lineWidth: on ? 2 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(r.detail), \(CaptureHistory.timeLabel(r.date))")
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// 최근 캡처를 크게 보고 다시 복사하는 창. 쓰던 앱은 활성 상태로 두어 복사한 뒤 바로 붙여 넣을 수 있다.
@MainActor
final class HistoryController {
    static let size = CGSize(width: 760, height: 560)

    private(set) var window: OverlayWindow?
    let model: HistoryModel
    private var resign: NSObjectProtocol?
    var onAction: ((HistoryAction, CaptureRecord) -> Void)?
    var onClose: (() -> Void)?

    init(screen: NSScreen, history: CaptureHistory = .shared) {
        model = HistoryModel(history: history)
        let v = screen.visibleFrame
        let frame = CGRect(x: v.midX - Self.size.width / 2, y: v.midY - Self.size.height / 2, width: Self.size.width, height: Self.size.height).integral
        let win = OverlayWindow(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        win.setFrame(frame, display: false)
        win.becomesKeyOnlyIfNeeded = false
        win.hidesOnDeactivate = false
        win.level = .floating
        win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        win.isOpaque = false
        win.backgroundColor = .clear
        win.hasShadow = true
        win.animationBehavior = .none
        win.isReleasedWhenClosed = false
        let view = HistoryView(frame: CGRect(origin: .zero, size: frame.size))
        view.controller = self
        let host = NSHostingView(rootView: HistoryFace(model: model) { [weak self] in self?.act($0) })
        host.sizingOptions = []
        host.frame = view.bounds
        view.addSubview(host)
        win.contentView = view
        window = win
    }

    func show() {
        guard let window else { return }
        window.orderFrontRegardless()
        window.makeKey()
        window.makeFirstResponder(window.contentView)
        resign = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
    }

    func close() {
        guard let window else { return }
        self.window = nil
        if let resign { NotificationCenter.default.removeObserver(resign) }
        resign = nil
        window.orderOut(nil)
        onClose?()
    }

    func act(_ a: HistoryAction) {
        if a == .clear { model.clear(); return }
        guard a != .close else { close(); return }
        guard let r = model.current else { return }
        close()
        onAction?(a, r)
    }

    /// 처리한 키면 true
    func key(_ e: NSEvent) -> Bool {
        if e.modifierFlags.contains(.command) {
            guard let c = KeyCombo.asciiLabel(keyCode: e.keyCode) else { return false }
            switch c {
            case "C": act(.copy)
            case "S": act(.save)
            case "W": close()
            default: return false
            }
            return true
        }
        switch e.keyCode {
        case 53: close()
        case 36, 76: act(.copy)
        case 123: model.select(model.selected - 1)
        case 124: model.select(model.selected + 1)
        default: return false
        }
        return true
    }
}

final class HistoryView: NSView {
    weak var controller: HistoryController?
    override var acceptsFirstResponder: Bool { true }
    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        e.modifierFlags.contains(.command) && controller?.key(e) == true || super.performKeyEquivalent(with: e)
    }
    override func keyDown(with e: NSEvent) { if controller?.key(e) != true { super.keyDown(with: e) } }
}
