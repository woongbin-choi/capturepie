import AppKit
import Carbon.HIToolbox
import SwiftUI

enum Theme {
    static let accent = Color(red: 0.2, green: 0.9, blue: 0.6)
    static let fill = Color(red: 0.07, green: 0.56, blue: 0.39)
    static let base = Color(red: 0.11, green: 0.125, blue: 0.133)
    static let card = Color.white.opacity(0.07)
    static let well = Color.black.opacity(0.35)
    static let line = Color.white.opacity(0.16)
    static let dim = Color.white.opacity(0.65)
    static let warn = Color(red: 1, green: 0.78, blue: 0.4)
}

struct SettingsView: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        VStack(spacing: 0) {
            header.frame(height: 64)
            Group {
                switch model.tab {
                case .actions: ActionsTab(model: model)
                case .style: StyleTab(model: model)
                case .permission: PermissionTab(model: model)
                case .about: AboutTab(model: model)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding([.horizontal, .bottom], 20)
        }
        .frame(width: SettingsWindowController.size.width, height: SettingsWindowController.size.height)
        .background(Theme.base.opacity(0.86))
        .background(KeyCatcher(model: model))
        .foregroundStyle(.white)
        .font(.system(size: 13))
        .tint(Theme.fill)
        .ignoresSafeArea()
        .environment(\.colorScheme, .dark)
    }

    private var header: some View {
        ZStack {
            HStack(spacing: 2) {
                ForEach(SettingsTab.allCases, id: \.self) { t in
                    Button { model.stopRecording(); model.tab = t } label: {
                        Label(t.title, systemImage: t.symbol)
                            .font(.system(size: 13, weight: .semibold))
                            .padding(.horizontal, 14).frame(height: 30)
                            .background(Capsule().fill(model.tab == t ? Theme.fill : .clear))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(model.tab == t ? .white : Theme.dim)
                    .accessibilityAddTraits(model.tab == t ? .isSelected : [])
                }
            }
            .padding(4)
            .background(Capsule().fill(Theme.well))
            HStack {
                Spacer()
                if case .available(let r) = model.update {
                    Button { model.tab = .about } label: {
                        Label("업데이트 \(r.version)", systemImage: "arrow.down.circle.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .padding(.horizontal, 12).frame(height: 28)
                            .background(Capsule().fill(Theme.fill))
                    }
                    .buttonStyle(.plain)
                } else {
                    Text(Updater.shared.currentVersion).font(.system(size: 12)).foregroundStyle(Theme.dim)
                }
            }
            .padding(.trailing, 20)
        }
    }
}

// MARK: - 기능

/// 원을 count 개로 나눈 칸. 칸 사이 간격은 안쪽이나 바깥쪽이나 같은 너비이고 모서리는 둥글다.
struct RingSlice: Shape {
    let index: Int
    let count: Int
    let inner: CGFloat
    var gap: CGFloat = 8
    var corner: CGFloat = 8

    /// 칸 가운데의 방향(오른쪽이 0, 시계 방향이 +). 맨 위부터 시계 방향이고, 2칸만 왼쪽·오른쪽이다.
    static func angle(_ i: Int, of count: Int) -> Double { (count == 2 ? -Double.pi : -Double.pi / 2) + Double(i) * 2 * .pi / Double(count) }

    func path(in rect: CGRect) -> Path {
        let c = CGPoint(x: rect.midX, y: rect.midY), mid = Self.angle(index, of: count), half = Double.pi / Double(count)
        // 둥근 모서리만큼 안쪽에 그린 뒤 그 굵기의 둥근 선으로 부풀린다
        let outer = min(rect.width, rect.height) / 2 - corner, inr = inner + corner, off = gap / 2 + corner
        let a = half - asin(off / outer), b = half - asin(off / inr)
        var p = Path()
        p.addArc(center: c, radius: outer, startAngle: .radians(mid - a), endAngle: .radians(mid + a), clockwise: false)
        p.addArc(center: c, radius: inr, startAngle: .radians(mid + b), endAngle: .radians(mid - b), clockwise: true)
        p.closeSubpath()
        return p.union(p.strokedPath(StrokeStyle(lineWidth: corner * 2, lineJoin: .round)))
    }
}

/// 원의 한 칸. 설정 창과 원형 메뉴가 함께 쓴다. kind 가 nil 이면 빈 칸.
struct SliceFace: View {
    let index: Int
    let count: Int
    let kind: ShapeKind?
    let combo: KeyCombo?
    let on: Bool
    var hover = false
    var dimmed = false
    /// 빈 칸에 + 를 보여 줄지
    var showsPlus = false
    let ring: CGFloat
    let inner: CGFloat

    var body: some View {
        let shape = RingSlice(index: index, count: count, inner: inner)
        let a = RingSlice.angle(index, of: count), r = (ring / 2 + inner) / 2 + 6
        ZStack {
            shape.fill(on ? Theme.fill.opacity(0.5) : .white.opacity(hover ? 0.15 : kind == nil ? 0.03 : 0.08))
            shape.stroke(on ? Theme.accent : Theme.line, style: StrokeStyle(lineWidth: on ? 2 : 1, dash: kind == nil && !on ? [5, 5] : []))
            Group {
                if let kind {
                    VStack(spacing: 5) {
                        Image(systemName: kind.symbol).font(.system(size: 21)).frame(height: 24)
                        Text(kind.shortTitle).font(.system(size: 13, weight: .semibold))
                        Text(combo?.display ?? "없음").font(.system(size: 14, weight: .medium))
                            .foregroundStyle(dimmed ? Theme.dim : Theme.accent)
                    }
                } else if showsPlus {
                    Image(systemName: "plus").font(.system(size: 20)).foregroundStyle(Theme.dim)
                }
            }
            .offset(x: r * cos(a), y: r * sin(a))
        }
        .contentShape(shape)
    }
}

private struct ActionsTab: View {
    @ObservedObject var model: SettingsModel
    @State private var hover: Int?
    @State private var hoverWheel = false
    /// 끌고 있는 기능. at 은 왼쪽 묶음(원 + 기능 목록) 안의 좌표.
    @State private var drag: (kind: ShapeKind, fromRing: Bool, at: CGPoint)?
    private let ring: CGFloat = 440, inner: CGFloat = 78

    /// 놓으면 들어갈 칸
    private var target: Int? { drag.flatMap { slot(at: $0.at) } }

    private func slot(at p: CGPoint) -> Int? {
        // 화면 좌표는 아래가 + 라 뒤집어 넘긴다
        WheelGeometry.slot(at: CGPoint(x: p.x, y: -p.y), center: CGPoint(x: ring / 2, y: -ring / 2),
                           count: model.wheelCount, inner: inner, outer: ring / 2)
    }

    var body: some View {
        HStack(spacing: 24) {
            VStack(spacing: 14) {
                ZStack {
                    ForEach(0..<model.wheelCount, id: \.self) { slotView($0) }
                    wheelButton
                }
                .frame(width: ring, height: ring)
                // 칸마다 onHover 를 붙이면 감지 영역이 원 전체 사각형이라, 맨 위 칸이 아래 칸의 클릭을 막는다(macOS 27.3).
                .onContinuousHover(coordinateSpace: .named("board")) { phase in
                    guard case .active(let p) = phase else { (hover, hoverWheel) = (nil, false); return }
                    let i = slot(at: p), center = hypot(p.x - ring / 2, p.y - ring / 2) <= inner
                    if hover != i { hover = i }
                    if hoverWheel != center { hoverWheel = center }
                }
                shelf
            }
            .frame(width: ring)
            .coordinateSpace(name: "board")
            .overlay(alignment: .topLeading) { ghost }
            detail
        }
    }

    @ViewBuilder private var ghost: some View {
        if let drag {
            VStack(spacing: 4) {
                Image(systemName: drag.kind.symbol).font(.system(size: 20)).frame(height: 22)
                Text(drag.kind.shortTitle).font(.system(size: 11, weight: .semibold))
            }
            .frame(width: 76, height: 60)
            .background(RoundedRectangle(cornerRadius: 12).fill(Theme.fill))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.accent, lineWidth: 1.5))
            .shadow(color: .black.opacity(0.4), radius: 8, y: 3)
            .position(drag.at)
            .allowsHitTesting(false)
        }
    }

    private func dragging(_ k: ShapeKind, fromRing: Bool) -> some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .named("board"))
            .onChanged { drag = (k, fromRing, $0.location) }
            .onEnded { v in
                drag = nil
                model.select(k)
                if let i = slot(at: v.location) { model.place(k, at: i) }
                else if fromRing, hypot(v.location.x - ring / 2, v.location.y - ring / 2) > ring / 2 { model.removeFromWheel(k) }
            }
    }

    /// 칸 수와 기능 목록
    private var shelf: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Text("칸 수")
                HStack(spacing: 2) {
                    ForEach(Settings.wheelCounts, id: \.self) { n in
                        Button { model.setWheelCount(n) } label: {
                            Text("\(n)").font(.system(size: 13, weight: .semibold)).frame(width: 36, height: 24)
                                .background(Capsule().fill(model.wheelCount == n ? Theme.fill : .clear))
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(model.wheelCount == n ? .white : Theme.dim)
                        .accessibilityLabel("\(n)칸")
                        .accessibilityAddTraits(model.wheelCount == n ? .isSelected : [])
                    }
                }
                .padding(3)
                .background(Capsule().fill(Theme.well))
                Spacer()
                if model.isDefaultWheel {
                    Text("끌어서 넣고, 밖으로 끌어서 빼기").font(.system(size: 12)).foregroundStyle(Theme.dim)
                } else {
                    Button("처음 구성으로") { model.resetWheel() }.buttonStyle(.plain)
                        .font(.system(size: 12)).foregroundStyle(Theme.dim)
                }
            }
            .frame(height: 30)
            HStack(spacing: 4) { ForEach(ShapeKind.allCases, id: \.self) { tile($0) } }
        }
    }

    private func tile(_ k: ShapeKind) -> some View {
        let used = model.slot(of: k) != nil, on = !model.wheelSelected && model.kind == k
        return Button { model.select(k) } label: {
            VStack(spacing: 5) {
                Image(systemName: k.symbol).font(.system(size: 18)).frame(height: 22)
                Text(k.shortTitle).font(.system(size: 10, weight: .medium)).lineLimit(1).minimumScaleFactor(0.8)
            }
            .foregroundStyle(used ? Theme.dim : .white)
            .frame(maxWidth: .infinity).frame(height: 68)
            .background(RoundedRectangle(cornerRadius: 10).fill(used ? Theme.well : .white.opacity(0.14)))
            .overlay(alignment: .topTrailing) {
                if used { Image(systemName: "checkmark").font(.system(size: 8, weight: .bold)).foregroundStyle(Theme.accent).padding(6) }
            }
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(on ? Theme.accent : Theme.line, lineWidth: on ? 2 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .highPriorityGesture(dragging(k, fromRing: false))
        .accessibilityLabel("\(k.menuTitle), \(used ? "원형 메뉴에 있음" : "원형 메뉴에 없음")")
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    /// 가운데: 원형 메뉴를 여는 단축키
    private var wheelButton: some View {
        let on = model.wheelSelected
        return Button { model.selectWheel() } label: {
            VStack(spacing: 4) {
                Image(systemName: model.paused ? "pause.fill" : "lasso").font(.system(size: 22))
                    .foregroundStyle(model.paused ? Theme.warn : Theme.accent)
                Text(model.paused ? "일시정지됨" : "원형 메뉴").font(.system(size: 13, weight: .semibold))
                Text(model.wheelHotkey?.display ?? "없음").font(.system(size: 14, weight: .medium))
                    .foregroundStyle(model.paused ? Theme.dim : Theme.accent)
            }
            .frame(width: inner * 2 - 8, height: inner * 2 - 8)
            .background(Circle().fill(on ? Theme.fill.opacity(0.5) : Theme.well))
            .background(Circle().fill(.white.opacity(hoverWheel ? 0.15 : 0)))
            .overlay(Circle().stroke(on ? Theme.accent : Theme.line, lineWidth: on ? 2 : 1))
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("원형 메뉴, 단축키 \(model.wheelHotkey?.display ?? "없음")")
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    @ViewBuilder private func slotView(_ i: Int) -> some View {
        if let k = model.wheelSlots[i] {
            slotButton(i, k) { model.select(k) }.highPriorityGesture(dragging(k, fromRing: true))
        } else {
            slotButton(i, nil) { model.fillEmpty(i) }
        }
    }

    private func slotButton(_ i: Int, _ k: ShapeKind?, action: @escaping () -> Void) -> some View {
        let on = drag != nil ? target == i : (k != nil && !model.wheelSelected && model.kind == k)
        let combo = k.flatMap { model.hotkeys[$0] }
        return Button(action: action) {
            SliceFace(index: i, count: model.wheelCount, kind: k, combo: combo, on: on, hover: hover == i && drag == nil,
                      dimmed: model.paused, showsPlus: true, ring: ring, inner: inner)
                .opacity(drag?.fromRing == true && drag?.kind == k ? 0.4 : 1)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(k.map { "\($0.menuTitle), 단축키 \(combo?.display ?? "없음")" } ?? "빈 칸, 고른 기능 넣기")
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private var detailTitle: String {
        if model.wheelSelected { return "원형 메뉴" }
        return model.kind == .recapture ? "같은 영역 다시 캡처" : model.kind.menuTitle
    }

    private var detail: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Image(systemName: model.wheelSelected ? "circle.hexagongrid" : model.kind.symbol).font(.system(size: 26)).foregroundStyle(Theme.accent).frame(height: 30)
                Text(detailTitle).font(.system(size: 18, weight: .semibold))
                Text(model.wheelSelected ? "마우스 자리에 이 원을 띄웁니다. 클릭하거나, 누른 채 움직였다가 떼서 고릅니다." : model.kind.summary).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
            }
            .frame(height: 112, alignment: .topLeading)

            Button { model.recording ? model.stopRecording() : model.startRecording() } label: {
                Group {
                    if model.recording { Text("새 조합을 누르세요").font(.system(size: 14)) }
                    else { Text(model.currentCombo?.display ?? "없음").font(.system(size: 24, weight: .medium)) }
                }
                .frame(maxWidth: .infinity).frame(height: 56)
                .background(RoundedRectangle(cornerRadius: 10).fill(Theme.well))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(model.recording ? Theme.accent : Theme.line, lineWidth: model.recording ? 2 : 1))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("단축키 바꾸기")

            noteView.font(.system(size: 12)).frame(maxWidth: .infinity, alignment: .leading)
            Spacer(minLength: 0)
            Divider().overlay(Theme.line)
            if model.wheelSelected {
                VStack(alignment: .leading, spacing: 8) {
                    Text("추천 단축키")
                    HStack(spacing: 8) {
                        ForEach(Settings.wheelPresets, id: \.display) { c in
                            SoftButton(c.display, primary: model.wheelHotkey?.sameKeys(as: c) == true) { model.useWheelPreset(c) }
                        }
                    }
                }
            } else {
                HStack {
                    Text(model.slot(of: model.kind) != nil ? "원형 메뉴에 있음" : "원형 메뉴에 없음")
                    Spacer()
                    if model.slot(of: model.kind) != nil {
                        SoftButton("빼기") { model.removeFromWheel(model.kind) }.fixedSize()
                    } else if let i = model.emptySlot {
                        SoftButton("넣기", primary: true) { model.place(model.kind, at: i) }.fixedSize()
                    } else {
                        Text("끌어서 바꾸기").font(.system(size: 12)).foregroundStyle(Theme.dim)
                    }
                }
                .frame(height: 30)
                Divider().overlay(Theme.line)
                HStack {
                    Text("원형 메뉴 단축키")
                    Spacer()
                    SoftButton("\(model.wheelHotkey?.display ?? "없음")  바꾸기") { model.selectWheel() }.fixedSize()
                }
                Divider().overlay(Theme.line)
                VStack(alignment: .leading, spacing: 8) {
                    Text("한 번에 바꾸기")
                    HStack(spacing: 8) {
                        SoftButton("⌥1~8") { model.setAll(modifier: optionKey) }
                        SoftButton("⌘1~8") { model.setAll(modifier: cmdKey) }
                    }
                }
            }
            Divider().overlay(Theme.line)
            ToggleRow(title: "단축키 일시정지", isOn: Binding(get: { model.paused }, set: { model.setPaused($0) }))
        }
        .padding(18)
        .frame(maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 14).fill(Theme.card))
    }

    @ViewBuilder private var noteView: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch model.note {
            case .warning(let t):
                Text(t).foregroundStyle(Theme.warn)
            case .reserved(let c, let what):
                Text("\(c.display) 는 \(what)에 쓰는 조합입니다. 그래도 쓰면 LassoCap 이 대신 실행됩니다.").foregroundStyle(Theme.warn)
                SoftButton("그래도 쓰기") { model.useReserved() }
            case .bulk(let t):
                Text(t).foregroundStyle(Theme.accent)
                SoftButton("되돌리기") { model.undoBulk() }
            case nil:
                if model.recording { Text("ESC 로 취소").foregroundStyle(Theme.dim) }
                else if let s = model.sideEffect { Text(s).foregroundStyle(Theme.dim) }
                else { Text("눌러서 바꾸기").foregroundStyle(Theme.dim) }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - 스타일

private struct StyleTab: View {
    @ObservedObject var model: SettingsModel
    private var color: CGColor { Settings.color(hex: model.strokeHex) }

    var body: some View {
        VStack(spacing: 14) {
            ToolbarCard(model: model)
            Card("선과 화살표", trailing: AnyView(Text(model.toolbarPattern ? "종류는 캡처 중에 F 로도 바꿉니다." : "").font(.system(size: 12)).foregroundStyle(Theme.dim))) {
                HStack(spacing: 16) {
                    sample
                    VStack(spacing: 8) {
                        row("굵기", LineWeight.allCases, title: \.title, picked: $model.lineWeight) { weight in
                            line(width: weight.points, pattern: .solid)
                        }
                        row("종류", LinePattern.allCases, title: \.title, picked: $model.linePattern) { pattern in
                            line(width: 3, pattern: pattern)
                        }
                        row("화살표", ArrowStyle.allCases, title: \.title, picked: $model.arrowStyle) { style in
                            StylePreview.image(Self.choiceSize) { ctx in
                                Annotations.draw([Annotations.arrow(CGPoint(x: 10, y: 10), CGPoint(x: 74, y: 10), width: 3,
                                                                    color: color, style: style)], in: ctx)
                            }
                        }
                    }
                }
            }
            HStack(spacing: 14) {
                Card("모양 바깥") {
                    HStack(spacing: 10) {
                        Choice(title: "흰색", on: model.fillWhite) { model.fillWhite = true } preview: { outside(white: true) }
                        Choice(title: "투명", on: !model.fillWhite) { model.fillWhite = false } preview: { outside(white: false) }
                    }
                }
                .frame(width: 244)
                HStack(spacing: 16) {
                    StylePreview.mosaic(block: model.mosaicBlock).clipShape(RoundedRectangle(cornerRadius: 8))
                    VStack(alignment: .leading, spacing: 6) {
                        Text("모자이크 강도").font(.system(size: 15, weight: .semibold))
                        Spacer(minLength: 0)
                        Slider(value: $model.mosaicBlock, in: Settings.mosaicRange)
                            .accessibilityLabel("모자이크 강도")
                        HStack { Text("보통"); Spacer(); Text("강하게") }.font(.system(size: 12)).foregroundStyle(Theme.dim)
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(RoundedRectangle(cornerRadius: 14).fill(Theme.card))
            }
        }
        .fixedSize(horizontal: false, vertical: true)   // 카드가 늘어나 속이 비지 않게
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private static let choiceSize = CGSize(width: 84, height: 20)

    private func line(width: CGFloat, pattern: LinePattern) -> some View {
        StylePreview.image(Self.choiceSize) { ctx in
            Annotations.draw([Annotations.line(CGPoint(x: 10, y: 10), CGPoint(x: 74, y: 10), width: width, color: color, pattern: pattern)], in: ctx)
        }
    }

    /// 고른 굵기·종류·화살표가 모두 들어간 완성 모습
    private var sample: some View {
        StylePreview.image(CGSize(width: 200, height: 170)) { ctx in
            let w = model.lineWeight.points, p = model.linePattern
            Annotations.draw([
                Annotations.box(CGPoint(x: 16, y: 100), CGPoint(x: 90, y: 154), square: false, width: w, color: color, pattern: p),
                Annotations.ellipse(CGPoint(x: 110, y: 100), CGPoint(x: 184, y: 154), square: false, width: w, color: color, pattern: p),
                Annotations.arrow(CGPoint(x: 20, y: 62), CGPoint(x: 180, y: 62), width: w, color: color, style: model.arrowStyle, pattern: p),
                Annotations.line(CGPoint(x: 20, y: 24), CGPoint(x: 180, y: 24), width: w, color: color, pattern: p),
            ], in: ctx)
        }
        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.well))
        .accessibilityHidden(true)
    }

    private func row<T: Hashable, P: View>(_ name: String, _ items: [T], title: KeyPath<T, String>, picked: Binding<T>,
                                           @ViewBuilder preview: @escaping (T) -> P) -> some View {
        HStack(spacing: 8) {
            Text(name).font(.system(size: 12)).foregroundStyle(Theme.dim).frame(width: 40, alignment: .leading)
            ForEach(items, id: \.self) { item in
                Choice(title: item[keyPath: title], on: picked.wrappedValue == item) { picked.wrappedValue = item } preview: { preview(item) }
            }
        }
    }

    private func outside(white: Bool) -> some View {
        StylePreview.image(CGSize(width: 96, height: 44)) { ctx in
            if white {
                ctx.setFillColor(gray: 1, alpha: 1)
                ctx.fill(CGRect(x: 0, y: 0, width: 96, height: 44))
            } else {
                for y in 0..<7 { for x in 0..<14 {
                    ctx.setFillColor(gray: (x + y) % 2 == 0 ? 0.55 : 0.42, alpha: 1)
                    ctx.fill(CGRect(x: x * 7, y: y * 7, width: 7, height: 7))
                } }
            }
            ctx.setFillColor(red: 0.42, green: 0.66, blue: 0.9, alpha: 1)
            ctx.fillEllipse(in: CGRect(x: 12, y: 3, width: 72, height: 38))
        }
        .clipShape(RoundedRectangle(cornerRadius: 5))
    }
}

/// 캡처 툴바 구성. 실제 막대와 같은 크기로 그려 놓고 거기서 바로 끌어 넣고 뺀다.
private struct ToolbarCard: View {
    @ObservedObject var model: SettingsModel
    /// 끌고 있는 것. at 은 카드 안쪽(막대 + 뺀 도구) 좌표.
    @State private var drag: (item: ToolbarItem, at: CGPoint)?
    @State private var hover: ToolbarItem?
    private static let width: CGFloat = 708

    private var layout: ToolbarLayout { model.toolbarLayout }
    private var barX: CGFloat { (Self.width - layout.width) / 2 }

    /// 막대 근처에 놓았으면 끼어들 자리, 벗어났으면 nil
    private func gap(at p: CGPoint) -> Int? {
        let bar = CGRect(x: barX, y: 0, width: layout.width, height: ToolbarLayout.height).insetBy(dx: -24, dy: -8)
        return bar.contains(p) ? layout.gap(at: p.x - barX) : nil
    }

    var body: some View {
        Card("캡처 툴바", trailing: AnyView(trailing)) {
            VStack(spacing: 12) {
                bar
                shelf
            }
            .frame(width: Self.width)
            .coordinateSpace(name: "toolbar")
            .overlay(alignment: .topLeading) { ghost }
        }
        .zIndex(1)   // 끄는 그림이 아래 카드에 가리지 않게
    }

    private var trailing: some View {
        HStack(spacing: 14) {
            if model.toolbarRefused {
                Text("그리는 도구는 하나 이상 있어야 합니다.").foregroundStyle(Theme.warn)
            } else {
                Text("끌어서 순서 바꾸기, 밖으로 끌어서 빼기, 색은 눌러서 바꾸기").foregroundStyle(Theme.dim)
            }
            if model.palette != Settings.defaultPalette { link("기본 색으로") { model.resetColors() } }
            if !model.isDefaultToolbar { link("처음 구성으로") { model.resetToolbar() } }
        }
        .font(.system(size: 12))
    }

    private func link(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(title, action: action).buttonStyle(.plain).foregroundStyle(Theme.accent)
    }

    // MARK: 막대

    private var bar: some View {
        ZStack(alignment: .topLeading) {
            Capsule().fill(Theme.well)
            ForEach(Array(model.toolbarTools.enumerated()), id: \.element) { i, t in
                cell(.tool(t), width: ToolbarLayout.tool.width).offset(x: layout.toolX(i), y: 5)
            }
            ForEach(layout.separators, id: \.self) { x in
                Rectangle().fill(.white.opacity(0.25)).frame(width: 1, height: ToolbarLayout.color).offset(x: x - 0.5, y: 8)
            }
            if model.toolbarPattern { cell(.pattern, width: ToolbarLayout.pattern).offset(x: layout.patternX, y: 5) }
            ForEach(0..<model.palette.count, id: \.self) { i in swatch(i).offset(x: layout.colorX(i) - 5, y: 3) }
            if let drag, case .tool = drag.item, let g = gap(at: drag.at) {
                Capsule().fill(Theme.accent).frame(width: 3, height: 30)
                    .offset(x: layout.toolX(g) - ToolbarLayout.toolGap / 2 - 1.5, y: 4)
            }
        }
        .frame(width: layout.width, height: ToolbarLayout.height, alignment: .topLeading)
        .frame(maxWidth: .infinity)
    }

    /// 버튼이라야 창이 뒤에 있을 때도 첫 끌기를 받는다. 누르기만 하면 아무 일도 없다.
    private func cell(_ item: ToolbarItem, width: CGFloat) -> some View {
        Button {} label: {
            icon(item, size: 14)
                .frame(width: width, height: ToolbarLayout.tool.height)
                .overlay(alignment: .bottomTrailing) {
                    Text(item.keyLabel).font(.system(size: 8, weight: .bold)).foregroundStyle(.white.opacity(0.75)).padding(.trailing, 2)
                }
                .background(RoundedRectangle(cornerRadius: 6).fill(.white.opacity(hover == item && drag == nil ? 0.18 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(drag?.item == item ? 0.3 : 1)
        .onHover { hover = $0 ? item : (hover == item ? nil : hover) }
        .help("\(item.title) (\(item.keyLabel))")
        .highPriorityGesture(dragging(item))
        .accessibilityLabel("\(item.title), 툴바에 있음")
        .accessibilityAction(named: "빼기") { model.removeFromToolbar(item) }
    }

    @ViewBuilder private func icon(_ item: ToolbarItem, size: CGFloat) -> some View {
        switch item {
        case .tool(let t):
            // 글자 도구 그림이 한글에서 "가가"로 바뀌지 않게. 캡처 화면은 "Aa" 다.
            Image(systemName: t.symbol).font(.system(size: size, weight: .semibold)).environment(\.locale, Locale(identifier: "en"))
        case .pattern:
            StylePreview.image(CGSize(width: 38, height: 16)) { ctx in
                Annotations.draw([Annotations.line(CGPoint(x: 4, y: 8), CGPoint(x: 34, y: 8), width: 2.5,
                                                   color: CGColor(gray: 1, alpha: 1), pattern: model.linePattern)], in: ctx)
            }
        }
    }

    private func swatch(_ i: Int) -> some View {
        let on = model.palette[i] == model.strokeHex
        return Button { model.editColor(i) } label: {
            Circle().fill(Color(cgColor: Settings.color(hex: model.palette[i])))
                .frame(width: ToolbarLayout.color, height: ToolbarLayout.color)
                .padding(3)
                .overlay(Circle().stroke(on ? .white : .white.opacity(0.3), lineWidth: on ? 2.5 : 1))
                .padding(2)
                .overlay(alignment: .topLeading) {
                    Text("\(i + 1)").font(.system(size: 9, weight: .bold)).frame(width: 12, height: 12).background(Circle().fill(.black.opacity(0.85)))
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(i + 1)번 색 바꾸기")
        .accessibilityLabel("\(i + 1)번 색 #\(model.palette[i]) 바꾸기")
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    // MARK: 뺀 도구

    private var shelf: some View {
        HStack(spacing: 4) {
            Text("뺀 도구").font(.system(size: 12)).foregroundStyle(Theme.dim).frame(width: 50, alignment: .leading)
            if model.toolbarRemoved.isEmpty {
                Text("없음").font(.system(size: 12)).foregroundStyle(Theme.dim)
            }
            ForEach(model.toolbarRemoved, id: \.self) { item in
                Button { model.putInToolbar(item) } label: { tile(item) }
                    .buttonStyle(.plain)
                    .opacity(drag?.item == item ? 0.3 : 1)
                    .highPriorityGesture(dragging(item))
                    .help("눌러서 넣기")
                    .accessibilityLabel("\(item.title), 툴바에 넣기")
            }
            Spacer(minLength: 0)
        }
        .frame(height: 44)
    }

    private func tile(_ item: ToolbarItem) -> some View {
        VStack(spacing: 3) {
            icon(item, size: 13).frame(height: 17)
            Text(item.title).font(.system(size: 10, weight: .medium)).lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(width: 54, height: 44)
        .background(RoundedRectangle(cornerRadius: 9).fill(.white.opacity(0.14)))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(Theme.line))
        .contentShape(Rectangle())
    }

    @ViewBuilder private var ghost: some View {
        if let drag {
            tile(drag.item)
                .background(RoundedRectangle(cornerRadius: 9).fill(Theme.fill))
                .shadow(color: .black.opacity(0.4), radius: 8, y: 3)
                .position(drag.at)
                .allowsHitTesting(false)
        }
    }

    private func dragging(_ item: ToolbarItem) -> some Gesture {
        DragGesture(minimumDistance: 5, coordinateSpace: .named("toolbar"))
            .onChanged { drag = (item, $0.location) }
            .onEnded { v in
                drag = nil
                if let g = gap(at: v.location) { model.putInToolbar(item, gap: g) }
                else if model.inToolbar(item) { model.removeFromToolbar(item) }
            }
    }
}

/// 설정 미리보기 그림. 실제 캡처와 같은 그리기 함수를 써서 고른 값이 결과와 다르게 보이지 않게 한다.
enum StylePreview {
    static func render(_ size: CGSize, _ draw: (CGContext) -> Void) -> CGImage? {
        let k: CGFloat = 2
        guard let ctx = CGContext(data: nil, width: Int(size.width * k), height: Int(size.height * k), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.scaleBy(x: k, y: k)
        draw(ctx)
        return ctx.makeImage()
    }

    @ViewBuilder static func image(_ size: CGSize, _ draw: (CGContext) -> Void) -> some View {
        if let img = render(size, draw) { Image(decorative: img, scale: 2) }
    }

    static let mosaicSize = CGSize(width: 312, height: 112)

    private static let sample = render(mosaicSize) { ctx in
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(CGRect(origin: .zero, size: mosaicSize))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        let attr: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 18, weight: .medium), .foregroundColor: NSColor(white: 0.13, alpha: 1)]
        for (i, t) in [("전화", "010-1234-5678"), ("메일", "hello@example.com")].enumerated() {
            let y = 64 - CGFloat(i) * 42
            (t.0 as NSString).draw(at: CGPoint(x: 20, y: y), withAttributes: attr)
            (t.1 as NSString).draw(at: CGPoint(x: 84, y: y), withAttributes: attr)
        }
        NSGraphicsContext.restoreGraphicsState()
    }

    static func mosaicImage(block: Double) -> CGImage? {
        guard let sample else { return nil }
        return render(mosaicSize) { ctx in
            ctx.draw(sample, in: CGRect(origin: .zero, size: mosaicSize))
            if let s = Annotations.mosaic(CGPoint(x: 78, y: 10), CGPoint(x: 298, y: 102), screenImage: sample, screenSize: mosaicSize,
                                          block: CGFloat(block)) { Annotations.draw([s], in: ctx) }
        }
    }

    @ViewBuilder static func mosaic(block: Double) -> some View {
        if let img = mosaicImage(block: block) { Image(decorative: img, scale: 2) }
    }
}

// MARK: - 권한

private struct PermissionTab: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        VStack(spacing: 16) {
            row("rectangle.dashed.badge.record", "화면 기록", "캡처와 녹화에 꼭 필요합니다. 켠 뒤에도 안 되면 LassoCap 을 다시 실행하세요.",
                status: model.screenAllowed ? "허용됨" : "꺼져 있음", ok: model.screenAllowed, pane: "Privacy_ScreenCapture")
            row("menubar.dock.rectangle", "바탕화면 폴더", "녹화 파일을 저장하고 목록을 보여 주는 데 씁니다. 처음 쓸 때 macOS 가 물어봅니다.",
                status: nil, ok: true, pane: "Privacy_FilesAndFolders")
            Spacer()
        }
    }

    private func row(_ symbol: String, _ title: String, _ text: String, status: String?, ok: Bool, pane: String) -> some View {
        HStack(spacing: 16) {
            Image(systemName: symbol).font(.system(size: 24)).foregroundStyle(Theme.accent).frame(width: 36)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(title).font(.system(size: 15, weight: .semibold))
                    if let status {
                        Label(status, systemImage: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .font(.system(size: 12, weight: .medium)).foregroundStyle(ok ? Theme.accent : Theme.warn)
                    }
                }
                Text(text).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            SoftButton("시스템 설정 열기") { model.openPrivacy(pane) }.fixedSize()
        }
        .padding(18)
        .background(RoundedRectangle(cornerRadius: 14).fill(Theme.card))
    }
}

// MARK: - 정보

private struct AboutTab: View {
    @ObservedObject var model: SettingsModel

    private var status: String {
        switch model.update {
        case .idle: return "새 버전이 있는지 확인할 수 있습니다."
        case .checking: return "확인하는 중…"
        case .upToDate: return "최신 버전입니다."
        case .available(let r): return "새 버전 \(r.version) 이 있습니다."
        case .installing(let step): return "업데이트 중: \(step)"
        case .failed(let m): return m
        }
    }

    private var busy: Bool {
        switch model.update {
        case .checking, .installing: return true
        default: return false
        }
    }

    var body: some View {
        VStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 16) {
                    Image(systemName: "lasso").font(.system(size: 30)).foregroundStyle(Theme.accent).frame(width: 44)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("LassoCap \(Updater.shared.currentVersion)").font(.system(size: 17, weight: .semibold))
                        Text(status).foregroundStyle(Theme.dim)
                    }
                    Spacer()
                    if case .available(let r) = model.update {
                        SoftButton("\(r.version) 으로 업데이트", primary: true) { model.installUpdate() }.fixedSize()
                    } else {
                        SoftButton("업데이트 확인", primary: true) { model.checkUpdate() }.fixedSize().disabled(busy)
                    }
                }
                if case .available(let r) = model.update, !r.notes.isEmpty {
                    ScrollView {
                        Text(r.notes.trimmingCharacters(in: .whitespacesAndNewlines)).foregroundStyle(Theme.dim)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 130)
                }
                Divider().overlay(Theme.line)
                ToggleRow(title: "하루 한 번 자동으로 새 버전 확인", isOn: $model.autoCheck)
            }
            .padding(18)
            .background(RoundedRectangle(cornerRadius: 14).fill(Theme.card))

            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("메뉴바에 아이콘이 안 보일 때").font(.system(size: 14, weight: .semibold))
                    Text("노치에 가려졌거나 메뉴 막대 설정에서 꺼졌을 수 있습니다. 응용 프로그램에서 LassoCap 을 한 번 더 열면 이 창이 뜹니다.")
                        .foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                SoftButton("LassoCap 종료") { NSApp.terminate(nil) }.fixedSize()
            }
            .padding(18)
            .background(RoundedRectangle(cornerRadius: 14).fill(Theme.card))
            Spacer()
        }
    }
}

// MARK: - 공통 조각

private struct Card<Content: View>: View {
    let title: String
    let trailing: AnyView?
    let content: Content

    init(_ title: String, trailing: AnyView? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.trailing = trailing
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack { Text(title).font(.system(size: 15, weight: .semibold)); Spacer(); trailing }
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 14).fill(Theme.card))
    }
}

private struct Choice<Preview: View>: View {
    let title: String
    let on: Bool
    let action: () -> Void
    @ViewBuilder let preview: () -> Preview

    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                preview()
                Text(title).font(.system(size: 12)).foregroundStyle(on ? .white : Theme.dim)
            }
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 10).fill(Theme.well))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(on ? Theme.accent : Theme.line, lineWidth: on ? 2 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

private struct ToggleRow: View {
    let title: String
    @Binding var isOn: Bool
    var body: some View {
        HStack {
            Text(title)
            Spacer()
            Toggle(title, isOn: $isOn).labelsHidden().toggleStyle(.switch)
        }
    }
}

private struct SoftButton: View {
    let title: String
    var primary = false
    let action: () -> Void
    init(_ title: String, primary: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.primary = primary
        self.action = action
    }
    var body: some View {
        Button(action: action) {
            Text(title).font(.system(size: 13, weight: .medium))
                .padding(.horizontal, 14).frame(maxWidth: .infinity).frame(height: 30)
                .background(RoundedRectangle(cornerRadius: 8).fill(primary ? Theme.fill : .white.opacity(0.12)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
