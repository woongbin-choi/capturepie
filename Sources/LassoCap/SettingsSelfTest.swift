import AppKit
import Carbon.HIToolbox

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
        let savedWheel = UserDefaults.standard.data(forKey: "wheelHotkey")
        let saved = (s.hotkeys, s.hotkeysPaused, s.palette, s.strokeColorHex, s.fillWhite, s.arrowStyle, s.lineWeight, s.mosaicBlock)
        defer {
            UserDefaults.standard.set(savedWheel, forKey: "wheelHotkey")
            (s.hotkeys, s.hotkeysPaused, s.palette, s.strokeColorHex) = (saved.0, saved.1, saved.2, saved.3)
            (s.fillWhite, s.arrowStyle, s.lineWeight, s.mosaicBlock) = (saved.4, saved.5, saved.6, saved.7)
        }
        s.resetHotkeys()
        s.hotkeysPaused = false
        s.palette = Settings.defaultPalette
        s.strokeColorHex = "FF2626"
        (s.fillWhite, s.arrowStyle, s.lineWeight, s.mosaicBlock) = (true, .filled, .normal, 10)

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
        let all = ShapeKind.allCases.allSatisfy { s.hotkeys[$0]?.display == "⌘\($0.digit)" }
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
        (m.arrowStyle, m.lineWeight, m.mosaicBlock, m.fillWhite) = (.double, .bold, 24, false)
        check("고른 값이 바로 저장됨", s.arrowStyle == .double && s.lineWeight == .bold && s.mosaicBlock == 24 && !s.fillWhite)
        check("모자이크가 셀수록 칸이 적음", {
            guard let img = StylePreview.mosaicImage(block: 10) else { return false }
            func cells(_ k: CGFloat) -> Int {
                Annotations.mosaic(.zero, CGPoint(x: 240, y: 90), screenImage: img, screenSize: StylePreview.mosaicSize, block: k)?.mosaic?.width ?? 0
            }
            return cells(10) == 24 && cells(30) == 8
        }())

        // MARK: 실제 창에서 클릭과 그림
        (m.arrowStyle, m.lineWeight, m.mosaicBlock, m.fillWhite) = (.filled, .normal, 10, true)
        s.resetHotkeys()
        m.reload()
        w.setFrameOrigin(NSScreen.main?.visibleFrame.origin ?? .zero)
        w.orderFrontRegardless()
        m.select(.rectangle)
        shot("settings-actions.png")
        click(240, 302 - 150)
        check("원의 맨 위 칸을 클릭하면 전체 화면이 골라짐", m.kind == .fullscreen)
        click(240 + 150, 302)
        check("원의 오른쪽 칸을 클릭하면 원이 골라짐", m.kind == .ellipse)
        click(240, 302)
        check("원의 가운데를 클릭하면 원형 메뉴가 골라짐", m.wheelSelected)
        shot("settings-wheel.png")
        click(240 + 150, 302)
        click(622, 234)
        let armed = m.recording
        shot("settings-recording.png")
        w.sendEvent(key(kVK_ANSI_9, [.option], "ª"))
        check("단축키 칸을 클릭하고 ⌥9 를 누르면 바뀜", armed && !m.recording && s.hotkeys[.ellipse]?.display == "⌥9")
        click(622, 234)
        let took = w.performKeyEquivalent(with: key(kVK_ANSI_J, [.command], "j"))
        check("⌘ 조합도 창이 받음", took && s.hotkeys[.ellipse]?.display == "⌘J")
        click(350, 32)
        check("위 탭을 클릭하면 스타일로 바뀜", m.tab == .style)
        m.tab = .style; shot("settings-style.png")
        m.tab = .permission; shot("settings-permission.png")
        m.tab = .about; shot("settings-about.png")
        w.orderOut(nil)
        return failures
    }
}
