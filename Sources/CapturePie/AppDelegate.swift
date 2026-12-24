import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var overlay: OverlayController?
    private var settingsWC: SettingsWindowController?
    private var capturing = false
    private var wheel: WheelController?
    /// 화면 녹화: 녹화 창과 메뉴바 시간
    private var recorder: RecorderController?
    private var recordTimer: Timer?
    private var scroller: ScrollCaptureController?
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
        statusItem.button?.image = Logo.image(size: 18)
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        HotkeyManager.shared.installHandler()
        HotkeyManager.shared.onTrigger = { [weak self] kind in
            MainActor.assumeIsolated { self?.wheel?.close() }
            self?.startCapture(kind)
        }
        HotkeyManager.shared.onWheel = { [weak self] down in
            MainActor.assumeIsolated {
                if down { self?.toggleWheel() } else { self?.wheel?.hotkeyReleased(at: NSEvent.mouseLocation) }
            }
        }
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
    /// 그래서 열려 있는 동안은 풀어 두고, 메뉴가 키를 직접 받게 한다(menuHasKeyEquivalent).
    func menuWillOpen(_ menu: NSMenu) {
        HotkeyManager.shared.unregisterAll()
    }

    func menuDidClose(_ menu: NSMenu) {
        HotkeyManager.shared.registerAll()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if let r = Updater.shared.available {
            let up = NSMenuItem(title: "새 버전 \(r.version) 업데이트…", action: #selector(openUpdate), keyEquivalent: "")
            up.target = self
            up.image = NSImage(systemSymbolName: "arrow.down.circle.fill", accessibilityDescription: nil)
            menu.addItem(up)
        }
        // 지금 버전을 함께 보여 줘 업데이트가 됐는지 바로 알 수 있다
        let notes = NSMenuItem(title: "업데이트 내역 (\(Updater.shared.currentVersion))…", action: #selector(openReleaseNotes), keyEquivalent: "")
        notes.target = self
        notes.image = NSImage(systemSymbolName: "list.bullet.rectangle", accessibilityDescription: nil)
        menu.addItem(notes)
        menu.addItem(.separator())
        if ScreenRecorder.shared.isRecording {
            let elapsed = Date().timeIntervalSince(ScreenRecorder.shared.startDate ?? Date())
            let stop = NSMenuItem(title: "녹화 멈추고 복사 (\(RecordGeometry.clock(elapsed)))", action: #selector(stopRecordingFromMenu),
                                  keyEquivalent: "")
            stop.target = self
            stop.image = NSImage(systemSymbolName: "stop.circle.fill", accessibilityDescription: nil)
            menu.addItem(stop)
            menu.addItem(.separator())
        }
        menu.addItem(historyMenuItem())
        let pause = NSMenuItem(title: "단축키 일시정지", action: #selector(togglePause), keyEquivalent: "")
        pause.target = self
        pause.state = Settings.shared.hotkeysPaused ? .on : .off
        pause.image = NSImage(systemSymbolName: "pause.circle", accessibilityDescription: nil)
        menu.addItem(pause)
        let settings = NSMenuItem(title: "설정…", action: #selector(openSettings), keyEquivalent: ",")
        settings.target = self
        settings.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: nil)
        menu.addItem(settings)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "CapturePie 종료", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    @objc private func openReleaseNotes() { NSWorkspace.shared.open(Updater.releasesPage) }

    /// 메뉴가 열린 채 단축키를 눌렀을 때의 캡처. 오버레이를 띄우는 모양은 찍을 때 우리 창(메뉴 포함)을 빼므로 바로 시작하고,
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
        guard !Settings.shared.hotkeysPaused else { return false }
        if Settings.shared.wheelHotkey?.matches(event) == true {
            target.pointee = self
            action.pointee = #selector(openWheelFromMenuKey(_:))
            return true
        }
        guard let kind = Settings.shared.hotkeys.first(where: { $0.value.matches(event) })?.key else { return false }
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

    // MARK: 원형 메뉴

    @MainActor @objc private func openWheelFromMenuKey(_ sender: Any?) {
        DispatchQueue.main.async { self.toggleWheel() }   // 메뉴가 닫힌 뒤에 키를 받게
    }

    /// 원형 메뉴를 열고, 떠 있으면 닫는다. 캡처 화면이 떠 있는 동안에는 열지 않는다(숫자·도구로 바로 고를 수 있다).
    @MainActor private func toggleWheel() {
        if let wheel { wheel.close(); return }
        guard overlay == nil, !capturing else { return }
        // 칸을 다 비웠으면 고를 게 없으니 채우는 곳을 연다
        if Settings.shared.wheelSlots.prefix(Settings.shared.wheelCount).allSatisfy({ $0 == nil }) { openSettings(); return }
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main else { return }
        let w = WheelController(mouse: mouse, screen: screen)
        w.onClose = { [weak self] in self?.wheel = nil }
        // 막 닫힌 원형 메뉴가 화면에서 사라지기 전에 찍힐 수 있어 우리 막을 빼고 찍는다
        w.onPick = { [weak self] in self?.startCapture($0, hidingOverlay: true) }
        wheel = w
        w.show()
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

    private var historyWC: HistoryController?

    /// ⌥0·원형 메뉴: 최근 캡처를 크게 보는 창. 떠 있으면 닫는다.
    @MainActor private func toggleHistory() {
        if let historyWC { historyWC.close(); return }
        overlay?.close()
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main else { return }
        let h = HistoryController(screen: screen)
        h.onClose = { [weak self] in self?.historyWC = nil }
        h.onAction = { [weak self] action, rec in
            switch action {
            case .copy: self?.copyAgain(rec)
            case .save: self?.saveAgain(rec, on: screen)
            case .combine: self?.sendToCombine(rec)
            case .clear, .close: break
            }
        }
        historyWC = h
        h.show()
    }

    @MainActor @objc private func openHistoryFromMenu() { DispatchQueue.main.async { self.toggleHistory() } }

    private func saveAgain(_ rec: CaptureRecord, on screen: NSScreen) {
        guard let img = rec.image else { return }
        // 처음 저장할 때 macOS 가 바탕화면 접근을 물으며 멈출 수 있어 따로 쓴다
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try CaptureFile.save(img, pointScale: rec.scale, in: ScreenRecorder.folder) }
            DispatchQueue.main.async {
                switch result {
                case .success(let url):
                    NSSound(named: "Pop")?.play()
                    CopyToast.show(title: "바탕화면에 저장했습니다", detail: url.lastPathComponent, on: screen)
                case .failure:
                    CopyToast.show(title: "저장하지 못했습니다", detail: "시스템 설정 → 파일 및 폴더에서 바탕화면 접근을 확인해 주세요",
                                   on: screen, duration: 4, symbol: "exclamationmark.triangle")
                }
            }
        }
    }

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
        if !items.isEmpty {
            let all = NSMenuItem(title: "크게 보기…", action: #selector(openHistoryFromMenu), keyEquivalent: "")
            all.target = self
            sub.addItem(all)
            sub.addItem(.separator())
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
        guard let id = sender.representedObject as? UUID, let rec = CaptureHistory.shared.record(id: id) else { return }
        copyAgain(rec)
    }

    private func copyAgain(_ rec: CaptureRecord) {
        guard let img = rec.image else { return }
        ClipboardWriter.write(img, pointScale: rec.scale)
        NSSound(named: "Pop")?.play()
        CopyToast.show(detail: rec.detail)
    }

    @objc private func sendHistoryToCombine(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID, let rec = CaptureHistory.shared.record(id: id) else { return }
        sendToCombine(rec)
    }

    private func sendToCombine(_ rec: CaptureRecord) {
        guard let img = rec.image else { return }
        let c = openCombine()
        c.canvas.insert([img], startingAt: c.canvas.selected)
    }

    @objc private func clearHistory() { CaptureHistory.shared.clear() }

    @MainActor @objc private func togglePause() {
        Settings.shared.hotkeysPaused.toggle()
        applyHotkeys()
        settingsWC?.model.reload()
    }

    /// 이미 실행 중인데 Finder·Spotlight 에서 다시 열면 설정 창을 띄운다.
    /// 메뉴바 아이콘이 노치에 가려지거나 메뉴 막대 설정에서 꺼져도 설정·종료할 수 있게.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openSettings()
        return false
    }

    @MainActor @objc func openSettings() { showSettings() }

    @MainActor @objc private func openUpdate() { showSettings(.about) }

    @MainActor private func showSettings(_ tab: SettingsTab? = nil) {
        if settingsWC == nil {
            settingsWC = SettingsWindowController(register: { HotkeyManager.shared.registerAll() },
                                                  unregister: { HotkeyManager.shared.unregisterAll() })
        }
        settingsWC?.present(tab)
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
        let list = failed.joined(separator: ", ")
        let a = NSAlert()
        a.messageText = "단축키를 등록하지 못했습니다"
        a.informativeText = "\(list)\n다른 앱이 이미 쓰고 있을 수 있습니다. 설정에서 다른 조합으로 바꿔 주세요."
        NSApp.activate(ignoringOtherApps: true)
        a.runModal()
    }

    // MARK: 캡처

    private func startCapture(_ kind: ShapeKind, hidingOverlay: Bool = false) {
        if kind == .record {
            toggleRecorder()
            return
        }
        if kind == .scroll {
            MainActor.assumeIsolated { toggleScroll() }
            return
        }
        if kind == .recent {
            MainActor.assumeIsolated { toggleHistory() }
            return
        }
        if kind == .combine {
            openCombine()
            return
        }
        if kind == .recapture {
            recapture(hidingOverlay: hidingOverlay)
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
                let shots = try await ScreenGrabber.captureAll(excludingOverlay: hidingOverlay || early != nil || self.recorder?.isVisible == true)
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
                    let image = Settings.shared.watermark.stamped(shot.image, scale: scale)
                    ClipboardWriter.write(image, pointScale: scale)
                    let full = CGRect(origin: .zero, size: shot.screen.frame.size)
                    CaptureHistory.shared.add(image, scale: scale, title: kind.title,
                                              region: CaptureRegion(displayID: shot.screen.displayID,
                                                                    path: CGPath(rect: full, transform: nil), shape: .rectangle))
                    NSSound(named: "Pop")?.play()
                    CopyToast.show(detail: OverlayController.detail(title: kind.title, image: image, scale: scale),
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
    private func recapture(hidingOverlay: Bool) {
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
                let shots = try await ScreenGrabber.captureAll(excludingOverlay: hidingOverlay)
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

    // MARK: 스크롤 캡처

    /// ⌥9: 틀이 없으면 띄우고, 틀이 있으면 시작, 찍는 중이면 끝내고 복사한다.
    @MainActor private func toggleScroll() {
        if let scroller, scroller.isVisible { scroller.mainAction(); return }
        if ScreenRecorder.shared.isRecording {
            CopyToast.show(title: "녹화 중입니다", detail: "녹화를 멈춘 뒤 스크롤 캡처를 해 주세요", duration: 2.2, symbol: "video.fill")
            return
        }
        overlay?.close()
        recorder?.close()
        let s = scroller ?? ScrollCaptureController()
        s.onFinished = { img, screen, gaps in
            guard let img else {
                CopyToast.show(title: "스크롤 캡처를 만들지 못했습니다", detail: "틀 안 화면이 찍히지 않았습니다",
                               duration: 2.4, symbol: "exclamationmark.triangle")
                return
            }
            let scale = screen?.backingScaleFactor ?? 2
            ClipboardWriter.write(img, pointScale: scale)
            CaptureHistory.shared.add(img, scale: scale, title: ShapeKind.scroll.title)
            NSSound(named: "Pop")?.play()
            if gaps > 0 {
                CopyToast.show(title: "복사됨 · \(gaps)곳 빠짐", detail: "빠진 자리에 '여기 일부 빠짐'이라고 표시했습니다",
                               on: screen, duration: 3, symbol: "exclamationmark.triangle")
            } else {
                CopyToast.show(detail: OverlayController.detail(title: ShapeKind.scroll.title, image: img, scale: scale), on: screen)
            }
        }
        s.onError = { [weak self] error in
            if error is RecordError {
                CopyToast.show(title: "스크롤 캡처를 시작하지 못했습니다", detail: error.localizedDescription, duration: 3,
                               symbol: "exclamationmark.triangle")
            } else {
                self?.showPermissionAlert(error)
            }
        }
        s.onNeedsPermission = { [weak self] in self?.askAutoScroll($0) }
        scroller = s
        s.show()
    }

    /// 자동 스크롤 권한 안내. macOS 27.3 부터는 시스템 창이 뜨지 않아 누를 단추를 순서대로 알려 준다.
    @MainActor
    private func askAutoScroll(_ target: ScrollTarget?) {
        let level = ScrollPermission.level(for: target), name = target?.name ?? "굴릴 앱"
        ScrollPermission.request(for: target)
        guard #available(macOS 27.3, *) else { return }   // 시스템 창이 안내한다
        let a = NSAlert()
        if level == .app {
            a.messageText = "\(name) 창은 '앱 선택' 허용만으로는 굴릴 수 없습니다"
            a.informativeText = "이 창에는 옮길 수 있는 스크롤 막대가 없습니다. 자동으로 굴리려면 목록에서 CapturePie 를 지우고 다시 넣으면서 '시스템 보호 기능 오버라이드'를 골라야 합니다.\n\n이 허용은 Mac 과 모든 앱을 제어할 수 있는 큰 권한입니다. 원하지 않으면 '시작'을 누르고 직접 굴려 주세요."
        } else {
            a.messageText = "자동 스크롤을 쓰려면 설정에서 허용해 주세요"
            a.informativeText = """
            1. 목록 아래 + 를 누르고 '최근 요청'에서 CapturePie 를 고릅니다.
            2. 둘 중 하나를 고릅니다.
              • 앱 선택: \(name)만 허용합니다. 안 굴러가는 앱도 있습니다.
              • 시스템 보호 기능 오버라이드: 어느 앱이든 굴릴 수 있지만, Mac 전체를 제어할 수 있는 큰 권한입니다.
            3. 허용을 마치고 자동 스크롤을 다시 누릅니다.

            허용했는데도 이 창이 또 뜨면 CapturePie 를 껐다 켜 주세요. 직접 굴리는 스크롤 캡처는 허용 없이도 됩니다.
            """
        }
        a.addButton(withTitle: "설정 열기")
        a.addButton(withTitle: "닫기")
        NSApp.activate(ignoringOtherApps: true)
        guard a.runModal() == .alertFirstButtonReturn,
              let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") else { return }
        NSWorkspace.shared.open(url)
        ScrollPermission.waitForGrant(target, from: level) {
            CopyToast.show(title: "허용되었습니다", detail: "스크롤 캡처에서 자동 스크롤을 다시 눌러 주세요", duration: 4,
                           symbol: "checkmark.circle")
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
        statusItem.button?.image = Logo.image(size: 18)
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
        a.informativeText = "시스템 설정 → 개인정보 보호 및 보안 → 화면 및 시스템 오디오 기록에서 CapturePie 를 켠 뒤 앱을 다시 실행해 주세요.\n\n(\(error.localizedDescription))"
        a.addButton(withTitle: "설정 열기")
        a.addButton(withTitle: "닫기")
        NSApp.activate(ignoringOtherApps: true)
        if a.runModal() == .alertFirstButtonReturn { openPermission() }
    }
}
