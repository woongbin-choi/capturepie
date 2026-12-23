import AppKit
import Carbon.HIToolbox

/// 강조 도구와 창 캡처 검증. 실제 NSEvent 를 넣고, 복사된 PNG 의 픽셀을 확인한다.
enum AnnotationSelfTest {
    static func run(screen: CGImage, size: CGSize, scale: CGFloat, outDir: String) -> Int {
        var failures = 0
        var t: TimeInterval = 9000
        let savedTool = Settings.shared.annotationTool, savedColor = Settings.shared.strokeColorHex
        let styleBefore = ToolStyleBackup()
        defer { styleBefore.restore() }
        defer { Settings.shared.annotationTool = savedTool; Settings.shared.strokeColorHex = savedColor }
        Settings.shared.strokeColorHex = "FF2626"
        let savedTools = UserDefaults.standard.object(forKey: "toolbarTools"), savedShowsPattern = UserDefaults.standard.object(forKey: "toolbarPattern")
        defer {
            UserDefaults.standard.set(savedTools, forKey: "toolbarTools")
            UserDefaults.standard.set(savedShowsPattern, forKey: "toolbarPattern")
        }
        func resetToolbar() { (Settings.shared.toolbarTools, Settings.shared.toolbarPattern) = (AnnotationTool.slots, true) }
        resetToolbar()

        func mouse(_ type: NSEvent.EventType, _ p: CGPoint, clicks: Int = 1, flags: NSEvent.ModifierFlags = [],
                   _ w: NSWindow) -> NSEvent {
            t += 0.05
            return NSEvent.mouseEvent(with: type, location: p, modifierFlags: flags, timestamp: t,
                                      windowNumber: w.windowNumber, context: nil, eventNumber: 0,
                                      clickCount: clicks, pressure: 1)!
        }
        func press(_ v: OverlayView, _ w: NSWindow, _ code: Int, _ chars: String, flags: NSEvent.ModifierFlags = []) {
            t += 0.05
            let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: t,
                                     windowNumber: w.windowNumber, context: nil, characters: chars,
                                     charactersIgnoringModifiers: chars, isARepeat: false, keyCode: UInt16(code))!
            if flags.contains(.command), v.performKeyEquivalent(with: e) { return }
            v.keyDown(with: e)
        }
        /// 영역: (100,100)~(300,200) → 결과 400×200px
        func select(_ v: OverlayView, _ w: NSWindow) {
            v.mouseDown(with: mouse(.leftMouseDown, CGPoint(x: 100, y: 100), w))
            v.mouseDragged(with: mouse(.leftMouseDragged, CGPoint(x: 200, y: 150), w))
            v.mouseDragged(with: mouse(.leftMouseDragged, CGPoint(x: 300, y: 200), w))
            v.mouseUp(with: mouse(.leftMouseUp, CGPoint(x: 300, y: 200), w))
        }
        func drag(_ v: OverlayView, _ w: NSWindow, _ a: CGPoint, _ b: CGPoint, flags: NSEvent.ModifierFlags = []) {
            v.mouseDown(with: mouse(.leftMouseDown, a, flags: flags, w))
            v.mouseDragged(with: mouse(.leftMouseDragged, CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2), flags: flags, w))
            v.mouseDragged(with: mouse(.leftMouseDragged, b, flags: flags, w))
            v.mouseUp(with: mouse(.leftMouseUp, b, flags: flags, w))
        }
        func click(_ v: OverlayView, _ w: NSWindow, _ p: CGPoint, clicks: Int = 1) {
            v.mouseDown(with: mouse(.leftMouseDown, p, clicks: clicks, w))
            v.mouseUp(with: mouse(.leftMouseUp, p, clicks: clicks, w))
        }
        /// 복사된 결과에서 화면 point 위치의 색(RGB 0~255)
        func pixel(_ rep: NSBitmapImageRep, _ p: CGPoint) -> (Int, Int, Int) {
            let c = rep.colorAt(x: Int((p.x - 100) * scale), y: Int((200 - p.y) * scale))?.usingColorSpace(.sRGB)
            return (Int((c?.redComponent ?? 0) * 255), Int((c?.greenComponent ?? 0) * 255), Int((c?.blueComponent ?? 0) * 255))
        }
        func isRed(_ c: (Int, Int, Int)) -> Bool { c.0 > 200 && c.1 < 90 && c.2 < 90 }

        func check(_ name: String, shape: ShapeKind = .rectangle, prefix: String = "강조",
                   _ body: (OverlayView, NSWindow, OverlayController, NSPasteboard) -> Bool) {
            let pb = NSPasteboard(name: NSPasteboard.Name("CapturePieAnnoTest"))
            pb.clearContents()
            defer { pb.releaseGlobally() }
            let w = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless,
                             backing: .buffered, defer: true)
            let v = OverlayView(frame: NSRect(origin: .zero, size: size), image: screen, scale: scale, shape: shape)
            w.contentView = v
            let oc = OverlayController(shots: [], shape: shape, previousApp: nil)
            oc.pasteboard = pb
            oc.showsToast = false
            oc.attachForTesting(v)
            let ok = body(v, w, oc, pb)
            if !ok { failures += 1 }
            print("\(ok ? "PASS" : "FAIL") \(prefix) \(name)")
        }
        func copied(_ v: OverlayView, _ w: NSWindow, _ pb: NSPasteboard) -> NSBitmapImageRep? {
            press(v, w, kVK_Return, "\r")
            return pb.data(forType: .png).flatMap { NSBitmapImageRep(data: $0) }
        }

        check("Q W E R T(한글 상태 ㅂㅈㄷㄱㅅ)로 도구 전환") { v, w, _, _ in
            select(v, w)
            var seen: [AnnotationTool] = []
            for (code, ch) in [(kVK_ANSI_W, "ㅈ"), (kVK_ANSI_E, "ㄷ"), (kVK_ANSI_R, "ㄱ"), (kVK_ANSI_T, "ㅅ"), (kVK_ANSI_Q, "ㅂ")] {
                press(v, w, code, ch); seen.append(v.tool)
            }
            return seen == [.box, .arrow, .text, .mosaic, .pen] && Settings.shared.annotationTool == .pen
        }
        check("영역 잡기 전에는 Q~T 가 도구를 바꾸지 않음") { v, w, _, _ in
            press(v, w, kVK_ANSI_Q, "ㅂ"); let before = v.tool
            press(v, w, kVK_ANSI_E, "ㄷ")
            return v.tool == before
        }
        check("네모: 테두리만 빨강, 안쪽은 원본") { v, w, _, pb in
            select(v, w); v.setTool(.box)
            drag(v, w, CGPoint(x: 150, y: 130), CGPoint(x: 250, y: 170))
            guard v.strokes.count == 1, v.strokes[0].tool == .box, let rep = copied(v, w, pb) else { return false }
            return isRed(pixel(rep, CGPoint(x: 150, y: 150))) && !isRed(pixel(rep, CGPoint(x: 200, y: 150)))
        }
        check("네모 + ⇧ = 정사각형") { v, w, _, _ in
            select(v, w); v.setTool(.box)
            drag(v, w, CGPoint(x: 150, y: 120), CGPoint(x: 250, y: 150), flags: .shift)
            let r = v.strokes.first?.rect ?? .zero
            return r.width == 100 && r.height == 100
        }
        check("화살표: 끝부분 머리가 채워짐, 시작점 근처는 선") { v, w, _, pb in
            select(v, w); v.setTool(.arrow)
            let a = CGPoint(x: 130, y: 150), b = CGPoint(x: 270, y: 150)
            drag(v, w, a, b)
            guard v.strokes.first?.head != nil, let rep = copied(v, w, pb) else { return false }
            // 머리: 끝에서 6pt 안쪽, 축에서 4pt 벗어난 곳도 빨강(선 굵기 4 의 반 = 2 보다 넓음)
            let headWide = isRed(pixel(rep, CGPoint(x: 260, y: 154)))
            let shaftThin = !isRed(pixel(rep, CGPoint(x: 160, y: 154))) && isRed(pixel(rep, CGPoint(x: 160, y: 150)))
            return headWide && shaftThin
        }
        check("너무 짧은 드래그는 강조로 남지 않음") { v, w, _, _ in
            select(v, w); v.setTool(.arrow)
            drag(v, w, CGPoint(x: 150, y: 150), CGPoint(x: 152, y: 151))
            v.setTool(.box)
            drag(v, w, CGPoint(x: 150, y: 150), CGPoint(x: 151, y: 151))
            return v.strokes.isEmpty
        }
        check("모자이크: 한 칸 안은 같은 색(격자선이 사라짐)") { v, w, _, pb in
            select(v, w); v.setTool(.mosaic)
            drag(v, w, CGPoint(x: 120, y: 120), CGPoint(x: 220, y: 180))
            guard let rep = copied(v, w, pb) else { return false }
            // 원본에서는 x=150 이 흰 격자선, x=157 은 파랑. 모자이크 칸 [150,160) 안이라 같아야 한다
            let line = pixel(rep, CGPoint(x: 150.3, y: 125)), blue = pixel(rep, CGPoint(x: 157, y: 125))
            let outside = pixel(rep, CGPoint(x: 250.3, y: 125))   // 모자이크 밖의 격자선은 그대로
            return line == blue && outside != pixel(rep, CGPoint(x: 257, y: 125))
        }
        check("모자이크 위에 그린 네모는 가려지지 않음(모자이크가 항상 아래)") { v, w, _, pb in
            select(v, w); v.setTool(.box)
            drag(v, w, CGPoint(x: 140, y: 130), CGPoint(x: 200, y: 170))
            v.setTool(.mosaic)
            drag(v, w, CGPoint(x: 120, y: 120), CGPoint(x: 220, y: 180))
            guard let rep = copied(v, w, pb) else { return false }
            return isRed(pixel(rep, CGPoint(x: 140, y: 150)))
        }
        check("글자: 클릭 → 입력 → Enter 로 확정, 빨간 글자가 결과에 들어감") { v, w, _, pb in
            select(v, w); v.setTool(.text)
            click(v, w, CGPoint(x: 140, y: 150))
            guard v.textBox != nil else { return false }
            v.typeForTesting("확인 필요 OK")
            press(v, w, kVK_Return, "\r")
            guard v.textBox == nil, let s = v.strokes.last, s.tool == .text, s.text == "확인 필요 OK",
                  let rep = copied(v, w, pb) else { return false }
            var red = 0
            for x in stride(from: s.rect.minX, to: min(s.rect.maxX, 299), by: 1) {
                for y in stride(from: s.rect.minY, to: s.rect.maxY, by: 1) where isRed(pixel(rep, CGPoint(x: x, y: y))) {
                    red += 1
                }
            }
            return red > 40
        }
        check("글자 입력 중 ESC 는 입력만 취소(캡처는 유지)") { v, w, oc, pb in
            select(v, w); v.setTool(.text)
            click(v, w, CGPoint(x: 140, y: 150)); v.typeForTesting("지울 글자")
            press(v, w, kVK_Escape, "\u{1B}")
            return v.textBox == nil && v.strokes.isEmpty && v.selection != nil && pb.data(forType: .png) == nil
        }
        check("글자 입력 중 다른 곳 클릭 = 확정") { v, w, _, _ in
            select(v, w); v.setTool(.text)
            click(v, w, CGPoint(x: 140, y: 150)); v.typeForTesting("하나")
            click(v, w, CGPoint(x: 200, y: 120))
            return v.strokes.count == 1 && v.strokes[0].text == "하나" && v.textBox == nil
        }
        check("글자 입력 중 Enter 두 번 = 확정 후 복사") { v, w, _, pb in
            select(v, w); v.setTool(.text)
            click(v, w, CGPoint(x: 140, y: 150)); v.typeForTesting("둘")
            press(v, w, kVK_Return, "\r")
            let notYet = pb.data(forType: .png) == nil
            press(v, w, kVK_Return, "\r")
            return notYet && pb.data(forType: .png) != nil
        }
        check("⇧Enter 는 줄바꿈, Enter 는 확정") { v, w, _, _ in
            select(v, w); v.setTool(.text)
            click(v, w, CGPoint(x: 120, y: 180))
            guard let box = v.textBox else { return false }
            func enter(_ flags: NSEvent.ModifierFlags) {
                box.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: w.windowNumber,
                                                   context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: UInt16(kVK_Return))!)
            }
            v.typeForTesting("첫 줄"); box.setSelectedRange(NSRange(location: 3, length: 0))
            let top = box.frame.maxY
            enter(.shift)
            box.insertText("둘째 줄", replacementRange: box.selectedRange())
            let open = v.textBox != nil && box.string == "첫 줄\n둘째 줄" && box.frame.height == 54
            enter([])
            return open && v.textBox == nil && v.strokes.count == 1 && v.strokes[0].text == "첫 줄\n둘째 줄"
                && v.strokes[0].rect.maxY == top && v.strokes[0].rect.height == 54
        }
        check("글자 뒤에 그림자가 없음: 글자색과 배경 사이 색만") { v, w, _, _ in
            guard let ctx = CGContext(data: nil, width: 120, height: 40, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            let red = Settings.color(hex: "FF0000")
            ctx.setFillColor(red); ctx.fill(CGRect(x: 0, y: 0, width: 120, height: 40))
            Annotations.draw([Annotations.text("그림자", topLeft: CGPoint(x: 10, y: 34), color: red, style: TextStyle())], in: ctx)
            // 빨간 바탕에 빨간 글자라 다른 색이 하나라도 있으면 그림자다
            guard let img = ctx.makeImage() else { return false }
            let rep = NSBitmapImageRep(cgImage: img)
            for x in 0..<120 { for y in 0..<40 where (rep.colorAt(x: x, y: y)?.greenComponent ?? 1) > 0.02 { return false } }
            return true
        }
        check("막대에서 글꼴·굵기·크기를 눌러 바꾸면 입력 중인 글자에 바로, 다음 캡처에도") { v, w, _, _ in
            select(v, w); v.setTool(.text)
            click(v, w, CGPoint(x: 120, y: 160)); v.typeForTesting("모양")
            func pick(_ want: (TextStyle) -> Bool) {
                v.cacheDisplay(in: v.bounds, to: v.bitmapImageRepForCachingDisplay(in: v.bounds)!)
                if let r = v.textStyleRects.first(where: { want($0.style) && $0.style != v.textStyle })?.rect { click(v, w, CGPoint(x: r.midX, y: r.midY)) }
            }
            pick { $0.face == .myungjo }; pick { $0.weight == .heavy }; pick { $0.size == 28 }
            let want = TextStyle(face: .myungjo, weight: .heavy, size: 28)
            let live = v.textBox?.string == "모양" && v.textStyle == want && Settings.shared.textStyle == want
                && (v.textBox?.typingAttributes[.font] as? NSFont)?.pointSize == 28
            press(v, w, kVK_Return, "\r")
            Settings.shared.textStyle = TextStyle()
            return live && v.strokes.first?.textStyle == want
        }
        check("쓴 글자를 다시 누르면 고치기: 확정·ESC·비우기, ⌘Z") { v, w, _, pb in
            select(v, w); v.setTool(.text)
            click(v, w, CGPoint(x: 120, y: 160)); v.typeForTesting("처음"); press(v, w, kVK_Return, "\r")
            let at = CGPoint(x: v.strokes[0].rect.midX, y: v.strokes[0].rect.midY), top = v.strokes[0].rect.maxY
            func reopen() { click(v, w, at) }
            reopen()
            let opened = v.textBox?.string == "처음" && v.strokes.isEmpty
            v.typeForTesting("버릴 것"); press(v, w, kVK_Escape, "\u{1B}")
            let kept = v.strokes.first?.text == "처음"
            reopen(); v.typeForTesting("고침"); press(v, w, kVK_Return, "\r")
            let fixed = v.strokes.count == 1 && v.strokes[0].text == "고침" && v.strokes[0].rect.maxY == top
            reopen(); v.typeForTesting(""); press(v, w, kVK_Return, "\r")
            let gone = v.strokes.isEmpty
            press(v, w, kVK_ANSI_Z, "ㅋ", flags: .command); let one = v.strokes.first?.text == "고침"
            press(v, w, kVK_ANSI_Z, "ㅋ", flags: .command); let two = v.strokes.first?.text == "처음"
            return opened && kept && fixed && gone && one && two && pb.data(forType: .png) == nil
        }
        check("손 도구로 고른 글자도 모양을 바꾸고 ⌘Z 로 되돌림") { v, w, _, _ in
            select(v, w); v.setTool(.text)
            click(v, w, CGPoint(x: 120, y: 160)); v.typeForTesting("고르기"); press(v, w, kVK_Return, "\r")
            let r = v.strokes[0].rect
            v.setTool(.move); click(v, w, CGPoint(x: r.midX, y: r.midY))
            v.setTextStyle(TextStyle(face: .gothic, weight: .regular, size: 40))
            Settings.shared.textStyle = TextStyle()
            let big = v.strokes[0].rect.height == 54 && v.strokes[0].rect.maxY == r.maxY
            press(v, w, kVK_ANSI_Z, "ㅋ", flags: .command)
            return big && v.strokes[0].rect == r
        }
        check("입력 칸과 결과 그림의 글자 자리가 같음(눈으로 확인용 저장)") { v, w, _, _ in
            var same = true
            for (i, style) in [TextStyle(), TextStyle(face: .myungjo, weight: .bold, size: 28), TextStyle(face: .pen, weight: .heavy, size: 40)].enumerated() {
                Settings.shared.textStyle = style
                let v2 = OverlayView(frame: v.bounds, image: screen, scale: scale, shape: .rectangle)
                w.contentView = v2
                v2.preselect(CGPath(rect: CGRect(x: 100, y: 100, width: 400, height: 200), transform: nil), shape: .rectangle)
                v2.setTool(.text)
                click(v2, w, CGPoint(x: 130, y: 250)); v2.typeForTesting("여러 줄도\n됩니다 OK")
                v2.textBox?.insertionPointColor = .clear
                func inked() -> CGRect {
                    guard let bmp = v2.bitmapImageRepForCachingDisplay(in: v2.bounds) else { return .null }
                    v2.cacheDisplay(in: v2.bounds, to: bmp)
                    let name = "annotate-text-\(i)-\(v2.textBox == nil ? "done" : "typing").png"
                    try? bmp.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: (outDir as NSString).appendingPathComponent(name)))
                    let k = CGFloat(bmp.pixelsWide) / v2.bounds.width
                    var box = CGRect.null
                    for x in Int(105 * k)..<Int(495 * k) { for y in Int((v2.bounds.height - 295) * k)..<Int((v2.bounds.height - 105) * k) {
                        guard let c = bmp.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), c.redComponent > 0.8, c.greenComponent < 0.35 else { continue }
                        box = box.union(CGRect(x: CGFloat(x) / k, y: CGFloat(y) / k, width: 1 / k, height: 1 / k))
                    } }
                    return box
                }
                let typing = inked()
                v2.commitText()
                let done = inked()
                if typing.isNull || abs(typing.minX - done.minX) > 1 || abs(typing.minY - done.minY) > 1 || abs(typing.maxX - done.maxX) > 1 || abs(typing.maxY - done.maxY) > 1 {
                    print("      \(style): \(typing) ≠ \(done)")
                    same = false
                }
            }
            Settings.shared.textStyle = TextStyle()
            return same
        }
        check("글자 도구에서 빈 곳 더블클릭 = 복사") { v, w, _, pb in
            select(v, w); v.setTool(.text)
            click(v, w, CGPoint(x: 200, y: 150), clicks: 1)
            click(v, w, CGPoint(x: 200, y: 150), clicks: 2)
            return pb.data(forType: .png) != nil && v.strokes.isEmpty
        }
        check("⌘Z(한글 상태): 네모·화살표·모자이크 순서대로 하나씩 되돌리기") { v, w, _, _ in
            select(v, w)
            v.setTool(.box); drag(v, w, CGPoint(x: 150, y: 130), CGPoint(x: 250, y: 170))
            v.setTool(.arrow); drag(v, w, CGPoint(x: 130, y: 120), CGPoint(x: 270, y: 180))
            v.setTool(.mosaic); drag(v, w, CGPoint(x: 120, y: 120), CGPoint(x: 160, y: 160))
            var tools: [AnnotationTool] = []
            for _ in 0..<3 {
                tools.append(v.strokes.last?.tool ?? .pen)
                press(v, w, kVK_ANSI_Z, "ㅋ", flags: .command)
            }
            return tools == [.mosaic, .arrow, .box] && v.strokes.isEmpty && v.selection != nil
        }
        check("막대의 도구 아이콘 클릭으로 전환") { v, w, _, _ in
            select(v, w); v.setTool(.pen)
            guard let bmp = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return false }
            v.cacheDisplay(in: v.bounds, to: bmp)   // 막대 위치가 그릴 때 정해진다
            guard let r = v.toolRect(.arrow) else { return false }
            click(v, w, CGPoint(x: r.midX, y: r.midY))
            return v.tool == .arrow && v.strokes.isEmpty
        }
        // MARK: 툴바 구성
        (Settings.shared.toolbarTools, Settings.shared.toolbarPattern) = ([.arrow, .box, .pen], false)
        check("툴바에서 뺀 도구는 막대에도 없고 키도 안 들음, 남은 것은 고른 순서대로") { v, w, _, _ in
            select(v, w)
            v.setTool(.box)
            press(v, w, kVK_ANSI_T, "ㅅ"); press(v, w, kVK_ANSI_V, "ㅍ"); press(v, w, kVK_ANSI_F, "ㄹ")
            let ignored = v.tool == .box && v.linePattern == .solid
            guard let bmp = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return false }
            v.cacheDisplay(in: v.bounds, to: bmp)
            try? bmp.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(outDir)/toolbar-custom.png"))
            guard let a = v.toolRect(.arrow), let b = v.toolRect(.box), let q = v.toolRect(.pen) else { return false }
            press(v, w, kVK_ANSI_E, "ㄷ")
            return ignored && v.tool == .arrow && a.minX < b.minX && b.minX < q.minX && v.toolRect(.mosaic) == nil && v.patternRect == nil
        }
        resetToolbar()
        // MARK: 손(이동) 도구
        check("V(한글 ㅍ) → 손 도구, 네모를 끌어 옮기면 새 자리에 그려짐") { v, w, _, pb in
            select(v, w); v.setTool(.box)
            drag(v, w, CGPoint(x: 120, y: 120), CGPoint(x: 160, y: 160))
            press(v, w, kVK_ANSI_V, "ㅍ")
            guard v.tool == .move else { return false }
            drag(v, w, CGPoint(x: 120, y: 140), CGPoint(x: 220, y: 150))   // 왼쪽 변을 잡고 +100, +10
            let r = v.strokes.first?.rect ?? .zero
            guard r.minX == 220, r.minY == 130, v.strokes.count == 1, let rep = copied(v, w, pb) else { return false }
            return isRed(pixel(rep, CGPoint(x: 220, y: 150))) && !isRed(pixel(rep, CGPoint(x: 120, y: 140)))
        }
        check("손 도구로 화살표·글자도 옮겨짐") { v, w, _, _ in
            select(v, w)
            v.setTool(.arrow); drag(v, w, CGPoint(x: 120, y: 120), CGPoint(x: 200, y: 120))
            v.setTool(.text); click(v, w, CGPoint(x: 150, y: 170)); v.typeForTesting("메모"); press(v, w, kVK_Return, "\r")
            let textOrigin = v.strokes[1].origin, head = v.strokes[0].head?.boundingBoxOfPath ?? .zero
            v.setTool(.move)
            drag(v, w, CGPoint(x: 160, y: 120), CGPoint(x: 160, y: 140))
            drag(v, w, CGPoint(x: v.strokes[1].rect.midX, y: v.strokes[1].rect.midY),
                 CGPoint(x: v.strokes[1].rect.midX + 30, y: v.strokes[1].rect.midY))
            let headNow = v.strokes[0].head?.boundingBoxOfPath ?? .zero
            return headNow.minY == head.minY + 20 && v.strokes[1].origin.x == textOrigin.x + 30
        }
        check("모자이크를 옮기면 새 자리를 가리고 원래 자리는 원본으로") { v, w, _, pb in
            select(v, w); v.setTool(.mosaic)
            drag(v, w, CGPoint(x: 140, y: 110), CGPoint(x: 180, y: 140))
            v.setTool(.move)
            drag(v, w, CGPoint(x: 160, y: 125), CGPoint(x: 260, y: 125))   // +100
            guard let rep = copied(v, w, pb) else { return false }
            // 원래 자리의 x=150 격자선이 다시 보이고, 새 자리 칸 [250,260) 은 한 색
            let oldBack = pixel(rep, CGPoint(x: 150.3, y: 120)) != pixel(rep, CGPoint(x: 157, y: 120))
            let newCover = pixel(rep, CGPoint(x: 250.3, y: 120)) == pixel(rep, CGPoint(x: 257, y: 120))
            return oldBack && newCover
        }
        check("모자이크 위 네모를 누르면 네모가 잡힘") { v, w, _, _ in
            select(v, w)
            v.setTool(.box); drag(v, w, CGPoint(x: 130, y: 120), CGPoint(x: 190, y: 180))
            v.setTool(.mosaic); drag(v, w, CGPoint(x: 120, y: 110), CGPoint(x: 220, y: 190))
            v.setTool(.move)
            click(v, w, CGPoint(x: 130, y: 150))
            let onBox = v.selectedIndex == 0
            click(v, w, CGPoint(x: 160, y: 150))   // 네모 안쪽 = 모자이크
            return onBox && v.selectedIndex == 1
        }
        check("Delete 는 고른 것만 지우고, ⌘Z 로 삭제·이동을 차례로 되돌림") { v, w, _, _ in
            select(v, w)
            v.setTool(.box); drag(v, w, CGPoint(x: 120, y: 120), CGPoint(x: 160, y: 160))
            v.setTool(.arrow); drag(v, w, CGPoint(x: 200, y: 120), CGPoint(x: 280, y: 120))
            v.setTool(.move)
            drag(v, w, CGPoint(x: 120, y: 140), CGPoint(x: 130, y: 140))       // 네모 +10
            click(v, w, CGPoint(x: 240, y: 120))                               // 화살표 고르기
            press(v, w, kVK_Delete, "\u{7F}")
            let deleted = v.strokes.count == 1 && v.strokes[0].tool == .box
            press(v, w, kVK_ANSI_Z, "ㅋ", flags: .command)
            let restored = v.strokes.count == 2
            press(v, w, kVK_ANSI_Z, "ㅋ", flags: .command)
            let unmoved = v.strokes[0].rect.minX == 120
            return deleted && restored && unmoved
        }
        check("손 도구: 강조 위 두 번 클릭은 복사 아님, 빈 곳 더블클릭은 복사") { v, w, _, pb in
            select(v, w)
            v.setTool(.box); drag(v, w, CGPoint(x: 120, y: 120), CGPoint(x: 160, y: 160))
            v.setTool(.move)
            click(v, w, CGPoint(x: 120, y: 140)); click(v, w, CGPoint(x: 120, y: 140), clicks: 2)
            let notCopied = pb.data(forType: .png) == nil
            click(v, w, CGPoint(x: 250, y: 180)); click(v, w, CGPoint(x: 250, y: 180), clicks: 2)
            return notCopied && pb.data(forType: .png) != nil
        }
        check("손 도구는 다음 캡처에 기억하지 않음") { v, w, _, _ in
            select(v, w); v.setTool(.arrow); v.setTool(.move)
            return Settings.shared.annotationTool == .arrow
        }
        // MARK: 선·동그라미·형광펜과 선 종류
        check("A S D(한글 ㅁㄴㅇ)로 선·동그라미·형광펜") { v, w, _, _ in
            select(v, w)
            var seen: [AnnotationTool] = []
            for (code, ch) in [(kVK_ANSI_A, "ㅁ"), (kVK_ANSI_S, "ㄴ"), (kVK_ANSI_D, "ㅇ")] { press(v, w, code, ch); seen.append(v.tool) }
            return seen == [.line, .ellipse, .highlighter]
        }
        check("선: 머리 없이 양 끝까지, ⇧ 는 45° 맞춤") { v, w, _, pb in
            select(v, w); v.setTool(.line)
            drag(v, w, CGPoint(x: 130, y: 150), CGPoint(x: 270, y: 158), flags: .shift)
            guard let s = v.strokes.first, s.head == nil, abs(s.path.boundingBoxOfPath.height) < 0.01, let rep = copied(v, w, pb) else { return false }
            return isRed(pixel(rep, CGPoint(x: 131, y: 150))) && isRed(pixel(rep, CGPoint(x: 268, y: 150)))
                && !isRed(pixel(rep, CGPoint(x: 262, y: 155)))
        }
        check("동그라미: 테두리만, 모서리는 비고, ⇧ 는 정원") { v, w, _, pb in
            select(v, w); v.setTool(.ellipse)
            drag(v, w, CGPoint(x: 150, y: 120), CGPoint(x: 250, y: 180))
            drag(v, w, CGPoint(x: 110, y: 110), CGPoint(x: 130, y: 115), flags: .shift)
            guard v.strokes.count == 2, v.strokes[1].rect.size == CGSize(width: 20, height: 20), let rep = copied(v, w, pb) else { return false }
            return isRed(pixel(rep, CGPoint(x: 150, y: 150))) && !isRed(pixel(rep, CGPoint(x: 200, y: 150)))
                && !isRed(pixel(rep, CGPoint(x: 151, y: 179)))
        }
        check("형광펜: 나중에 그어도 선 밑에 깔리고 반투명") { v, w, _, pb in
            select(v, w); v.setTool(.line)
            drag(v, w, CGPoint(x: 200, y: 110), CGPoint(x: 200, y: 190))
            press(v, w, kVK_ANSI_4, "4"); v.setTool(.highlighter)
            drag(v, w, CGPoint(x: 130, y: 150), CGPoint(x: 270, y: 152), flags: .shift)
            press(v, w, kVK_ANSI_1, "1")
            v.setTool(.move)
            let top = v.hitIndex(CGPoint(x: 200, y: 150)) == 0 && v.hitIndex(CGPoint(x: 150, y: 150)) == 1
            let plain = screen.cropping(to: CGRect(x: 160 * scale, y: (size.height - 150) * scale, width: 1, height: 1)).map { NSBitmapImageRep(cgImage: $0) }
            guard top, let rep = copied(v, w, pb), let base = plain?.colorAt(x: 0, y: 0)?.usingColorSpace(.sRGB) else { return false }
            let c = pixel(rep, CGPoint(x: 160, y: 150)), was = Int(base.redComponent * 255)
            let want = Int(Double(was) * 0.6 + 47 * 0.4)   // 2F7BFF 의 빨강 47 을 40% 로 얹은 값
            return isRed(pixel(rep, CGPoint(x: 200, y: 150))) && abs(c.0 - want) < 12
        }
        check("F(한글 ㄹ)로 선 종류를 돌려 쓰고 다음 캡처에 이어짐, 막대를 눌러도 바뀜") { v, w, _, _ in
            select(v, w); v.setTool(.line)
            var seen = [v.linePattern]
            for _ in 0..<3 { press(v, w, kVK_ANSI_F, "ㄹ"); seen.append(v.linePattern) }
            v.cacheDisplay(in: v.bounds, to: v.bitmapImageRepForCachingDisplay(in: v.bounds)!)
            guard let r = v.patternRect else { return false }
            click(v, w, CGPoint(x: r.midX, y: r.midY))
            let ok = seen == [.solid, .dash, .dot, .solid] && v.linePattern == .dash && Settings.shared[pattern: .line] == .dash && Settings.shared[pattern: .box] == .solid && v.strokes.isEmpty
            Settings.shared[pattern: .line] = .solid
            return ok
        }
        check("점선: 사이가 비고, 틈을 눌러도 잡히고, 화살표 머리는 실선") { v, w, _, pb in
            select(v, w); v.setTool(.line)
            press(v, w, kVK_ANSI_F, "ㄹ")
            defer { Settings.shared[pattern: .line] = .solid }
            drag(v, w, CGPoint(x: 120, y: 130), CGPoint(x: 280, y: 130))
            v.setTool(.arrow)
            drag(v, w, CGPoint(x: 120, y: 170), CGPoint(x: 280, y: 170))
            v.setTool(.move)
            let grabs = stride(from: 122, to: 278, by: 2).allSatisfy { v.hitIndex(CGPoint(x: CGFloat($0), y: 130)) == 0 }
            guard let rep = copied(v, w, pb) else { return false }
            let ink = stride(from: 122.0, to: 278, by: 1).map { isRed(pixel(rep, CGPoint(x: $0, y: 130))) }
            let gaps = zip(ink, ink.dropFirst()).filter { $0 != $1 }.count
            let head = stride(from: 266.0, to: 277, by: 1).allSatisfy { isRed(pixel(rep, CGPoint(x: $0, y: 170))) }
            return grabs && gaps >= 12 && head
        }
        check("높이 없이 납작하게 끈 네모·동그라미도 죽지 않음") { v, w, _, pb in
            select(v, w)
            for t in [AnnotationTool.box, .ellipse] { v.setTool(t); drag(v, w, CGPoint(x: 130, y: 150), CGPoint(x: 200, y: 150)) }
            return v.strokes.count == 2 && copied(v, w, pb) != nil
        }
        // MARK: 골라 지우기
        /// 네모·점선·모자이크·번호를 차례로 그려 둔다
        func drawFour(_ v: OverlayView, _ w: NSWindow) {
            select(v, w)
            v.setTool(.box); drag(v, w, CGPoint(x: 110, y: 110), CGPoint(x: 150, y: 150))
            press(v, w, kVK_ANSI_F, "ㄹ")
            v.setTool(.line); drag(v, w, CGPoint(x: 170, y: 120), CGPoint(x: 290, y: 120))
            press(v, w, kVK_ANSI_F, "ㄹ"); press(v, w, kVK_ANSI_F, "ㄹ")
            v.setTool(.mosaic); drag(v, w, CGPoint(x: 170, y: 140), CGPoint(x: 220, y: 190))
            v.setTool(.number); click(v, w, CGPoint(x: 260, y: 170))
        }
        let spots = [CGPoint(x: 110, y: 130), CGPoint(x: 230, y: 120), CGPoint(x: 195, y: 165), CGPoint(x: 260, y: 170)]
        check("X(한글 ㅌ) 지우개: 누른 것만 지워지고 순서와 상관없음") { v, w, _, pb in
            drawFour(v, w)
            press(v, w, kVK_ANSI_X, "ㅌ")
            guard v.tool == .erase, v.strokes.count == 4 else { return false }
            click(v, w, spots[1])
            let first = v.strokes.map(\.tool) == [.box, .mosaic, .number]
            click(v, w, spots[0], clicks: 2)   // 빠르게 이어 눌러도 복사가 아님
            let second = v.strokes.map(\.tool) == [.mosaic, .number] && pb.data(forType: .png) == nil
            click(v, w, spots[2]); click(v, w, spots[3])
            return first && second && v.strokes.isEmpty && v.selection != nil && Settings.shared.annotationTool == .number
        }
        check("우클릭: 그리는 도구를 쓰는 중에도 그것만 지우고, 빈 곳은 그대로, ⌘Z 로 되살림") { v, w, _, _ in
            drawFour(v, w)
            v.setTool(.pen)
            func right(_ p: CGPoint) { v.rightMouseDown(with: mouse(.rightMouseDown, p, w)) }
            right(CGPoint(x: 290, y: 195))
            let kept = v.strokes.count == 4
            right(spots[2]); right(spots[1])
            let two = v.strokes.map(\.tool) == [.box, .number] && v.tool == .pen
            press(v, w, kVK_ANSI_Z, "ㅋ", flags: .command)
            return kept && two && v.strokes.map(\.tool) == [.box, .line, .number]
        }
        check("지우개를 올리면 지워질 것을 미리 표시") { v, w, _, _ in
            drawFour(v, w)
            v.setTool(.erase)
            v.mouseMoved(with: mouse(.mouseMoved, spots[1], w))
            let on = v.eraseIndex == 1
            if let bmp = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
                v.cacheDisplay(in: v.bounds, to: bmp)
                try? bmp.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: (outDir as NSString).appendingPathComponent("annotate-erase.png")))
            }
            v.mouseMoved(with: mouse(.mouseMoved, CGPoint(x: 290, y: 195), w))
            return on && v.eraseIndex == nil
        }
        // MARK: 도형끼리 잇기
        /// 높이가 어긋난 네모 둘: 왼쪽 (110,110)~(150,150), 오른쪽 (230,130)~(290,190)
        func twoBoxes(_ v: OverlayView, _ w: NSWindow) {
            select(v, w)
            v.setTool(.box)
            drag(v, w, CGPoint(x: 110, y: 110), CGPoint(x: 150, y: 150)); drag(v, w, CGPoint(x: 230, y: 130), CGPoint(x: 290, y: 190))
        }
        func spans(_ s: Stroke?, _ a: CGPoint, _ b: CGPoint) -> Bool {
            guard let r = s?.path.boundingBoxOfPath else { return false }
            let want = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
            return abs(r.minX - want.minX) < 0.5 && abs(r.minY - want.minY) < 0.5 && abs(r.maxX - want.maxX) < 0.5 && abs(r.maxY - want.maxY) < 0.5
        }
        func snapshot(_ v: OverlayView, _ name: String) {
            guard let bmp = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
            v.cacheDisplay(in: v.bounds, to: bmp)
            try? bmp.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: (outDir as NSString).appendingPathComponent(name)))
        }
        let rightOfA = CGPoint(x: 150, y: 130), leftOfB = CGPoint(x: 230, y: 160)
        check("네모 둘을 차례로 클릭하면 마주 보는 변 가운데끼리 이어짐, 미리보기·점 표시") { v, w, _, pb in
            twoBoxes(v, w)
            v.setTool(.line)
            click(v, w, CGPoint(x: 120, y: 118))
            let waiting = v.linkStart != nil && v.strokes.count == 2
            v.mouseMoved(with: mouse(.mouseMoved, CGPoint(x: 280, y: 180), w))
            snapshot(v, "annotate-link.png")
            click(v, w, CGPoint(x: 280, y: 180))
            return waiting && v.linkStart == nil && v.strokes.count == 3 && spans(v.strokes.last, rightOfA, leftOfB) && pb.data(forType: .png) == nil
        }
        check("네모에서 네모로 끌어도 가운데끼리, 화살표는 머리가 변에 닿음, 위아래로 놓이면 위아래 변") { v, w, _, _ in
            twoBoxes(v, w)
            v.setTool(.line); drag(v, w, CGPoint(x: 130, y: 125), CGPoint(x: 250, y: 140))
            let line = spans(v.strokes.last, rightOfA, leftOfB)
            v.setTool(.arrow); drag(v, w, CGPoint(x: 145, y: 112), CGPoint(x: 236, y: 185))
            let tip = v.strokes.last?.head.map { $0.boundingBoxOfPath.maxX } ?? 0
            return line && abs(tip - 230) < 0.5
        }
        check("직각으로만 꺾임: 나란하면 곧게, 어긋나면 ㄹ, 비스듬히 놓이면 ㄱ, 어디에 놓아도 네모를 안 가로지름") { _, _, _, _ in
            let a = CGRect(x: 200, y: 200, width: 80, height: 40)
            func bends(_ r: CGRect) -> Int { Connector.route(a, r, stub: 26).count - 2 }
            let shapes = bends(CGRect(x: 400, y: 203, width: 80, height: 40)) == 0          // 3pt 어긋남은 곧게
                && Connector.route(a, CGRect(x: 400, y: 230, width: 80, height: 60), stub: 26)
                    == [CGPoint(x: 280, y: 220), CGPoint(x: 340, y: 220), CGPoint(x: 340, y: 260), CGPoint(x: 400, y: 260)]
                && bends(CGRect(x: 330, y: 400, width: 30, height: 200)) == 1
            var bad = 0
            for x in stride(from: CGFloat(0), through: 480, by: 7) {
                for y in stride(from: CGFloat(0), through: 440, by: 7) {
                    let b = CGRect(x: x, y: y, width: 60, height: 90)
                    if a.insetBy(dx: -3, dy: -3).intersects(b) { continue }
                    let p = Connector.route(a, b, stub: 26)
                    let square = zip(p, p.dropFirst()).allSatisfy { abs($0.x - $1.x) < 0.01 || abs($0.y - $1.y) < 0.01 }
                    let through = zip(p, p.dropFirst()).contains { s, e in
                        (0...20).contains { k in
                            let t = CGFloat(k) / 20, q = CGPoint(x: s.x + (e.x - s.x) * t, y: s.y + (e.y - s.y) * t)
                            return a.insetBy(dx: 2, dy: 2).contains(q) || b.insetBy(dx: 2, dy: 2).contains(q)
                        }
                    }
                    if !square || through { bad += 1 }
                }
            }
            return shapes && bad == 0
        }
        check("여러 배치 그림") { v, w, _, _ in
            v.preselect(CGPath(rect: CGRect(x: 20, y: 20, width: 760, height: 420), transform: nil), shape: .rectangle)
            let pairs: [(CGRect, CGRect)] = [
                (CGRect(x: 40, y: 300, width: 120, height: 90), CGRect(x: 260, y: 190, width: 180, height: 140)),
                (CGRect(x: 40, y: 60, width: 60, height: 40), CGRect(x: 180, y: 130, width: 50, height: 40)),
                (CGRect(x: 500, y: 330, width: 60, height: 60), CGRect(x: 540, y: 180, width: 90, height: 60)),
                (CGRect(x: 300, y: 50, width: 80, height: 50), CGRect(x: 480, y: 52, width: 80, height: 50)),
                (CGRect(x: 660, y: 60, width: 40, height: 60), CGRect(x: 690, y: 260, width: 60, height: 120))]
            for (i, (a, b)) in pairs.enumerated() {
                v.setTool(i % 2 == 0 ? .box : .ellipse)
                for r in [a, b] { drag(v, w, r.origin, CGPoint(x: r.maxX, y: r.maxY)) }
                v.setTool(i == 3 ? .line : .arrow)
                click(v, w, CGPoint(x: a.midX, y: a.midY)); click(v, w, CGPoint(x: b.midX, y: b.midY))
            }
            snapshot(v, "annotate-elbows.png")
            return v.strokes.filter { $0.link?.elbow == true }.count == pairs.count
        }
        check("네모를 옮기면 이어진 선·화살표가 따라가고 ⌘Z 로 함께 돌아옴, 선을 끌면 떨어짐") { v, w, _, _ in
            twoBoxes(v, w)
            v.setTool(.arrow); drag(v, w, CGPoint(x: 130, y: 125), CGPoint(x: 250, y: 140))
            let before = v.strokes[2].path
            v.setTool(.move); drag(v, w, CGPoint(x: 230, y: 180), CGPoint(x: 220, y: 150))   // B 를 (-10,-30)
            let tip = v.strokes[2].head?.boundingBoxOfPath.maxX ?? 0
            let follows = abs(tip - 220) < 0.5 && v.strokes[2].path != before && v.strokes[1].rect.minX == 220
            press(v, w, kVK_ANSI_Z, "ㅋ", flags: .command)
            let back = v.strokes[2].path == before && v.strokes[1].rect.minX == 230
            drag(v, w, CGPoint(x: 110, y: 130), CGPoint(x: 115, y: 170))                      // A 를 (5,40): 시작 쪽도 따라감
            let start = v.strokes[2].link?.a ?? .zero
            snapshot(v, "annotate-follow.png")
            drag(v, w, CGPoint(x: 180, y: start.y), CGPoint(x: 180, y: start.y - 20))          // 선 자체를 끌기
            let loose = v.strokes[2].path
            drag(v, w, CGPoint(x: 230, y: 180), CGPoint(x: 235, y: 180))
            return follows && back && start == CGPoint(x: 155, y: 170) && v.strokes[2].link == nil && v.strokes[2].path == loose
        }
        check("이어진 네모 하나를 지워도 선은 남고, 남은 네모만 따라감") { v, w, _, _ in
            twoBoxes(v, w)
            v.setTool(.line); drag(v, w, CGPoint(x: 130, y: 125), CGPoint(x: 250, y: 140))
            v.rightMouseDown(with: mouse(.rightMouseDown, CGPoint(x: 290, y: 160), w))
            guard v.strokes.map(\.tool) == [.box, .line] else { return false }
            v.setTool(.move); drag(v, w, CGPoint(x: 110, y: 130), CGPoint(x: 110, y: 120))
            return v.strokes[1].link?.b == leftOfB
                && Annotations.anchors(of: v.strokes[0].rect).contains(v.strokes[1].link?.a ?? .zero) && v.strokes[0].rect.midY == 120
        }
        check("빈 곳 두 번 클릭도 선, 한쪽만 네모면 그쪽만 붙음, ⇧ 는 안 붙음") { v, w, _, _ in
            twoBoxes(v, w)
            v.setTool(.line)
            click(v, w, CGPoint(x: 120, y: 190)); click(v, w, CGPoint(x: 200, y: 170))
            let free = spans(v.strokes.last, CGPoint(x: 120, y: 190), CGPoint(x: 200, y: 170))
            click(v, w, CGPoint(x: 190, y: 130)); click(v, w, CGPoint(x: 115, y: 115))
            let one = spans(v.strokes.last, CGPoint(x: 190, y: 130), rightOfA)
            drag(v, w, CGPoint(x: 155, y: 120), CGPoint(x: 225, y: 120), flags: .shift)
            return free && one && spans(v.strokes.last, CGPoint(x: 155, y: 120), CGPoint(x: 225, y: 120))
        }
        check("큰 네모 안을 가리키거나 안에서 긋는 화살표는 그린 자리 그대로") { v, w, _, _ in
            select(v, w)
            v.setTool(.box); drag(v, w, CGPoint(x: 160, y: 110), CGPoint(x: 290, y: 190))
            v.setTool(.line)
            drag(v, w, CGPoint(x: 120, y: 120), CGPoint(x: 220, y: 140))
            let into = spans(v.strokes.last, CGPoint(x: 120, y: 120), CGPoint(x: 220, y: 140))
            drag(v, w, CGPoint(x: 165, y: 120), CGPoint(x: 250, y: 170))
            return into && spans(v.strokes.last, CGPoint(x: 165, y: 120), CGPoint(x: 250, y: 170))
        }
        check("첫 클릭만 한 상태: ESC·⌘Z·우클릭·도구 전환으로 취소, 더블클릭은 그대로 복사") { v, w, _, pb in
            twoBoxes(v, w)
            v.setTool(.arrow)
            let a = CGPoint(x: 120, y: 118)
            var ok = true
            for cancel in [{ press(v, w, kVK_Escape, "\u{1b}") }, { press(v, w, kVK_ANSI_Z, "ㅋ", flags: .command) },
                           { v.rightMouseDown(with: mouse(.rightMouseDown, CGPoint(x: 110, y: 130), w)) }, { v.setTool(.arrow) }] {
                click(v, w, a)
                ok = ok && v.linkStart != nil
                cancel()
                ok = ok && v.linkStart == nil && v.strokes.count == 2 && v.selection != nil
            }
            click(v, w, a); click(v, w, a, clicks: 2)
            return ok && pb.data(forType: .png) != nil && v.strokes.count == 2
        }
        // MARK: 번호 스탬프
        check("Y(한글 ㅛ) → 번호 도구, 누를 때마다 1·2·3") { v, w, _, _ in
            select(v, w)
            press(v, w, kVK_ANSI_Y, "ㅛ")
            guard v.tool == .number else { return false }
            for x in [130, 180, 230] { click(v, w, CGPoint(x: CGFloat(x), y: 150)) }
            return v.strokes.map { $0.text ?? "" } == ["1", "2", "3"] && v.strokes.allSatisfy { $0.tool == .number }
        }
        check("번호 도구에서 더블클릭: 첫 클릭에 찍힌 번호는 빼고 복사") { v, w, _, pb in
            select(v, w); v.setTool(.number)
            click(v, w, CGPoint(x: 150, y: 150))
            click(v, w, CGPoint(x: 230, y: 150))
            let before = v.strokes.count == 2 && pb.data(forType: .png) == nil
            click(v, w, CGPoint(x: 231, y: 150), clicks: 2)
            guard before, v.strokes.map({ $0.text ?? "" }) == ["1"],
                  let data = pb.data(forType: .png), let rep = NSBitmapImageRep(data: data) else { return false }
            return isRed(pixel(rep, CGPoint(x: 141, y: 150))) && !isRed(pixel(rep, CGPoint(x: 221, y: 150)))
        }
        check("번호 도구에서 떨어진 곳을 빠르게 이어 누르면 복사가 아니라 다음 번호") { v, w, _, pb in
            select(v, w); v.setTool(.number)
            click(v, w, CGPoint(x: 150, y: 150))
            click(v, w, CGPoint(x: 200, y: 150), clicks: 2)
            return pb.data(forType: .png) == nil && v.strokes.map { $0.text ?? "" } == ["1", "2"]
        }
        check("⌘Z 로 지우면 다음 번호도 되돌아감, 10 이상은 가로로 늘어남") { v, w, _, _ in
            select(v, w); v.setTool(.number)
            click(v, w, CGPoint(x: 130, y: 150)); click(v, w, CGPoint(x: 170, y: 150))
            press(v, w, kVK_ANSI_Z, "ㅋ", flags: .command)
            click(v, w, CGPoint(x: 210, y: 150))
            let again = v.strokes.map { $0.text ?? "" } == ["1", "2"]
            let ten = Annotations.number(10, at: .zero, color: CGColor(gray: 0, alpha: 1))
            return again && ten.rect.width > ten.rect.height && ten.rect.height == Annotations.numberDiameter
        }
        check("번호가 결과 이미지에 고른 색 동그라미로, 손 도구로 옮겨짐") { v, w, _, pb in
            select(v, w); v.setTool(.number)
            click(v, w, CGPoint(x: 150, y: 150))
            v.setTool(.move)
            drag(v, w, CGPoint(x: 150, y: 150), CGPoint(x: 230, y: 150))   // +80
            guard v.strokes.first?.origin == CGPoint(x: 230, y: 150), let rep = copied(v, w, pb) else { return false }
            // 숫자 글자를 피해 동그라미 안 왼쪽을 본다
            return isRed(pixel(rep, CGPoint(x: 221, y: 150))) && !isRed(pixel(rep, CGPoint(x: 141, y: 150)))
        }

        // MARK: 도형 · 스탬프 · 흐림 · 집중 조명
        func redraw(_ v: OverlayView) { v.cacheDisplay(in: v.bounds, to: v.bitmapImageRepForCachingDisplay(in: v.bounds)!) }
        func pick(_ v: OverlayView, _ w: NSWindow, _ p: OverlayView.Pick) -> Bool {
            redraw(v)
            guard let r = v.pickRects.first(where: { $0.pick == p })?.rect else { return false }
            click(v, w, CGPoint(x: r.midX, y: r.midY))
            return v.strokes.isEmpty
        }
        check("도형 칸을 누르면 목록이 나오고, 고른 도형이 그려지고, 다음에 그 도형으로 돌아옴") { v, w, _, _ in
            select(v, w); v.setTool(.pen); redraw(v)
            guard v.pickRects.isEmpty, let slot = v.toolRect(.box), v.toolRect(.ellipse) == nil else { return false }
            click(v, w, CGPoint(x: slot.midX, y: slot.midY))
            guard v.tool == .box, pick(v, w, .shape(.star)), v.tool == .star else { return false }
            drag(v, w, CGPoint(x: 150, y: 120), CGPoint(x: 230, y: 180))
            let r = v.strokes.first?.path.boundingBoxOfPath ?? .zero
            v.setTool(.pen)
            click(v, w, CGPoint(x: slot.midX, y: slot.midY))
            let back = v.tool == .star
            press(v, w, kVK_ANSI_W, "ㅈ")
            return back && v.tool == .box && v.strokes.first?.tool == .star && abs(r.width - 80) < 0.1 && abs(r.height - 60) < 0.1
        }
        check("채우기: 꽉 차게는 안쪽도 빨강이고 안쪽을 잡아 옮겨짐, 없음은 테두리만") { v, w, _, pb in
            select(v, w); v.setTool(.diamond)
            guard pick(v, w, .fill(.solid)) else { return false }
            defer { Settings.shared.fillStyle = .none }
            drag(v, w, CGPoint(x: 120, y: 120), CGPoint(x: 180, y: 180))
            Settings.shared.fillStyle = .none
            v.setTool(.triangle)
            drag(v, w, CGPoint(x: 220, y: 120), CGPoint(x: 280, y: 180))
            v.setTool(.move)
            drag(v, w, CGPoint(x: 150, y: 150), CGPoint(x: 160, y: 150))
            guard v.hitIndex(CGPoint(x: 250, y: 140)) == nil, let rep = copied(v, w, pb) else { return false }
            return isRed(pixel(rep, CGPoint(x: 160, y: 150))) && isRed(pixel(rep, CGPoint(x: 187, y: 150))) && !isRed(pixel(rep, CGPoint(x: 125, y: 150)))
                && !isRed(pixel(rep, CGPoint(x: 250, y: 140))) && isRed(pixel(rep, CGPoint(x: 250, y: 120)))
        }
        check("말풍선 꼬리는 왼쪽, 왼쪽으로 끌면 오른쪽") { v, w, _, _ in
            select(v, w); v.setTool(.bubble)
            Settings.shared.fillStyle = .solid
            defer { Settings.shared.fillStyle = .none }
            drag(v, w, CGPoint(x: 120, y: 180), CGPoint(x: 220, y: 120))
            drag(v, w, CGPoint(x: 220, y: 180), CGPoint(x: 120, y: 120))
            guard v.strokes.count == 2, let l = v.strokes[0].area, let r = v.strokes[1].area else { return false }
            let left = CGPoint(x: 144, y: 126), right = CGPoint(x: 196, y: 126)
            return l.contains(left) && !l.contains(right) && r.contains(right) && !r.contains(left)
        }
        check("선이 마름모에는 붙고 별에는 안 붙음") { v, w, _, _ in
            select(v, w)
            v.setTool(.diamond); drag(v, w, CGPoint(x: 120, y: 130), CGPoint(x: 160, y: 170))
            v.setTool(.star); drag(v, w, CGPoint(x: 240, y: 130), CGPoint(x: 280, y: 170))
            v.setTool(.line); drag(v, w, CGPoint(x: 162, y: 150), CGPoint(x: 238, y: 150))
            let link = v.strokes.last?.link
            return link?.from == v.strokes[0].id && link?.to == nil
        }
        check("G(한글 ㅎ) 스탬프: 고른 그림을 찍고, 더블클릭은 찍힌 것을 빼고 복사") { v, w, _, pb in
            select(v, w); press(v, w, kVK_ANSI_G, "ㅎ")
            defer { Settings.shared.stampKind = .check }
            guard v.tool == .stamp, pick(v, w, .stamp(.heart)) else { return false }
            click(v, w, CGPoint(x: 150, y: 150)); click(v, w, CGPoint(x: 230, y: 150))
            guard v.strokes.map(\.stamp) == [.heart, .heart] else { return false }
            click(v, w, CGPoint(x: 230, y: 150), clicks: 2)
            guard v.strokes.count == 1, let rep = pb.data(forType: .png).flatMap({ NSBitmapImageRep(data: $0) }) else { return false }
            let mid = pixel(rep, CGPoint(x: 150, y: 150))   // 하트는 흰색
            return mid.0 > 230 && mid.1 > 230 && isRed(pixel(rep, CGPoint(x: 150, y: 137))) && !isRed(pixel(rep, CGPoint(x: 230, y: 137)))
        }
        check("B(한글 ㅠ) 흐림: 격자선이 사라지고, 가장자리까지 덮고, 밖은 그대로, 옮기면 새 자리를 흐림") { v, w, _, pb in
            select(v, w); press(v, w, kVK_ANSI_B, "ㅠ")
            guard v.tool == .blur else { return false }
            drag(v, w, CGPoint(x: 160, y: 120), CGPoint(x: 240, y: 180))
            let id = v.strokes.first?.id
            v.setTool(.move)
            drag(v, w, CGPoint(x: 200, y: 150), CGPoint(x: 180, y: 150))   // 140~220 으로
            guard v.strokes.first?.id == id, v.strokes.first?.rect.minX == 140, let rep = copied(v, w, pb) else { return false }
            func gap(_ x: Double) -> Int { abs(pixel(rep, CGPoint(x: x + 0.3, y: 125)).0 - pixel(rep, CGPoint(x: x + 7, y: 125)).0) }
            let alpha = rep.colorAt(x: Int(40.5 * scale), y: Int(50 * scale))?.alphaComponent ?? 0
            return gap(150) < 40 && gap(200) < 40 && gap(250) > 40 && alpha > 0.99
        }
        check("C(한글 ㅊ) 집중 조명: 두 곳은 그대로 밝고 바깥은 한 번만 어두워짐, 그 위 네모는 어두워지지 않음") { v, w, _, pb in
            select(v, w); press(v, w, kVK_ANSI_C, "ㅊ")
            guard v.tool == .spotlight else { return false }
            drag(v, w, CGPoint(x: 120, y: 110), CGPoint(x: 180, y: 190)); drag(v, w, CGPoint(x: 160, y: 110), CGPoint(x: 220, y: 190))
            v.setTool(.box); drag(v, w, CGPoint(x: 240, y: 120), CGPoint(x: 290, y: 180))
            guard let rep = copied(v, w, pb) else { return false }
            func was(_ p: CGPoint) -> Int {
                let one = screen.cropping(to: CGRect(x: Int(p.x * scale), y: Int((size.height - p.y) * scale), width: 1, height: 1))
                return Int((one.map { NSBitmapImageRep(cgImage: $0) }?.colorAt(x: 0, y: 0)?.usingColorSpace(.sRGB)?.blueComponent ?? 0) * 255)
            }
            // PNG 를 읽을 때 색 공간 차이로 조금 밝게 나온다. 두 번 어두워졌으면 0.2 근처다.
            func ratio(_ p: CGPoint) -> Double { Double(pixel(rep, p).2) / Double(max(was(p), 1)) }
            let inside = CGPoint(x: 137, y: 145), both = CGPoint(x: 167, y: 145), out = CGPoint(x: 267, y: 145)
            return abs(pixel(rep, inside).2 - was(inside)) < 6 && abs(pixel(rep, both).2 - was(both)) < 6
                && (0.4...0.58).contains(ratio(out)) && isRed(pixel(rep, CGPoint(x: 240, y: 150)))
        }
        check("막대 아이콘에 마우스를 올리면 이름이 뜨고, 벗어나거나 도구를 바꾸거나 그리면 사라짐") { v, w, _, _ in
            select(v, w); v.setTool(.star); redraw(v)
            func hover(_ p: CGPoint) -> String? { v.mouseMoved(with: mouse(.mouseMoved, p, w)); redraw(v); return v.tipText }
            func mid(_ r: CGRect?) -> CGPoint { CGPoint(x: r?.midX ?? 0, y: r?.midY ?? 0) }
            let star = v.pickRects.first { $0.pick == .shape(.star) }?.rect, half = v.pickRects.first { $0.pick == .fill(.half) }?.rect
            let ok = hover(mid(v.toolRect(.box))) == "도형 (W)" && hover(mid(v.toolRect(.spotlight))) == "집중 조명 (C)" && hover(mid(v.patternRect)) == "선 종류 (F)"
                && hover(mid(half)) == "채우기 반투명" && hover(mid(star)) == "별" && hover(CGPoint(x: 200, y: 150)) == nil
            guard ok, hover(mid(star)) == "별" else { return false }
            v.setTool(.pen); redraw(v)
            let gone = v.tipText == nil
            guard hover(mid(v.toolRect(.blur))) == "흐림 (B)", let bmp = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return false }
            v.cacheDisplay(in: v.bounds, to: bmp)
            try? bmp.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(outDir)/toolbar-tip.png"))
            drag(v, w, CGPoint(x: 150, y: 120), CGPoint(x: 200, y: 160)); redraw(v)
            return gone && v.tipText == nil
        }
        check("번호 크기 설정") { v, w, _, _ in
            Settings.shared[markSize: .number] = .large
            defer { Settings.shared[markSize: .number] = .normal }
            select(v, w); v.setTool(.number)
            click(v, w, CGPoint(x: 150, y: 150))
            return v.strokes.first?.rect.height == Annotations.numberDiameter * 1.5
        }
        check("새 도구 그림 저장(눈으로 확인용)") { v, w, _, pb in
            select(v, w)
            v.setTool(.blur); drag(v, w, CGPoint(x: 105, y: 105), CGPoint(x: 150, y: 135))
            v.setTool(.spotlight); drag(v, w, CGPoint(x: 100, y: 100), CGPoint(x: 235, y: 200))
            Settings.shared.fillStyle = .half
            defer { Settings.shared.fillStyle = .none }
            v.setTool(.star); drag(v, w, CGPoint(x: 110, y: 145), CGPoint(x: 160, y: 192))
            v.setTool(.triangle); drag(v, w, CGPoint(x: 165, y: 145), CGPoint(x: 210, y: 192))
            press(v, w, kVK_ANSI_4, "4")
            v.setTool(.diamond); drag(v, w, CGPoint(x: 245, y: 145), CGPoint(x: 290, y: 192))
            for (i, k) in StampKind.allCases.enumerated() {
                Settings.shared.stampKind = k
                v.setTool(.stamp); click(v, w, CGPoint(x: 170 + CGFloat(i % 4) * 36, y: i < 4 ? 125 : 108))
            }
            Settings.shared.stampKind = .check
            func save(_ name: String) {
                guard let bmp = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
                v.cacheDisplay(in: v.bounds, to: bmp)
                try? bmp.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(outDir)/\(name)"))
            }
            save("tools-stamp-ui.png")
            v.setTool(.bubble); save("tools-shape-ui.png")
            press(v, w, kVK_Return, "\r")
            try? pb.data(forType: .png)?.write(to: URL(fileURLWithPath: "\(outDir)/tools-result.png"))
            return true
        }

        // MARK: 창 캡처 (앞 창이 뒤 창 위에 겹쳐 있음)
        let front = CGRect(x: 120, y: 110, width: 100, height: 60)
        let back = CGRect(x: 100, y: 100, width: 250, height: 150)
        check("마우스 아래 맨 앞 창을 밝힘", shape: .window, prefix: "창 캡처") { v, _, _, _ in
            v.windowRects = [front, back]
            v.updateHover(at: CGPoint(x: 130, y: 120))
            let onFront = v.hoverWindow == front
            v.updateHover(at: CGPoint(x: 300, y: 200))
            let onBack = v.hoverWindow == back
            v.updateHover(at: CGPoint(x: 10, y: 10))
            return onFront && onBack && v.hoverWindow == nil
        }
        check("클릭하면 그 창 자리가 잡히고 강조 단계로", shape: .window, prefix: "창 캡처") { v, w, _, pb in
            v.windowRects = [front, back]
            click(v, w, CGPoint(x: 300, y: 200))
            guard v.selection?.boundingBoxOfPath == back, v.phaseName == "annotating",
                  let rep = copied(v, w, pb) else { return false }
            return rep.pixelsWide == Int(back.width * scale) && rep.pixelsHigh == Int(back.height * scale)
        }
        check("Space 누른 채 클릭하면 바로 복사", shape: .window, prefix: "창 캡처") { v, w, _, pb in
            v.windowRects = [front, back]
            press(v, w, kVK_Space, " ")
            click(v, w, CGPoint(x: 130, y: 120))
            let rep = pb.data(forType: .png).flatMap { NSBitmapImageRep(data: $0) }
            return rep?.pixelsWide == Int(front.width * scale) && rep?.pixelsHigh == Int(front.height * scale)
        }
        check("창 밖 빈 곳 클릭은 무시, 드래그는 사각형", shape: .window, prefix: "창 캡처") { v, w, _, _ in
            v.windowRects = [front]
            click(v, w, CGPoint(x: 10, y: 10))
            let ignored = v.selection == nil && v.phaseName == "idle"
            drag(v, w, CGPoint(x: 20, y: 20), CGPoint(x: 80, y: 60))
            return ignored && v.selection?.boundingBoxOfPath == CGRect(x: 20, y: 20, width: 60, height: 40)
        }
        check("⌘Z 로 선택을 풀면 다시 창 고르기, 2 를 누르면 사각형으로", shape: .window, prefix: "창 캡처") { v, w, _, _ in
            v.windowRects = [front]
            click(v, w, CGPoint(x: 130, y: 120))
            press(v, w, kVK_ANSI_Z, "ㅋ", flags: .command)
            let back = v.selection == nil && v.phaseName == "idle"
            v.updateHover(at: CGPoint(x: 130, y: 120))
            let lit = v.hoverWindow == front
            press(v, w, kVK_ANSI_2, "2")
            return back && lit && v.shape == .rectangle && v.hoverWindow == nil
        }
        check("좌표 변환: CG(좌상단) → Cocoa(좌하단), 창 목록 읽기", prefix: "창 캡처") { _, _, _, _ in
            let r = WindowFinder.cocoaRect(fromCG: CGRect(x: 10, y: 20, width: 100, height: 50), primaryHeight: 900)
            _ = WindowFinder.visibleWindows()   // 권한·환경과 무관하게 죽지 않는지
            return r == CGRect(x: 10, y: 830, width: 100, height: 50)
                && WindowFinder.topmost(at: CGPoint(x: 5, y: 5), in: []) == nil
        }

        check("영역·크기 계산(좌표 뒤집기, 화면 밖 자르기, 4K 제한, 짝수)", prefix: "화면 녹화") { _, _, _, _ in
            let src = RecordGeometry.sourceRect(CGRect(x: 10, y: 20, width: 100, height: 50), displaySize: CGSize(width: 800, height: 600))
            let clipped = RecordGeometry.sourceRect(CGRect(x: 700, y: -10, width: 200, height: 50), displaySize: CGSize(width: 800, height: 600))
            let retina = RecordGeometry.outputSize(points: CGSize(width: 101, height: 51), scale: 2)
            let big = RecordGeometry.outputSize(points: CGSize(width: 2560, height: 1440), scale: 2)
            let odd = RecordGeometry.outputSize(points: CGSize(width: 333, height: 111), scale: 1)
            return src == CGRect(x: 10, y: 530, width: 100, height: 50)
                && clipped == CGRect(x: 700, y: 560, width: 100, height: 40)
                && retina == (202, 102) && big == (3840, 2160) && odd == (332, 110)
                && RecordGeometry.clock(7.9) == "0:07" && RecordGeometry.clock(65) == "1:05"
                && ScreenRecorder.newFileURL().pathExtension == "mp4"
        }

        check("화면 그림 저장(눈으로 확인용)") { v, w, _, pb in
            select(v, w)
            v.setTool(.mosaic); drag(v, w, CGPoint(x: 230, y: 110), CGPoint(x: 290, y: 140))
            v.setTool(.box); drag(v, w, CGPoint(x: 115, y: 150), CGPoint(x: 205, y: 190))
            press(v, w, kVK_ANSI_3, "3")
            v.setTool(.arrow); drag(v, w, CGPoint(x: 150, y: 115), CGPoint(x: 225, y: 160))
            press(v, w, kVK_ANSI_1, "1")
            v.setTool(.text); click(v, w, CGPoint(x: 210, y: 175)); v.typeForTesting("여기 확인")
            press(v, w, kVK_Return, "\r")
            press(v, w, kVK_ANSI_5, "5")
            v.setTool(.number); click(v, w, CGPoint(x: 260, y: 185)); click(v, w, CGPoint(x: 285, y: 160))
            press(v, w, kVK_ANSI_2, "2")
            v.setTool(.highlighter); drag(v, w, CGPoint(x: 115, y: 120), CGPoint(x: 190, y: 120), flags: .shift)
            press(v, w, kVK_ANSI_4, "4"); press(v, w, kVK_ANSI_F, "ㄹ")
            v.setTool(.ellipse); drag(v, w, CGPoint(x: 225, y: 105), CGPoint(x: 295, y: 145))
            press(v, w, kVK_ANSI_F, "ㄹ")
            v.setTool(.line); drag(v, w, CGPoint(x: 110, y: 140), CGPoint(x: 200, y: 140))
            v.setTool(.move); click(v, w, CGPoint(x: 115, y: 170))   // 네모를 골라 선택 테두리까지 보이게
            guard let bmp = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return false }
            v.cacheDisplay(in: v.bounds, to: bmp)
            let ui = (outDir as NSString).appendingPathComponent("annotate-ui.png")
            try? bmp.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: ui))
            press(v, w, kVK_Return, "\r")
            guard let data = pb.data(forType: .png) else { return false }
            let out = (outDir as NSString).appendingPathComponent("annotate-result.png")
            try? data.write(to: URL(fileURLWithPath: out))
            print("      → \(ui)\n      → \(out)")
            return true
        }
        return failures
    }
}
