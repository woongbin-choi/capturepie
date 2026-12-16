import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var overlay: OverlayController?
    private var settingsWC: SettingsWindowController?
    private var capturing = false
    /// 화면 녹화: 녹화 창과 메뉴바 시간
    private var recorder: RecorderController?
    private var recordTimer: Timer?
    private var startingRecord = false
    private var stoppingRecord = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let i = CommandLine.arguments.firstIndex(of: "--bench-capture"), i + 1 < CommandLine.arguments.count {
            let out = CommandLine.arguments[i + 1]
            Task { @MainActor in await CaptureBench.run(out: out) }
            return
        }
        if let i = CommandLine.arguments.firstIndex(of: "--bench-exclude"), i + 1 < CommandLine.arguments.count {
            let out = CommandLine.arguments[i + 1]
            Task { @MainActor in await ExcludeProbe.run(out: out) }
            return
        }
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let icon = NSImage(systemSymbolName: "lasso", accessibilityDescription: "LassoCap")
            ?? NSImage(systemSymbolName: "scissors", accessibilityDescription: "LassoCap")
        icon?.isTemplate = true
        statusItem.button?.image = icon
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        HotkeyManager.shared.installHandler()
        HotkeyManager.shared.onTrigger = { [weak self] kind in self?.startCapture(kind) }
        applyHotkeys()

        Updater.shared.startAutomaticChecks()
        ScreenRecorder.shared.onUnexpectedStop = { [weak self] _ in self?.stopRecording() }

        if CGPreflightScreenCaptureAccess() { ScreenGrabber.warmUp() }

        if !CGPreflightScreenCaptureAccess() {
            CGRequestScreenCaptureAccess()
        }
    }

    // MARK: 메뉴

    /// 메뉴가 열려 있는 동안 전역 단축키는 메뉴가 닫힐 때까지 전달되지 않는다.
    /// 그래서 열려 있는 동안은 풀어 두고, 메뉴 항목의 단축키가 대신 받게 한다.
    func menuWillOpen(_ menu: NSMenu) {
        HotkeyManager.shared.unregisterAll()
    }

    func menuDidClose(_ menu: NSMenu) {
        HotkeyManager.shared.registerAll()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if let r = Updater.shared.available {
            let up = NSMenuItem(title: "새 버전 \(r.version) 업데이트…", action: #selector(openSettings), keyEquivalent: "")
            up.target = self
            up.image = NSImage(systemSymbolName: "arrow.down.circle.fill", accessibilityDescription: nil)
            menu.addItem(up)
            menu.addItem(.separator())
        }
        if ScreenRecorder.shared.isRecording {
            let elapsed = Date().timeIntervalSince(ScreenRecorder.shared.startDate ?? Date())
            let stop = NSMenuItem(title: "녹화 멈추고 복사 (\(RecordGeometry.clock(elapsed)))", action: #selector(stopRecordingFromMenu),
                                  keyEquivalent: "")
            stop.target = self
            stop.image = NSImage(systemSymbolName: "stop.circle.fill", accessibilityDescription: nil)
            menu.addItem(stop)
            menu.addItem(.separator())
        }
        let hotkeys = Settings.shared.hotkeys
        let paused = Settings.shared.hotkeysPaused
        for kind in ShapeKind.allCases {
            // 단축키를 메뉴 항목의 진짜 단축키로 단다. 메뉴가 열려 있는 동안에는 전역 단축키를 잠시 풀어
            // (menuWillOpen) 같은 키를 누르면 메뉴가 닫히고 바로 캡처가 시작된다.
            let equiv = paused ? nil : hotkeys[kind]?.menuKeyEquivalent
            let keyText = paused || equiv != nil ? "" : "   \(hotkeys[kind]?.display ?? "")"
            let name = kind == .record && ScreenRecorder.shared.isRecording ? "화면 녹화 멈추기" : kind.menuTitle
            let item = NSMenuItem(title: "\(name)\(keyText)", action: #selector(captureFromMenu(_:)),
                                  keyEquivalent: equiv?.key ?? "")
            if let equiv { item.keyEquivalentModifierMask = equiv.modifiers }
            item.target = self
            item.tag = kind.digit
            menu.addItem(item)
        }
        menu.addItem(historyMenuItem())
        menu.addItem(.separator())
        let pause = NSMenuItem(title: "단축키 일시정지", action: #selector(togglePause), keyEquivalent: "")
        pause.target = self
        pause.state = paused ? .on : .off
        menu.addItem(pause)
        let fill = NSMenuItem(title: "모양 바깥을 흰색으로 채우기", action: #selector(toggleFill), keyEquivalent: "")
        fill.target = self
        fill.state = Settings.shared.fillWhite ? .on : .off
        menu.addItem(fill)
        menu.addItem(colorMenuItem())
        menu.addItem(.separator())
        let settings = NSMenuItem(title: "단축키 설정…", action: #selector(openSettings), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)
        let perm = NSMenuItem(title: "화면 기록 권한 열기…", action: #selector(openPermission), keyEquivalent: "")
        perm.target = self
        menu.addItem(perm)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "LassoCap 종료", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        menu.addItem(.separator())
        // 누를 수 없는 회색 줄. 업데이트가 됐는지 눈으로 바로 확인하는 용도.
        let version = NSMenuItem(title: "LassoCap \(Updater.shared.currentVersion)", action: nil, keyEquivalent: "")
        version.isEnabled = false
        menu.addItem(version)
    }

    @objc private func captureFromMenu(_ sender: NSMenuItem) {
        guard let kind = ShapeKind.fromDigit(sender.tag) else { return }
        startCaptureAfterMenu(kind)
    }

    /// 메뉴에서 고른 뒤 캡처. 오버레이를 띄우는 모양은 찍을 때 우리 창(메뉴 포함)을 빼므로 바로 시작하고,
    /// 오버레이 없이 바로 찍는 전체 화면만 메뉴가 사라진 뒤 찍히도록 살짝 늦춘다.
    private func startCaptureAfterMenu(_ kind: ShapeKind) {
        let delay = kind == .fullscreen ? 0.25 : 0.0
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { self.startCapture(kind) }
    }

    // 메뉴가 열려 있을 때 누른 단축키: 글자가 아니라 키 위치·수정키로 맞춘다(⇧1 이 "!", ⌥1 이 "¡" 로 들어와도 맞게).
    private var menuKeyKind: ShapeKind?

    func menuHasKeyEquivalent(_ menu: NSMenu, for event: NSEvent,
                              target: AutoreleasingUnsafeMutablePointer<AnyObject?>,
                              action: UnsafeMutablePointer<Selector?>) -> Bool {
        guard !Settings.shared.hotkeysPaused,
              let kind = Settings.shared.hotkeys.first(where: { $0.value.matches(event) })?.key else { return false }
        menuKeyKind = kind
        target.pointee = self
        action.pointee = #selector(captureFromMenuKey(_:))
        return true
    }

    @objc private func captureFromMenuKey(_ sender: Any?) {
        guard let kind = menuKeyKind else { return }
        menuKeyKind = nil
        startCaptureAfterMenu(kind)
    }

    private var combine: CombineController?

    /// 이미지 합치기 창. 이미 떠 있으면 앞으로 가져온다.
    /// replacing 을 주면 기본 두 칸에 왼쪽부터 넣는다(전/후 비교). 이전 내용은 ⌘Z 로 되돌릴 수 있다.
    @discardableResult
    func openCombine(replacing imgs: [CGImage] = []) -> CombineController {
        overlay?.close()
        let c: CombineController
        if let combine {
            c = combine
        } else {
            c = CombineController()
            c.onClose = { [weak self] in self?.combine = nil }
            combine = c
        }
        if !imgs.isEmpty { c.canvas.replaceAll(with: imgs) }
        c.show()
        return c
    }

    // MARK: 최근 캡처

    private func historyMenuItem() -> NSMenuItem {
        let items = CaptureHistory.shared.items
        let root = NSMenuItem(title: items.isEmpty ? "최근 캡처" : "최근 캡처 (\(items.count))", action: nil, keyEquivalent: "")
        root.image = NSImage(systemSymbolName: "clock.arrow.circlepath", accessibilityDescription: nil)
        let sub = NSMenu()
        if items.isEmpty {
            let none = NSMenuItem(title: "아직 복사한 캡처가 없습니다", action: nil, keyEquivalent: "")
            none.isEnabled = false
            sub.addItem(none)
        }
        for rec in items {
            let title = "\(rec.detail)   \(CaptureHistory.timeLabel(rec.date))"
            let copy = NSMenuItem(title: title, action: #selector(copyFromHistory(_:)), keyEquivalent: "")
            copy.target = self
            copy.representedObject = rec.id
            copy.image = CaptureHistory.thumbnail(rec)
            sub.addItem(copy)
            // ⌥ 를 누르고 있으면 같은 자리가 '합치기 창에 넣기' 로 바뀐다
            let send = NSMenuItem(title: "합치기 창에 넣기 — \(rec.detail)", action: #selector(sendHistoryToCombine(_:)), keyEquivalent: "")
            send.target = self
            send.representedObject = rec.id
            send.image = copy.image
            send.isAlternate = true
            send.keyEquivalentModifierMask = .option
            sub.addItem(send)
        }
        if !items.isEmpty {
            sub.addItem(.separator())
            let tip = NSMenuItem(title: "누르면 다시 복사 · ⌥ 누른 채 고르면 합치기 창에 넣기", action: nil, keyEquivalent: "")
            tip.isEnabled = false
            sub.addItem(tip)
            let clear = NSMenuItem(title: "기록 지우기", action: #selector(clearHistory), keyEquivalent: "")
            clear.target = self
            sub.addItem(clear)
        }
        root.submenu = sub
        return root
    }

    @objc private func copyFromHistory(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID, let rec = CaptureHistory.shared.record(id: id),
              let img = rec.image else { return }
        ClipboardWriter.write(img, pointScale: rec.scale)
        NSSound(named: "Pop")?.play()
        CopyToast.show(detail: rec.detail)
    }

    @objc private func sendHistoryToCombine(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID, let img = CaptureHistory.shared.record(id: id)?.image else { return }
        let c = openCombine()
        c.canvas.insert([img], startingAt: c.canvas.selected)
    }

    @objc private func clearHistory() { CaptureHistory.shared.clear() }

    @objc private func togglePause() {
        Settings.shared.hotkeysPaused.toggle()
        applyHotkeys()
    }

    // MARK: 강조 색

    private func colorMenuItem() -> NSMenuItem {
        let current = Settings.shared.strokeColorHex
        let item = NSMenuItem(title: "강조 브러시 색", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        var matched = false
        for (i, preset) in Settings.presetColors.enumerated() {
            let mi = NSMenuItem(title: "\(preset.name)   (오버레이에서 \(i + 1))",
                                action: #selector(pickPreset(_:)), keyEquivalent: "")
            mi.target = self
            mi.representedObject = preset.hex
            mi.image = swatch(hex: preset.hex)
            if preset.hex == current { mi.state = .on; matched = true }
            sub.addItem(mi)
        }
        sub.addItem(.separator())
        let custom = NSMenuItem(title: matched ? "직접 고르기…" : "직접 고르기… (#\(current))",
                                action: #selector(openColorPanel), keyEquivalent: "")
        custom.target = self
        if !matched { custom.state = .on; custom.image = swatch(hex: current) }
        sub.addItem(custom)
        item.submenu = sub
        item.image = swatch(hex: current)
        return item
    }

    private func swatch(hex: String) -> NSImage {
        NSImage(size: NSSize(width: 14, height: 14), flipped: false) { r in
            NSColor(cgColor: Settings.color(hex: hex))?.setFill()
            let p = NSBezierPath(ovalIn: r.insetBy(dx: 1, dy: 1))
            p.fill()
            NSColor(white: 0.5, alpha: 0.6).setStroke()
            p.lineWidth = 0.5
            p.stroke()
            return true
        }
    }

    @objc private func pickPreset(_ sender: NSMenuItem) {
        if let hex = sender.representedObject as? String { Settings.shared.strokeColorHex = hex }
    }

    @objc private func openColorPanel() {
        let panel = NSColorPanel.shared
        panel.showsAlpha = false
        panel.color = NSColor(cgColor: Settings.shared.strokeColor) ?? .red
        panel.setTarget(self)
        panel.setAction(#selector(colorPanelChanged(_:)))
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    @objc private func colorPanelChanged(_ sender: NSColorPanel) {
        Settings.shared.strokeColorHex = Settings.hex(from: sender.color)
    }

    @objc private func toggleFill() {
        Settings.shared.fillWhite.toggle()
    }

    /// 이미 실행 중인데 Finder·Spotlight 에서 다시 열면 설정 창을 띄운다.
    /// 메뉴바 아이콘이 노치에 가려지거나 메뉴 막대 설정에서 꺼져도 설정·종료할 수 있게.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openSettings()
        return false
    }

    @objc func openSettings() {
        if settingsWC == nil {
            settingsWC = SettingsWindowController(onChange: { [weak self] in self?.applyHotkeys() })
        }
        settingsWC?.present()
    }

    @objc private func openPermission() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: 단축키

    func applyHotkeys() {
        let failed = HotkeyManager.shared.registerAll()
        guard !failed.isEmpty else { return }
        let hotkeys = Settings.shared.hotkeys
        let list = failed.map { "\($0.menuTitle) (\(hotkeys[$0]?.display ?? "?"))" }.joined(separator: ", ")
        let a = NSAlert()
        a.messageText = "단축키를 등록하지 못했습니다"
        a.informativeText = "\(list)\n다른 앱이 이미 쓰고 있을 수 있습니다. 설정에서 다른 조합으로 바꿔 주세요."
        NSApp.activate(ignoringOtherApps: true)
        a.runModal()
    }

    // MARK: 캡처

    private func startCapture(_ kind: ShapeKind) {
        if kind == .record {
            toggleRecorder()
            return
        }
        if kind == .combine {
            openCombine()
            return
        }
        if kind == .recapture {
            recapture()
            return
        }
        if let overlay {
            overlay.setShape(kind)
            return
        }
        guard !capturing else { return }
        capturing = true
        let previous = NSWorkspace.shared.frontmostApplication
        // 화면을 다 찍을 때까지(0.1초 남짓) 기다리지 않고 어두운 막부터 띄운다.
        // 찍을 때는 이 막을 빼고 찍고, 쓰던 앱이 회색으로 찍히지 않게 활성화는 찍은 뒤에 한다.
        var early: OverlayController?
        if kind != .fullscreen {
            let oc = OverlayController(screens: NSScreen.screens, shape: kind, previousApp: previous)
            oc.onClose = { [weak self] in self?.overlay = nil }
            self.overlay = oc
            oc.show(activate: false)
            early = oc
        }
        Task { @MainActor in
            defer { self.capturing = false }
            do {
                let shots = try await ScreenGrabber.captureAll(excludingOverlay: early != nil || self.recorder?.isVisible == true)
                if let early {
                    early.fill(shots)
                    early.becomeActive()
                    return
                }
                guard !shots.isEmpty else { return }
                if kind == .fullscreen {
                    // 전체 화면: 오버레이 없이 마우스가 있는 화면을 바로 복사
                    let mouse = NSEvent.mouseLocation
                    let shot = shots.first(where: { $0.screen.frame.contains(mouse) }) ?? shots[0]
                    let scale = shot.screen.backingScaleFactor
                    ClipboardWriter.write(shot.image, pointScale: scale)
                    let full = CGRect(origin: .zero, size: shot.screen.frame.size)
                    CaptureHistory.shared.add(shot.image, scale: scale, title: kind.title,
                                              region: CaptureRegion(displayID: shot.screen.displayID,
                                                                    path: CGPath(rect: full, transform: nil), shape: .rectangle))
                    NSSound(named: "Pop")?.play()
                    CopyToast.show(detail: OverlayController.detail(title: kind.title, image: shot.image, scale: scale),
                                   on: shot.screen)
                    return
                }
            } catch {
                early?.close()
                self.showPermissionAlert(error)
            }
        }
    }

    /// ⌥6: 마지막에 잡은 영역을 지금 화면에서 다시 잡아 둔 채 오버레이를 연다.
    /// 강조하고 Enter 하면 이전 캡처(왼쪽)와 이번 캡처(오른쪽)를 합치기 창에 넣는다.
    private func recapture() {
        if overlay != nil { return }
        guard let region = CaptureHistory.shared.lastRegion,
              let before = CaptureHistory.shared.lastRegionRecord?.image else {
            let keys = [ShapeKind.rectangle, .ellipse, .freeform].compactMap { Settings.shared.hotkeys[$0]?.display }
            let detail = keys.isEmpty ? "먼저 사각형·원·자유형으로 캡처해 주세요" : "먼저 \(keys.joined(separator: " · ")) 로 캡처해 주세요"
            CopyToast.show(title: "다시 찍을 영역이 없습니다", detail: detail,
                           duration: 2.2, symbol: "arrow.counterclockwise")
            return
        }
        guard !capturing else { return }
        capturing = true
        let previous = NSWorkspace.shared.frontmostApplication
        Task { @MainActor in
            defer { self.capturing = false }
            do {
                let shots = try await ScreenGrabber.captureAll()
                guard shots.contains(where: { $0.screen.displayID == region.displayID }) else {
                    CopyToast.show(title: "그 화면을 찾을 수 없습니다", detail: "지난 캡처를 한 모니터가 연결돼 있지 않습니다",
                                   duration: 2.2, symbol: "display")
                    return
                }
                let oc = OverlayController(shots: shots, shape: region.shape, previousApp: previous)
                oc.showsToast = false
                oc.onClose = { [weak self] in self?.overlay = nil }
                oc.onCopied = { [weak self] after in
                    DispatchQueue.main.async { self?.openCombine(replacing: [before, after]) }
                }
                self.overlay = oc
                oc.show()
                oc.preselect(region, note: "같은 영역 다시 캡처 → Enter 하면 전/후 합치기")
            } catch {
                self.showPermissionAlert(error)
            }
        }
    }

    // MARK: 화면 녹화

    /// ⌥8·메뉴: 녹화 창이 없으면 열고, 열려 있으면 녹화 시작, 녹화 중이면 멈춘다.
    private func toggleRecorder() {
        if ScreenRecorder.shared.isRecording { stopRecording(); return }
        if let recorder, recorder.isVisible { beginRecording(); return }
        overlay?.close()
        let r = recorder ?? RecorderController()
        r.onRecordButton = { [weak self] in
            if ScreenRecorder.shared.isRecording { self?.stopRecording() } else { self?.beginRecording() }
        }
        recorder = r
        r.show()
    }

    private func beginRecording() {
        guard !startingRecord, !stoppingRecord, let recorder, let (screen, rect) = recorder.region() else { return }
        startingRecord = true
        recorder.setRecording(true)   // 시작하는 동안 틀이 움직이지 않게 먼저 잠근다
        Task { @MainActor in
            defer { self.startingRecord = false }
            do {
                try await ScreenRecorder.shared.start(displayID: screen.displayID, rect: rect, screenSize: screen.frame.size,
                                                      scale: screen.backingScaleFactor)
            } catch {
                recorder.setRecording(false)
                if error is RecordError {
                    CopyToast.show(title: "녹화를 시작하지 못했습니다", detail: error.localizedDescription, duration: 3,
                                   symbol: "exclamationmark.triangle")
                } else {
                    recorder.close()   // 안내 창을 가리지 않게
                    self.showPermissionAlert(error)
                }
                return
            }
            self.statusItem.length = NSStatusItem.variableLength
            let dot = NSImage(systemSymbolName: "record.circle.fill", accessibilityDescription: "녹화 중")?
                .withSymbolConfiguration(.init(paletteColors: [.white, .systemRed]))
            dot?.isTemplate = false
            self.statusItem.button?.image = dot
            self.statusItem.button?.imagePosition = .imageLeading
            self.updateRecordClock()
            self.recordTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateRecordClock() }
            }
        }
    }

    private func updateRecordClock() {
        guard let began = ScreenRecorder.shared.startDate else { return }
        let elapsed = Date().timeIntervalSince(began)
        statusItem.button?.title = " \(RecordGeometry.clock(elapsed))"
        recorder?.setClock(RecordGeometry.clock(elapsed))
        if elapsed >= ScreenRecorder.maxDuration { stopRecording() }
    }

    @objc private func stopRecordingFromMenu() { stopRecording() }

    /// 녹화를 멈추고 파일을 클립보드에 올린다(카톡·슬랙·Jira 에 ⌘V 하면 파일로 붙는다).
    private func stopRecording() {
        guard !stoppingRecord else { return }
        stoppingRecord = true
        recordTimer?.invalidate()
        recordTimer = nil
        let icon = NSImage(systemSymbolName: "lasso", accessibilityDescription: "LassoCap")
        icon?.isTemplate = true
        statusItem.button?.image = icon
        statusItem.button?.title = ""
        statusItem.length = NSStatusItem.squareLength
        Task { @MainActor in
            let stopped = await ScreenRecorder.shared.stop()
            self.stoppingRecord = false
            self.recorder?.setRecording(false)   // 파일이 다 만들어진 뒤라 목록에 바로 나온다
            guard let result = stopped else {
                CopyToast.show(title: "녹화를 저장하지 못했습니다", detail: "화면이 바뀌지 않았거나 녹화가 중간에 끊겼습니다",
                               duration: 2.4, symbol: "exclamationmark.triangle")
                return
            }
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.writeObjects([result.url as NSURL])
            NSSound(named: "Pop")?.play()
            CopyToast.show(title: "녹화가 복사되었습니다",
                           detail: "\(RecordGeometry.clock(result.duration)) · 바탕화면에 저장",
                           duration: 2.4, symbol: "video.fill")
        }
    }

    private func showPermissionAlert(_ error: Error) {
        let a = NSAlert()
        a.messageText = "화면을 캡처할 수 없습니다"
        a.informativeText = "시스템 설정 → 개인정보 보호 및 보안 → 화면 및 시스템 오디오 기록에서 LassoCap 을 켠 뒤 앱을 다시 실행해 주세요.\n\n(\(error.localizedDescription))"
        a.addButton(withTitle: "설정 열기")
        a.addButton(withTitle: "닫기")
        NSApp.activate(ignoringOtherApps: true)
        if a.runModal() == .alertFirstButtonReturn { openPermission() }
    }
}
