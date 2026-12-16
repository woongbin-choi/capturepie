import AppKit
import Carbon.HIToolbox

/// 원형 메뉴 검증: 방향 계산, 실제 창에 보낸 마우스·키, 누른 채 움직여 고르기, 그림.
@MainActor
enum WheelSelfTest {
    static func run(outDir: String) -> Int {
        var failures = 0
        func check(_ name: String, _ ok: Bool) {
            if !ok { failures += 1 }
            print("\(ok ? "PASS" : "FAIL") 원형 메뉴 \(name)")
        }
        guard let screen = NSScreen.main else { return 1 }
        func at(_ k: ShapeKind, _ c: CGPoint, _ r: CGFloat = 140) -> CGPoint {
            let a = CGFloat(RingSlice.angle(k.digit - 1, of: ShapeKind.allCases.count))
            return CGPoint(x: c.x + r * cos(a), y: c.y - r * sin(a))   // 그림은 위가 원점이라 y 를 뒤집는다
        }
        let o = CGPoint(x: 500, y: 500)
        check("칸마다 그 방향의 기능", ShapeKind.allCases.allSatisfy { WheelGeometry.kind(at: at($0, o), center: o) == $0 })
        check("가운데와 바깥은 안 골라짐, 누른 채면 멀리 가도 골라짐",
              WheelGeometry.kind(at: CGPoint(x: 530, y: 500), center: o) == nil && WheelGeometry.kind(at: at(.ellipse, o, 400), center: o) == nil
              && WheelGeometry.kind(at: at(.ellipse, o, 400), center: o, anyDistance: true) == .ellipse)
        let vis = CGRect(x: -1440, y: 100, width: 1440, height: 800)
        let corner = WheelGeometry.center(mouse: CGPoint(x: -1440, y: 900), in: vis)
        check("모서리에서도 원이 화면 안", vis.contains(CGRect(x: corner.x - 210, y: corner.y - 210, width: 420, height: 420)))

        var picked: [ShapeKind] = [], closed = 0
        func open(_ mouse: CGPoint) -> WheelController {
            (picked, closed) = ([], 0)
            let w = WheelController(mouse: mouse, screen: screen)
            w.onPick = { picked.append($0) }
            w.onClose = { closed += 1 }
            w.window?.orderFrontRegardless()
            return w
        }
        func send(_ w: WheelController, _ t: NSEvent.EventType, _ p: CGPoint) {
            guard let win = w.window else { return }
            win.sendEvent(NSEvent.mouseEvent(with: t, location: win.convertPoint(fromScreen: p), modifierFlags: [],
                                             timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber, context: nil,
                                             eventNumber: 0, clickCount: 1, pressure: 1)!)
        }
        func key(_ code: Int, _ chars: String) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                             characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: UInt16(code))!
        }
        let mid = CGPoint(x: screen.visibleFrame.midX, y: screen.visibleFrame.midY)

        var w = open(mid)
        w.window?.contentView?.mouseMoved(with: NSEvent.mouseEvent(with: .mouseMoved, location: w.window!.convertPoint(fromScreen: at(.recapture, mid)),
            modifierFlags: [], timestamp: 0, windowNumber: w.window!.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)!)
        check("마우스를 올린 칸이 밝아짐", w.model.hover == .recapture && picked.isEmpty)
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        if let v = w.window?.contentView?.subviews.first, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
            v.cacheDisplay(in: v.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: outDir).appendingPathComponent("wheel.png"))
        }
        send(w, .leftMouseDown, at(.rectangle, mid))
        let notYet = picked.isEmpty
        send(w, .leftMouseUp, at(.rectangle, mid))
        check("클릭하면 닫히고 그 기능을 고름", notYet && picked == [.rectangle] && closed == 1 && w.window == nil)

        w = open(mid)
        send(w, .leftMouseDown, CGPoint(x: mid.x + 300, y: mid.y))
        send(w, .leftMouseUp, CGPoint(x: mid.x + 300, y: mid.y))
        check("바깥을 클릭하면 취소", picked.isEmpty && closed == 1)

        w = open(mid)
        w.hotkeyReleased(at: CGPoint(x: mid.x + 3, y: mid.y))
        check("제자리에서 떼면 떠 있음", picked.isEmpty && w.window != nil)
        w.hotkeyReleased(at: at(.window, mid))
        check("누른 채 움직였다 떼면 바로 고름", picked == [.window] && closed == 1)

        let edge = CGPoint(x: screen.visibleFrame.minX + 1, y: mid.y)
        w = open(edge)
        w.mouseMoved(to: edge)
        w.hotkeyReleased(at: edge)
        check("화면 끝에서 눌렀다 떼기만 하면 안 골라짐", picked.isEmpty && w.model.hover == nil && w.window != nil)
        w.window?.contentView?.keyDown(with: key(kVK_Escape, "\u{1B}"))
        check("ESC 로 취소", picked.isEmpty && closed == 1 && w.window == nil)

        w = open(mid)
        w.window?.contentView?.keyDown(with: key(kVK_ANSI_5, "5"))
        check("숫자로 고르기", picked == [.combine] && closed == 1)

        // 시스템이 보내는 것과 같은 단축키 이벤트(누름·뗌)를 처리기에 직접 보낸다
        let hk = HotkeyManager.shared, before = (hk.onWheel, hk.onTrigger)
        defer { (hk.onWheel, hk.onTrigger) = before }
        var downs: [Bool] = [], fired = 0
        hk.onWheel = { downs.append($0) }
        hk.onTrigger = { _ in fired += 1 }
        hk.installHandler()
        for kind in [kEventHotKeyPressed, kEventHotKeyReleased] {
            var ev: EventRef?
            CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kind), 0, EventAttributes(kEventAttributeNone), &ev)
            var id = EventHotKeyID(signature: 0x4C53_4350, id: HotkeyManager.wheelID)
            SetEventParameter(ev, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), MemoryLayout<EventHotKeyID>.size, &id)
            SendEventToEventTarget(ev, GetApplicationEventTarget())
            ReleaseEvent(ev)
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        check("단축키 누름과 뗌을 구분해 받음", downs == [true, false] && fired == 0)
        return failures
    }
}
