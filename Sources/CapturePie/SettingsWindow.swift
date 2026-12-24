import AppKit
import Carbon.HIToolbox
import SwiftUI

enum SettingsTab: String, CaseIterable {
    case actions, style, permission, about

    var title: String {
        switch self {
        case .actions: return "기능"
        case .style: return "스타일"
        case .permission: return "권한"
        case .about: return "정보"
        }
    }

    var symbol: String {
        switch self {
        case .actions: return "circle.hexagongrid"
        case .style: return "paintbrush"
        case .permission: return "lock.shield"
        case .about: return "info.circle"
        }
    }
}

/// 설정 창의 상태. 값은 Settings 에 바로 저장하고, 화면은 이 모델만 본다.
@MainActor
final class SettingsModel: ObservableObject {
    enum Note: Equatable {
        case warning(String)
        /// 시스템·흔한 앱이 쓰는 조합. 그래도 쓰겠다고 누르면 저장한다.
        case reserved(KeyCombo, String)
        case bulk(String)
    }

    @Published var tab: SettingsTab = .actions
    @Published private(set) var kind: ShapeKind = .rectangle
    /// 원 가운데(원형 메뉴 단축키)를 골랐는지. 고른 동안 kind 는 쓰지 않는다.
    @Published private(set) var wheelSelected = false
    @Published private(set) var wheelHotkey: KeyCombo?
    @Published private(set) var wheelCount = 8
    /// 늘 8칸. 앞에서부터 wheelCount 칸만 보인다.
    @Published private(set) var wheelSlots: [ShapeKind?] = Settings.defaultWheelSlots
    @Published private(set) var hotkeys: [ShapeKind: KeyCombo] = [:]
    @Published private(set) var paused = false
    @Published private(set) var recording = false
    @Published private(set) var note: Note?

    @Published private(set) var toolbarTools: [AnnotationTool] = AnnotationTool.slots
    @Published private(set) var toolbarPattern = true
    /// 마지막 그리는 도구를 빼려다 막혔는지
    @Published private(set) var toolbarRefused = false
    @Published private(set) var palette: [String] = []
    @Published private(set) var strokeHex = ""
    @Published var fillWhite = true { didSet { if !loading { store.fillWhite = fillWhite } } }
    @Published var arrowStyle: ArrowStyle = .filled { didSet { if !loading { store.arrowStyle = arrowStyle } } }
    /// 스타일 탭에서 설정을 보고 있는 도구(툴바 칸 기준). nil 이면 결과 이미지.
    @Published var styleTool: AnnotationTool? = .box { didSet { styleWatermark = false } }
    /// 스타일 탭에서 워터마크를 열었는지. 연 동안 styleTool 은 쓰지 않는다.
    @Published var styleWatermark = false
    /// 고른 파일을 로고로 읽지 못했는지
    @Published private(set) var logoRefused = false
    @Published var mosaicBlock = 10.0 { didSet { if !loading { store.mosaicBlock = mosaicBlock } } }

    @Published private(set) var screenAllowed = false
    @Published private(set) var scrollAllowed = false
    @Published private(set) var update: Updater.State = .idle
    @Published var autoCheck = true {
        didSet {
            guard !loading else { return }
            store.autoCheckUpdates = autoCheck
            Updater.shared.startAutomaticChecks()
        }
    }

    private let store = Settings.shared
    private var loading = false
    /// 한 번에 바꾸기 직전 단축키(되돌리기용)
    private var beforeBulk: [ShapeKind: KeyCombo]?
    /// 전역 단축키를 다시 등록하고, 등록하지 못한 기능을 돌려준다.
    private let register: () -> [String]
    private let unregister: () -> Void
    private var observer: NSObjectProtocol?

    init(register: @escaping () -> [String], unregister: @escaping () -> Void) {
        self.register = register
        self.unregister = unregister
        reload()
        observer = NotificationCenter.default.addObserver(forName: Updater.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.update = Updater.shared.state }
        }
    }

    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

    /// 메뉴나 캡처 화면에서 바뀐 값을 다시 읽는다.
    func reload() {
        loading = true
        defer { loading = false }
        hotkeys = store.hotkeys
        wheelHotkey = store.wheelHotkey
        wheelCount = store.wheelCount
        wheelSlots = store.wheelSlots
        paused = store.hotkeysPaused
        toolbarTools = store.toolbarTools
        toolbarPattern = store.toolbarPattern
        toolbarRefused = false
        palette = store.palette
        strokeHex = store.strokeColorHex
        fillWhite = store.fillWhite
        arrowStyle = store.arrowStyle
        mosaicBlock = store.mosaicBlock
        autoCheck = store.autoCheckUpdates
        update = Updater.shared.state
        refreshPermission()
    }

    func refreshPermission() { (screenAllowed, scrollAllowed) = (CGPreflightScreenCaptureAccess(), ScrollPermission.any) }

    // MARK: 단축키

    func select(_ k: ShapeKind) {
        stopRecording()
        kind = k
        wheelSelected = false
        note = nil
    }

    func selectWheel() {
        stopRecording()
        wheelSelected = true
        note = nil
    }

    /// 지금 고른 항목의 단축키
    var currentCombo: KeyCombo? { wheelSelected ? wheelHotkey : hotkeys[kind] }

    func startRecording() {
        guard !recording else { return }
        note = nil
        recording = true
        unregister()   // 전역 단축키를 내려야 ⌥1 같은 조합이 이 창까지 온다
    }

    func stopRecording() {
        guard recording else { return }
        recording = false
        if case .reserved = note { note = nil }
        applyHotkeys()
    }

    /// 녹화 중 눌린 키
    func pressed(_ event: NSEvent) {
        guard recording else { return }
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if event.keyCode == 53 && mods.isEmpty { note = nil; stopRecording(); return }
        if mods.isEmpty {
            NSSound.beep()
            note = .warning("⇧ ⌘ ⌃ ⌥ 중 하나와 함께 누르세요.")
            return
        }
        propose(KeyCombo(keyCode: UInt32(event.keyCode), modifiers: KeyCombo.carbonModifiers(from: mods),
                         keyLabel: KeyCombo.label(for: event)))
    }

    func propose(_ combo: KeyCombo) {
        if let other = hotkeys.first(where: { (wheelSelected || $0.key != kind) && $0.value.sameKeys(as: combo) }) {
            note = .warning("\(combo.display) 는 이미 '\(other.key.menuTitle)'에 쓰고 있습니다.")
        } else if !wheelSelected, wheelHotkey?.sameKeys(as: combo) == true {
            note = .warning("\(combo.display) 는 이미 '원형 메뉴'에 쓰고 있습니다.")
        } else if let hit = Self.reserved.first(where: { $0.0 == combo.keyCode && $0.1 == combo.modifiers }) {
            note = .reserved(combo, hit.2)
        } else {
            save(combo)
        }
    }

    /// 추천 조합을 원형 메뉴 단축키로 쓴다.
    func useWheelPreset(_ combo: KeyCombo) {
        selectWheel()
        propose(combo)
    }

    func useReserved() {
        if case .reserved(let combo, _) = note { save(combo) }
    }

    private func save(_ combo: KeyCombo) {
        if wheelSelected {
            store.wheelHotkey = combo
        } else {
            hotkeys[kind] = combo
            store.hotkeys = hotkeys
        }
        wheelHotkey = store.wheelHotkey
        recording = false
        note = nil
        applyHotkeys()
    }

    /// 모두 같은 수정키 + 숫자(1~9, 0)로 맞춘다.
    func setAll(modifier: Int) {
        stopRecording()
        beforeBulk = hotkeys
        var all = Settings.defaultHotkeys
        for k in all.keys { all[k]?.modifiers = UInt32(modifier) }
        hotkeys = all
        store.hotkeys = all
        wheelHotkey = store.wheelHotkey
        note = .bulk("모두 \(all[.fullscreen]!.display)~0 으로 바꿨습니다.")
        applyHotkeys()
    }

    func undoBulk() {
        guard let before = beforeBulk else { return }
        beforeBulk = nil
        hotkeys = before
        store.hotkeys = before
        wheelHotkey = store.wheelHotkey
        note = nil
        applyHotkeys()
    }

    func setPaused(_ on: Bool) {
        stopRecording()
        paused = on
        store.hotkeysPaused = on
        applyHotkeys()
    }

    private func applyHotkeys() {
        let failed = register()
        guard !failed.isEmpty else { return }
        note = .warning("다른 앱이 쓰고 있어 등록하지 못했습니다: \(failed.joined(separator: ", "))")
    }

    /// 지금 조합이 다른 앱의 무엇을 막는지. 막는 게 없으면 nil.
    var sideEffect: String? {
        if let c = currentCombo, c.keyCode == UInt32(kVK_ANSI_T), c.modifiers == UInt32(cmdKey) {
            return "⌘T 는 브라우저의 새 탭 키이기도 합니다. 켜 둔 동안에는 CapturePie 가 먼저 받습니다."
        }
        guard let c = currentCombo, Settings.defaultHotkeys.values.contains(where: { $0.keyCode == c.keyCode }) else { return nil }
        if c.modifiers == UInt32(cmdKey), c.keyCode == UInt32(kVK_ANSI_0) { return "⌘0 은 브라우저의 원래 크기로 보기 키이기도 합니다. 켜 둔 동안에는 CapturePie 가 먼저 받습니다." }
        if c.modifiers == UInt32(cmdKey) { return "\(c.display) 는 브라우저의 탭 이동 키이기도 합니다. 켜 둔 동안에는 CapturePie 가 먼저 받습니다." }
        if c.modifiers == UInt32(shiftKey) { return "켜 둔 동안에는 다른 앱에서 이 키의 기호(! @ # 등)를 입력할 수 없습니다." }
        return nil
    }

    private static let reserved: [(UInt32, UInt32, String)] = [
        (20, UInt32(cmdKey | shiftKey), "macOS 화면 캡처"),
        (21, UInt32(cmdKey | shiftKey), "macOS 영역 캡처"),
        (23, UInt32(cmdKey | shiftKey), "macOS 캡처 도구"),
        (49, UInt32(cmdKey), "Spotlight"),
        (48, UInt32(cmdKey), "앱 전환"),
        (12, UInt32(cmdKey), "앱 종료"),
        (13, UInt32(cmdKey), "창 닫기"),
    ]

    // MARK: 원형 메뉴 구성

    var visibleSlots: [ShapeKind?] { Array(wheelSlots.prefix(wheelCount)) }
    func slot(of k: ShapeKind) -> Int? { visibleSlots.firstIndex(of: k) }
    var emptySlot: Int? { visibleSlots.firstIndex(of: nil) }
    var isDefaultWheel: Bool { wheelCount == 8 && wheelSlots == Settings.defaultWheelSlots }

    func setWheelCount(_ n: Int) {
        guard Settings.wheelCounts.contains(n) else { return }
        wheelCount = n
        store.wheelCount = n
    }

    /// 기능을 칸에 넣는다. 다른 칸에 있던 기능이면 두 칸을 맞바꾸고, 없던 기능이면 그 칸의 기능을 밀어낸다.
    func place(_ k: ShapeKind, at i: Int) {
        guard i >= 0, i < wheelCount else { return }
        if let from = wheelSlots.firstIndex(of: k) { wheelSlots[from] = wheelSlots[i] }
        wheelSlots[i] = k
        store.wheelSlots = wheelSlots
    }

    func removeFromWheel(_ k: ShapeKind) {
        guard let i = wheelSlots.firstIndex(of: k) else { return }
        wheelSlots[i] = nil
        store.wheelSlots = wheelSlots
    }

    /// 빈 칸을 누르면 지금 고른 기능을 넣는다(이미 원에 있으면 그대로 둔다).
    func fillEmpty(_ i: Int) {
        stopRecording()
        guard !wheelSelected, slot(of: kind) == nil else { return }
        place(kind, at: i)
    }

    func resetWheel() {
        setWheelCount(8)
        wheelSlots = Settings.defaultWheelSlots
        store.wheelSlots = wheelSlots
    }

    // MARK: 도구별 설정

    /// 설정이 있는 도구들. 이동과 지우개는 정할 것이 없다.
    static let styledTools: [AnnotationTool] = [.box, .arrow, .line, .pen, .highlighter, .text, .number, .stamp, .mosaic, .blur, .spotlight]

    subscript<T>(_ key: KeyPath<Settings, T>) -> T { store[keyPath: key] }

    /// 고르면 바로 저장하고 화면을 다시 그리는 값
    func bind<T>(_ key: ReferenceWritableKeyPath<Settings, T>) -> Binding<T> {
        Binding(get: { self.store[keyPath: key] }, set: { self.objectWillChange.send(); self.store[keyPath: key] = $0 })
    }

    // MARK: 워터마크

    func setLogo(from url: URL) {
        let data = Watermark.logoData(from: url)
        logoRefused = data == nil
        guard let data else { return }
        store.watermarkLogo = data
        objectWillChange.send()
    }

    func pickLogo() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.image, .pdf]
        p.message = "워터마크로 쓸 그림을 고르세요. 배경이 투명한 PNG 가 좋습니다."
        p.prompt = "고르기"
        guard p.runModal() == .OK, let url = p.url else { return }
        setLogo(from: url)
    }

    // MARK: 캡처 툴바 구성

    var toolbarLayout: ToolbarLayout { ToolbarLayout(toolCount: toolbarTools.count, showsPattern: toolbarPattern, colorCount: palette.count,
                                                        showsWatermark: store.watermark.active) }
    var isDefaultToolbar: Bool { toolbarTools == AnnotationTool.slots && toolbarPattern }
    /// 툴바에서 뺀 것들. 순서는 늘 처음 구성 순서.
    var toolbarRemoved: [ToolbarItem] { ToolbarItem.all.filter { !inToolbar($0) } }

    func inToolbar(_ item: ToolbarItem) -> Bool {
        switch item {
        case .tool(let t): return toolbarTools.contains(t)
        case .pattern: return toolbarPattern
        }
    }

    /// 도구를 gap 번째 틈에 넣는다. 이미 있으면 그리로 옮긴다. nil 이면 맨 뒤. 선 종류는 자리가 정해져 있다.
    func putInToolbar(_ item: ToolbarItem, gap: Int? = nil) {
        toolbarRefused = false
        switch item {
        case .pattern: toolbarPattern = true
        case .tool(let t):
            var tools = toolbarTools, at = gap ?? tools.count
            if let from = tools.firstIndex(of: t) {
                tools.remove(at: from)
                if from < at { at -= 1 }
            }
            tools.insert(t, at: min(max(at, 0), tools.count))
            toolbarTools = tools
        }
        saveToolbar()
    }

    /// 그리는 도구는 하나 이상 남긴다.
    func removeFromToolbar(_ item: ToolbarItem) {
        toolbarRefused = false
        switch item {
        case .pattern: toolbarPattern = false
        case .tool(let t):
            let left = toolbarTools.filter { $0 != t }
            guard left.contains(where: \.draws) else { toolbarRefused = true; return }
            toolbarTools = left
        }
        saveToolbar()
    }

    func resetToolbar() {
        toolbarRefused = false
        toolbarTools = AnnotationTool.slots
        toolbarPattern = true
        saveToolbar()
    }

    private func saveToolbar() {
        store.toolbarTools = toolbarTools
        store.toolbarPattern = toolbarPattern
    }

    // MARK: 색

    private var editingSlot: Int?
    /// 색 고르는 창을 옆에 띄울 설정 창
    weak var window: NSWindow?

    /// 설정 창 오른쪽, 자리가 없으면 왼쪽, 둘 다 없으면 설정 창 오른쪽 끝에 겹친다. 늘 같은 모니터 안이다.
    nonisolated static func colorPanelOrigin(panel: CGSize, beside win: CGRect, in visible: CGRect) -> CGPoint {
        let gap: CGFloat = 12
        var x = win.maxX + gap
        if x + panel.width > visible.maxX { x = win.minX - gap - panel.width }
        if x < visible.minX { x = win.maxX - panel.width - gap }
        return CGPoint(x: max(visible.minX, min(x, visible.maxX - panel.width)),
                       y: max(visible.minY, min(win.maxY - panel.height, visible.maxY - panel.height)))
    }

    /// macOS 는 마지막에 쓴 자리에 띄워 다른 모니터 구석에 나올 수 있다. 이미 이 모니터에 떠 있으면 옮겨 둔 자리를 지킨다.
    private func showColorPanel(_ panel: NSColorPanel) {
        let stay = panel.isVisible && panel.screen == window?.screen
        panel.orderFront(nil)
        guard !stay, let window, let screen = window.screen else { return }
        panel.setFrameOrigin(Self.colorPanelOrigin(panel: panel.frame.size, beside: window.frame, in: screen.visibleFrame))
    }

    /// 칸을 누르면 그 색을 쓰고, 색 고르는 창을 열어 바꿀 수 있게 한다.
    func editColor(_ i: Int) {
        guard palette.indices.contains(i) else { return }
        store.strokeColorHex = palette[i]
        strokeHex = palette[i]
        let panel = NSColorPanel.shared
        panel.setTarget(nil)   // 시작 색을 넣을 때 이전 칸이 바뀌지 않게
        editingSlot = i
        panel.showsAlpha = false
        panel.color = NSColor(cgColor: Settings.color(hex: palette[i])) ?? .red
        panel.setTarget(self)
        panel.setAction(#selector(colorPanelChanged(_:)))
        showColorPanel(panel)
    }

    @objc private func colorPanelChanged(_ sender: NSColorPanel) {
        if let i = editingSlot { setColor(Settings.hex(from: sender.color), at: i) }
    }

    func setColor(_ hex: String, at i: Int) {
        store.setPaletteColor(hex, at: i)
        palette = store.palette
        strokeHex = store.strokeColorHex
    }

    func resetColors() {
        closeColorPanel()
        store.palette = Settings.defaultPalette
        store.strokeColorHex = Settings.defaultPalette[0]
        palette = store.palette
        strokeHex = store.strokeColorHex
    }

    func closeColorPanel() {
        guard editingSlot != nil else { return }
        editingSlot = nil
        NSColorPanel.shared.setTarget(nil)
        NSColorPanel.shared.orderOut(nil)
    }

    // MARK: 권한·업데이트

    func openPrivacy(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") { NSWorkspace.shared.open(url) }
    }

    func checkUpdate() { Task { await Updater.shared.check(userInitiated: true) } }

    func installUpdate() {
        guard let r = Updater.shared.available else { return }
        let a = NSAlert()
        a.messageText = "CapturePie \(r.version) 으로 업데이트할까요?"
        a.informativeText = "내려받아 지금 앱을 바꾼 뒤 다시 실행합니다. 업데이트 뒤 캡처가 안 되면 시스템 설정 → 화면 및 시스템 오디오 기록에서 CapturePie 를 껐다 켜 주세요."
        a.addButton(withTitle: "업데이트")
        a.addButton(withTitle: "취소")
        guard a.runModal() == .alertFirstButtonReturn else { return }
        Task { await Updater.shared.install(r) }
    }
}

/// 녹화 중 키를 받는 보이지 않는 뷰. 녹화가 켜지면 스스로 첫 응답자가 된다.
struct KeyCatcher: NSViewRepresentable {
    @ObservedObject var model: SettingsModel

    final class Catcher: NSView {
        weak var model: SettingsModel?
        override var acceptsFirstResponder: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard let model, model.recording, event.type == .keyDown else { return edit(event) || super.performKeyEquivalent(with: event) }
            model.pressed(event)
            return true
        }
        /// 메뉴가 없는 앱이라 글자 칸의 ⌘V 같은 편집 단축키를 여기서 넘겨준다.
        private func edit(_ event: NSEvent) -> Bool {
            let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
            guard event.type == .keyDown, flags.contains(.command), flags.isSubset(of: [.command, .shift]),
                  let field = window?.firstResponder as? NSTextView else { return false }
            switch Int(event.keyCode) {
            case kVK_ANSI_A: field.selectAll(nil)
            case kVK_ANSI_C: field.copy(nil)
            case kVK_ANSI_X: field.cut(nil)
            case kVK_ANSI_V: field.pasteAsPlainText(nil)
            case kVK_ANSI_Z: flags.contains(.shift) ? field.undoManager?.redo() : field.undoManager?.undo()
            default: return false
            }
            return true
        }
        override func keyDown(with event: NSEvent) {
            guard let model, model.recording else { return super.keyDown(with: event) }
            model.pressed(event)
        }
    }

    func makeNSView(context: Context) -> Catcher {
        let v = Catcher()
        v.model = model
        return v
    }

    func updateNSView(_ v: Catcher, context: Context) {
        v.model = model
        guard model.recording, v.window?.firstResponder !== v else { return }
        DispatchQueue.main.async { v.window?.makeFirstResponder(v) }
    }
}

final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    static let size = NSSize(width: 780, height: 660)
    let model: SettingsModel

    @MainActor
    init(register: @escaping () -> [String], unregister: @escaping () -> Void) {
        model = SettingsModel(register: register, unregister: unregister)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: Self.size),
                              styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = "CapturePie 설정"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        super.init(window: window)
        window.delegate = self
        model.window = window

        let back = NSVisualEffectView(frame: NSRect(origin: .zero, size: Self.size))
        back.material = .hudWindow
        back.blendingMode = .behindWindow
        back.state = .active
        let host = NSHostingView(rootView: SettingsView(model: model))
        host.sizingOptions = []
        host.frame = back.bounds
        host.autoresizingMask = [.width, .height]
        back.addSubview(host)
        window.contentView = back
        window.setContentSize(Self.size)
    }

    required init?(coder: NSCoder) { fatalError() }

    @MainActor
    func present(_ tab: SettingsTab? = nil) {
        model.reload()
        if let tab { model.tab = tab }
        if window?.isVisible != true { window?.center() }
        NSApp.activate(ignoringOtherApps: true)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    // 녹화하다 말고 다른 데로 가면 전역 단축키가 꺼진 채 남지 않게 끝낸다
    func windowDidResignKey(_ notification: Notification) { MainActor.assumeIsolated { model.stopRecording() } }
    func windowDidBecomeKey(_ notification: Notification) { MainActor.assumeIsolated { model.refreshPermission() } }
    func windowWillClose(_ notification: Notification) {
        MainActor.assumeIsolated {
            model.stopRecording()
            model.closeColorPanel()
        }
    }
}
