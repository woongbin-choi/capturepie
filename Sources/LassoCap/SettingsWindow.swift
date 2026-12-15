import AppKit
import Carbon.HIToolbox

/// 클릭 후 원하는 조합을 직접 누르면 저장되는 단축키 녹화 버튼.
final class ShortcutRecorder: NSButton {
    let kind: ShapeKind
    /// 새 조합을 받았을 때 호출. false 를 돌려주면 녹화 상태를 유지한다.
    var onRecord: ((KeyCombo) -> Bool)?
    var onRecordingChanged: ((Bool) -> Void)?

    var combo: KeyCombo? { didSet { refreshTitle() } }
    private(set) var recording = false {
        didSet { refreshTitle(); onRecordingChanged?(recording) }
    }

    init(kind: ShapeKind) {
        self.kind = kind
        super.init(frame: .zero)
        bezelStyle = .rounded
        setButtonType(.momentaryPushIn)
        target = self
        action = #selector(toggleRecording)
        widthAnchor.constraint(greaterThanOrEqualToConstant: 180).isActive = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }

    private func refreshTitle() {
        title = recording ? "조합을 누르세요… (ESC 취소)" : (combo?.display ?? "없음")
    }

    @objc private func toggleRecording() {
        if recording { stop() } else {
            recording = true
            window?.makeFirstResponder(self)
        }
    }

    func stop() { if recording { recording = false } }

    override func resignFirstResponder() -> Bool {
        stop()
        return super.resignFirstResponder()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard recording else { return super.performKeyEquivalent(with: event) }
        handle(event)
        return true
    }

    override func keyDown(with event: NSEvent) {
        guard recording else { return super.keyDown(with: event) }
        handle(event)
    }

    private func handle(_ event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if event.keyCode == 53 && mods.isEmpty { stop(); return }
        if mods.isEmpty {
            NSSound.beep()
            title = "⇧ ⌘ ⌃ ⌥ 중 하나와 함께 누르세요"
            return
        }
        let newCombo = KeyCombo(keyCode: UInt32(event.keyCode),
                                modifiers: KeyCombo.carbonModifiers(from: mods),
                                keyLabel: KeyCombo.label(for: event))
        if onRecord?(newCombo) ?? true {
            combo = newCombo
            recording = false
        }
    }
}

final class SettingsWindowController: NSWindowController {
    private var recorders: [ShortcutRecorder] = []
    /// ⇧+숫자 조합을 쓸 때만 보이는 안내
    private var shiftDigitNote: NSTextField?
    private let onChange: () -> Void

    /// 시스템이나 흔한 앱이 쓰는 조합. 고르면 경고한다.
    private static let reserved: [(UInt32, UInt32, String)] = [
        (20, UInt32(1 << 8 | 1 << 9), "macOS 화면 캡처(⌘⇧3)"),
        (21, UInt32(1 << 8 | 1 << 9), "macOS 영역 캡처(⌘⇧4)"),
        (23, UInt32(1 << 8 | 1 << 9), "macOS 캡처 도구(⌘⇧5)"),
        (49, UInt32(1 << 8), "Spotlight(⌘Space)"),
        (48, UInt32(1 << 8), "앱 전환(⌘⇥)"),
        (12, UInt32(1 << 8), "앱 종료(⌘Q)"),
        (13, UInt32(1 << 8), "창 닫기(⌘W)"),
    ]

    init(onChange: @escaping () -> Void) {
        self.onChange = onChange
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 300),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "LassoCap 설정"
        window.isReleasedWhenClosed = false
        super.init(window: window)
        buildUI()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func buildUI() {
        guard let content = window?.contentView else { return }
        let header = NSTextField(labelWithString: "모양별 단축키 — 버튼을 누른 뒤 원하는 조합을 누르세요")
        header.font = .boldSystemFont(ofSize: 13)

        var rows: [[NSView]] = []
        let hotkeys = Settings.shared.hotkeys
        for kind in ShapeKind.allCases {
            let label = NSTextField(labelWithString: kind.menuTitle)
            let rec = ShortcutRecorder(kind: kind)
            rec.combo = hotkeys[kind]
            rec.onRecord = { [weak self] combo in self?.accept(combo, for: kind) ?? false }
            rec.onRecordingChanged = { [weak self] isRecording in
                // 녹화 중에는 전역 단축키를 내려야 ⌥1 같은 조합이 이 창까지 온다.
                if isRecording { HotkeyManager.shared.unregisterAll() } else { self?.onChange() }
            }
            recorders.append(rec)
            rows.append([label, rec])
        }
        let grid = NSGridView(views: rows)
        grid.rowSpacing = 10
        grid.columnSpacing = 16

        let reset = NSButton(title: "기본값(⌥1~8)으로 되돌리기", target: self, action: #selector(resetDefaults))
        reset.bezelStyle = .rounded
        let quit = NSButton(title: "LassoCap 종료", target: NSApp, action: #selector(NSApplication.terminate(_:)))
        quit.bezelStyle = .rounded
        let buttons = NSStackView(views: [reset, quit])
        buttons.spacing = 10

        let note = NSTextField(wrappingLabelWithString:
            "⇧+숫자 조합을 쓰는 동안에는 다른 앱에서 그 기호(! @ # $ % ^)를 입력할 수 없습니다. 메뉴바의 '단축키 일시정지'로 잠시 끄거나 여기서 조합을 바꾸세요.")
        note.font = .systemFont(ofSize: 11)
        note.textColor = .secondaryLabelColor
        shiftDigitNote = note
        refreshShiftDigitNote()
        let reopen = NSTextField(wrappingLabelWithString:
            "메뉴바에 아이콘이 안 보이면(노치에 가려졌거나 시스템 설정 → 메뉴 막대에서 꺼진 경우) Applications 에서 LassoCap 을 한 번 더 열면 이 창이 뜹니다.")
        reopen.font = .systemFont(ofSize: 11)
        reopen.textColor = .secondaryLabelColor

        let stack = NSStackView(views: [header, grid, buttons, note, reopen, makeUpdateSection()])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor, constant: -20),
        ])
    }

    // MARK: 업데이트

    private let updateStatus = NSTextField(wrappingLabelWithString: "")
    private let updateCheckButton = NSButton(title: "업데이트 확인", target: nil, action: nil)
    private let updateInstallButton = NSButton(title: "지금 업데이트", target: nil, action: nil)
    private let autoCheckBox = NSButton(checkboxWithTitle: "하루 한 번 자동으로 새 버전 확인", target: nil, action: nil)

    private func makeUpdateSection() -> NSView {
        let line = NSBox()
        line.boxType = .separator
        let title = NSTextField(labelWithString: "업데이트")
        title.font = .boldSystemFont(ofSize: 13)
        updateStatus.font = .systemFont(ofSize: 12)
        updateStatus.preferredMaxLayoutWidth = 400
        for b in [updateCheckButton, updateInstallButton] { b.bezelStyle = .rounded; b.target = self }
        updateCheckButton.action = #selector(checkUpdate)
        updateInstallButton.action = #selector(installUpdate)
        updateInstallButton.bezelColor = .controlAccentColor
        autoCheckBox.target = self
        autoCheckBox.action = #selector(toggleAutoCheck)
        autoCheckBox.state = Settings.shared.autoCheckUpdates ? .on : .off
        let row = NSStackView(views: [updateCheckButton, updateInstallButton])
        row.spacing = 10
        let section = NSStackView(views: [line, title, updateStatus, row, autoCheckBox])
        section.orientation = .vertical
        section.alignment = .leading
        section.spacing = 8
        line.translatesAutoresizingMaskIntoConstraints = false
        line.widthAnchor.constraint(equalToConstant: 400).isActive = true
        NotificationCenter.default.addObserver(forName: Updater.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshUpdate() }
        }
        refreshUpdate()
        return section
    }

    private func refreshUpdate() {
        let u = Updater.shared
        let current = "현재 버전 \(u.currentVersion)"
        updateInstallButton.isHidden = true
        updateCheckButton.isEnabled = true
        switch u.state {
        case .idle:
            updateStatus.stringValue = current
        case .checking:
            updateStatus.stringValue = "\(current) · 확인하는 중…"
            updateCheckButton.isEnabled = false
        case .upToDate:
            updateStatus.stringValue = "\(current) · 최신 버전입니다"
        case .available(let r):
            let notes = r.notes.trimmingCharacters(in: .whitespacesAndNewlines)
            updateStatus.stringValue = "새 버전 \(r.version) 이 있습니다 (\(current))" + (notes.isEmpty ? "" : "\n\(notes.prefix(400))")
            updateInstallButton.title = "\(r.version) 으로 업데이트"
            updateInstallButton.isHidden = false
        case .installing(let step):
            updateStatus.stringValue = "업데이트 중: \(step)"
            updateCheckButton.isEnabled = false
        case .failed(let m):
            updateStatus.stringValue = "\(current) · \(m)"
        }
        window?.layoutIfNeeded()
    }

    @objc private func checkUpdate() { Task { await Updater.shared.check(userInitiated: true) } }

    @objc private func installUpdate() {
        guard let r = Updater.shared.available else { return }
        let a = NSAlert()
        a.messageText = "LassoCap \(r.version) 으로 업데이트할까요?"
        a.informativeText = "내려받아 지금 앱을 바꾼 뒤 다시 실행합니다. 업데이트 뒤 캡처가 안 되면 시스템 설정 → 화면 및 시스템 오디오 기록에서 LassoCap 을 껐다 켜 주세요."
        a.addButton(withTitle: "업데이트")
        a.addButton(withTitle: "취소")
        guard a.runModal() == .alertFirstButtonReturn else { return }
        Task { await Updater.shared.install(r) }
    }

    @objc private func toggleAutoCheck() {
        Settings.shared.autoCheckUpdates = autoCheckBox.state == .on
        Updater.shared.startAutomaticChecks()
    }

    private func accept(_ combo: KeyCombo, for kind: ShapeKind) -> Bool {
        var hotkeys = Settings.shared.hotkeys
        if let other = hotkeys.first(where: { $0.key != kind && $0.value.sameKeys(as: combo) }) {
            alert("\(combo.display) 는 이미 '\(other.key.menuTitle)'에 쓰고 있습니다.")
            return false
        }
        if let hit = Self.reserved.first(where: { $0.0 == combo.keyCode && $0.1 == combo.modifiers }) {
            let a = NSAlert()
            a.messageText = "\(combo.display) 는 \(hit.2)에 쓰이는 조합입니다."
            a.informativeText = "그래도 쓰면 원래 기능 대신 LassoCap 이 실행됩니다."
            a.addButton(withTitle: "다른 조합 고르기")
            a.addButton(withTitle: "그래도 쓰기")
            if a.runModal() == .alertFirstButtonReturn { return false }
        }
        hotkeys[kind] = combo
        Settings.shared.hotkeys = hotkeys
        refreshShiftDigitNote()
        return true
    }

    /// 지금 단축키 중에 ⇧+숫자(기호 입력을 막는 조합)가 있을 때만 안내를 보인다.
    private func refreshShiftDigitNote() {
        let digitKeys: Set<UInt32> = Set([kVK_ANSI_0, kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4,
                                          kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9].map { UInt32($0) })
        let usesShiftDigit = Settings.shared.hotkeys.values.contains {
            $0.modifiers == UInt32(shiftKey) && digitKeys.contains($0.keyCode)
        }
        shiftDigitNote?.isHidden = !usesShiftDigit
    }

    @objc private func resetDefaults() {
        Settings.shared.resetHotkeys()
        let hotkeys = Settings.shared.hotkeys
        recorders.forEach { $0.stop(); $0.combo = hotkeys[$0.kind] }
        refreshShiftDigitNote()
        onChange()
    }

    private func alert(_ text: String) {
        let a = NSAlert()
        a.messageText = text
        a.runModal()
    }

    func present() {
        let hotkeys = Settings.shared.hotkeys
        recorders.forEach { $0.combo = hotkeys[$0.kind] }
        window?.center()
        NSApp.activate(ignoringOtherApps: true)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }
}
