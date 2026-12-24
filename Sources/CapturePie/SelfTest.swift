import AppKit

/// 화면 기록 권한 없이 자르기·합성·클립보드 쓰기를 검증한다.
/// `CapturePie --selftest <출력폴더>` : 모양별 PNG 를 만들고, 전용 페이스트보드(일반 클립보드 아님)에 써서 되읽는다.
/// `CapturePie --selftest <출력폴더> 스크롤 설정 …` : 고른 묶음만 돌린다(묶음 이름은 `groups`).
enum SelfTest {
    /// 묶음 이름과 설명
    static let groups: [(name: String, about: String)] = [
        ("캡처", "모양별 자르기·클립보드, 색, 오버레이 마우스·키보드"),
        ("강조", "캡처 화면 도구(선·글자·번호·잇기 등)"),
        ("편집", "회전·자르기·버리기·완료 저장"),
        ("기록", "최근 캡처"),
        ("채우기", "빈 곳 채우기"),
        ("합치기", "여러 장 합치기"),
        ("스크롤", "스크롤 캡처 이어 붙이기"),
        ("업데이트", "업데이트 확인(오프라인)"),
        ("알림", "복사 알림, 단축키 글자"),
        ("메뉴", "트레이 메뉴 키"),
        ("녹화", "화면 녹화 창"),
        ("설정", "설정 창"),
        ("워터마크", "워터마크 그리기·자동 적용·캡처마다 빼기"),
        ("원형", "원형 메뉴"),
    ]

    static func run(outDir: String, only: [String] = []) -> Int32 {
        let unknown = only.filter { name in !groups.contains { $0.name == name } }
        if !unknown.isEmpty {
            print("FAIL 모르는 묶음: \(unknown.joined(separator: ", "))")
            for g in groups { print("  \(g.name) — \(g.about)") }
            return 1
        }
        func on(_ name: String) -> Bool { only.isEmpty || only.contains(name) }
        let size = CGSize(width: 800, height: 600)
        let scale: CGFloat = 2
        guard let screen = makeFakeScreen(size: size, scale: scale) else {
            print("FAIL: 가짜 화면 이미지 생성 실패"); return 1
        }
        try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)
        let pb = NSPasteboard(name: NSPasteboard.Name("CapturePieSelfTest"))
        defer { pb.releaseGlobally() }

        let start = CGPoint(x: 100, y: 100), end = CGPoint(x: 500, y: 400)
        var circlePts: [CGPoint] = []
        for i in 0..<60 {
            let t = Double(i) / 60 * 2 * .pi
            circlePts.append(CGPoint(x: 300 + 200 * cos(t), y: 250 + 120 * sin(t) + 30 * sin(3 * t)))
        }
        let stroke = Stroke(path: smoothPath([CGPoint(x: 250, y: 220), CGPoint(x: 300, y: 260), CGPoint(x: 350, y: 230)], closed: false),
                            width: 6, color: CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        var failures = 0
        if on("캡처") {
        for kind in ShapeKind.allCases where kind != .fullscreen && kind.isCaptureShape {
            for constrained in [false, true] {
                let path = kind.shape.path(start: start, current: end, points: circlePts, constrained: constrained)
                guard let img = Cropper.render(screenImage: screen, screenSize: size, clip: path,
                                               strokes: [stroke], fillWhite: kind != .ellipse) else {
                    print("FAIL \(kind.rawValue): render nil"); failures += 1; continue
                }
                let box = path.boundingBoxOfPath.integral
                let expectW = Int(box.width * scale), expectH = Int(box.height * scale)
                let sizeOK = abs(img.width - expectW) <= 2 && abs(img.height - expectH) <= 2
                ClipboardWriter.write(img, pointScale: scale, to: pb)
                let types = pb.types ?? []
                let back = pb.data(forType: .png).flatMap { NSBitmapImageRep(data: $0) }
                let pbOK = types.contains(.png) && types.contains(.tiff) && back?.pixelsWide == img.width
                let file = "\(outDir)/\(kind.rawValue)\(constrained ? "-constrained" : "").png"
                if let png = NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:]) {
                    try? png.write(to: URL(fileURLWithPath: file))
                }
                let ok = sizeOK && pbOK
                if !ok { failures += 1 }
                print("\(ok ? "PASS" : "FAIL") \(kind.rawValue)\(constrained ? " ⇧" : "") \(img.width)x\(img.height) (기대 \(expectW)x\(expectH)) pasteboard=\(pbOK) → \(file)")
            }
        }
        // 강조 색: 프리셋 hex → CGColor → hex 가 그대로 돌아오는지, 렌더 결과 획 픽셀이 그 색인지
        for preset in Settings.defaultPalette + ["000000", "FFFFFF"] {
            let back = Settings.hex(from: NSColor(cgColor: Settings.color(hex: preset))!)
            let path = CGPath(rect: CGRect(x: 100, y: 100, width: 200, height: 200), transform: nil)
            let line = CGMutablePath()
            line.move(to: CGPoint(x: 120, y: 200)); line.addLine(to: CGPoint(x: 280, y: 200))
            let img = Cropper.render(screenImage: screen, screenSize: size, clip: path,
                                     strokes: [Stroke(path: line, width: 10, color: Settings.color(hex: preset))],
                                     fillWhite: true)
            let rep = img.map { NSBitmapImageRep(cgImage: $0) }
            // colorAt 은 색공간 변환이 끼므로 원시 바이트(sRGB 컨텍스트)를 직접 읽는다
            var raw = [Int](repeating: 0, count: 4)
            rep?.getPixel(&raw, atX: 200, y: 200)
            let px = String(format: "%02X%02X%02X", raw[0], raw[1], raw[2])
            let ok = back == preset && px == preset
            if !ok { failures += 1 }
            print("\(ok ? "PASS" : "FAIL") color \(preset) hex=\(back) 획픽셀=\(px)")
        }
        failures += overlayInteractionTests(screen: screen, size: size, scale: scale)
        failures += keyboardTests(screen: screen, size: size, scale: scale)
        // 전체 화면 결과 이미지(README 예시용)
        if let png = NSBitmapImageRep(cgImage: screen).representation(using: .png, properties: [:]) {
            try? png.write(to: URL(fileURLWithPath: "\(outDir)/fullscreen.png"))
        }
        }
        if on("강조") { failures += AnnotationSelfTest.run(screen: screen, size: size, scale: scale, outDir: outDir) }
        if on("편집") { failures += EditSelfTest.run(screen: screen, size: size, scale: scale, outDir: outDir) }
        if on("기록") {
            failures += HistorySelfTest.run(screen: screen, size: size, scale: scale)
            failures += MainActor.assumeIsolated { HistorySelfTest.window(screen: screen, scale: scale, outDir: outDir) }
        }
        if on("채우기") { failures += FillSelfTest.run(screen: screen) }
        if on("합치기") { failures += CombineSelfTest.run(outDir: outDir) }
        if on("스크롤") { failures += ScrollSelfTest.run(outDir: outDir) }
        if on("업데이트") { failures += UpdateSelfTest.offline() }
        if on("알림") {
        // 복사 알림 모양: 그려서 파일로 남기고 크기·문구 확인
        let toast = ToastView(title: "복사되었습니다", detail: "사각형 · 640 × 320")
        toast.frame = NSRect(origin: .zero, size: toast.fittingSize)
        toast.layoutSubtreeIfNeeded()
        if let bmp = toast.bitmapImageRepForCachingDisplay(in: toast.bounds) {
            toast.cacheDisplay(in: toast.bounds, to: bmp)
            try? bmp.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(outDir)/toast.png"))
        }
        let tOK = toast.bounds.width >= 190 && toast.bounds.width < 300 && toast.bounds.height < 56
            && toast.titleLabel.stringValue == "복사되었습니다"
        if !tOK { failures += 1 }
        print("\(tOK ? "PASS" : "FAIL") 복사 알림 크기 \(Int(toast.bounds.width))x\(Int(toast.bounds.height)) → \(outDir)/toast.png")

        // 튕기는 곡선: 0 에서 시작, 목표를 살짝 넘었다가, 끝에서 정확히 1
        let samples = stride(from: 0.0, through: CopyToast.riseDuration, by: 0.01).map { CopyToast.bounce($0) }
        let peak = samples.max() ?? 0
        let bOK = CopyToast.bounce(0) == 0 && peak > 1.05 && peak < 1.2 && CopyToast.bounce(CopyToast.riseDuration) == 1
        if !bOK { failures += 1 }
        print("\(bOK ? "PASS" : "FAIL") 알림 튕김 곡선: 최대 \(String(format: "%.3f", Double(peak)))배 넘었다가 1 로 멈춤")

        // 실제 알림 패널을 띄워 0.8초 돌린 뒤 화면 아래 가운데에 멈췄는지 확인 (화면에 잠깐 보임)
        if let screen = NSScreen.main {
            let p = CopyToast.show(detail: "자체 테스트", on: screen, duration: 1.2)
            let rest = CopyToast.restingOrigin(size: p.frame.size, in: screen.visibleFrame)
            let startY = p.frame.minY
            RunLoop.main.run(until: Date().addingTimeInterval(0.8))
            let f = p.frame
            let lOK = abs(f.minY - rest.y) < 1 && abs(f.midX - screen.visibleFrame.midX) < 1
                && startY < rest.y - 30 && p.alphaValue > 0.99
            if !lOK { failures += 1 }
            print("\(lOK ? "PASS" : "FAIL") 알림 실제 표시: 시작 y=\(Int(startY)) → 멈춤 y=\(Int(f.minY)) (기대 \(Int(rest.y)), 화면 아래 여백 \(Int(f.minY - screen.visibleFrame.minY)))")
            p.orderOut(nil)
        }
        // 단축키 녹화 표시: 한글 입력 상태여도 영문 자판 글자로
        for (code, want) in [(UInt16(0), "A"), (UInt16(6), "Z"), (UInt16(18), "1"), (UInt16(21), "4")] {
            let got = KeyCombo.asciiLabel(keyCode: code) ?? "nil"
            let ok = got == want
            if !ok { failures += 1 }
            print("\(ok ? "PASS" : "FAIL") 단축키 표시 keyCode \(code) → \(got)")
        }
        }
        if on("메뉴") { failures += MenuKeySelfTest.run() }
        if on("녹화") { failures += RecorderSelfTest.run(outDir: outDir) }
        if on("워터마크") { failures += WatermarkSelfTest.run(screen: screen, size: size, scale: scale, outDir: outDir) }
        if on("설정") { failures += MainActor.assumeIsolated { SettingsSelfTest.run(outDir: outDir) } }
        if on("원형") { failures += MainActor.assumeIsolated { WheelSelfTest.run(outDir: outDir) } }
        print(failures == 0 ? "ALL PASS" : "\(failures) FAIL")
        return failures == 0 ? 0 : 1
    }

    /// 실제 NSEvent 를 OverlayView 에 직접 넣어 마우스 흐름을 검증한다(화면 권한 불필요).
    private static func overlayInteractionTests(screen: CGImage, size: CGSize, scale: CGFloat) -> Int {
        var failures = 0
        var t: TimeInterval = 1000
        func ev(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat, clicks: Int = 1,
                flags: NSEvent.ModifierFlags = [], win: NSWindow) -> NSEvent {
            t += 0.05
            return NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: y), modifierFlags: flags,
                                      timestamp: t, windowNumber: win.windowNumber, context: nil,
                                      eventNumber: 0, clickCount: clicks, pressure: 1)!
        }
        /// 시나리오 하나: 새 오버레이를 만들고 steps 를 실행한 뒤 복사됐는지/이미지 크기를 돌려준다.
        func scenario(_ name: String, shape: ShapeKind, expectCopy: Bool, expectSize: (Int, Int)? = nil,
                      _ steps: (OverlayView, NSWindow) -> Void) {
            let pb = NSPasteboard(name: NSPasteboard.Name("CapturePieSelfTest-\(name)"))
            pb.clearContents()
            defer { pb.releaseGlobally() }
            let win = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless,
                               backing: .buffered, defer: true)
            let view = OverlayView(frame: NSRect(origin: .zero, size: size), image: screen, scale: scale, shape: shape)
            win.contentView = view
            let oc = OverlayController(shots: [], shape: shape, previousApp: nil)
            oc.pasteboard = pb
            oc.showsToast = false
            oc.attachForTesting(view)
            steps(view, win)
            let rep = pb.data(forType: .png).flatMap { NSBitmapImageRep(data: $0) }
            var ok = (rep != nil) == expectCopy
            if let e = expectSize, let rep { ok = ok && rep.pixelsWide == e.0 && rep.pixelsHigh == e.1 }
            if !ok { failures += 1 }
            let got = rep.map { "\($0.pixelsWide)x\($0.pixelsHigh)" } ?? "복사 안 됨"
            print("\(ok ? "PASS" : "FAIL") 조작 \(name): \(got)")
        }
        func select(_ v: OverlayView, _ w: NSWindow, flags: NSEvent.ModifierFlags = []) {
            v.mouseDown(with: ev(.leftMouseDown, 100, 100, flags: flags, win: w))
            v.mouseDragged(with: ev(.leftMouseDragged, 200, 150, flags: flags, win: w))
            v.mouseDragged(with: ev(.leftMouseDragged, 300, 200, flags: flags, win: w))
            v.mouseUp(with: ev(.leftMouseUp, 300, 200, flags: flags, win: w))
        }
        func stroke(_ v: OverlayView, _ w: NSWindow) {
            v.mouseDown(with: ev(.leftMouseDown, 150, 150, win: w))
            v.mouseDragged(with: ev(.leftMouseDragged, 200, 170, win: w))
            v.mouseDragged(with: ev(.leftMouseDragged, 250, 160, win: w))
            v.mouseUp(with: ev(.leftMouseUp, 250, 160, win: w))
        }
        func doubleClick(_ v: OverlayView, _ w: NSWindow, at x: CGFloat = 220, _ y: CGFloat = 140) {
            v.mouseDown(with: ev(.leftMouseDown, x, y, clicks: 1, win: w))
            v.mouseUp(with: ev(.leftMouseUp, x, y, clicks: 1, win: w))
            v.mouseDown(with: ev(.leftMouseDown, x, y, clicks: 2, win: w))
            v.mouseUp(with: ev(.leftMouseUp, x, y, clicks: 2, win: w))
        }
        let full = (Int(200 * scale), Int(100 * scale))
        scenario("영역만 잡고 더블클릭", shape: .rectangle, expectCopy: true, expectSize: full) { v, w in
            select(v, w); doubleClick(v, w)
        }
        scenario("강조 1번 후 더블클릭", shape: .rectangle, expectCopy: true, expectSize: full) { v, w in
            select(v, w); stroke(v, w); doubleClick(v, w)
        }
        scenario("강조 여러 번 후 더블클릭", shape: .freeform, expectCopy: true) { v, w in
            select(v, w); stroke(v, w); stroke(v, w); doubleClick(v, w, at: 180, 160)
        }
        scenario("강조 직후 같은 자리 클릭은 복사 아님", shape: .rectangle, expectCopy: false) { v, w in
            select(v, w); stroke(v, w)
            v.mouseDown(with: ev(.leftMouseDown, 250, 160, clicks: 2, win: w))
            v.mouseUp(with: ev(.leftMouseUp, 250, 160, clicks: 2, win: w))
        }
        scenario("⇧1 누른 손 그대로 드래그해도 비율 고정 안 됨", shape: .rectangle, expectCopy: true, expectSize: full) { v, w in
            // 단축키의 ⇧ 를 아직 안 뗀 채 오버레이가 열린 상태: 정사각형이 되면 안 된다
            v.shiftReleasedSinceOpen = false
            select(v, w, flags: .shift); doubleClick(v, w)
        }
        scenario("⇧ 뗀 신호를 못 받았어도(오버레이 활성화 전에 뗌) 드래그 중 ⇧ 면 정사각형", shape: .rectangle, expectCopy: true,
                 expectSize: (Int(200 * scale), Int(200 * scale))) { v, w in
            // 0.4.3 회귀: flagsChanged 가 쓰던 앱으로 가 버려 비율 고정이 영영 안 켜지던 경우
            v.shiftReleasedSinceOpen = false
            v.mouseDown(with: ev(.leftMouseDown, 100, 100, win: w))
            v.mouseDragged(with: ev(.leftMouseDragged, 300, 240, flags: .shift, win: w))
            v.mouseUp(with: ev(.leftMouseUp, 300, 240, flags: .shift, win: w))
            doubleClick(v, w)
        }
        scenario("⇧ 한 번 뗐다가 다시 누르면 정사각형", shape: .rectangle, expectCopy: true,
                 expectSize: (Int(200 * scale), Int(200 * scale))) { v, w in
            v.shiftReleasedSinceOpen = false
            v.flagsChanged(with: NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: [],
                                                  timestamp: 0, windowNumber: w.windowNumber, context: nil,
                                                  characters: "", charactersIgnoringModifiers: "",
                                                  isARepeat: false, keyCode: 56)!)
            select(v, w, flags: .shift); doubleClick(v, w)
        }
        return failures
    }

    /// 키보드 조작 검증. 사용자는 한글 입력 상태로 쓰므로 글자를 한글 자모로 넣어
    /// "키 위치(keyCode)" 로 판별하는지 확인한다. AppKit 처럼 ⌘ 조합은 performKeyEquivalent 를 먼저 거친다.
    private static func keyboardTests(screen: CGImage, size: CGSize, scale: CGFloat) -> Int {
        var failures = 0
        var t: TimeInterval = 5000
        let savedColor = Settings.shared.strokeColorHex
        // 내 색을 바꿔 쓰는 사람의 설정으로도 결과가 같게 기본 색으로 시작한다
        let savedPalette = Settings.shared.palette
        Settings.shared.palette = Settings.defaultPalette
        defer { Settings.shared.palette = savedPalette; Settings.shared.strokeColorHex = savedColor }

        func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat, clicks: Int = 1, _ w: NSWindow) -> NSEvent {
            t += 0.05
            return NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: y), modifierFlags: [], timestamp: t,
                                      windowNumber: w.windowNumber, context: nil, eventNumber: 0,
                                      clickCount: clicks, pressure: 1)!
        }
        /// 한 키 누르기. chars 는 한글 입력 상태에서 실제로 들어오는 글자.
        func press(_ v: OverlayView, _ w: NSWindow, keyCode: UInt16, chars: String, flags: NSEvent.ModifierFlags = []) {
            t += 0.05
            let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: t,
                                     windowNumber: w.windowNumber, context: nil, characters: chars,
                                     charactersIgnoringModifiers: chars, isARepeat: false, keyCode: keyCode)!
            if flags.contains(.command), v.performKeyEquivalent(with: e) { return }
            v.keyDown(with: e)
        }
        func select(_ v: OverlayView, _ w: NSWindow) {
            v.mouseDown(with: mouse(.leftMouseDown, 100, 100, w))
            v.mouseDragged(with: mouse(.leftMouseDragged, 200, 150, w))
            v.mouseDragged(with: mouse(.leftMouseDragged, 300, 200, w))
            v.mouseUp(with: mouse(.leftMouseUp, 300, 200, w))
        }
        func stroke(_ v: OverlayView, _ w: NSWindow) {
            v.mouseDown(with: mouse(.leftMouseDown, 150, 150, w))
            v.mouseDragged(with: mouse(.leftMouseDragged, 200, 170, w))
            v.mouseDragged(with: mouse(.leftMouseDragged, 250, 160, w))
            v.mouseUp(with: mouse(.leftMouseUp, 250, 160, w))
        }
        func check(_ name: String, shape: ShapeKind = .rectangle,
                   _ body: (OverlayView, NSWindow, OverlayController, NSPasteboard, ClosedFlag) -> Bool) {
            let pb = NSPasteboard(name: NSPasteboard.Name("CapturePieKeyTest"))
            pb.clearContents()
            defer { pb.releaseGlobally() }
            let w = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless,
                             backing: .buffered, defer: true)
            let v = OverlayView(frame: NSRect(origin: .zero, size: size), image: screen, scale: scale, shape: shape)
            w.contentView = v
            let oc = OverlayController(shots: [], shape: shape, previousApp: nil)
            oc.pasteboard = pb
            oc.showsToast = false
            let closed = ClosedFlag()
            oc.onClose = { closed.value = true }
            oc.attachForTesting(v)
            let ok = body(v, w, oc, pb, closed)
            if !ok { failures += 1 }
            print("\(ok ? "PASS" : "FAIL") 키 \(name)")
        }
        let kZ: UInt16 = 6, kDelete: UInt16 = 51, kG: UInt16 = 5, k1: UInt16 = 18, k3: UInt16 = 20, kEnter: UInt16 = 36, kEsc: UInt16 = 53

        check("⌘Z(한글 상태) 강조 2개 → 1개") { v, w, _, _, _ in
            select(v, w); stroke(v, w); stroke(v, w)
            press(v, w, keyCode: kZ, chars: "ㅋ", flags: .command)
            return v.strokes.count == 1
        }
        check("⌘Z 반복: 강조 다 지우고 영역 선택까지 취소, 다시 드래그 가능") { v, w, _, _, _ in
            select(v, w); stroke(v, w)
            press(v, w, keyCode: kZ, chars: "ㅋ", flags: .command)
            press(v, w, keyCode: kZ, chars: "ㅋ", flags: .command)
            let cleared = v.strokes.isEmpty && v.selection == nil && v.phaseName == "idle"
            select(v, w)
            return cleared && v.selection != nil
        }
        check("Delete 키도 되돌리기") { v, w, _, _, _ in
            select(v, w); stroke(v, w)
            press(v, w, keyCode: kDelete, chars: "\u{7F}")
            return v.strokes.isEmpty
        }
        let k4: UInt16 = 21, k8: UInt16 = 28
        func lastHex(_ v: OverlayView) -> String? { v.strokes.last.map { Settings.hex(from: NSColor(cgColor: $0.color)!) } }
        check("영역 지정 후 숫자 3 → 다음 획이 초록") { v, w, _, _, _ in
            select(v, w)
            press(v, w, keyCode: 20, chars: "3")
            stroke(v, w)
            return lastHex(v) == "22C55E"
        }
        check("영역 지정 후 숫자 4 → 파랑, 8 은 무시, 1 → 빨강(전체 복사 아님)") { v, w, _, pb, closed in
            select(v, w)
            press(v, w, keyCode: k4, chars: "4"); press(v, w, keyCode: k8, chars: "8"); stroke(v, w)
            let blue = lastHex(v) == "2F7BFF"
            press(v, w, keyCode: k1, chars: "1"); stroke(v, w)
            return blue && lastHex(v) == "FF2626" && !closed.value && pb.data(forType: .png) == nil
        }
        check("글자 G 는 더 이상 색을 바꾸지 않음") { v, w, _, _, _ in
            select(v, w)
            press(v, w, keyCode: k1, chars: "1")      // 빨강으로 맞춘 뒤
            press(v, w, keyCode: kG, chars: "ㅎ")     // 예전엔 초록이 되던 키
            stroke(v, w)
            return lastHex(v) == "FF2626"
        }
        check("팔레트 그림 저장 (숫자 배지 확인용)") { v, w, _, _, _ in
            select(v, w)
            guard let bmp = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return false }
            v.cacheDisplay(in: v.bounds, to: bmp)
            let file = NSTemporaryDirectory() + "capturepie-palette.png"
            try? bmp.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: file))
            print("      → \(file)")
            return true
        }
        check("숫자 3 → 원") { v, w, _, _, _ in
            press(v, w, keyCode: k3, chars: "3")
            return v.shape == .ellipse
        }
        check("숫자 1 → 영역 지정 없이 화면 전체 복사") { v, w, oc, pb, closed in
            press(v, w, keyCode: k1, chars: "1")
            let rep = pb.data(forType: .png).flatMap { NSBitmapImageRep(data: $0) }
            return rep?.pixelsWide == screen.width && rep?.pixelsHigh == screen.height && closed.value
                && oc.lastCopyDetail == "전체 화면 · \(Int(size.width)) × \(Int(size.height))"
        }
        check("복사 알림 문구: 모양 · 크기") { v, w, oc, _, _ in
            select(v, w)
            press(v, w, keyCode: kEnter, chars: "\r")
            return oc.lastCopyDetail == "사각형 · 200 × 100"
        }
        check("Enter → 복사") { v, w, _, pb, closed in
            select(v, w); stroke(v, w)
            press(v, w, keyCode: kEnter, chars: "\r")
            return pb.data(forType: .png) != nil && closed.value
        }
        check("ESC → 복사 없이 닫힘") { v, w, _, pb, closed in
            select(v, w)
            press(v, w, keyCode: kEsc, chars: "\u{1B}")
            return pb.data(forType: .png) == nil && closed.value
        }
        return failures
    }

    /// 격자와 글자가 있는 가짜 화면(Retina 배율 픽셀).
    private static func makeFakeScreen(size: CGSize, scale: CGFloat) -> CGImage? {
        let w = Int(size.width * scale), h = Int(size.height * scale)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.scaleBy(x: scale, y: scale)
        ctx.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1))
        ctx.fill(CGRect(origin: .zero, size: size))
        ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.5))
        for x in stride(from: 0, through: size.width, by: 50) {
            ctx.move(to: CGPoint(x: x, y: 0)); ctx.addLine(to: CGPoint(x: x, y: size.height))
        }
        for y in stride(from: 0, through: size.height, by: 50) {
            ctx.move(to: CGPoint(x: 0, y: y)); ctx.addLine(to: CGPoint(x: size.width, y: y))
        }
        ctx.strokePath()
        let ns = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ns
        NSAttributedString(string: "CapturePie 테스트 화면 ↑ 위쪽", attributes: [
            .font: NSFont.boldSystemFont(ofSize: 28), .foregroundColor: NSColor.white,
        ]).draw(at: NSPoint(x: 140, y: 330))
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage()
    }
}

final class ClosedFlag { var value = false }
