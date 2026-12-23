import AppKit

/// 캡처 결과에 얹는 워터마크. 캡처 화면의 미리보기, 결과 이미지, 설정 창이 모두 같은 draw 로 그린다.
struct Watermark {
    enum Kind: String, CaseIterable {
        case text, logo
        var title: String { self == .text ? "글자" : "로고" }
    }

    enum Spot: String, CaseIterable {
        case topLeft, topRight, bottomLeft, bottomRight, center, tile

        var title: String {
            switch self {
            case .topLeft: return "왼쪽 위"
            case .topRight: return "오른쪽 위"
            case .bottomLeft: return "왼쪽 아래"
            case .bottomRight: return "오른쪽 아래"
            case .center: return "가운데"
            case .tile: return "전체 반복"
            }
        }

        /// 놓을 쪽(-1 왼쪽·아래, 0 가운데, 1 오른쪽·위)
        fileprivate var side: CGPoint {
            switch self {
            case .topLeft: return CGPoint(x: -1, y: 1)
            case .topRight: return CGPoint(x: 1, y: 1)
            case .bottomLeft: return CGPoint(x: -1, y: -1)
            case .bottomRight: return CGPoint(x: 1, y: -1)
            case .center, .tile: return .zero
            }
        }
    }

    static let sizeRange: ClosedRange<Double> = 10...48
    static let opacityRange: ClosedRange<Double> = 0.1...1
    static let gapRange: ClosedRange<Double> = 20...160
    static let colors = ["FFFFFF", "000000", "8E8E93", "FF2626"]
    static let dateToken = "{날짜}", timeToken = "{시각}"
    /// 전체 반복의 기울기(오른쪽 위로 올라간다)
    static let tilt: CGFloat = 24 * .pi / 180

    /// 캡처마다 넣을지
    var auto = false
    var kind = Kind.text
    var text = ""
    var logo: CGImage?
    var spot = Spot.bottomRight
    var size = 16.0
    var opacity = 0.3
    var colorHex = "FFFFFF"
    var gap = 60.0

    /// 넣을 글자나 로고가 있는지
    var hasContent: Bool { kind == .text ? !text.trimmingCharacters(in: .whitespaces).isEmpty : logo != nil }
    /// 캡처에 넣을 수 있는 상태인지
    var active: Bool { auto && hasContent }

    /// 날짜와 시각 자리를 채운 글자
    func filled(at date: Date) -> String {
        func format(_ f: String) -> String {
            let d = DateFormatter()
            d.locale = Locale(identifier: "en_US_POSIX")
            d.dateFormat = f
            return d.string(from: date)
        }
        return text.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: Self.dateToken, with: format("yyyy-MM-dd"))
            .replacingOccurrences(of: Self.timeToken, with: format("HH:mm"))
    }

    // MARK: 그리기

    /// 워터마크 한 개(불투명)와 그 크기(point). 진하기는 놓을 때 준다.
    private func mark(scale: CGFloat, date: Date) -> (image: CGImage, size: CGSize)? {
        guard hasContent else { return nil }
        if kind == .logo {
            guard let logo else { return nil }
            let h = CGFloat(size) * 2.5
            return (logo, CGSize(width: h * CGFloat(logo.width) / CGFloat(logo.height), height: h))
        }
        let string = filled(at: date), color = Settings.color(hex: colorHex)
        // 밝은 화면의 흰 글자, 어두운 화면의 검은 글자도 보이게 반대 밝기로 얇게 두른다
        let edge = NSColor(white: Annotations.isLight(color) ? 0 : 1, alpha: 0.6)
        let font = NSFont.systemFont(ofSize: CGFloat(size), weight: .semibold)
        let fill = NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: NSColor(cgColor: color) ?? .white])
        let line = NSAttributedString(string: string, attributes: [.font: font, .strokeWidth: 12, .strokeColor: edge])
        let pad = ceil(CGFloat(size) * 0.1), s = fill.size()
        let box = CGSize(width: ceil(s.width) + pad * 2, height: ceil(s.height) + pad * 2)
        guard let ctx = CGContext(data: nil, width: Int(ceil(box.width * scale)), height: Int(ceil(box.height * scale)), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.scaleBy(x: scale, y: scale)
        ctx.setLineJoin(.round)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        line.draw(at: CGPoint(x: pad, y: pad))
        fill.draw(at: CGPoint(x: pad, y: pad))
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage().map { ($0, box) }
    }

    /// 한 개를 놓을 자리. 작은 캡처에서는 줄이고, 원·자유형이면 모양 안에 다 들어올 때까지 가운데로 당긴다.
    func frame(for mark: CGSize, in area: CGRect, shape: CGPath?) -> CGRect {
        let margin = min(12, min(area.width, area.height) * 0.06)
        let room = area.insetBy(dx: margin, dy: margin)
        let fit = min(1, room.width / mark.width, room.height / mark.height)
        func rect(_ k: CGFloat, _ pull: CGFloat) -> CGRect {
            let s = CGSize(width: mark.width * fit * k, height: mark.height * fit * k)
            let c = CGPoint(x: area.midX + spot.side.x * (room.width - s.width) / 2 * (1 - pull),
                            y: area.midY + spot.side.y * (room.height - s.height) / 2 * (1 - pull))
            return CGRect(x: c.x - s.width / 2, y: c.y - s.height / 2, width: s.width, height: s.height)
        }
        guard let shape else { return rect(1, 0) }
        for k in [1, 0.75, 0.5] as [CGFloat] {
            for step in 0...20 {
                let r = rect(k, CGFloat(step) / 20)
                let corners = [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.maxX, y: r.maxY)]
                if corners.allSatisfy({ shape.contains($0) }) { return r }
            }
        }
        return rect(1, 1)
    }

    /// 전체 반복의 가운데 점들. 벽돌처럼 한 줄 걸러 반 칸씩 어긋난다.
    func tileCenters(for mark: CGSize, in area: CGRect) -> [CGPoint] {
        let stepX = max(mark.width + CGFloat(gap), 30), stepY = max(mark.height + CGFloat(gap), 24)
        let reach = hypot(area.width, area.height) / 2, near = area.insetBy(dx: -mark.width, dy: -mark.width)
        let rows = Int(ceil(reach / stepY)) + 1, cols = Int(ceil(reach / stepX)) + 1
        var out: [CGPoint] = []
        for r in -rows...rows {
            for c in -cols...cols {
                let x = (CGFloat(c) + (r % 2 == 0 ? 0 : 0.5)) * stepX, y = CGFloat(r) * stepY
                let p = CGPoint(x: area.midX + x * cos(Self.tilt) - y * sin(Self.tilt), y: area.midY + x * sin(Self.tilt) + y * cos(Self.tilt))
                if near.contains(p) { out.append(p) }
            }
        }
        return out
    }

    /// area(point, 좌하단 원점) 안에 그린다. shape 를 주면 그 모양 안에만 보인다. scale 은 화면 배율.
    func draw(in ctx: CGContext, area: CGRect, shape: CGPath? = nil, scale: CGFloat, date: Date = Date()) {
        guard area.width >= 1, area.height >= 1, let mark = mark(scale: scale, date: date) else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }
        if let shape { ctx.addPath(shape); ctx.clip() } else { ctx.clip(to: area) }
        ctx.setAlpha(CGFloat(opacity))
        ctx.interpolationQuality = .high
        guard spot == .tile else {
            ctx.draw(mark.image, in: frame(for: mark.size, in: area, shape: shape))
            return
        }
        for p in tileCenters(for: mark.size, in: area) {
            ctx.saveGState()
            ctx.translateBy(x: p.x, y: p.y)
            ctx.rotate(by: Self.tilt)
            ctx.draw(mark.image, in: CGRect(x: -mark.size.width / 2, y: -mark.size.height / 2, width: mark.size.width, height: mark.size.height))
            ctx.restoreGState()
        }
    }

    /// 이미 만든 그림 전체에 얹는다(전체 화면, 스크롤 캡처). 꺼져 있으면 받은 그림을 그대로 돌려준다.
    func stamped(_ image: CGImage, scale: CGFloat, date: Date = Date()) -> CGImage {
        guard active else { return image }
        func context(_ space: CGColorSpace?) -> CGContext? {
            space.flatMap { CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0, space: $0,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) }
        }
        // 화면의 색공간을 그대로 써야 워터마크를 켰다고 색이 달라지지 않는다
        let own = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil }
        guard let ctx = context(own) ?? context(CGColorSpace(name: CGColorSpace.sRGB)) else { return image }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        ctx.scaleBy(x: scale, y: scale)
        draw(in: ctx, area: CGRect(x: 0, y: 0, width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale), scale: scale, date: date)
        return ctx.makeImage() ?? image
    }

    // MARK: 로고

    /// 설정에 넣어 둘 로고. 원본을 옮기거나 지워도 남도록 긴 쪽 800px 이하 PNG 로 줄여 둔다. 그림이 아니면 nil.
    static func logoData(from url: URL) -> Data? {
        guard let img = NSImage(contentsOf: url), img.size.width > 0, img.size.height > 0 else { return nil }
        // SVG·PDF 는 픽셀이 없으니 늘 800 으로 뜬다
        let pixels = img.representations.compactMap { ($0 as? NSBitmapImageRep).map { max($0.pixelsWide, $0.pixelsHigh) } }.max()
        let k = CGFloat(min(pixels ?? 800, 800)) / max(img.size.width, img.size.height)
        let w = max(1, Int((img.size.width * k).rounded())), h = max(1, Int((img.size.height * k).rounded()))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.current?.imageInterpolation = .high
        img.draw(in: CGRect(x: 0, y: 0, width: w, height: h))
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage().flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
    }
}
