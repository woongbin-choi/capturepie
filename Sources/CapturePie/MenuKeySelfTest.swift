import AppKit
import Carbon.HIToolbox

/// 메뉴가 열린 동안 단축키를 메뉴가 받을 때 실제 키 입력과 맞는지 확인.
enum MenuKeySelfTest {
    private final class Sink: NSObject {
        var hits: [Int] = []
    }

    static func run() -> Int {
        var failures = 0
        func check(_ name: String, _ ok: Bool) {
            if !ok { failures += 1 }
            print("\(ok ? "PASS" : "FAIL") 메뉴 단축키 \(name)")
        }
        let shiftF2 = KeyCombo(keyCode: UInt32(kVK_F2), modifiers: UInt32(shiftKey), keyLabel: "F2")
        let shift1 = KeyCombo(keyCode: UInt32(kVK_ANSI_1), modifiers: UInt32(shiftKey), keyLabel: "1")
        let cmdShiftA = KeyCombo(keyCode: UInt32(kVK_ANSI_A), modifiers: UInt32(cmdKey | shiftKey), keyLabel: "A")
        let f2 = String(Character(UnicodeScalar(NSF2FunctionKey)!))
        let opt1 = KeyCombo(keyCode: UInt32(kVK_ANSI_1), modifiers: UInt32(optionKey), keyLabel: "1")
        check("⌥1 표시", opt1.display == "⌥1")

        // 기본값: ⌥1~9, ⌥0 (모양 순서대로)
        let defaults = Settings.defaultHotkeys
        check("기본값 ⌥1~9, ⌥0", ShapeKind.allCases.allSatisfy { kind in
            defaults[kind].map { $0.modifiers == UInt32(optionKey) && $0.keyLabel == "\(kind.digitKey)" } ?? false
        })

        // v2 → v3 이전: 옛 기본값(⇧숫자)만 빠지고 직접 바꾼 건 남는다
        let saved: [String: KeyCombo] = [
            ShapeKind.fullscreen.rawValue: shift1,                    // 옛 기본값 → 빠짐
            ShapeKind.rectangle.rawValue: cmdShiftA,                  // 직접 바꿈 → 남음
            ShapeKind.ellipse.rawValue: KeyCombo(keyCode: UInt32(kVK_ANSI_3), modifiers: UInt32(shiftKey), keyLabel: "3"), // 옛 기본값 → 빠짐
            ShapeKind.freeform.rawValue: KeyCombo(keyCode: UInt32(kVK_ANSI_1), modifiers: UInt32(shiftKey), keyLabel: "1"), // 다른 숫자로 바꿈 → 남음
        ]
        let kept = Settings.migrateV2toV3(saved: saved)
        check("이전: 옛 기본값만 빠지고 직접 바꾼 건 남음",
              Set(kept.keys) == [ShapeKind.rectangle.rawValue, ShapeKind.freeform.rawValue]
              && kept[ShapeKind.rectangle.rawValue] == cmdShiftA)

        let sink = Sink()
        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: "t", action: nil, keyEquivalent: ""))
        // 키 위치(keyCode)로 고르는 메뉴 대리자: 글자 비교로는 ⇧1 이 "!" 라 안 맞는 문제를 피한다
        let picker = MenuKeyPicker(combos: [1: shift1, 2: shiftF2, 3: cmdShiftA, 4: opt1]) { sink.hits.append($0) }
        menu.delegate = picker
        func pressD(_ chars: String, _ code: Int, _ flags: NSEvent.ModifierFlags) -> Bool {
            let ev = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                                      context: nil, characters: chars, charactersIgnoringModifiers: chars,
                                      isARepeat: false, keyCode: UInt16(code))!
            return menu.performKeyEquivalent(with: ev)
        }
        sink.hits = []
        check("대리자: ⇧1(! 입력) 누르면 그 모양", pressD("!", kVK_ANSI_1, [.shift]) && sink.hits == [1])
        sink.hits = []
        check("대리자: ⌥1(¡ 입력) 누르면 그 모양", pressD("¡", kVK_ANSI_1, [.option]) && sink.hits == [4])
        sink.hits = []
        check("대리자: ⌘⇧A 누르면 그 모양", pressD("A", kVK_ANSI_A, [.command, .shift]) && sink.hits == [3])
        sink.hits = []
        check("대리자: ⇧F2 누르면 그 모양", pressD(f2, kVK_F2, [.shift, .function]) && sink.hits == [2])
        sink.hits = []
        check("대리자: 수정키가 다르면 안 골라짐", !pressD("1", kVK_ANSI_1, []) && sink.hits.isEmpty)
        withExtendedLifetime(picker) {}

        // 트레이 메뉴에는 캡처 항목이 없고, 그래도 메뉴가 열린 채 누른 단축키는 받는다
        let app = AppDelegate()
        let tray = NSMenu()
        tray.delegate = app
        app.menuNeedsUpdate(tray)
        let rows = tray.items.filter { !$0.isSeparatorItem }
        let names = rows.map { String($0.title.prefix { $0 != "(" && $0 != "…" }).trimmingCharacters(in: .whitespaces) }
        check("트레이 구성 \(names)", names == ["업데이트 내역", "최근 캡처", "단축키 일시정지", "설정", "CapturePie 종료"]
              && rows.dropLast().allSatisfy { $0.image != nil })
        if let combo = Settings.shared.hotkeys[.rectangle], !Settings.shared.hotkeysPaused {
            let ev = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: combo.modifiers == UInt32(cmdKey) ? .command : .option,
                                      timestamp: 0, windowNumber: 0, context: nil, characters: "2", charactersIgnoringModifiers: "2",
                                      isARepeat: false, keyCode: UInt16(combo.keyCode))!
            var target: AnyObject?
            var action: Selector?
            check("트레이가 열린 채 사각형 단축키를 받음", app.menuHasKeyEquivalent(tray, for: ev, target: &target, action: &action) && action != nil)
        }
        return failures
    }
}

/// 메뉴가 열린 동안 눌린 키를 keyCode·수정키로 단축키와 맞춰 고른다.
final class MenuKeyPicker: NSObject, NSMenuDelegate {
    var combos: [Int: KeyCombo]
    let onPick: (Int) -> Void
    private var picked: Int?
    init(combos: [Int: KeyCombo], onPick: @escaping (Int) -> Void) {
        self.combos = combos
        self.onPick = onPick
    }
    func match(_ event: NSEvent) -> Int? { combos.first { $0.value.matches(event) }?.key }
    func menuHasKeyEquivalent(_ menu: NSMenu, for event: NSEvent,
                              target: AutoreleasingUnsafeMutablePointer<AnyObject?>,
                              action: UnsafeMutablePointer<Selector?>) -> Bool {
        guard let tag = match(event) else { return false }
        picked = tag
        target.pointee = self
        action.pointee = #selector(fire(_:))
        return true
    }
    @objc private func fire(_ sender: Any?) {
        if let picked { onPick(picked) }
        picked = nil
    }
}
