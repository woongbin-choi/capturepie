import AppKit
import Carbon.HIToolbox

/// 최근 캡처 기록·⇧6 같은 영역 다시 캡처(전/후 합치기) 검증.
enum HistorySelfTest {
    static func run(screen: CGImage, size: CGSize, scale: CGFloat) -> Int {
        var failures = 0
        var t: TimeInterval = 20000
        func check(_ name: String, _ ok: Bool) {
            if !ok { failures += 1 }
            print("\(ok ? "PASS" : "FAIL") 기록 \(name)")
        }
        func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat, _ w: NSWindow) -> NSEvent {
            t += 0.05
            return NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: y), modifierFlags: [], timestamp: t,
                                      windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        func press(_ v: OverlayView, _ w: NSWindow, _ code: Int, _ chars: String) {
            t += 0.05
            v.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: t,
                                             windowNumber: w.windowNumber, context: nil, characters: chars,
                                             charactersIgnoringModifiers: chars, isARepeat: false, keyCode: UInt16(code))!)
        }
        /// 테스트용 오버레이 하나 (화면 번호 77)
        func overlay(_ history: CaptureHistory, _ pb: NSPasteboard, shape: ShapeKind = .ellipse)
            -> (OverlayView, NSWindow, OverlayController) {
            let w = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: true)
            let v = OverlayView(frame: NSRect(origin: .zero, size: size), image: screen, scale: scale, shape: shape)
            v.displayID = 77
            w.contentView = v
            let oc = OverlayController(shots: [], shape: shape, previousApp: nil)
            oc.pasteboard = pb
            oc.showsToast = false
            oc.history = history
            oc.attachForTesting(v)
            return (v, w, oc)
        }
        let pb = NSPasteboard(name: NSPasteboard.Name("CapturePieHistoryTest"))
        defer { pb.releaseGlobally() }

        // 1) 원으로 캡처 → 기록·영역 저장
        let history = CaptureHistory()
        do {
            let (v, w, oc) = overlay(history, pb)   // 뷰는 컨트롤러를 약하게 잡으므로 끝까지 붙잡아 둔다
            v.mouseDown(with: mouse(.leftMouseDown, 100, 100, w))
            v.mouseDragged(with: mouse(.leftMouseDragged, 300, 200, w))
            v.mouseUp(with: mouse(.leftMouseUp, 300, 200, w))
            press(v, w, kVK_Return, "\r")
            _ = oc
        }
        let first = history.items.first
        check("캡처하면 기록 1장 + 마지막 영역(원·화면 77) 저장",
              history.items.count == 1 && history.lastRegion?.shape == .ellipse && history.lastRegion?.displayID == 77
                && history.lastRegionRecord?.id == first?.id && first?.detail == "원 · 200 × 100")

        // 2) ⇧6: 같은 영역을 미리 잡아 둔 채로 열림 → Enter → 같은 크기, 전/후 콜백
        var after: CGImage?
        do {
            guard let region = history.lastRegion else { check("⇧6 영역 미리 잡기", false); return failures }
            let (v, w, oc) = overlay(history, pb, shape: .rectangle)
            var got: CGImage?
            oc.onCopied = { got = $0 }
            let ok = oc.preselect(region, note: "전/후")
            let ready = ok && v.phaseName == "annotating" && v.shape == .ellipse
                && v.selection?.boundingBoxOfPath == region.path.boundingBoxOfPath
            v.setTool(.box)
            v.mouseDown(with: mouse(.leftMouseDown, 150, 120, w))
            v.mouseDragged(with: mouse(.leftMouseDragged, 250, 180, w))
            v.mouseUp(with: mouse(.leftMouseUp, 250, 180, w))
            press(v, w, kVK_Return, "\r")
            after = got
            check("⇧6 지난 영역(원)이 잡힌 채 강조 단계로 시작", ready)
            check("⇧6 Enter → 같은 크기로 복사 + 전/후 콜백",
                  got?.width == first?.pixelSize.width.intValue && got?.height == first?.pixelSize.height.intValue
                    && history.items.count == 2)
        }
        do {
            let (_, _, oc) = overlay(history, pb)
            let other = CaptureRegion(displayID: 5, path: CGPath(rect: CGRect(x: 0, y: 0, width: 10, height: 10), transform: nil), shape: .rectangle)
            check("⇧6 그 모니터가 없으면 미리 잡기 실패", oc.preselect(other) == false)
        }

        // 3) 합치기 창: 전/후로 바꿔 넣기, ⌘Z 로 원래 내용 복구
        if let beforeImg = first?.image, let after {
            let c = CombineController()
            c.interactive = false
            c.history = history
            c.panel.contentView?.layoutSubtreeIfNeeded()
            let red = solid(80, 40, CGColor(red: 1, green: 0, blue: 0, alpha: 1))!
            c.canvas.splitSelected(vertical: false)
            c.canvas.insert([red], startingAt: c.canvas.layout.leafIDs[0])
            let leavesBefore = c.canvas.layout.leafIDs.count
            c.canvas.replaceAll(with: [beforeImg, after])
            let ids = c.canvas.layout.leafIDs
            let placed = ids.count == 2 && c.canvas.images[ids[0]]?.width == beforeImg.width
                && c.canvas.images[ids[1]] === after
            c.canvas.undo()
            check("전/후: 기본 두 칸에 왼쪽=전, 오른쪽=후", placed)
            check("전/후로 바꾼 뒤 ⌘Z 하면 원래 칸·이미지로", c.canvas.layout.leafIDs.count == leavesBefore
                  && c.canvas.images.values.contains { $0 === red })
            c.canvas.replaceAll(with: [beforeImg, after])
            c.outputPasteboard = pb
            c.copyCombined()
            check("합친 결과도 기록에 남음(맨 앞)", history.items.first?.title == "이미지 합치기" && history.items.count == 3)
        }

        // 4) 최대 10장, 오래된 것부터 밀려남. 영역 없는 기록은 마지막 영역을 바꾸지 않음
        let h2 = CaptureHistory()
        let img = solid(40, 20, CGColor(gray: 0.5, alpha: 1))!
        let reg = CaptureRegion(displayID: 1, path: CGPath(rect: .init(x: 0, y: 0, width: 20, height: 10), transform: nil), shape: .rectangle)
        h2.add(img, scale: 2, title: "첫째", region: reg)
        for i in 0..<11 { h2.add(img, scale: 2, title: "n\(i)") }
        check("10장까지만 보관, 최신이 맨 앞", h2.items.count == 10 && h2.items.first?.title == "n10" && !h2.items.contains { $0.title == "첫째" })
        check("영역 없는 기록(합치기 등)은 ⇧6 영역을 바꾸지 않음", h2.lastRegion?.displayID == 1 && h2.lastRegionRecord?.title == "첫째")
        let thumb = h2.items.first.flatMap(CaptureHistory.thumbnail)
        check("메뉴 미리보기 높이 36, 비율 유지(최대 96)", thumb?.size == NSSize(width: 72, height: 36))
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        check("시간 표시: 오늘은 HH:mm, 다른 날은 M/d HH:mm",
              CaptureHistory.timeLabel(now, now: now).count == 5
                && CaptureHistory.timeLabel(now.addingTimeInterval(-3 * 86400), now: now).contains("/"))
        h2.clear()
        check("기록 지우기", h2.items.isEmpty && h2.lastRegion == nil)
        return failures
    }

    /// 최근 캡처 창: 화살표·Enter·⌘S·단추, 긴 그림, 빈 상태
    @MainActor
    static func window(screen: CGImage, scale: CGFloat, outDir: String) -> Int {
        var failures = 0
        func check(_ name: String, _ ok: Bool) {
            if !ok { failures += 1 }
            print("\(ok ? "PASS" : "FAIL") 최근 캡처 창 \(name)")
        }
        guard let display = NSScreen.main, let small = solid(300, 200, CGColor(srgbRed: 0.2, green: 0.5, blue: 1, alpha: 1)),
              let doc = ScrollSelfTest.makeDoc(width: 800, height: 6000, seed: 4), let long = ScrollStitcher.image(doc.pixels, width: 800, height: 6000) else { return 1 }
        let h = CaptureHistory()
        h.add(small, scale: 2, title: "사각형")
        h.add(long, scale: 2, title: "스크롤 캡처")
        h.add(screen, scale: scale, title: "전체 화면")
        var got: [String] = [], closed = 0
        func open() -> HistoryController {
            let c = HistoryController(screen: display, history: h)
            c.onAction = { got.append("\($0) \($1.title)") }
            c.onClose = { closed += 1 }
            c.window?.orderFrontRegardless()
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
            return c
        }
        func key(_ code: Int, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                             characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(code))!
        }
        func shot(_ c: HistoryController, _ name: String) {
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
            guard let v = c.window?.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
            v.cacheDisplay(in: v.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: outDir).appendingPathComponent(name))
        }
        func click(_ c: HistoryController, _ x: CGFloat, _ y: CGFloat) {
            guard let w = c.window else { return }
            for t in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                w.sendEvent(NSEvent.mouseEvent(with: t, location: CGPoint(x: x, y: y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            }
        }
        var c = open()
        shot(c, "history-1.png")
        let first = c.model.selected == 0 && c.model.current?.title == "전체 화면"
        c.window?.contentView?.keyDown(with: key(123))
        let stays = c.model.selected == 0
        c.window?.contentView?.keyDown(with: key(124))
        check("최신부터 보이고 화살표로 넘김", first && stays && c.model.current?.title == "스크롤 캡처")
        shot(c, "history-2.png")
        click(c, 18 + 73 * 2 + 32, 18 + 26)
        check("아래 작은 그림을 클릭해 고름", c.model.current?.title == "사각형")
        c.window?.contentView?.keyDown(with: key(36))
        check("Enter 로 복사하고 닫힘", got == ["copy 사각형"] && closed == 1 && c.window == nil)
        c = open()
        let took = c.window?.contentView?.performKeyEquivalent(with: key(1, .command)) == true
        check("⌘S 로 저장", took && got.last == "save 전체 화면" && closed == 2)
        c = open()
        click(c, HistoryController.size.width - 18 - 30, 18 + 52 + 14 + 16)
        check("복사 단추 클릭", got.last == "copy 전체 화면" && got.count == 3 && closed == 3)
        c = open()
        c.act(.clear)
        shot(c, "history-0.png")
        c.window?.contentView?.keyDown(with: key(36))
        let quiet = got.count == 3 && c.window != nil
        c.window?.contentView?.keyDown(with: key(53))
        check("기록을 지우면 빈 안내, ESC 로 닫힘", h.items.isEmpty && quiet && closed == 4)
        return failures
    }

    private static func solid(_ w: Int, _ h: Int, _ c: CGColor) -> CGImage? {
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(c)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }
}

private extension CGFloat { var intValue: Int { Int(self) } }
