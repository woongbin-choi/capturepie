import AppKit
import Carbon.HIToolbox

/// 강조 도구(펜·네모·화살표·글자·모자이크·번호)와 창 캡처 검증. 실제 NSEvent 를 넣고, 복사된 PNG 의 픽셀을 확인한다.
enum AnnotationSelfTest {
    static func run(screen: CGImage, size: CGSize, scale: CGFloat, outDir: String) -> Int {
        var failures = 0
        var t: TimeInterval = 9000
        let savedTool = Settings.shared.annotationTool, savedColor = Settings.shared.strokeColorHex
        defer { Settings.shared.annotationTool = savedTool; Settings.shared.strokeColorHex = savedColor }
        Settings.shared.strokeColorHex = "FF2626"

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
            let pb = NSPasteboard(name: NSPasteboard.Name("LassoCapAnnoTest"))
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
            guard v.textField != nil else { return false }
            v.typeForTesting("확인 필요 OK")
            press(v, w, kVK_Return, "\r")
            guard v.textField == nil, let s = v.strokes.last, s.tool == .text, s.text == "확인 필요 OK",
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
            return v.textField == nil && v.strokes.isEmpty && v.selection != nil && pb.data(forType: .png) == nil
        }
        check("글자 입력 중 다른 곳 클릭 = 확정") { v, w, _, _ in
            select(v, w); v.setTool(.text)
            click(v, w, CGPoint(x: 140, y: 150)); v.typeForTesting("하나")
            click(v, w, CGPoint(x: 200, y: 120))
            return v.strokes.count == 1 && v.strokes[0].text == "하나" && v.textField == nil
        }
        check("글자 입력 중 Enter 두 번 = 확정 후 복사") { v, w, _, pb in
            select(v, w); v.setTool(.text)
            click(v, w, CGPoint(x: 140, y: 150)); v.typeForTesting("둘")
            press(v, w, kVK_Return, "\r")
            let notYet = pb.data(forType: .png) == nil
            press(v, w, kVK_Return, "\r")
            return notYet && pb.data(forType: .png) != nil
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
        // MARK: 번호 스탬프
        check("Y(한글 ㅛ) → 번호 도구, 누를 때마다 1·2·3") { v, w, _, _ in
            select(v, w)
            press(v, w, kVK_ANSI_Y, "ㅛ")
            guard v.tool == .number else { return false }
            for x in [130, 180, 230] { click(v, w, CGPoint(x: CGFloat(x), y: 150)) }
            return v.strokes.map { $0.text ?? "" } == ["1", "2", "3"] && v.strokes.allSatisfy { $0.tool == .number }
        }
        check("번호 도구에서 빠르게 두 번 눌러도 복사가 아니라 두 개") { v, w, _, pb in
            select(v, w); v.setTool(.number)
            click(v, w, CGPoint(x: 150, y: 150), clicks: 1)
            click(v, w, CGPoint(x: 150, y: 150), clicks: 2)
            return pb.data(forType: .png) == nil && v.strokes.count == 2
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

        // MARK: 화면 녹화(⌥8) 영역 고르기 — 고르면 강조 단계 없이 녹화로 넘긴다
        func recordCheck(_ name: String, _ body: (OverlayView, NSWindow, () -> CGRect?) -> Bool) {
            check(name, shape: .record, prefix: "화면 녹화") { v, w, oc, _ in
                var got: CGRect?
                oc.onRecordRegion = { _, r, _ in got = r }
                return body(v, w, { got })
            }
        }
        recordCheck("창을 클릭하면 그 창 영역으로 녹화") { v, w, got in
            v.windowRects = [front, back]
            v.updateHover(at: CGPoint(x: 300, y: 200))
            let lit = v.hoverWindow == back
            click(v, w, CGPoint(x: 300, y: 200))
            return lit && got() == back
        }
        recordCheck("드래그하면 그 사각형으로 녹화") { v, w, got in
            drag(v, w, CGPoint(x: 20, y: 20), CGPoint(x: 120, y: 80))
            return got() == CGRect(x: 20, y: 20, width: 100, height: 60)
        }
        recordCheck("Enter 는 이 화면 전체") { v, w, got in
            press(v, w, kVK_Return, "\r")
            return got() == v.bounds
        }
        recordCheck("빈 곳 클릭·너무 작은 드래그는 무시, 숫자키로 모양이 바뀌지 않음") { v, w, got in
            click(v, w, CGPoint(x: 10, y: 10))
            drag(v, w, CGPoint(x: 20, y: 20), CGPoint(x: 30, y: 26))
            press(v, w, kVK_ANSI_2, "2")
            press(v, w, kVK_ANSI_1, "1")
            return got() == nil && v.shape == .record && v.phaseName == "idle"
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
