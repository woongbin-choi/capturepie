import AppKit
import Carbon.HIToolbox

/// Carbon RegisterEventHotKey 기반 전역 단축키. 손쉬운 사용 권한이 필요 없다.
final class HotkeyManager {
    static let shared = HotkeyManager()

    var onTrigger: ((ShapeKind) -> Void)?
    /// 원형 메뉴 단축키를 눌렀을 때 true, 뗐을 때 false
    var onWheel: ((Bool) -> Void)?
    static let wheelID: UInt32 = 100

    private var refs: [EventHotKeyRef] = []
    private var idMap: [UInt32: ShapeKind] = [:]
    private var handlerInstalled = false
    private let signature: OSType = 0x4C53_4350 // 'LSCP'

    func installHandler() {
        guard !handlerInstalled else { return }
        handlerInstalled = true
        let specs = [kEventHotKeyPressed, kEventHotKeyReleased].map {
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0))
        }
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ -> OSStatus in
            var hkID = EventHotKeyID()
            let st = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                       EventParamType(typeEventHotKeyID), nil,
                                       MemoryLayout<EventHotKeyID>.size, nil, &hkID)
            if st == noErr {
                let id = hkID.id, down = GetEventKind(event) == UInt32(kEventHotKeyPressed)
                DispatchQueue.main.async { HotkeyManager.shared.fire(id, down: down) }
            }
            return noErr
        }, specs.count, specs, nil, nil)
    }

    private func fire(_ id: UInt32, down: Bool) {
        if id == Self.wheelID { onWheel?(down) }
        else if down, let kind = idMap[id] { onTrigger?(kind) }
    }

    /// 설정값으로 전부 다시 등록. 등록에 실패한(다른 앱이 쓰는 등) 단축키를 "창 ⌥7" 꼴로 돌려준다.
    @discardableResult
    func registerAll() -> [String] {
        unregisterAll()
        if Settings.shared.hotkeysPaused { return [] }
        var failed: [String] = []
        func register(_ combo: KeyCombo, id: UInt32, name: String) -> Bool {
            var ref: EventHotKeyRef?
            let st = RegisterEventHotKey(combo.keyCode, combo.modifiers, EventHotKeyID(signature: signature, id: id),
                                         GetApplicationEventTarget(), 0, &ref)
            guard st == noErr, let ref else { failed.append("\(name) \(combo.display)"); return false }
            refs.append(ref)
            return true
        }
        let hotkeys = Settings.shared.hotkeys
        for kind in ShapeKind.allCases {
            guard let combo = hotkeys[kind] else { continue }
            let id = UInt32(kind.digit)
            if register(combo, id: id, name: kind.shortTitle) { idMap[id] = kind }
        }
        if let combo = Settings.shared.wheelHotkey { _ = register(combo, id: Self.wheelID, name: "원형 메뉴") }
        return failed
    }

    func unregisterAll() {
        refs.forEach { UnregisterEventHotKey($0) }
        refs.removeAll()
        idMap.removeAll()
    }
}
