import AppKit
import Carbon.HIToolbox

/// 도구별 설정을 비워 처음 값에서 시험하고, 끝나면 되돌린다.
struct ToolStyleBackup {
    private static let prefixes = ["linePattern", "lineWeight", "markSize", "fillStyle", "stampKind", "spotShape", "spotDim", "blurRadius", "shapeTool", "toolbarKnown",
                                   "textFace", "textWeight", "textSize"]
    private static var keys: [String] {
        UserDefaults.standard.dictionaryRepresentation().keys.filter { k in prefixes.contains { k == $0 || k.hasPrefix($0 + ".") } }
    }
    private let saved: [String: Any]

    init() {
        saved = Dictionary(uniqueKeysWithValues: Self.keys.compactMap { k in UserDefaults.standard.object(forKey: k).map { (k, $0) } })
        Self.keys.forEach(UserDefaults.standard.removeObject)
    }

    func restore() {
        Self.keys.forEach(UserDefaults.standard.removeObject)
        saved.forEach { UserDefaults.standard.set($1, forKey: $0) }
    }
}

/// 설정 창 검증: 단축키 바꾸기 규칙, 스타일 값이 캡처에 쓰이는지, 실제 클릭, 탭별 그림.
@MainActor
enum SettingsSelfTest {
    static func run(outDir: String) -> Int {
        var failures = 0
        func check(_ name: String, _ ok: Bool) {
            if !ok { failures += 1 }
            print("\(ok ? "PASS" : "FAIL") 설정 \(name)")
        }
        let s = Settings.shared
        let wheelBefore = (UserDefaults.standard.object(forKey: "wheelCount"), UserDefaults.standard.object(forKey: "wheelSlots"))
        let savedWheel = UserDefaults.standard.data(forKey: "wheelHotkey")
        let saved = (s.hotkeys, s.hotkeysPaused, s.palette, s.strokeColorHex, s.fillWhite, s.arrowStyle, s.mosaicBlock)
        defer {
            UserDefaults.standard.set(savedWheel, forKey: "wheelHotkey")
            UserDefaults.standard.set(wheelBefore.0, forKey: "wheelCount")
            UserDefaults.standard.set(wheelBefore.1, forKey: "wheelSlots")
            (s.hotkeys, s.hotkeysPaused, s.palette, s.strokeColorHex) = (saved.0, saved.1, saved.2, saved.3)
            (s.fillWhite, s.arrowStyle, s.mosaicBlock) = (saved.4, saved.5, saved.6)
        }
        let styleBefore = ToolStyleBackup()
        defer { styleBefore.restore() }
        let ud = UserDefaults.standard, toolbarBefore = (ud.object(forKey: "toolbarTools"), ud.object(forKey: "toolbarPattern"), ud.object(forKey: "annotationTool"))
        defer {
            ud.set(toolbarBefore.0, forKey: "toolbarTools")
            ud.set(toolbarBefore.1, forKey: "toolbarPattern")
            ud.set(toolbarBefore.2, forKey: "annotationTool")
        }
        s.toolbarTools = AnnotationTool.slots
        s.toolbarPattern = true
        s.resetHotkeys()
        UserDefaults.standard.removeObject(forKey: "wheelCount")
        UserDefaults.standard.removeObject(forKey: "wheelSlots")
        s.hotkeysPaused = false
        s.palette = Settings.defaultPalette
        s.strokeColorHex = "FF2626"
        (s.fillWhite, s.arrowStyle, s.mosaicBlock) = (true, .filled, 10)

        var registered = 0, unregistered = 0
        var fail: [String] = []
        let wc = SettingsWindowController(register: { registered += 1; return fail }, unregister: { unregistered += 1 })
        let m = wc.model
        guard let w = wc.window, let content = w.contentView else { return 1 }
        func key(_ code: Int, _ flags: NSEvent.ModifierFlags, _ chars: String) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: w.windowNumber, context: nil,
                             characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: UInt16(code))!
        }
        func spin(_ t: TimeInterval = 0.25) { RunLoop.main.run(until: Date().addingTimeInterval(t)) }
        func click(_ x: CGFloat, _ yFromTop: CGFloat) {
            let p = CGPoint(x: x, y: content.bounds.height - yFromTop)
            for t in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                w.sendEvent(NSEvent.mouseEvent(with: t, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
                spin(0.05)
            }
            spin()
        }
        func shot(_ name: String) {
            spin()
            content.layoutSubtreeIfNeeded()
            guard let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds) else { return }
            content.cacheDisplay(in: content.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: outDir).appendingPathComponent(name))
        }

        // MARK: 단축키
        m.select(.ellipse)
        m.startRecording()
        check("녹화를 시작하면 전역 단축키를 내림", m.recording && unregistered == 1)
        m.pressed(key(kVK_ANSI_A, [], "a"))
        check("수정키 없는 키는 안 받음", m.recording && s.hotkeys[.ellipse] == Settings.defaultHotkeys[.ellipse])
        m.pressed(key(kVK_ANSI_1, [.option], "¡"))
        check("다른 기능이 쓰는 조합은 안 받음", m.recording && s.hotkeys[.ellipse] == Settings.defaultHotkeys[.ellipse])
        m.pressed(key(kVK_Space, [.command], " "))
        var warned = false
        if case .reserved = m.note { warned = true }
        check("시스템 조합은 경고하고 저장하지 않음", warned && m.recording && s.hotkeys[.ellipse] == Settings.defaultHotkeys[.ellipse])
        m.useReserved()
        check("'그래도 쓰기'를 누르면 저장", !m.recording && s.hotkeys[.ellipse]?.display == "⌘Space" && registered == 1)
        m.startRecording()
        m.pressed(key(kVK_ANSI_K, [.command, .shift], "k"))
        check("새 조합 저장 후 다시 등록", !m.recording && s.hotkeys[.ellipse]?.display == "⇧⌘K" && registered == 2)
        m.startRecording()
        m.pressed(key(kVK_Escape, [], "\u{1B}"))
        check("ESC 는 취소, 단축키 다시 켜짐", !m.recording && s.hotkeys[.ellipse]?.display == "⇧⌘K" && registered == 3)
        m.startRecording()
        wc.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification))
        check("녹화 중 창을 떠나면 단축키가 꺼진 채 남지 않음", !m.recording && registered == 4)
        m.setAll(modifier: cmdKey)
        let all = ShapeKind.allCases.allSatisfy { s.hotkeys[$0]?.display == "⌘\($0.digitKey)" }
        m.undoBulk()
        check("한 번에 바꾸고 되돌리기", all && s.hotkeys[.ellipse]?.display == "⇧⌘K" && s.hotkeys[.record]?.display == "⌥8")
        fail = ["창 ⌥7"]
        m.setPaused(true)
        var told = false
        if case .warning(let t) = m.note { told = t.contains("⌥7") }
        check("등록 실패를 창 안에서 알림", told && s.hotkeysPaused)
        fail = []
        m.setPaused(false)

        // MARK: 원형 메뉴 단축키
        check("원형 메뉴 기본값 ⌥C", s.wheelHotkey?.display == "⌥C" && m.wheelHotkey?.display == "⌥C")
        m.select(.window)
        m.startRecording()
        m.pressed(key(kVK_ANSI_C, [.option], "ç"))
        check("기능에 원형 메뉴 조합은 안 받음", m.recording && s.hotkeys[.window]?.display == "⌥7")
        m.selectWheel()
        m.startRecording()
        m.pressed(key(kVK_ANSI_7, [.option], "¶"))
        let refused = m.recording && s.wheelHotkey?.display == "⌥C"
        m.pressed(key(kVK_ANSI_3, [.command], "3"))
        check("원형 메뉴 단축키를 바꾸고, 기능이 쓰는 조합은 안 받음", refused && !m.recording && s.wheelHotkey?.display == "⌘3" && s.hotkeys[.window]?.display == "⌥7")
        m.setAll(modifier: cmdKey)
        let yielded = s.wheelHotkey == nil && m.wheelHotkey == nil
        m.undoBulk()
        check("한 번에 바꾸다 겹치면 원형 메뉴가 비켜나고, 되돌리면 돌아옴", yielded && m.wheelHotkey?.display == "⌘3")

        m.useWheelPreset(Settings.wheelPresets[2])
        let cmdT = s.wheelHotkey?.display == "⌘T" && m.sideEffect?.contains("새 탭") == true
        m.useWheelPreset(Settings.wheelPresets[0])
        check("추천 조합: ⌘T 는 새 탭 안내와 함께 저장, 첫 번째는 기본값", cmdT && s.wheelHotkey == Settings.defaultWheelHotkey && m.sideEffect == nil)

        // MARK: 원형 메뉴 구성
        check("구성 기본값은 최근 캡처가 든 8칸", m.wheelCount == 8 && s.wheelSlots == Settings.defaultWheelSlots && m.isDefaultWheel && m.slot(of: .recent) == 5)
        let mine: [ShapeKind?] = [.fullscreen, .rectangle, .scroll, .record, .combine, nil, .freeform, .ellipse]
        let grown = Settings.addingRecent(to: mine, count: 5)
        let hole = Settings.addingRecent(to: [.record, nil, .ellipse, .window, .rectangle, nil, nil, nil], count: 4)
        let shifted = Settings.addingRecent(to: [.fullscreen, .rectangle, .ellipse, .freeform, nil, nil, nil, nil], count: 3)
        let packed: [ShapeKind?] = Array(ShapeKind.allCases.prefix(8))
        let same = Settings.addingRecent(to: packed, count: 8)
        check("꾸민 원에 최근 캡처를 한 번 넣음: 한 칸 늘리거나 빈 칸에, 다 찼으면 그대로",
              grown.1 == 6 && grown.0 == [.fullscreen, .rectangle, .scroll, .record, .combine, .recent, .freeform, .ellipse]
              && hole.1 == 4 && hole.0[1] == .recent && shifted.1 == 4 && shifted.0 == [.fullscreen, .rectangle, .ellipse, .recent, nil, nil, nil, .freeform]
              && same.1 == 8 && same.0 == packed)
        let hkSaved = UserDefaults.standard.data(forKey: "hotkeys")
        let zero = Settings.defaultHotkeys[.recent]!
        UserDefaults.standard.set(try? JSONEncoder().encode(["window": zero]), forKey: "hotkeys")
        check("직접 정한 ⌥0 은 새 기능의 기본값에 밀리지 않음", s.hotkeys[.window] == zero && s.hotkeys[.recent] == nil)
        UserDefaults.standard.set(hkSaved, forKey: "hotkeys")
        m.setWheelCount(4)
        check("4칸으로 줄이면 앞의 4개만", s.wheelCount == 4 && m.visibleSlots == [.fullscreen, .rectangle, .ellipse, .freeform] && m.slot(of: .record) == nil)
        m.place(.record, at: 1)
        m.place(.record, at: 3)
        check("넣기와 칸 맞바꾸기", m.visibleSlots == [.fullscreen, .freeform, .ellipse, .record] && Set(s.wheelSlots.compactMap { $0 }).count == 8)
        m.removeFromWheel(.ellipse)
        m.select(.window)
        m.fillEmpty(2)
        let filled = m.visibleSlots == [.fullscreen, .freeform, .window, .record]
        m.removeFromWheel(.freeform)
        m.fillEmpty(1)
        check("빼고, 빈 칸을 누르면 고른 기능이 들어가고, 이미 있으면 그대로", filled && m.visibleSlots == [.fullscreen, nil, .window, .record])
        m.setWheelCount(1)
        m.setWheelCount(9)
        check("2칸보다 적거나 8칸보다 많게는 안 됨", m.wheelCount == 4)
        m.setWheelCount(5)
        check("홀수 칸도 저장되고, 늘리면 숨었던 칸이 돌아옴", s.wheelCount == 5 && m.visibleSlots == Array(s.wheelSlots.prefix(5)) && m.visibleSlots.count == 5)
        UserDefaults.standard.set(["window", "window", "nope"], forKey: "wheelSlots")
        check("잘못 저장된 구성은 겹치거나 모르는 칸만 비움", s.wheelSlots == [.window, nil, nil, nil, nil, nil, nil, nil])
        m.resetWheel()
        check("처음 구성으로", m.isDefaultWheel && s.wheelCount == 8 && s.wheelSlots == Settings.defaultWheelSlots)

        // MARK: 캡처 툴바 구성
        check("툴바 처음 구성은 도구 전부와 선 종류", m.isDefaultToolbar && m.toolbarRemoved.isEmpty)
        s.annotationTool = .mosaic
        m.removeFromToolbar(.tool(.mosaic))
        m.removeFromToolbar(.pattern)
        check("빼면 저장되고 뺀 목록에 나옴", !s.toolbarTools.contains(.mosaic) && s.toolbarTools.count == 12 && !s.toolbarPattern
              && m.toolbarRemoved == [.tool(.mosaic), .pattern])
        check("마지막에 쓴 도구를 뺐으면 네모로 시작", s.annotationTool == .box)
        m.removeFromToolbar(.tool(.box))
        check("네모도 뺐으면 남은 첫 번째 그리는 도구로 시작", s.annotationTool == .pen)
        m.putInToolbar(.tool(.mosaic), gap: 0)
        let front = s.toolbarTools.first == .mosaic
        m.putInToolbar(.tool(.mosaic), gap: 3)
        let moved3 = Array(s.toolbarTools.prefix(4)) == [.move, .erase, .mosaic, .pen]
        m.putInToolbar(.tool(.mosaic), gap: 2)
        let stay = Array(s.toolbarTools.prefix(4)) == [.move, .erase, .mosaic, .pen]
        m.putInToolbar(.tool(.box))
        check("넣을 자리를 고르고, 옮기고, 누르면 맨 뒤로", front && moved3 && stay && s.toolbarTools.last == .box && Set(s.toolbarTools).count == 13)
        for t in AnnotationTool.slots where t != .pen { m.removeFromToolbar(.tool(t)) }
        m.removeFromToolbar(.tool(.pen))
        check("마지막 그리는 도구는 안 빠지고 이유를 알림", s.toolbarTools == [.pen] && m.toolbarRefused)
        check("뺀 도구가 많아도 한 줄, 처음 구성 막대는 카드 안", ToolbarLayout(toolCount: AnnotationTool.slots.count, showsPattern: true, colorCount: 4).width <= 708)
        ud.removeObject(forKey: "toolbarKnown")
        ud.set(["ellipse", "arrow", "box", "move"], forKey: "toolbarTools")
        check("도형을 묶기 전 구성: 네모·동그라미는 한 칸이 되고, 그 뒤에 생긴 도구는 맨 뒤에 붙음",
              s.toolbarTools == [.box, .arrow, .move, .stamp, .blur, .spotlight])
        s.toolbarTools = [.arrow, .box]
        check("새 도구를 뺀 뒤에는 다시 붙지 않음", s.toolbarTools == [.arrow, .box])
        s.annotationTool = .star
        check("도형 칸이 있으면 별도 마지막 도구로 기억", s.annotationTool == .star)
        ud.set(["arrow", "arrow", "nope", "move"], forKey: "toolbarTools")
        let cleaned = s.toolbarTools == [.arrow, .move]
        ud.set(["move", "erase"], forKey: "toolbarTools")
        check("잘못 저장된 구성: 겹치거나 모르는 것은 버리고, 그릴 게 없으면 처음 구성", cleaned && s.toolbarTools == AnnotationTool.slots)
        m.resetToolbar()
        check("처음 구성으로 돌리면 저장값도 지움(새 도구가 바로 보이게)", m.isDefaultToolbar && !m.toolbarRefused && ud.object(forKey: "toolbarTools") == nil)
        let lay = m.toolbarLayout
        check("막대에서 놓은 자리 → 틈", lay.gap(at: -20) == 0 && lay.gap(at: lay.toolX(0) + 10) == 0 && lay.gap(at: lay.toolX(0) + 20) == 1
              && lay.gap(at: lay.toolX(4) + 10) == 4 && lay.gap(at: 9999) == 13)

        // MARK: 스타일
        check("옛 색이 4칸에 없으면 1번 칸에 남김", Settings.initialPalette(current: "a855f7") == ["A855F7", "FFD600", "22C55E", "2F7BFF"]
              && Settings.initialPalette(current: "22C55E") == Settings.defaultPalette && Settings.initialPalette(current: nil) == Settings.defaultPalette)
        m.setColor("123456", at: 0)
        let follows = s.strokeColorHex == "123456"
        m.setColor("ABCDEF", at: 2)
        check("쓰는 색을 바꾸면 따라오고, 다른 칸은 영향 없음", follows && s.strokeColorHex == "123456" && s.palette == ["123456", "FFD600", "ABCDEF", "2F7BFF"])
        m.resetColors()
        check("기본 색으로", s.palette == Settings.defaultPalette && s.strokeColorHex == "FF2626")
        let a = CGPoint(x: 10, y: 50), b = CGPoint(x: 110, y: 50), red = Settings.color(hex: "FF2626")
        func tri(_ st: ArrowStyle) -> Stroke { Annotations.arrow(a, b, width: 4, color: red, style: st) }
        let wing = CGPoint(x: 94, y: 57), back = CGPoint(x: 26, y: 55)
        check("화살표: 채움은 한쪽, 양쪽은 시작점에도 머리, 선은 채우지 않음",
              tri(.filled).head?.contains(CGPoint(x: 98, y: 53)) == true && tri(.filled).head?.contains(back) == false
              && tri(.double).head?.contains(back) == true && tri(.open).head == nil && tri(.open).hit(wing))
        (m.arrowStyle, m.mosaicBlock, m.fillWhite) = (.double, 24, false)
        ud.set("thin", forKey: "lineWeight")   // 도구별로 나누기 전에 고른 값
        m.bind(\.[weight: .star]).wrappedValue = .bold
        m.bind(\.[pattern: .arrow]).wrappedValue = .dot
        check("굵기와 선 종류는 도구마다 따로, 도형끼리는 함께, 안 고른 도구는 옛 값 그대로",
              s[weight: .box] == .bold && s[weight: .ellipse] == .bold && s[weight: .pen] == .thin && s[pattern: .arrow] == .dot && s[pattern: .line] == .solid)
        check("고른 값이 바로 저장됨", s.arrowStyle == .double && s.mosaicBlock == 24 && !s.fillWhite)
        check("모자이크가 셀수록 칸이 적음", {
            guard let img = StylePreview.mosaicImage(block: 10) else { return false }
            func cells(_ k: CGFloat) -> Int {
                Annotations.mosaic(.zero, CGPoint(x: 240, y: 90), screenImage: img, screenSize: StylePreview.mosaicSize, block: k)?.mosaic?.width ?? 0
            }
            return cells(10) == 24 && cells(30) == 8
        }())

        // MARK: 실제 창에서 클릭과 그림
        _ = ToolStyleBackup()   // 처음 값으로
        (m.arrowStyle, m.mosaicBlock, m.fillWhite) = (.filled, 10, true)
        s.resetHotkeys()
        m.reload()
        w.setFrameOrigin(NSScreen.main?.visibleFrame.origin ?? .zero)
        w.orderFrontRegardless()
        m.select(.rectangle)
        shot("settings-actions.png")
        click(240, 284 - 150)
        check("원의 맨 위 칸을 클릭하면 전체 화면이 골라짐", m.kind == .fullscreen)
        click(240 + 150, 284)
        check("원의 오른쪽 칸을 클릭하면 원이 골라짐", m.kind == .ellipse)
        // 8칸 모두, 그리고 가운데 단추 모서리와 맞닿는 안쪽 구석까지 눌리는지
        var hit: [ShapeKind] = []
        for radius in [150.0, 95.0] {
            for i in 0..<8 {
                m.selectWheel()
                let a = RingSlice.angle(i, of: 8)
                click(240 + radius * cos(a), 284 + radius * sin(a))
                if !m.wheelSelected { hit.append(m.kind) }
            }
        }
        check("8칸이 바깥쪽·안쪽 모두 눌림", hit == (Settings.defaultWheelSlots + Settings.defaultWheelSlots).compactMap { $0 })
        click(240, 284)
        check("원의 가운데를 클릭하면 원형 메뉴가 골라짐", m.wheelSelected)
        shot("settings-wheel.png")
        click(240 + 150, 284)
        click(622, 234)
        let armed = m.recording
        shot("settings-recording.png")
        w.sendEvent(key(kVK_ANSI_G, [.option], "©"))
        check("단축키 칸을 클릭하고 ⌥G 를 누르면 바뀜", armed && !m.recording && s.hotkeys[.ellipse]?.display == "⌥G")
        click(622, 234)
        let took = w.performKeyEquivalent(with: key(kVK_ANSI_J, [.command], "j"))
        check("⌘ 조합도 창이 받음", took && s.hotkeys[.ellipse]?.display == "⌘J")
        click(350, 32)
        check("위 탭을 클릭하면 스타일로 바뀜", m.tab == .style)
        m.tab = .actions
        spin()
        func dragMouse(_ a: CGPoint, _ b: CGPoint, midShot: String? = nil) {
            func send(_ t: NSEvent.EventType, _ p: CGPoint) {
                w.sendEvent(NSEvent.mouseEvent(with: t, location: CGPoint(x: p.x, y: content.bounds.height - p.y), modifierFlags: [],
                                               timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil,
                                               eventNumber: 0, clickCount: 1, pressure: 1)!)
                spin(0.03)
            }
            send(.leftMouseDown, a)
            for i in 1...6 { send(.leftMouseDragged, CGPoint(x: a.x + (b.x - a.x) * CGFloat(i) / 6, y: a.y + (b.y - a.y) * CGFloat(i) / 6)) }
            if let midShot { shot(midShot) }
            send(.leftMouseUp, b)
            spin()
        }
        m.setWheelCount(4)
        m.removeFromWheel(.freeform)
        let up = CGPoint(x: 240, y: 134), right = CGPoint(x: 390, y: 284), down = CGPoint(x: 240, y: 434), left = CGPoint(x: 90, y: 284)
        dragMouse(CGPoint(x: 351, y: 600), left, midShot: "settings-drag.png")
        check("목록에서 화면 녹화를 끌어 왼쪽 빈 칸에 넣음", m.visibleSlots == [.fullscreen, .rectangle, .ellipse, .record])
        dragMouse(left, up)
        check("칸끼리 끌면 맞바뀜", m.visibleSlots == [.record, .rectangle, .ellipse, .fullscreen])
        dragMouse(right, CGPoint(x: 240, y: 520))
        check("원 밖으로 끌면 빠짐", m.visibleSlots == [.record, nil, .ellipse, .fullscreen])
        m.select(.combine)
        click(right.x, right.y)
        check("빈 칸을 클릭하면 고른 기능이 들어감", m.visibleSlots == [.record, .combine, .ellipse, .fullscreen])
        dragMouse(down, CGPoint(x: 240, y: 284))
        check("가운데에 놓으면 그대로", m.visibleSlots == [.record, .combine, .ellipse, .fullscreen])
        shot("settings-4.png")
        m.setWheelCount(2); shot("settings-2.png")
        // 칸 수 단추: − 는 왼쪽 끝, + 는 그 오른쪽. 끝에서는 더 안 움직인다.
        let minus = CGPoint(x: 39, y: 533), plus = CGPoint(x: 117, y: 533)
        click(minus.x, minus.y)
        let floor = m.wheelCount == 2
        click(plus.x, plus.y)
        let three = m.wheelCount == 3
        shot("settings-3.png")
        for _ in 0..<7 { click(plus.x, plus.y) }
        let top = m.wheelCount == 8
        click(minus.x, minus.y)
        check("− + 단추로 한 칸씩, 2~8칸 사이에서만 바뀜", floor && three && top && m.wheelCount == 7)
        shot("settings-7.png")
        m.resetWheel()
        m.tab = .style; shot("settings-style.png")
        // 막대는 카드 안에서 가운데. 위에서부터 머리 64 + 여백 16 + 제목 줄 뒤에 온다.
        func at(_ i: Int) -> CGPoint { CGPoint(x: 390 - m.toolbarLayout.width / 2 + m.toolbarLayout.toolX(i) + 15, y: 130) }
        let mosaicAt = AnnotationTool.slots.firstIndex(of: .mosaic)!
        dragMouse(at(mosaicAt), CGPoint(x: 390, y: 300), midShot: "settings-toolbar-drag.png")
        check("막대에서 모자이크를 밖으로 끌면 빠짐", !m.toolbarTools.contains(.mosaic) && m.toolbarRemoved == [.tool(.mosaic)])
        dragMouse(at(3), CGPoint(x: at(0).x - 8, y: at(0).y))
        check("막대 안에서 네모를 맨 앞으로 끌면 순서가 바뀜", m.toolbarTools.first == .box)
        click(110, 185)
        check("뺀 도구를 누르면 맨 뒤에 들어감", m.toolbarTools.last == .mosaic && m.toolbarRemoved.isEmpty)
        for t in [AnnotationTool.mosaic, .erase, .highlighter] { m.removeFromToolbar(.tool(t)) }
        shot("settings-toolbar.png")
        for t in AnnotationTool.slots { m.removeFromToolbar(.tool(t)) }
        m.removeFromToolbar(.pattern)
        shot("settings-toolbar-min.png")
        m.resetToolbar()
        // 도구별 설정: 옆 목록과 막대의 도구를 눌러 바꾸고, 선택지를 누른다
        let sideTop = 220.0 + 14 + 16
        func sideY(_ t: AnnotationTool) -> CGFloat { sideTop + StyleTab.sideRow * (CGFloat(SettingsModel.styledTools.firstIndex(of: t)!) + 0.5) }
        click(100, sideY(.stamp))
        let bySide = m.styleTool == .stamp
        click(at(4).x, 130)
        check("옆 목록과 막대의 도구를 누르면 그 도구의 설정이 열림", bySide && m.styleTool == .arrow && m.toolbarTools == AnnotationTool.slots)
        click(690, 445)
        check("화살표에서 굵게를 누르면 화살표만 굵어짐", s[weight: .arrow] == .bold && s[weight: .box] == .normal)
        for t in SettingsModel.styledTools { m.styleTool = t; shot("settings-tool-\(t.rawValue).png") }
        m.styleTool = nil; shot("settings-tool-result.png")
        (s[pattern: .box], s[weight: .box], s.fillStyle) = (.dash, .bold, .half)
        m.styleTool = .box; shot("settings-tool-box-dash.png")
        failures += WatermarkSelfTest.settings(m, click: click, sideY: sideTop + StyleTab.sideRow * 12.5, shot: shot) {
            _ = w.performKeyEquivalent(with: key(kVK_ANSI_A, [.command], "ㅁ"))
            return (w.firstResponder as? NSTextView)?.selectedRange().length ?? -1
        }
        m.tab = .permission; shot("settings-permission.png")
        m.tab = .about; shot("settings-about.png")
        // MARK: 색 고르는 창 자리
        let second = CGRect(x: -1920, y: 0, width: 1920, height: 1055), size = CGSize(width: 228, height: 300)
        func origin(_ x: CGFloat, _ y: CGFloat = 200) -> CGPoint {
            SettingsModel.colorPanelOrigin(panel: size, beside: CGRect(x: x, y: y, width: 780, height: 660), in: second)
        }
        let narrow = SettingsModel.colorPanelOrigin(panel: size, beside: CGRect(x: 100, y: 50, width: 780, height: 660), in: CGRect(x: 0, y: 0, width: 1000, height: 700))
        check("색 고르는 창: 오른쪽, 자리 없으면 왼쪽, 둘 다 없으면 겹쳐서 화면 안",
              origin(-1500) == CGPoint(x: -708, y: 560) && origin(-800) == CGPoint(x: -1040, y: 560) && origin(-1500, -500).y == 0
              && narrow == CGPoint(x: 640, y: 400))
        let cp = NSColorPanel.shared, kept = cp.frame
        cp.setFrameOrigin(CGPoint(x: -4000, y: -4000))
        m.editColor(0)
        spin()
        let want = SettingsModel.colorPanelOrigin(panel: cp.frame.size, beside: w.frame, in: w.screen?.visibleFrame ?? .zero)
        check("색을 누르면 설정 창 옆에 뜸", cp.isVisible && cp.screen == w.screen && abs(cp.frame.minX - want.x) < 1 && abs(cp.frame.minY - want.y) < 1)
        let moved = CGPoint(x: want.x - 30, y: want.y - 20)
        cp.setFrameOrigin(moved)
        m.editColor(1)
        spin()
        check("떠 있는 동안 옮겨 둔 자리는 지킴", abs(cp.frame.minX - moved.x) < 1 && abs(cp.frame.minY - moved.y) < 1)
        m.closeColorPanel()
        cp.setFrame(kept, display: false)
        w.orderOut(nil)
        return failures
    }
}
