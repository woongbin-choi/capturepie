import AppKit

/// CapturePie 그림: 한 조각 빠진 파이를 올가미 고리와 가위가 잘라내는 모양.
/// 메뉴바·설정 창·앱 아이콘이 모두 이 그림 하나를 쓴다.
enum Logo {
    /// 그림이 차지하는 자리 (아래 좌표의 단위, 위가 0)
    private static let frame = CGRect(x: 226, y: 254, width: 592, height: 552)

    /// rect 안에 비율을 지켜 가운데에 그린다. 위가 큰 y 인 보통 좌표계 기준.
    static func draw(in ctx: CGContext, rect: CGRect, color: CGColor) {
        let k = min(rect.width / frame.width, rect.height / frame.height)
        ctx.saveGState()
        ctx.translateBy(x: rect.midX - frame.midX * k, y: rect.midY + frame.midY * k)
        ctx.scaleBy(x: k, y: -k)
        ctx.setStrokeColor(color)
        ctx.setFillColor(color)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }

        // 파이
        ctx.setLineWidth(42)
        ctx.move(to: p(586, 302))
        ctx.addCurve(to: p(251, 487), control1: p(420, 255), control2: p(251, 350))
        ctx.addCurve(to: p(470, 642), control1: p(251, 590), control2: p(345, 645))
        ctx.addCurve(to: p(690, 382), control1: p(655, 640), control2: p(760, 510))
        ctx.addLine(to: p(486, 452))
        ctx.closePath()
        ctx.strokePath()

        // 올가미 고리에서 가위 날까지 이어지는 줄
        ctx.setLineWidth(38)
        ctx.move(to: p(478, 642))
        ctx.addCurve(to: p(535, 532), control1: p(415, 610), control2: p(445, 532))
        ctx.addCurve(to: p(652, 678), control1: p(610, 532), control2: p(632, 610))
        ctx.strokePath()

        // 가위 손잡이
        ctx.setLineWidth(32)
        ctx.strokeEllipse(in: CGRect(x: 533, y: 690, width: 84, height: 80))
        ctx.move(to: p(604, 700))
        ctx.addLine(to: p(655, 682))
        ctx.strokePath()

        // 가위 날
        ctx.setLineWidth(8)
        ctx.move(to: p(640, 668))
        ctx.addLine(to: p(764, 648))
        ctx.addQuadCurve(to: p(810, 674), control: p(796, 648))
        ctx.addLine(to: p(662, 698))
        ctx.closePath()
        ctx.move(to: p(676, 666))
        ctx.addLine(to: p(772, 782))
        ctx.addQuadCurve(to: p(718, 770), control: p(738, 792))
        ctx.addLine(to: p(640, 682))
        ctx.closePath()
        ctx.drawPath(using: .fillStroke)
        ctx.restoreGState()
    }

    /// 글자색을 따라가는 그림. 메뉴바와 창 안에서 쓴다.
    static func image(size: CGFloat) -> NSImage {
        let img = NSImage(size: NSSize(width: size, height: size), flipped: false) { r in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            draw(in: ctx, rect: r, color: .black)
            return true
        }
        img.isTemplate = true
        img.accessibilityDescription = "CapturePie"
        return img
    }

    /// Finder·권한 창에 보이는 앱 아이콘. macOS 아이콘 규격(1024 안에 824 둥근 네모)대로 여백을 둔다.
    static func appIcon(pixels n: Int) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let fill = CGGradient(colorSpace: space, colorComponents: [0.36, 0.45, 0.66, 1, 0.20, 0.27, 0.46, 1], locations: [0, 1], count: 2) else { return nil }
        ctx.scaleBy(x: CGFloat(n) / 1024, y: CGFloat(n) / 1024)
        let box = CGRect(x: 100, y: 100, width: 824, height: 824)
        ctx.saveGState()
        ctx.addPath(CGPath(roundedRect: box, cornerWidth: 185, cornerHeight: 185, transform: nil))
        ctx.clip()
        ctx.drawLinearGradient(fill, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
        ctx.restoreGState()
        // 가위가 오른쪽 아래로 뻗어 있어, 무게가 가운데로 오게 조금 왼쪽 위로 올린다
        draw(in: ctx, rect: box.insetBy(dx: 118, dy: 118).offsetBy(dx: 8, dy: -4), color: CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        return ctx.makeImage()
    }

    /// `--app-icon 폴더.iconset`: iconutil 이 읽는 크기별 PNG 를 만든다
    static func writeIconSet(to dir: URL) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for pt in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                guard let img = appIcon(pixels: pt * scale),
                      let png = NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
                try png.write(to: dir.appendingPathComponent("icon_\(pt)x\(pt)\(scale == 2 ? "@2x" : "").png"))
            }
        }
    }
}
