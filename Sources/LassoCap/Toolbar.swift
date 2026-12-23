import Foundation

/// 캡처 툴바에서 넣고 뺄 수 있는 것: 도구와 선 종류(F)
enum ToolbarItem: Hashable {
    case tool(AnnotationTool)
    case pattern

    static let all: [ToolbarItem] = AnnotationTool.slots.map { .tool($0) } + [.pattern]

    var title: String {
        switch self {
        case .tool(let t): return t.slotTitle
        case .pattern: return "선 종류"
        }
    }

    var keyLabel: String {
        switch self {
        case .tool(let t): return t.keyLabel
        case .pattern: return "F"
        }
    }
}

/// 캡처 툴바의 치수. 캡처 화면과 설정 창이 같은 값으로 그려 둘이 달라 보이지 않게 한다. x 는 막대 왼쪽 끝이 0.
struct ToolbarLayout {
    var toolCount: Int
    var showsPattern: Bool
    var colorCount: Int
    /// 워터마크를 자동으로 넣는 동안에만 선 종류 옆에 끄기 단추가 붙는다
    var showsWatermark = false

    static let pad: CGFloat = 12, tool = CGSize(width: 30, height: 28), toolGap: CGFloat = 4
    static let sep: CGFloat = 22, pattern: CGFloat = 38, color: CGFloat = 22, colorGap: CGFloat = 10, height: CGFloat = 38

    func toolX(_ i: Int) -> CGFloat { Self.pad + CGFloat(i) * (Self.tool.width + Self.toolGap) }
    var toolsEnd: CGFloat { toolX(toolCount) - Self.toolGap }
    var patternX: CGFloat { toolsEnd + Self.sep }
    var watermarkX: CGFloat { showsPattern ? patternX + Self.pattern + Self.toolGap : patternX }
    var colorsX: CGFloat {
        if showsWatermark { return watermarkX + Self.tool.width + Self.sep }
        return showsPattern ? patternX + Self.pattern + Self.sep : patternX
    }
    func colorX(_ i: Int) -> CGFloat { colorsX + CGFloat(i) * (Self.color + Self.colorGap) }
    var width: CGFloat { colorX(colorCount) - Self.colorGap + Self.pad }
    /// 세로 구분선 자리
    var separators: [CGFloat] { (showsPattern || showsWatermark ? [patternX, colorsX] : [colorsX]).map { $0 - Self.sep / 2 } }

    /// x 에 놓으면 끼어들 자리(0 = 맨 앞, toolCount = 맨 뒤)
    func gap(at x: CGFloat) -> Int {
        let step = Self.tool.width + Self.toolGap
        return min(max(Int(((x - Self.pad + Self.toolGap / 2) / step).rounded()), 0), toolCount)
    }
}
