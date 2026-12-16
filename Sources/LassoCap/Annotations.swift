import AppKit
import Carbon.HIToolbox

/// 영역을 잡은 뒤 쓰는 강조 도구. 키는 글자가 아니라 키 위치(V X, Q~Y, A~D)라 한글 입력 상태에서도 같다.
/// move(손)·erase(지우개)는 그리는 도구가 아니라 이미 그린 강조를 골라 옮기거나 지우는 도구다.
enum AnnotationTool: String, CaseIterable {
    case move, erase, pen, box, arrow, text, mosaic, number, line, ellipse, highlighter

    var title: String {
        switch self {
        case .move: return "이동"
        case .erase: return "지우개"
        case .pen: return "펜"
        case .box: return "네모"
        case .arrow: return "화살표"
        case .text: return "글자"
        case .mosaic: return "모자이크"
        case .number: return "번호"
        case .line: return "선"
        case .ellipse: return "동그라미"
        case .highlighter: return "형광펜"
        }
    }

    var symbol: String {
        switch self {
        case .move: return "hand.raised"
        case .erase: return "eraser"
        case .pen: return "scribble"
        case .box: return "rectangle"
        case .arrow: return "arrow.up.right"
        case .text: return "textformat"
        case .mosaic: return "checkerboard.rectangle"
        case .number: return "1.circle"
        case .line: return "line.diagonal"
        case .ellipse: return "circle"
        case .highlighter: return "highlighter"
        }
    }

    var keyLabel: String {
        switch self {
        case .move: return "V"
        case .erase: return "X"
        case .pen: return "Q"
        case .box: return "W"
        case .arrow: return "E"
        case .text: return "R"
        case .mosaic: return "T"
        case .number: return "Y"
        case .line: return "A"
        case .ellipse: return "S"
        case .highlighter: return "D"
        }
    }

    var keyCode: UInt16 {
        switch self {
        case .move: return UInt16(kVK_ANSI_V)
        case .erase: return UInt16(kVK_ANSI_X)
        case .pen: return UInt16(kVK_ANSI_Q)
        case .box: return UInt16(kVK_ANSI_W)
        case .arrow: return UInt16(kVK_ANSI_E)
        case .text: return UInt16(kVK_ANSI_R)
        case .mosaic: return UInt16(kVK_ANSI_T)
        case .number: return UInt16(kVK_ANSI_Y)
        case .line: return UInt16(kVK_ANSI_A)
        case .ellipse: return UInt16(kVK_ANSI_S)
        case .highlighter: return UInt16(kVK_ANSI_D)
        }
    }

    /// 그리는 도구인지. 아니면(이동·지우개) 다음 캡처에 기억하지 않는다.
    var draws: Bool { self != .move && self != .erase }

    /// 선 종류(실선·점선)가 먹는 도구
    var usesPattern: Bool { [.box, .arrow, .line, .ellipse].contains(self) }

    /// 화면 위 안내에 덧붙일 이 도구만의 조작. 없으면 nil.
    var hint: String? {
        switch self {
        case .box: return "⇧ 정사각형"
        case .ellipse: return "⇧ 정원"
        case .arrow, .line: return "⇧ 45° 맞춤"
        case .highlighter: return "⇧ 반듯하게"
        case .number: return "누를 때마다 다음 번호"
        case .text: return "쓴 글자를 누르면 고치기"
        case .move, .erase, .pen, .mosaic: return nil
        }
    }

    /// 쌓이는 순서. 모자이크가 맨 아래, 형광펜은 그 위, 나머지가 맨 위.
    var layer: Int { self == .mosaic ? 0 : self == .highlighter ? 1 : 2 }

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

/// 선 종류. 선·네모·동그라미·화살표에 쓴다.
enum LinePattern: String, CaseIterable {
    case solid, dash, dot

    var title: String {
        switch self {
        case .solid: return "실선"
        case .dash: return "긴 점선"
        case .dot: return "둥근 점선"
        }
    }

    var next: LinePattern {
        let all = LinePattern.allCases
        return all[(all.firstIndex(of: self)! + 1) % all.count]
    }

    /// 선을 무늬대로 끊은 경로. 끝이 둥근 선으로 긋는 것을 전제로 틈을 잡는다.
    func apply(to path: CGPath, width: CGFloat) -> CGPath {
        switch self {
        case .solid: return path
        case .dash: return path.copy(dashingWithPhase: 0, lengths: [width * 2.5, width * 2.5])
        case .dot: return path.copy(dashingWithPhase: 0, lengths: [0.01, width * 2.2])
        }
    }
}

/// 펜·도형·화살표 선 굵기. 형광펜은 여기에 배수를 곱한다.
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

/// 강조 하나(펜 획·도형·화살표·글자·모자이크·번호). 좌표는 화면 point(좌하단 원점).
struct Stroke {
    var tool: AnnotationTool = .pen
    /// 펜·도형·화살표 몸통 선. 점선이면 이미 끊긴 경로다.
    var path: CGPath
    var width: CGFloat
    var color: CGColor
    /// 화살표 머리(채움)
    var head: CGPath? = nil
    /// 글자, 번호 스탬프의 숫자
    var text: String? = nil
    var origin: CGPoint = .zero
    var textStyle = TextStyle()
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

    static func box(_ a: CGPoint, _ b: CGPoint, square: Bool, width: CGFloat, color: CGColor, pattern: LinePattern = .solid) -> Stroke {
        let r = dragRect(a, b, square: square)
        return Stroke(tool: .box, path: pattern.apply(to: CGPath(roundedRect: r, cornerWidth: 3, cornerHeight: 3, transform: nil), width: width),
                      width: width, color: color, rect: r)
    }

    static func ellipse(_ a: CGPoint, _ b: CGPoint, square: Bool, width: CGFloat, color: CGColor, pattern: LinePattern = .solid) -> Stroke {
        let r = dragRect(a, b, square: square)
        return Stroke(tool: .ellipse, path: pattern.apply(to: CGPath(ellipseIn: r, transform: nil), width: width),
                      width: width, color: color, rect: r)
    }

    static func line(_ a: CGPoint, _ b: CGPoint, width: CGFloat, color: CGColor, pattern: LinePattern = .solid) -> Stroke {
        Stroke(tool: .line, path: pattern.apply(to: segment(a, b), width: width), width: width, color: color)
    }

    /// 형광펜은 같은 굵기 설정에서 펜보다 이만큼 굵다 (보통 = 16pt, 본문 글자 한 줄 높이)
    static let highlighterScale: CGFloat = 4
    static let highlighterAlpha: CGFloat = 0.4

    static func highlighter(_ path: CGPath, width: CGFloat, color: CGColor) -> Stroke {
        Stroke(tool: .highlighter, path: path, width: width * highlighterScale, color: color)
    }

    static func segment(_ a: CGPoint, _ b: CGPoint) -> CGPath {
        let p = CGMutablePath()
        p.move(to: a)
        p.addLine(to: b)
        return p
    }

    /// a 에서 b 로 가는 방향을 45° 단위로 맞춘 끝점. 길이는 그대로.
    static func snapped(_ a: CGPoint, _ b: CGPoint) -> CGPoint {
        let len = hypot(b.x - a.x, b.y - a.y), step = CGFloat.pi / 4
        let angle = (atan2(b.y - a.y, b.x - a.x) / step).rounded() * step
        return CGPoint(x: a.x + cos(angle) * len, y: a.y + sin(angle) * len)
    }

    /// filled·double 은 몸통을 머리 밑까지만 긋고 머리를 채운 삼각형으로, open 은 머리도 선으로 긋는다.
    static func arrow(_ a: CGPoint, _ b: CGPoint, width: CGFloat, color: CGColor, style: ArrowStyle = .filled,
                      pattern: LinePattern = .solid) -> Stroke {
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
        // 점선은 몸통에만. 머리는 늘 실선이라야 방향이 읽힌다.
        let shaft = CGMutablePath()
        var head: CGMutablePath?
        if style == .open {
            shaft.addPath(pattern.apply(to: segment(a, b), width: width))
            let w = wings(b, 1)
            shaft.move(to: w.0)
            shaft.addLine(to: b)
            shaft.addLine(to: w.1)
        } else {
            let inset = headLen * 0.6
            shaft.addPath(pattern.apply(to: segment(style == .double ? CGPoint(x: a.x + ux * inset, y: a.y + uy * inset) : a,
                                                    CGPoint(x: b.x - ux * inset, y: b.y - uy * inset)), width: width))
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

    /// 왼쪽 위를 topLeft 에 맞춘 글자. 줄바꿈을 그대로 살린다.
    static func text(_ s: String, topLeft: CGPoint, color: CGColor, style: TextStyle) -> Stroke {
        let size = style.measure(s)
        let r = CGRect(x: topLeft.x, y: topLeft.y - size.height, width: size.width, height: size.height)
        return Stroke(tool: .text, path: CGPath(rect: r, transform: nil), width: 0, color: color,
                      text: s, origin: r.origin, textStyle: style, rect: r)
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

    /// 화면(오버레이)과 결과 이미지(Cropper)가 같은 함수로 그린다. 모자이크, 형광펜, 나머지 순으로 쌓는다.
    static func draw(_ strokes: [Stroke], in ctx: CGContext) {
        ctx.saveGState()
        ctx.interpolationQuality = .none
        for s in strokes where s.tool == .mosaic {
            if let m = s.mosaic { ctx.draw(m, in: s.rect) }
        }
        ctx.restoreGState()

        ctx.saveGState()
        ctx.setLineJoin(.round)
        ctx.setLineCap(.butt)
        for s in strokes where s.tool == .highlighter {
            ctx.setStrokeColor(s.color.copy(alpha: highlighterAlpha) ?? s.color)
            ctx.setLineWidth(s.width)
            ctx.addPath(s.path)
            ctx.strokePath()
        }
        ctx.setLineCap(.round)
        for s in strokes where s.tool.layer == 2 {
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
                let attr = NSAttributedString(string: t, attributes: s.textStyle.attributes(color: s.color))
                // 폭은 넉넉히 줘서 반올림 때문에 줄이 접히지 않게 한다
                attr.draw(with: CGRect(x: s.rect.minX, y: s.rect.minY, width: s.rect.width + 100, height: s.rect.height), options: .usesLineFragmentOrigin)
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
