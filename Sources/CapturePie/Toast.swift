import AppKit

/// 화면 아래에서 통통 튀며 올라왔다 사라지는 "복사되었습니다" 알림. 검은 둥근 배경 + 초록 체크.
enum CopyToast {
    private static var panel: NSPanel?
    private static var timer: Timer?
    private static var hideWork: DispatchWorkItem?

    /// 화면(Dock 제외) 아래쪽에서 얼마나 띄울지
    static let bottomMargin: CGFloat = 56
    /// 올라오기 시작하는 거리
    static let riseDistance: CGFloat = 44
    /// 올라오는 시간
    static let riseDuration: TimeInterval = 0.6

    /// 0→1 로 가되 목표를 살짝 넘었다가 돌아오는 감쇠 스프링(튕기는 느낌). t 는 초.
    /// 최대 약 13% 넘어갔다가 0.6초쯤 거의 1 에 멈춘다.
    static func bounce(_ t: TimeInterval) -> CGFloat {
        if t <= 0 { return 0 }
        if t >= riseDuration { return 1 }
        return CGFloat(1 - exp(-7 * t) * cos(11 * t))
    }

    /// 알림이 최종적으로 멈출 위치(화면 아래 가운데)
    static func restingOrigin(size: NSSize, in visible: NSRect) -> NSPoint {
        NSPoint(x: visible.midX - size.width / 2, y: visible.minY + bottomMargin)
    }

    /// 마우스가 있는 화면 아래에 띄운다. 테스트에서 확인할 수 있게 만든 패널을 돌려준다.
    @discardableResult
    static func show(title: String = "복사되었습니다", detail: String?, on screen: NSScreen? = nil,
                     duration: TimeInterval = 1.6, symbol: String? = nil) -> NSPanel {
        timer?.invalidate()
        hideWork?.cancel()
        panel?.orderOut(nil)

        let content = ToastView(title: title, detail: detail, symbol: symbol)
        let size = content.fittingSize
        let p = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.level = .screenSaver
        p.ignoresMouseEvents = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        p.contentView = content

        let target = screen ?? NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main
        let visible = target?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let rest = restingOrigin(size: size, in: visible)
        let startY = rest.y - riseDistance
        p.setFrameOrigin(NSPoint(x: rest.x, y: startY))
        p.alphaValue = 0
        p.orderFrontRegardless()
        panel = p

        // 올라오기: 60fps 로 스프링 위치 계산
        let began = CACurrentMediaTime()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { tm in
            let t = CACurrentMediaTime() - began
            p.setFrameOrigin(NSPoint(x: rest.x, y: startY + riseDistance * bounce(t)))
            p.alphaValue = min(1, CGFloat(t / 0.15))
            if t >= riseDuration { tm.invalidate() }
        }

        // 사라지기: 살짝 내려가며 흐려짐
        let work = DispatchWorkItem { [weak p] in
            guard let p else { return }
            var f = p.frame
            f.origin.y -= 16
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.25
                ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
                p.animator().setFrame(f, display: true)
                p.animator().alphaValue = 0
            }, completionHandler: { p.orderOut(nil) })
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
        return p
    }
}

final class ToastView: NSView {
    let titleLabel: NSTextField
    let detailLabel: NSTextField?

    init(title: String, detail: String?, symbol: String? = nil) {
        titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = .systemFont(ofSize: 14, weight: .bold)
        titleLabel.textColor = .white
        if let detail {
            let l = NSTextField(labelWithString: detail)
            l.font = .systemFont(ofSize: 11.5, weight: .medium)
            l.textColor = NSColor(white: 1, alpha: 0.65)
            l.lineBreakMode = .byTruncatingMiddle
            detailLabel = l
        } else {
            detailLabel = nil
        }
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor(white: 0.08, alpha: 0.92).cgColor
        layer?.borderColor = NSColor(white: 1, alpha: 0.14).cgColor
        layer?.borderWidth = 1

        let check = CheckBadge()
        check.symbol = symbol
        let texts = NSStackView(views: [titleLabel] + (detailLabel.map { [$0] } ?? []))
        texts.orientation = .vertical
        texts.alignment = .leading
        texts.spacing = 1
        let row = NSStackView(views: [check, texts])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 10
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -22),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
            widthAnchor.constraint(greaterThanOrEqualToConstant: 190),
            widthAnchor.constraint(lessThanOrEqualToConstant: 460),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        layer?.cornerRadius = bounds.height / 2   // 양 끝이 둥근 알약 모양
    }
}

/// 초록 원 안의 흰 체크. symbol 을 주면 파란 원 안에 그 SF Symbol 을 그린다(업데이트 알림 등).
final class CheckBadge: NSView {
    var symbol: String?
    override var intrinsicContentSize: NSSize { NSSize(width: 30, height: 30) }

    override func draw(_ dirtyRect: NSRect) {
        if let symbol, let img = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .bold)) {
            NSColor(srgbRed: 0.18, green: 0.48, blue: 1, alpha: 1).setFill()
            NSBezierPath(ovalIn: bounds).fill()
            let tinted = NSImage(size: img.size, flipped: false) { r in
                img.draw(in: r)
                NSColor.white.set()
                r.fill(using: .sourceAtop)
                return true
            }
            tinted.draw(in: NSRect(x: bounds.midX - img.size.width / 2, y: bounds.midY - img.size.height / 2,
                                   width: img.size.width, height: img.size.height))
            return
        }
        NSColor(srgbRed: 0.20, green: 0.78, blue: 0.35, alpha: 1).setFill()
        NSBezierPath(ovalIn: bounds).fill()
        let c = NSBezierPath()
        c.move(to: NSPoint(x: bounds.width * 0.29, y: bounds.height * 0.52))
        c.line(to: NSPoint(x: bounds.width * 0.44, y: bounds.height * 0.36))
        c.line(to: NSPoint(x: bounds.width * 0.72, y: bounds.height * 0.66))
        c.lineWidth = 2.8
        c.lineCapStyle = .round
        c.lineJoinStyle = .round
        NSColor.white.setStroke()
        c.stroke()
    }
}
