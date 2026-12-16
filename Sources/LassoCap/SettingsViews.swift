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

    static func angle(_ i: Int, of count: Int) -> Double { -Double.pi / 2 + Double(i) * 2 * .pi / Double(count) }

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

/// 원의 한 칸. 설정 창과 원형 메뉴가 함께 쓴다.
struct SliceFace: View {
    let kind: ShapeKind
    let combo: KeyCombo?
    let on: Bool
    var hover = false
    var dimmed = false
    let ring: CGFloat
    let inner: CGFloat

    var body: some View {
        let count = ShapeKind.allCases.count, shape = RingSlice(index: kind.digit - 1, count: count, inner: inner)
        let a = RingSlice.angle(kind.digit - 1, of: count), r = (ring / 2 + inner) / 2 + 6
        ZStack {
            shape.fill(on ? Theme.fill.opacity(0.5) : .white.opacity(hover ? 0.15 : 0.08))
            shape.stroke(on ? Theme.accent : Theme.line, lineWidth: on ? 2 : 1)
            VStack(spacing: 5) {
                Image(systemName: kind.symbol).font(.system(size: 21)).frame(height: 24)
                Text(kind.shortTitle).font(.system(size: 13, weight: .semibold))
                Text(combo?.display ?? "없음").font(.system(size: 14, weight: .medium))
                    .foregroundStyle(dimmed ? Theme.dim : Theme.accent)
            }
            .offset(x: r * cos(a), y: r * sin(a))
        }
        .contentShape(shape)
    }
}

private struct ActionsTab: View {
    @ObservedObject var model: SettingsModel
    @State private var hover: ShapeKind?
    @State private var hoverWheel = false
    private let ring: CGFloat = 440, inner: CGFloat = 78

    var body: some View {
        HStack(spacing: 24) {
            ZStack {
                ForEach(ShapeKind.allCases, id: \.self) { slice($0) }
                wheelButton
            }
            .frame(width: ring, height: ring)
            detail
        }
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
        .onHover { hoverWheel = $0 }
        .accessibilityLabel("원형 메뉴, 단축키 \(model.wheelHotkey?.display ?? "없음")")
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func slice(_ k: ShapeKind) -> some View {
        let on = !model.wheelSelected && model.kind == k
        return Button { model.select(k) } label: {
            SliceFace(kind: k, combo: model.hotkeys[k], on: on, hover: hover == k, dimmed: model.paused, ring: ring, inner: inner)
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 ? k : (hover == k ? nil : hover) }
        .accessibilityLabel("\(k.menuTitle), 단축키 \(model.hotkeys[k]?.display ?? "없음")")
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
        Grid(horizontalSpacing: 16, verticalSpacing: 16) {
            GridRow {
                Card("내 색", trailing: AnyView(Button("기본 색으로") { model.resetColors() }.buttonStyle(.plain)
                    .font(.system(size: 12)).foregroundStyle(Theme.dim)
                    .opacity(model.palette == Settings.defaultPalette ? 0 : 1)
                    .disabled(model.palette == Settings.defaultPalette))) {
                    HStack(spacing: 10) { ForEach(0..<model.palette.count, id: \.self) { swatch($0) } }
                    Text("눌러서 색을 바꿉니다. 캡처 중에는 숫자 1~4 로 고릅니다.").font(.system(size: 12)).foregroundStyle(Theme.dim)
                }
                Card("모양 바깥") {
                    HStack(spacing: 10) {
                        Choice(title: "흰색", on: model.fillWhite) { model.fillWhite = true } preview: { outside(white: true) }
                        Choice(title: "투명", on: !model.fillWhite) { model.fillWhite = false } preview: { outside(white: false) }
                    }
                }
            }
            GridRow {
                Card("화살표와 선") {
                    HStack(spacing: 8) {
                        ForEach(ArrowStyle.allCases, id: \.self) { s in
                            Choice(title: s.title, on: model.arrowStyle == s) { model.arrowStyle = s } preview: {
                                StylePreview.image(CGSize(width: 84, height: 44)) { ctx in
                                    Annotations.draw([Annotations.arrow(CGPoint(x: 8, y: 22), CGPoint(x: 76, y: 22),
                                                                        width: model.lineWeight.points, color: color, style: s)], in: ctx)
                                }
                            }
                        }
                    }
                    HStack(spacing: 8) {
                        ForEach(LineWeight.allCases, id: \.self) { w in
                            Choice(title: w.title, on: model.lineWeight == w) { model.lineWeight = w } preview: {
                                StylePreview.image(CGSize(width: 84, height: 18)) { ctx in
                                    ctx.setStrokeColor(color); ctx.setLineWidth(w.points); ctx.setLineCap(.round)
                                    ctx.strokeLineSegments(between: [CGPoint(x: 10, y: 9), CGPoint(x: 74, y: 9)])
                                }
                            }
                        }
                    }
                }
                Card("모자이크 강도") {
                    StylePreview.mosaic(block: model.mosaicBlock)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .frame(maxWidth: .infinity)
                    Spacer(minLength: 0)
                    HStack(spacing: 10) {
                        Text("보통").foregroundStyle(Theme.dim)
                        Slider(value: $model.mosaicBlock, in: Settings.mosaicRange)
                            .accessibilityLabel("모자이크 강도")
                        Text("강하게").foregroundStyle(Theme.dim)
                    }
                    .font(.system(size: 12))
                }
            }
        }
    }

    private func swatch(_ i: Int) -> some View {
        let on = model.palette[i] == model.strokeHex
        return Button { model.editColor(i) } label: {
            VStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color(cgColor: Settings.color(hex: model.palette[i])))
                    .frame(height: 100)
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.line, lineWidth: 1))
                    .padding(4)
                    .overlay(RoundedRectangle(cornerRadius: 13).stroke(on ? Theme.accent : .clear, lineWidth: 2))
                Text("\(i + 1)").font(.system(size: 12, weight: on ? .semibold : .regular)).foregroundStyle(on ? .white : Theme.dim)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(i + 1)번 색 #\(model.palette[i]) 바꾸기")
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func outside(white: Bool) -> some View {
        StylePreview.image(CGSize(width: 140, height: 112)) { ctx in
            if white {
                ctx.setFillColor(gray: 1, alpha: 1)
                ctx.fill(CGRect(x: 0, y: 0, width: 140, height: 112))
            } else {
                for y in 0..<16 { for x in 0..<20 {
                    ctx.setFillColor(gray: (x + y) % 2 == 0 ? 0.55 : 0.42, alpha: 1)
                    ctx.fill(CGRect(x: x * 7, y: y * 7, width: 7, height: 7))
                } }
            }
            ctx.setFillColor(red: 0.42, green: 0.66, blue: 0.9, alpha: 1)
            ctx.fillEllipse(in: CGRect(x: 4, y: 4, width: 132, height: 104))
        }
        .clipShape(RoundedRectangle(cornerRadius: 5))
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
            Spacer(minLength: 0)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
