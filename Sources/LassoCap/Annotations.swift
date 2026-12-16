import AppKit
import Carbon.HIToolbox

/// 영역을 잡은 뒤 쓰는 강조 도구. 키는 글자가 아니라 키 위치(V Q W E R T)라 한글 입력 상태에서도 같다.
/// move(손)는 그리는 도구가 아니라 이미 그린 강조를 골라 옮기는 도구다.
enum AnnotationTool: String, CaseIterable {
    case move, pen, box, arrow, text, mosaic, number

    var title: String {
        switch self {
        case .move: return "이동"
        case .pen: return "펜"
        case .box: return "네모"
        case .arrow: return "화살표"
        case .text: return "글자"
        case .mosaic: return "모자이크"
        case .number: return "번호"
        }
    }

    var symbol: String {
        switch self {
        case .move: return "hand.raised"
        case .pen: return "scribble"
        case .box: return "rectangle"
        case .arrow: return "arrow.up.right"
        case .text: return "textformat"
        case .mosaic: return "checkerboard.rectangle"
        case .number: return "1.circle"
        }
    }

    var keyLabel: String {
        switch self {
        case .move: return "V"
        case .pen: return "Q"
        case .box: return "W"
        case .arrow: return "E"
        case .text: return "R"
        case .mosaic: return "T"
        case .number: return "Y"
        }
    }

    var keyCode: UInt16 {
        switch self {
        case .move: return UInt16(kVK_ANSI_V)
        case .pen: return UInt16(kVK_ANSI_Q)
        case .box: return UInt16(kVK_ANSI_W)
        case .arrow: return UInt16(kVK_ANSI_E)
        case .text: return UInt16(kVK_ANSI_R)
        case .mosaic: return UInt16(kVK_ANSI_T)
        case .number: return UInt16(kVK_ANSI_Y)
        }
    }

    static func from(keyCode: UInt16) -> AnnotationTool? { allCases.first { $0.keyCode == keyCode } }
}

/// 화살표 모양
enum ArrowStyle: String, CaseIterable {
    case filled, open, double

    var title: String {
        switch self {
        case .filled: return "채운 화살표"
        case .open: return "선 화살표"
        case .double: return "양쪽"
        }
    }
}

/// 펜·네모·화살표 선 굵기
enum LineWeight: String, CaseIterable {
    case thin, normal, bold

    var title: String {
        switch self {
        case .thin: return "얇게"
        case .normal: return "보통"
        case .bold: return "굵게"
        }
    }

    var points: CGFloat {
        switch self {
        case .thin: return 2.5
        case .normal: return 4
        case .bold: return 7
        }
    }
}

/// 강조 하나(펜 획·네모·화살표·글자·모자이크·번호). 좌표는 화면 point(좌하단 원점).
struct Stroke {
    var tool: AnnotationTool = .pen
    /// 펜·네모·화살표 몸통 선
    var path: CGPath
    var width: CGFloat
    var color: CGColor
    /// 화살표 머리(채움)
    var head: CGPath? = nil
    /// 글자, 번호 스탬프의 숫자
    var text: String? = nil
    var origin: CGPoint = .zero
    var fontSize: CGFloat = Annotations.fontSize
    /// 모자이크: 작게 줄인 화면 조각을 rect 에 확대해서(보간 없이) 그린다
    var mosaic: CGImage? = nil
    var rect: CGRect = .zero
}

extension Stroke {
    /// 손 도구로 잡을 수 있는 자리인지. 선은 굵기보다 넉넉하게, 글자·모자이크는 사각형 안.
    func hit(_ p: CGPoint) -> Bool {
        switch tool {
        case .text, .mosaic, .number:
            return rect.insetBy(dx: -4, dy: -4).contains(p)
        default:
            let wide = path.copy(strokingWithWidth: width + 12, lineCap: .round, lineJoin: .round, miterLimit: 10)
            return wide.contains(p) || (head?.contains(p) ?? false)
        }
    }

    /// 옮긴 사본. 모자이크는 그림을 따로 다시 만들어야 하므로 위치만 옮긴다.
    func moved(by d: CGVector) -> Stroke {
        var s = self
        var t = CGAffineTransform(translationX: d.dx, y: d.dy)
        s.path = path.copy(using: &t) ?? path
        if let h = head { s.head = h.copy(using: &t) }
        s.origin = CGPoint(x: origin.x + d.dx, y: origin.y + d.dy)
        s.rect = rect.offsetBy(dx: d.dx, dy: d.dy)
        return s
    }

    /// 선택 표시용 테두리
    var bounds: CGRect {
        switch tool {
        case .text, .mosaic, .number: return rect
        default: return path.boundingBoxOfPath.union(head?.boundingBoxOfPath ?? .null).insetBy(dx: -width / 2, dy: -width / 2)
        }
    }
}

enum Annotations {
    static let fontSize: CGFloat = 20
    static func box(_ a: CGPoint, _ b: CGPoint, square: Bool, width: CGFloat, color: CGColor) -> Stroke {
        let r = dragRect(a, b, square: square)
        return Stroke(tool: .box, path: CGPath(roundedRect: r, cornerWidth: 3, cornerHeight: 3, transform: nil),
                      width: width, color: color, rect: r)
    }

    /// filled·double 은 몸통을 머리 밑까지만 긋고 머리를 채운 삼각형으로, open 은 머리도 선으로 긋는다.
    static func arrow(_ a: CGPoint, _ b: CGPoint, width: CGFloat, color: CGColor, style: ArrowStyle = .filled) -> Stroke {
        let len = hypot(b.x - a.x, b.y - a.y)
        let headLen = min(max(width * 4.5, 14), len * (style == .double ? 0.45 : 0.6))
        let headHalf = headLen * 0.55
        let ux = len > 0 ? (b.x - a.x) / len : 1, uy = len > 0 ? (b.y - a.y) / len : 0
        /// 끝점 tip 에서 d 방향(몸통 쪽은 -d)으로 뾰족한 머리의 양 날개
        func wings(_ tip: CGPoint, _ d: CGFloat) -> (CGPoint, CGPoint) {
            let base = CGPoint(x: tip.x - d * ux * headLen, y: tip.y - d * uy * headLen)
            return (CGPoint(x: base.x - uy * headHalf, y: base.y + ux * headHalf),
                    CGPoint(x: base.x + uy * headHalf, y: base.y - ux * headHalf))
        }
        let shaft = CGMutablePath()
        var head: CGMutablePath?
        if style == .open {
            shaft.move(to: a)
            shaft.addLine(to: b)
            let w = wings(b, 1)
            shaft.move(to: w.0)
            shaft.addLine(to: b)
            shaft.addLine(to: w.1)
        } else {
            let inset = headLen * 0.6
            shaft.move(to: style == .double ? CGPoint(x: a.x + ux * inset, y: a.y + uy * inset) : a)
            shaft.addLine(to: CGPoint(x: b.x - ux * inset, y: b.y - uy * inset))
            let h = CGMutablePath()
            for (tip, d) in style == .double ? [(b, CGFloat(1)), (a, CGFloat(-1))] : [(b, CGFloat(1))] {
                let w = wings(tip, d)
                h.addLines(between: [tip, w.0, w.1])
                h.closeSubpath()
            }
            head = h
        }
        return Stroke(tool: .arrow, path: shaft, width: width, color: color, head: head,
                      rect: CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y)))
    }

    /// 번호 스탬프 지름(point)
    static let numberDiameter: CGFloat = 28

    /// center 에 n 이 적힌 동그라미. 두 자리 이상이면 가로로 늘린다.
    static func number(_ n: Int, at center: CGPoint, color: CGColor) -> Stroke {
        let s = "\(n)"
        let d = numberDiameter
        let w = max(d, NSAttributedString(string: s, attributes: [.font: numberFont]).size().width + 14)
        let r = CGRect(x: center.x - w / 2, y: center.y - d / 2, width: w, height: d)
        return Stroke(tool: .number, path: CGPath(roundedRect: r, cornerWidth: d / 2, cornerHeight: d / 2, transform: nil),
                      width: 0, color: color, text: s, origin: center, rect: r)
    }

    /// 다음에 찍을 번호: 지금 있는 번호 중 가장 큰 것 + 1 (되돌리거나 지우면 그만큼 다시 줄어든다)
    static func nextNumber(in strokes: [Stroke]) -> Int {
        (strokes.filter { $0.tool == .number }.compactMap { $0.text.flatMap(Int.init) }.max() ?? 0) + 1
    }

    static var numberFont: NSFont { .systemFont(ofSize: 15, weight: .heavy) }

    /// 밝은 색 동그라미엔 검은 글자, 어두운 색엔 흰 글자
    static func isLight(_ color: CGColor) -> Bool {
        let c = NSColor(cgColor: color)?.usingColorSpace(.sRGB) ?? .red
        return 0.299 * c.redComponent + 0.587 * c.greenComponent + 0.114 * c.blueComponent > 0.6
    }

    static func font(_ size: CGFloat) -> NSFont { .systemFont(ofSize: size, weight: .bold) }

    /// 어떤 배경에서도 읽히도록 반대 밝기의 그림자를 두른다
    static func textAttributes(color: CGColor, size: CGFloat) -> [NSAttributedString.Key: Any] {
        let c = NSColor(cgColor: color)?.usingColorSpace(.sRGB) ?? .red
        let light = 0.299 * c.redComponent + 0.587 * c.greenComponent + 0.114 * c.blueComponent > 0.6
        let halo = NSShadow()
        halo.shadowBlurRadius = 3
        halo.shadowOffset = .zero
        halo.shadowColor = light ? NSColor(white: 0, alpha: 0.9) : NSColor(white: 1, alpha: 0.95)
        return [.font: font(size), .foregroundColor: c, .shadow: halo]
    }

    static func text(_ s: String, at origin: CGPoint, color: CGColor, size: CGFloat = fontSize) -> Stroke {
        let attr = NSAttributedString(string: s, attributes: textAttributes(color: color, size: size))
        let r = CGRect(origin: origin, size: attr.size())
        return Stroke(tool: .text, path: CGPath(rect: r, transform: nil), width: 0, color: color,
                      text: s, origin: origin, fontSize: size, rect: r)
    }

    /// 화면 이미지의 rect 부분을 칸 단위로 뭉개 둔다. 원본 글자는 남지 않는다.
    static func mosaic(_ a: CGPoint, _ b: CGPoint, screenImage: CGImage, screenSize: CGSize,
                       block: CGFloat = Settings.mosaicRange.lowerBound) -> Stroke? {
        let r = dragRect(a, b, square: false).intersection(CGRect(origin: .zero, size: screenSize))
        guard !r.isNull, r.width >= 2, r.height >= 2 else { return nil }
        let scale = CGFloat(screenImage.width) / screenSize.width
        // CGImage 는 위가 원점
        let px = CGRect(x: r.minX * scale, y: (screenSize.height - r.maxY) * scale,
                        width: r.width * scale, height: r.height * scale).integral
        guard let piece = screenImage.cropping(to: px) else { return nil }
        let w = max(1, Int((r.width / block).rounded())), h = max(1, Int((r.height / block).rounded()))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .medium   // 칸마다 평균 색
        ctx.draw(piece, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let small = ctx.makeImage() else { return nil }
        return Stroke(tool: .mosaic, path: CGPath(rect: r, transform: nil), width: 0,
                      color: CGColor(gray: 0, alpha: 1), mosaic: small, rect: r)
    }

    /// 화면(오버레이)과 결과 이미지(Cropper)가 같은 함수로 그린다. 모자이크를 먼저 깔고 그 위에 선·글자.
    static func draw(_ strokes: [Stroke], in ctx: CGContext) {
        ctx.saveGState()
        ctx.interpolationQuality = .none
        for s in strokes where s.tool == .mosaic {
            if let m = s.mosaic { ctx.draw(m, in: s.rect) }
        }
        ctx.restoreGState()

        ctx.saveGState()
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        for s in strokes where s.tool != .mosaic {
            switch s.tool {
            case .number:
                guard let t = s.text else { continue }
                let pill = CGPath(roundedRect: s.rect, cornerWidth: s.rect.height / 2, cornerHeight: s.rect.height / 2, transform: nil)
                ctx.saveGState()
                // 어느 배경에서도 보이게 살짝 그림자 + 흰 테두리
                ctx.setShadow(offset: CGSize(width: 0, height: -1), blur: 3, color: CGColor(gray: 0, alpha: 0.45))
                ctx.setFillColor(s.color)
                ctx.addPath(pill)
                ctx.fillPath()
                ctx.restoreGState()
                ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.95))
                ctx.setLineWidth(2)
                ctx.addPath(CGPath(roundedRect: s.rect.insetBy(dx: 1, dy: 1), cornerWidth: s.rect.height / 2 - 1,
                                   cornerHeight: s.rect.height / 2 - 1, transform: nil))
                ctx.strokePath()
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
                let attr = NSAttributedString(string: t, attributes: [
                    .font: numberFont,
                    .foregroundColor: isLight(s.color) ? NSColor.black : NSColor.white,
                ])
                let sz = attr.size()
                attr.draw(at: CGPoint(x: s.rect.midX - sz.width / 2, y: s.rect.midY - sz.height / 2))
                NSGraphicsContext.restoreGraphicsState()
            case .text:
                guard let t = s.text else { continue }
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
                let attr = NSAttributedString(string: t, attributes: textAttributes(color: s.color, size: s.fontSize))
                attr.draw(at: s.origin)
                attr.draw(at: s.origin)   // 두 번 그려 그림자(테두리)를 진하게
                NSGraphicsContext.restoreGraphicsState()
            default:
                ctx.setStrokeColor(s.color)
                ctx.setLineWidth(s.width)
                ctx.addPath(s.path)
                ctx.strokePath()
                if let head = s.head {
                    ctx.setFillColor(s.color)
                    ctx.addPath(head)
                    ctx.fillPath()
                }
            }
        }
        ctx.restoreGState()
    }
}
