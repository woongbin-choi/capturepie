import AppKit
import SwiftUI

/// 원형 메뉴의 좌표 계산. 좌표는 전부 좌하단 원점.
enum WheelGeometry {
    static let ring: CGFloat = 400
    static let inner: CGFloat = 70
    /// 원판은 칸보다 조금 크다
    static let disc: CGFloat = ring + 20
    /// 이만큼 움직이기 전에는 고르지 않는다. 화면 가장자리에서는 원이 마우스에서 밀려나 처음부터 칸 위에 있을 수 있다.
    static let slack: CGFloat = 6
    /// 단축키를 누른 채 이만큼 움직이고 떼면 바로 고른 것으로 본다
    static let flick: CGFloat = 40

    /// 마우스를 가운데로 하되 화면 밖으로 나가지 않는 원의 중심
    static func center(mouse: CGPoint, in visible: CGRect) -> CGPoint {
        let r = visible.insetBy(dx: min(disc / 2 + 8, visible.width / 2), dy: min(disc / 2 + 8, visible.height / 2))
        return CGPoint(x: min(max(mouse.x, r.minX), r.maxX), y: min(max(mouse.y, r.minY), r.maxY))
    }

    /// 몇 번째 칸인지(순서는 RingSlice.angle 과 같다). 가운데와 outer 바깥은 nil.
    static func slot(at p: CGPoint, center c: CGPoint, count n: Int, inner: CGFloat = inner, outer: CGFloat = disc / 2) -> Int? {
        let dx = p.x - c.x, dy = p.y - c.y, d = hypot(dx, dy)
        guard d > inner, d <= outer else { return nil }
        let clockwise = atan2(dx, dy)   // 위쪽이 0, 시계 방향이 +
        let first = CGFloat(RingSlice.angle(0, of: n)) + .pi / 2   // 첫 칸의 방향을 위쪽 기준으로
        let i = Int(((clockwise - first) / (2 * .pi / CGFloat(n))).rounded())
        return (i + n) % n
    }
}

@MainActor
final class WheelModel: ObservableObject {
    @Published var hover: ShapeKind?
    let hotkeys = Settings.shared.hotkeys
    let slots = Array(Settings.shared.wheelSlots.prefix(Settings.shared.wheelCount))
}

struct WheelFace: View {
    @ObservedObject var model: WheelModel
    let pick: (ShapeKind) -> Void

    var body: some View {
        ZStack {
            Circle().fill(Theme.base.opacity(0.94))
            Circle().stroke(Theme.line, lineWidth: 1)
            ForEach(model.slots.indices, id: \.self) { i in
                let k = model.slots[i]
                SliceFace(mid: RingSlice.angle(i, of: model.slots.count), half: .pi / Double(model.slots.count), kind: k, combo: k.flatMap { model.hotkeys[$0] },
                          on: k != nil && model.hover == k, ring: WheelGeometry.ring, inner: WheelGeometry.inner)
                    .frame(width: WheelGeometry.ring, height: WheelGeometry.ring)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(k?.menuTitle ?? "빈 칸")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { if let k { pick(k) } }
            }
            VStack(spacing: 4) {
                Image(nsImage: Logo.image(size: 28)).foregroundStyle(Theme.accent)
                Text("CapturePie").font(.system(size: 15, weight: .semibold))
                Text("ESC 취소").font(.system(size: 11)).foregroundStyle(Theme.dim)
            }
            .frame(width: WheelGeometry.inner * 2 - 8, height: WheelGeometry.inner * 2 - 8)
            .background(Circle().fill(Theme.well))
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
    }
}

/// 단축키로 마우스 자리에 뜨는 원형 메뉴.
/// 눌렀다 떼면 떠 있고 클릭으로 고른다. 누른 채 움직였다가 떼면 그 방향의 기능을 바로 고른다.
@MainActor
final class WheelController {
    private(set) var window: OverlayWindow?
    let model = WheelModel()
    let center: CGPoint      // 화면 전체 좌표
    private let start: CGPoint
    private var moved = false
    private var resign: NSObjectProtocol?
    var onPick: ((ShapeKind) -> Void)?
    var onClose: (() -> Void)?

    init(mouse: CGPoint, screen: NSScreen) {
        start = mouse
        center = WheelGeometry.center(mouse: mouse, in: screen.visibleFrame)
        // 바깥을 눌러 취소할 수 있게 화면 전체를 덮는다
        let win = OverlayWindow(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        win.setFrame(screen.frame, display: false)
        win.becomesKeyOnlyIfNeeded = false
        win.hidesOnDeactivate = false
        win.level = .screenSaver
        win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        win.isOpaque = false
        win.backgroundColor = NSColor(white: 0, alpha: 0.2)
        win.hasShadow = false
        win.animationBehavior = .none
        win.acceptsMouseMovedEvents = true
        win.isReleasedWhenClosed = false
        let view = WheelView(frame: NSRect(origin: .zero, size: screen.frame.size))
        view.controller = self
        let host = NSHostingView(rootView: WheelFace(model: model) { [weak self] in self?.pick($0) })
        host.sizingOptions = []
        let d = WheelGeometry.disc
        host.frame = NSRect(x: center.x - screen.frame.minX - d / 2, y: center.y - screen.frame.minY - d / 2, width: d, height: d)
        view.addSubview(host)
        win.contentView = view
        window = win
    }

    func show() {
        guard let window else { return }
        window.orderFrontRegardless()
        window.makeKey()   // 쓰던 앱은 활성 상태로 둔 채 ESC·숫자를 받는다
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

    func pick(_ k: ShapeKind) {
        guard window != nil else { return }
        close()
        onPick?(k)
    }

    func mouseMoved(to p: CGPoint) {
        if !moved { moved = hypot(p.x - start.x, p.y - start.y) > WheelGeometry.slack }
        let k = moved ? slot(at: p).flatMap { model.slots[$0] } : nil
        if model.hover != k { model.hover = k }
    }

    private func slot(at p: CGPoint, anyDistance: Bool = false) -> Int? {
        WheelGeometry.slot(at: p, center: center, count: model.slots.count, outer: anyDistance ? .infinity : WheelGeometry.disc / 2)
    }

    /// 빈 칸을 누르면 아무 일도 하지 않고, 가운데나 바깥을 누르면 닫는다.
    func clicked(at p: CGPoint) {
        guard let i = slot(at: p) else { close(); return }
        if let k = model.slots[i] { pick(k) }
    }

    /// 단축키를 뗐을 때. 제자리에서 뗐으면 떠 있는 채로 둔다.
    func hotkeyReleased(at p: CGPoint) {
        guard hypot(p.x - start.x, p.y - start.y) > WheelGeometry.flick,
              let k = slot(at: p, anyDistance: true).flatMap({ model.slots[$0] }) else { return }
        pick(k)
    }

    /// 처리한 키면 true
    func key(_ event: NSEvent) -> Bool {
        if event.keyCode == 53 { close(); return true }
        guard let label = KeyCombo.asciiLabel(keyCode: event.keyCode), let d = Int(label), let k = ShapeKind.fromDigit(d == 0 ? 10 : d), model.slots.contains(k) else { return false }
        pick(k)
        return true
    }
}

/// 마우스와 키를 모두 직접 받는다. 그림(SwiftUI)은 보여 주기만 한다.
final class WheelView: NSView {
    weak var controller: WheelController?
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { self }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: self))
    }

    private func point(_ e: NSEvent) -> CGPoint { window?.convertPoint(toScreen: e.locationInWindow) ?? NSEvent.mouseLocation }
    override func mouseMoved(with e: NSEvent) { controller?.mouseMoved(to: point(e)) }
    override func mouseDragged(with e: NSEvent) { controller?.mouseMoved(to: point(e)) }
    override func mouseDown(with e: NSEvent) {}
    // 누를 때 고르면 이어서 뜨는 캡처 화면이 버튼 떼기를 받으므로 뗄 때 고른다
    override func mouseUp(with e: NSEvent) { controller?.clicked(at: point(e)) }
    override func rightMouseUp(with e: NSEvent) { controller?.close() }
    override func keyDown(with e: NSEvent) { if controller?.key(e) != true { super.keyDown(with: e) } }
}
