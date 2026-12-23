import AppKit
import Carbon.HIToolbox

/// 영역을 잡은 뒤 쓰는 강조 도구. 키는 글자가 아니라 키 위치라 한글 입력 상태에서도 같다.
/// move(손)·erase(지우개)는 그리는 도구가 아니라 이미 그린 강조를 골라 옮기거나 지우는 도구다.
enum AnnotationTool: String, CaseIterable {
    case move, erase, pen, box, arrow, text, mosaic, number, line, ellipse, highlighter
    case triangle, diamond, star, bubble, stamp, blur, spotlight

    /// 도형들. 툴바에서는 네모 칸 하나를 함께 쓰고, 고르면 막대 아래에 목록이 나온다.
    static let shapes: [AnnotationTool] = [.box, .ellipse, .triangle, .diamond, .star, .bubble]
    /// 툴바에 놓는 칸. 도형은 네모(box)가 대표한다.
    static let slots: [AnnotationTool] = allCases.filter { $0.slot == $0 }

    var isShape: Bool { Self.shapes.contains(self) }
    var slot: AnnotationTool { isShape ? .box : self }

    private var info: (title: String, symbol: String, key: String, code: Int?) {
        switch self {
        case .move: return ("이동", "hand.raised", "V", kVK_ANSI_V)
        case .erase: return ("지우개", "eraser", "X", kVK_ANSI_X)
        case .pen: return ("펜", "scribble", "Q", kVK_ANSI_Q)
        case .box: return ("네모", "rectangle", "W", kVK_ANSI_W)
        case .arrow: return ("화살표", "arrow.up.right", "E", kVK_ANSI_E)
        case .text: return ("글자", "textformat", "R", kVK_ANSI_R)
        case .mosaic: return ("모자이크", "checkerboard.rectangle", "T", kVK_ANSI_T)
        case .number: return ("번호", "1.circle", "Y", kVK_ANSI_Y)
        case .line: return ("선", "line.diagonal", "A", kVK_ANSI_A)
        case .ellipse: return ("동그라미", "circle", "S", kVK_ANSI_S)
        case .highlighter: return ("형광펜", "highlighter", "D", kVK_ANSI_D)
        case .triangle: return ("삼각형", "triangle", "", nil)
        case .diamond: return ("마름모", "diamond", "", nil)
        case .star: return ("별", "star", "", nil)
        case .bubble: return ("말풍선", "bubble.left", "", nil)
        case .stamp: return ("스탬프", "checkmark.seal", "G", kVK_ANSI_G)
        case .blur: return ("흐림", "drop", "B", kVK_ANSI_B)
        case .spotlight: return ("집중 조명", "flashlight.on.fill", "C", kVK_ANSI_C)
        }
    }

    var title: String { info.title }
    var symbol: String { info.symbol }
    var keyLabel: String { info.key }
    /// 키로 바로 고를 수 없는 도형이면 nil
    var keyCode: UInt16? { info.code.map(UInt16.init) }

    /// 툴바 칸으로 부를 때의 이름과 그림
    var slotTitle: String { self == .box ? "도형" : title }
    var slotSymbol: String { self == .box ? "square.on.circle" : symbol }

    /// 그리는 도구인지. 아니면(이동·지우개) 다음 캡처에 기억하지 않는다.
    var draws: Bool { self != .move && self != .erase }

    /// 두 점을 잇는 도구. 끝이 네모·동그라미에 닿으면 변 가운데에 붙는다.
    var connects: Bool { self == .arrow || self == .line }

    /// 선 종류(실선·점선)가 먹는 도구
    var usesPattern: Bool { isShape || connects }

    /// 선·화살표가 변 가운데에 붙을 수 있는 도형. 네 변 가운데가 테두리 위에 있는 것만.
    var linkable: Bool { self == .box || self == .ellipse || self == .diamond }

    /// 화면을 다시 읽어 만드는 가리기 도구
    var covers: Bool { self == .mosaic || self == .blur }

    /// 화면 위 안내에 덧붙일 이 도구만의 조작. 없으면 nil.
    var hint: String? {
        switch self {
        case .box: return "⇧ 정사각형"
        case .ellipse: return "⇧ 정원"
        case .triangle, .diamond, .star: return "⇧ 가로세로 같게"
        case .bubble: return "왼쪽으로 끌면 꼬리가 오른쪽"
        case .stamp: return "누른 자리에 찍기"
        case .spotlight: return "밝게 남길 곳을 끌기"
        case .arrow, .line: return "끌거나 두 곳을 클릭 · ⇧ 45° 맞춤"
        case .highlighter: return "⇧ 반듯하게"
        case .number: return "누를 때마다 다음 번호"
        case .text: return "쓴 글자를 누르면 고치기"
        case .move, .erase, .pen, .mosaic, .blur: return nil
        }
    }

    /// 쌓이는 순서. 가리기가 맨 아래, 집중 조명, 형광펜, 나머지 순으로 위.
    var layer: Int { covers ? 0 : self == .spotlight ? 1 : self == .highlighter ? 2 : 3 }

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

/// 도형 안쪽 채우기
enum FillStyle: String, CaseIterable {
    case none, half, solid

    var title: String {
        switch self {
        case .none: return "없음"
        case .half: return "반투명"
        case .solid: return "꽉 차게"
        }
    }

    var alpha: CGFloat {
        switch self {
        case .none: return 0
        case .half: return 0.3
        case .solid: return 1
        }
    }
}

/// 번호와 스탬프 크기
enum MarkSize: String, CaseIterable {
    case small, normal, large

    var title: String {
        switch self {
        case .small: return "작게"
        case .normal: return "보통"
        case .large: return "크게"
        }
    }

    var scale: CGFloat {
        switch self {
        case .small: return 0.75
        case .normal: return 1
        case .large: return 1.5
        }
    }
}

enum StampKind: String, CaseIterable {
    case check, cross, star, exclamation, question, heart, thumb

    var title: String {
        switch self {
        case .check: return "체크"
        case .cross: return "엑스"
        case .star: return "별"
        case .exclamation: return "느낌표"
        case .question: return "물음표"
        case .heart: return "하트"
        case .thumb: return "좋아요"
        }
    }

    var symbol: String {
        switch self {
        case .check: return "checkmark"
        case .cross: return "xmark"
        case .star: return "star.fill"
        case .exclamation: return "exclamationmark"
        case .question: return "questionmark"
        case .heart: return "heart.fill"
        case .thumb: return "hand.thumbsup.fill"
        }
    }
}

/// 집중 조명으로 밝게 남길 모양
enum SpotShape: String, CaseIterable {
    case box, ellipse
    var title: String { self == .box ? "네모" : "동그라미" }
}

/// 강조 하나(펜 획·도형·화살표·글자·모자이크·번호). 좌표는 화면 point(좌하단 원점).
struct Stroke {
    /// 선이 이어진 도형을 찾는 이름표. 옮겨도 그대로다.
    var id = UUID()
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
    /// 도형 안쪽(채웠을 때만)과 진하기. 집중 조명은 바깥을 어둡게 하는 정도를 alpha 에 둔다.
    var area: CGPath? = nil
    var alpha: CGFloat = 1
    var stamp: StampKind? = nil
    /// 모자이크·흐림: 작게 줄인 화면 조각을 rect 에 확대해서 그린다(모자이크는 보간 없이)
    var mosaic: CGImage? = nil
    var rect: CGRect = .zero
    /// 선·화살표가 도형에 붙어 있으면 그 정보
    var link: Link? = nil
}

extension Stroke {
    /// 손 도구로 잡을 수 있는 자리인지. 선은 굵기보다 넉넉하게, 글자·모자이크는 사각형 안.
    func hit(_ p: CGPoint) -> Bool {
        switch tool {
        case .text, .mosaic, .number, .stamp, .blur, .spotlight:
            return rect.insetBy(dx: -4, dy: -4).contains(p)
        default:
            let wide = path.copy(strokingWithWidth: width + 12, lineCap: .round, lineJoin: .round, miterLimit: 10)
            return wide.contains(p) || (head?.contains(p) ?? false) || (area?.contains(p) ?? false)
        }
    }

    /// 옮긴 사본. 이어진 선을 직접 끌면 도형에서 떨어진다. 모자이크는 그림을 따로 다시 만들어야 하므로 위치만 옮긴다.
    func moved(by d: CGVector) -> Stroke {
        var s = self
        var t = CGAffineTransform(translationX: d.dx, y: d.dy)
        s.path = path.copy(using: &t) ?? path
        if let h = head { s.head = h.copy(using: &t) }
        if let a = area { s.area = a.copy(using: &t) }
        s.origin = CGPoint(x: origin.x + d.dx, y: origin.y + d.dy)
        s.rect = rect.offsetBy(dx: d.dx, dy: d.dy)
        s.link = nil
        return s
    }

    /// 선택 표시용 테두리
    var bounds: CGRect {
        switch tool {
        case .text, .mosaic, .number, .stamp, .blur, .spotlight: return rect
        default: return path.boundingBoxOfPath.union(head?.boundingBoxOfPath ?? .null).insetBy(dx: -width / 2, dy: -width / 2)
        }
    }
}

enum Annotations {

    static func box(_ a: CGPoint, _ b: CGPoint, square: Bool, width: CGFloat, color: CGColor, pattern: LinePattern = .solid) -> Stroke {
        shape(.box, a, b, square: square, width: width, color: color, pattern: pattern)
    }

    static func ellipse(_ a: CGPoint, _ b: CGPoint, square: Bool, width: CGFloat, color: CGColor, pattern: LinePattern = .solid) -> Stroke {
        shape(.ellipse, a, b, square: square, width: width, color: color, pattern: pattern)
    }

    static func shape(_ tool: AnnotationTool, _ a: CGPoint, _ b: CGPoint, square: Bool, width: CGFloat, color: CGColor,
                      pattern: LinePattern = .solid, fill: FillStyle = .none) -> Stroke {
        let r = dragRect(a, b, square: square), outline = outline(tool, in: r, mirrored: b.x < a.x)
        return Stroke(tool: tool, path: pattern.apply(to: outline, width: width), width: width, color: color,
                      area: fill == .none ? nil : outline, alpha: fill.alpha, rect: r)
    }

    /// 도형의 테두리. mirrored 는 말풍선 꼬리를 오른쪽에 단다.
    private static func outline(_ tool: AnnotationTool, in r: CGRect, mirrored: Bool) -> CGPath {
        func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: r.minX + (mirrored ? 1 - x : x) * r.width, y: r.minY + y * r.height) }
        let p = CGMutablePath()
        switch tool {
        case .ellipse:
            return CGPath(ellipseIn: r, transform: nil)
        case .triangle:
            p.addLines(between: [at(0.5, 1), at(1, 0), at(0, 0)])
        case .diamond:
            p.addLines(between: [at(0.5, 1), at(1, 0.5), at(0.5, 0), at(0, 0.5)])
        case .star:
            let tips = (0..<10).map { i -> CGPoint in
                let angle = CGFloat.pi / 2 + CGFloat(i) * .pi / 5, far: CGFloat = i % 2 == 0 ? 1 : 0.42
                return CGPoint(x: cos(angle) * far, y: sin(angle) * far)
            }
            // 끌어서 만든 사각형에 꽉 차게
            let xs = tips.map(\.x), ys = tips.map(\.y)
            let (x0, x1, y0, y1) = (xs.min()!, xs.max()!, ys.min()!, ys.max()!)
            p.addLines(between: tips.map { at(($0.x - x0) / (x1 - x0), ($0.y - y0) / (y1 - y0)) })
        case .bubble:
            let floor: CGFloat = 0.22   // 몸통 바닥. 그 아래는 꼬리
            let corner = min(12, r.width / 4, r.height * (1 - floor) / 3)
            p.move(to: at(0.5, 1))
            for (turn, next) in [(at(1, 1), at(1, 0.6)), (at(1, floor), at(0.6, floor))] { p.addArc(tangent1End: turn, tangent2End: next, radius: corner) }
            p.addLine(to: at(0.44, floor))
            p.addLine(to: at(0.16, 0))
            p.addLine(to: at(0.25, floor))
            for (turn, next) in [(at(0, floor), at(0, 0.6)), (at(0, 1), at(0.5, 1))] { p.addArc(tangent1End: turn, tangent2End: next, radius: corner) }
        default:
            return r.width >= 6 && r.height >= 6 ? CGPath(roundedRect: r, cornerWidth: 3, cornerHeight: 3, transform: nil) : CGPath(rect: r, transform: nil)
        }
        p.closeSubpath()
        return p
    }

    /// 밝게 남길 곳. 바깥을 dim 만큼 어둡게 한다.
    static func spotlight(_ a: CGPoint, _ b: CGPoint, square: Bool, shape: SpotShape, dim: CGFloat) -> Stroke {
        let r = dragRect(a, b, square: square)
        return Stroke(tool: .spotlight, path: outline(shape == .box ? .box : .ellipse, in: r, mirrored: false), width: 0,
                      color: CGColor(gray: 0, alpha: 1), alpha: dim, rect: r)
    }

    static func line(_ a: CGPoint, _ b: CGPoint, width: CGFloat, color: CGColor, pattern: LinePattern = .solid) -> Stroke {
        line([a, b], width: width, color: color, pattern: pattern)
    }

    static func line(_ points: [CGPoint], width: CGFloat, color: CGColor, pattern: LinePattern) -> Stroke {
        Stroke(tool: .line, path: pattern.apply(to: Connector.path(points), width: width), width: width, color: color)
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

    // MARK: 도형끼리 잇기

    /// 도형 테두리에서 이만큼 안이면 닿은 것으로 본다
    static let linkReach: CGFloat = 14

    /// 선이 붙는 자리: 네 변의 가운데 (동그라미도 위·아래·왼쪽·오른쪽 끝)
    static func anchors(of r: CGRect) -> [CGPoint] {
        [CGPoint(x: r.midX, y: r.maxY), CGPoint(x: r.midX, y: r.minY), CGPoint(x: r.minX, y: r.midY), CGPoint(x: r.maxX, y: r.midY)]
    }

    /// p 가 안에 있거나 테두리에 닿은 네모·동그라미·마름모. 겹쳐 있으면 가장 작은 것.
    static func linkTarget(at p: CGPoint, in strokes: [Stroke]) -> Stroke? {
        strokes.filter { $0.tool.linkable && $0.rect.insetBy(dx: -linkReach, dy: -linkReach).contains(p) }
            .min { $0.rect.width * $0.rect.height < $1.rect.width * $1.rect.height }
    }

    /// a→b 선의 양 끝이 붙을 도형. 한 도형 안에서 긋는 선은 붙이지 않는다.
    /// 끌어서 그릴 때(clicked 가 false) 한쪽만 도형에 닿으면 테두리 근처일 때만 붙인다. 도형 안쪽의 무언가를 가리키는 화살표를 밀어내지 않으려고.
    static func linkTargets(_ a: CGPoint, _ b: CGPoint, clicked: Bool, in strokes: [Stroke]) -> (from: Stroke?, to: Stroke?) {
        let ra = linkTarget(at: a, in: strokes), rb = linkTarget(at: b, in: strokes)
        if ra?.id == rb?.id { return (nil, nil) }
        let from = ra.flatMap { $0.rect.contains(b) ? nil : $0 }, to = rb.flatMap { $0.rect.contains(a) ? nil : $0 }
        if clicked || (from != nil && to != nil) { return (from, to) }
        func nearEdge(_ s: Stroke?, _ p: CGPoint) -> Stroke? {
            s.flatMap { $0.rect.insetBy(dx: linkReach, dy: linkReach).contains(p) ? nil : $0 }
        }
        return (nearEdge(from, a), nearEdge(to, b))
    }

    /// 서로 가장 가까운 두 점
    static func nearest(_ from: [CGPoint], _ to: [CGPoint]) -> [CGPoint] {
        var best: [CGPoint] = [], shortest = CGFloat.infinity
        for p in from {
            for q in to where hypot(q.x - p.x, q.y - p.y) < shortest { (best, shortest) = ([p, q], hypot(q.x - p.x, q.y - p.y)) }
        }
        return best
    }

    /// 선·화살표를 link 대로 긋는다. 양쪽이 도형이면 직각으로 꺾어서, 한쪽만이면 그 변 가운데로 곧게.
    /// 이어져 있던 도형이 지워졌으면 그 끝은 있던 자리에 둔다. 이을 길이가 없으면 nil.
    static func connector(_ tool: AnnotationTool, _ link: Link, width: CGFloat, color: CGColor, in strokes: [Stroke]) -> Stroke? {
        func rect(_ id: UUID?, _ p: CGPoint) -> CGRect {
            id.flatMap { id in strokes.first { $0.id == id }?.rect } ?? CGRect(origin: p, size: .zero)
        }
        let ra = rect(link.from, link.a), rb = rect(link.to, link.b)
        // 화살표 머리가 마지막 꺾임 뒤에 다 들어가게
        let points = link.elbow ? Connector.route(ra, rb, stub: max(20, width * 4.5 + 8)) : nearest(anchors(of: ra), anchors(of: rb))
        guard let a = points.first, let b = points.last, a != b else { return nil }
        var made = tool == .line ? line(points, width: width, color: color, pattern: link.pattern)
            : arrow(points, width: width, color: color, style: link.arrowStyle, pattern: link.pattern)
        if link.from != nil || link.to != nil {
            made.link = link
            (made.link!.a, made.link!.b) = (a, b)
        }
        return made
    }

    /// id 도형이 움직인 뒤 거기 이어진 선들을 다시 긋는다.
    static func relink(_ strokes: inout [Stroke], to id: UUID) {
        for i in strokes.indices {
            let s = strokes[i]
            guard let link = s.link, link.from == id || link.to == id,
                  var made = connector(s.tool, link, width: s.width, color: s.color, in: strokes) else { continue }
            made.id = s.id
            strokes[i] = made
        }
    }

    static func arrow(_ a: CGPoint, _ b: CGPoint, width: CGFloat, color: CGColor, style: ArrowStyle = .filled,
                      pattern: LinePattern = .solid) -> Stroke {
        arrow([a, b], width: width, color: color, style: style, pattern: pattern)
    }

    /// points 를 차례로 지나는 화살표. filled·double 은 몸통을 머리 밑까지만 긋고 머리를 채운 삼각형으로, open 은 머리도 선으로 긋는다.
    static func arrow(_ points: [CGPoint], width: CGFloat, color: CGColor, style: ArrowStyle, pattern: LinePattern) -> Stroke {
        let n = points.count, a = points[0], b = points[n - 1]
        /// 끝점 tip 에 달 머리. prev 는 바로 앞에 꺾인 자리.
        func tipHead(_ tip: CGPoint, from prev: CGPoint) -> (wings: (CGPoint, CGPoint), neck: CGPoint) {
            let len = hypot(tip.x - prev.x, tip.y - prev.y)
            let ux = len > 0 ? (tip.x - prev.x) / len : 1, uy = len > 0 ? (tip.y - prev.y) / len : 0
            let headLen = min(max(width * 4.5, 14), len * (style == .double && n == 2 ? 0.45 : 0.6))
            let half = headLen * 0.55
            let base = CGPoint(x: tip.x - ux * headLen, y: tip.y - uy * headLen)
            return ((CGPoint(x: base.x - uy * half, y: base.y + ux * half), CGPoint(x: base.x + uy * half, y: base.y - ux * half)),
                    CGPoint(x: tip.x - ux * headLen * 0.6, y: tip.y - uy * headLen * 0.6))
        }
        let end = tipHead(b, from: points[n - 2]), begin = tipHead(a, from: points[1])
        // 점선은 몸통에만. 머리는 늘 실선이라야 방향이 읽힌다.
        let shaft = CGMutablePath()
        var head: CGMutablePath?
        if style == .open {
            shaft.addPath(pattern.apply(to: Connector.path(points), width: width))
            shaft.move(to: end.wings.0)
            shaft.addLine(to: b)
            shaft.addLine(to: end.wings.1)
        } else {
            var body = points
            body[n - 1] = end.neck
            if style == .double { body[0] = begin.neck }
            shaft.addPath(pattern.apply(to: Connector.path(body), width: width))
            let h = CGMutablePath()
            for (tip, w) in style == .double ? [(b, end.wings), (a, begin.wings)] : [(b, end.wings)] {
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
    static func number(_ n: Int, at center: CGPoint, color: CGColor, size: MarkSize = .normal) -> Stroke {
        let s = "\(n)"
        let d = numberDiameter * size.scale
        let w = max(d, NSAttributedString(string: s, attributes: [.font: numberFont(d)]).size().width + d / 2)
        let r = CGRect(x: center.x - w / 2, y: center.y - d / 2, width: w, height: d)
        return Stroke(tool: .number, path: CGPath(roundedRect: r, cornerWidth: d / 2, cornerHeight: d / 2, transform: nil),
                      width: 0, color: color, text: s, origin: center, rect: r)
    }

    /// 다음에 찍을 번호: 지금 있는 번호 중 가장 큰 것 + 1 (되돌리거나 지우면 그만큼 다시 줄어든다)
    static func nextNumber(in strokes: [Stroke]) -> Int {
        (strokes.filter { $0.tool == .number }.compactMap { $0.text.flatMap(Int.init) }.max() ?? 0) + 1
    }

    private static func numberFont(_ diameter: CGFloat) -> NSFont { .systemFont(ofSize: diameter * 15 / numberDiameter, weight: .heavy) }

    /// center 에 그림이 든 동그라미
    static func stamp(_ kind: StampKind, at center: CGPoint, color: CGColor, size: MarkSize = .normal) -> Stroke {
        let d = 34 * size.scale
        let r = CGRect(x: center.x - d / 2, y: center.y - d / 2, width: d, height: d)
        return Stroke(tool: .stamp, path: CGPath(ellipseIn: r, transform: nil), width: 0, color: color, origin: center, stamp: kind, rect: r)
    }

    /// SF 심볼을 color 로 칠해 center 에 그린다.
    static func symbol(_ name: String, size: CGFloat, weight: NSFont.Weight, color: NSColor, center: CGPoint) {
        let cfg = NSImage.SymbolConfiguration(pointSize: size, weight: weight).applying(.init(paletteColors: [color]))
        guard let img = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(cfg) else { return }
        img.draw(in: NSRect(x: center.x - img.size.width / 2, y: center.y - img.size.height / 2, width: img.size.width, height: img.size.height))
    }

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
        guard let (r, small) = shrunk(a, b, screenImage: screenImage, screenSize: screenSize, cell: block) else { return nil }
        return Stroke(tool: .mosaic, path: CGPath(rect: r, transform: nil), width: 0,
                      color: CGColor(gray: 0, alpha: 1), mosaic: small, rect: r)
    }

    private static let blurContext = CIContext()

    /// 화면 이미지의 rect 부분을 흐린다. 줄인 뒤 흐려서 끄는 동안에도 밀리지 않고, 원본 글자도 남지 않는다.
    static func blur(_ a: CGPoint, _ b: CGPoint, screenImage: CGImage, screenSize: CGSize,
                     radius: CGFloat = Settings.blurRange.lowerBound) -> Stroke? {
        guard let (r, small) = shrunk(a, b, screenImage: screenImage, screenSize: screenSize, cell: radius / 4) else { return nil }
        let source = CIImage(cgImage: small)
        // 가장자리 색을 바깥으로 늘려 두지 않으면 테두리가 투명해져 원본이 비친다
        let soft = source.clampedToExtent().applyingGaussianBlur(sigma: 4)
        guard let made = blurContext.createCGImage(soft, from: source.extent) else { return nil }
        return Stroke(tool: .blur, path: CGPath(rect: r, transform: nil), width: 0,
                      color: CGColor(gray: 0, alpha: 1), mosaic: made, rect: r)
    }

    /// 끌어 놓은 사각형과, 그 부분을 cell(point)마다 한 화소로 줄인 그림. 화소는 칸의 평균 색이다.
    private static func shrunk(_ a: CGPoint, _ b: CGPoint, screenImage: CGImage, screenSize: CGSize, cell: CGFloat) -> (CGRect, CGImage)? {
        let r = dragRect(a, b, square: false).intersection(CGRect(origin: .zero, size: screenSize))
        guard !r.isNull, r.width >= 2, r.height >= 2 else { return nil }
        let scale = CGFloat(screenImage.width) / screenSize.width
        // CGImage 는 위가 원점
        let px = CGRect(x: r.minX * scale, y: (screenSize.height - r.maxY) * scale,
                        width: r.width * scale, height: r.height * scale).integral
        guard let piece = screenImage.cropping(to: px) else { return nil }
        let w = max(1, Int((r.width / cell).rounded())), h = max(1, Int((r.height / cell).rounded()))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(piece, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage().map { (r, $0) }
    }

    /// 화면(오버레이)과 결과 이미지(Cropper)가 같은 함수로 그린다. 가리기, 집중 조명, 형광펜, 나머지 순으로 쌓는다.
    static func draw(_ strokes: [Stroke], in ctx: CGContext) {
        ctx.saveGState()
        for s in strokes where s.tool.covers {
            ctx.interpolationQuality = s.tool == .mosaic ? .none : .high
            if let m = s.mosaic { ctx.draw(m, in: s.rect) }
        }
        ctx.restoreGState()

        let spots = strokes.filter { $0.tool == .spotlight }
        if let dim = spots.map(\.alpha).max() {
            // 여러 곳이면 한 번만 어둡게 하고 각각을 뚫는다
            ctx.saveGState()
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
            ctx.setFillColor(CGColor(gray: 0, alpha: dim))
            ctx.fill(ctx.boundingBoxOfClipPath)
            ctx.setBlendMode(.clear)
            for s in spots {
                ctx.addPath(s.path)
                ctx.fillPath()
            }
            ctx.endTransparencyLayer()
            ctx.restoreGState()
        }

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
        for s in strokes where s.tool.layer == 3 {
            switch s.tool {
            case .number, .stamp:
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
                let ink = isLight(s.color) ? NSColor.black : NSColor.white
                if let kind = s.stamp {
                    symbol(kind.symbol, size: s.rect.height * 0.46, weight: .heavy, color: ink, center: CGPoint(x: s.rect.midX, y: s.rect.midY))
                } else if let t = s.text {
                    let attr = NSAttributedString(string: t, attributes: [.font: numberFont(s.rect.height), .foregroundColor: ink])
                    let sz = attr.size()
                    attr.draw(at: CGPoint(x: s.rect.midX - sz.width / 2, y: s.rect.midY - sz.height / 2))
                }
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
                if let area = s.area {
                    ctx.setFillColor(s.color.copy(alpha: s.alpha) ?? s.color)
                    ctx.addPath(area)
                    ctx.fillPath()
                }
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
