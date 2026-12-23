import AppKit
import Carbon.HIToolbox

/// 이미지 합치기 창 자체 테스트. 창을 화면에 띄우지 않고 마우스·키 이벤트를 직접 넣는다.
enum CombineSelfTest {
    static func run(outDir: String) -> Int {
        var failures = 0
        var t: TimeInterval = 9000

        func solid(_ w: Int, _ h: Int, _ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> CGImage {
            let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.setFillColor(CGColor(srgbRed: r, green: g, blue: b, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            return ctx.makeImage()!
        }
        let red = solid(400, 300, 1, 0, 0), blue = solid(300, 400, 0, 0, 1), green = solid(200, 200, 0, 0.8, 0)

        final class Env {
            let c: CombineController
            let input = NSPasteboard(name: .init("capturepie.combine.in.\(UUID().uuidString)"))
            let output = NSPasteboard(name: .init("capturepie.combine.out.\(UUID().uuidString)"))
            var closed = false
            init() {
                c = CombineController()
                c.interactive = false
                c.inputPasteboard = input
                c.outputPasteboard = output
                input.clearContents(); output.clearContents()
                c.panel.setContentSize(NSSize(width: 860, height: 560))
                c.panel.contentView?.layoutSubtreeIfNeeded()
                c.onClose = { [unowned self] in self.closed = true }
            }
            var v: CombineView { c.canvas }
            var board: CGRect { v.canvasRect }
            func paneRect(_ id: Int) -> CGRect { v.layout.resolve(in: board).panes.first { $0.id == id }!.rect }
            func outputRep() -> NSBitmapImageRep? { output.data(forType: .png).flatMap { NSBitmapImageRep(data: $0) } }
        }

        func mouse(_ e: Env, _ type: NSEvent.EventType, _ p: CGPoint, clicks: Int = 1) -> NSEvent {
            t += 0.05
            return NSEvent.mouseEvent(with: type, location: e.v.convert(p, to: nil), modifierFlags: [], timestamp: t,
                                      windowNumber: e.c.panel.windowNumber, context: nil, eventNumber: 0,
                                      clickCount: clicks, pressure: 1)!
        }
        func click(_ e: Env, _ p: CGPoint, clicks: Int = 1) {
            e.v.mouseDown(with: mouse(e, .leftMouseDown, p, clicks: clicks))
            e.v.mouseUp(with: mouse(e, .leftMouseUp, p, clicks: clicks))
        }
        func press(_ e: Env, _ keyCode: Int, _ chars: String, cmd: Bool = false) {
            t += 0.05
            let ev = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: cmd ? [.command] : [], timestamp: t,
                                      windowNumber: e.c.panel.windowNumber, context: nil, characters: chars,
                                      charactersIgnoringModifiers: chars, isARepeat: false, keyCode: UInt16(keyCode))!
            if cmd, e.v.performKeyEquivalent(with: ev) { return }
            e.v.keyDown(with: ev)
        }
        func putImage(_ e: Env, _ img: CGImage) {
            e.input.clearContents()
            e.input.writeObjects([NSImage(cgImage: img, size: NSSize(width: img.width, height: img.height))])
        }
        /// 결과 이미지의 (fx, fy) 비율 위치 색. fy 는 위에서부터.
        func hexAt(_ rep: NSBitmapImageRep, _ fx: CGFloat, _ fy: CGFloat) -> String {
            var raw = [Int](repeating: 0, count: 4)
            rep.getPixel(&raw, atX: Int(CGFloat(rep.pixelsWide) * fx), y: Int(CGFloat(rep.pixelsHigh) * fy))
            return String(format: "%02X%02X%02X", raw[0], raw[1], raw[2])
        }
        func check(_ name: String, _ body: (Env) -> Bool) {
            let ok = body(Env())
            if !ok { failures += 1 }
            print("\(ok ? "PASS" : "FAIL") 합치기 \(name)")
        }

        check("기본: 가운데 세로선 하나로 왼쪽·오른쪽 두 칸") { e in
            let ps = e.v.layout.resolve(in: e.board)
            return ps.panes.count == 2 && ps.dividers.count == 1 && ps.dividers[0].vertical
                && abs(ps.dividers[0].position - e.board.midX) < 1 && e.v.selected == 1
        }
        check("⌘V 두 번(한글 ㅍ) → 왼쪽·오른쪽 차례로 채움") { e in
            putImage(e, red); press(e, kVK_ANSI_V, "ㅍ", cmd: true)
            let first = e.v.images[1] != nil && e.v.selected == 2
            putImage(e, blue); press(e, kVK_ANSI_V, "ㅍ", cmd: true)
            return first && e.v.images[2]?.width == 300 && e.v.layout.leafIDs.count == 2
        }
        check("Enter → 합친 이미지 복사: 왼쪽 빨강·오른쪽 파랑·가운데 분할선, 창 닫힘") { e in
            putImage(e, red); press(e, kVK_ANSI_V, "ㅍ", cmd: true)
            putImage(e, blue); press(e, kVK_ANSI_V, "ㅍ", cmd: true)
            press(e, kVK_Return, "\r")
            guard let rep = e.outputRep() else { return false }
            let left = hexAt(rep, 0.25, 0.5), right = hexAt(rep, 0.75, 0.5), mid = hexAt(rep, 0.5, 0.5)
            print("      결과 \(rep.pixelsWide)x\(rep.pixelsHigh) 왼쪽=\(left) 오른쪽=\(right) 가운데=\(mid) · \(e.c.lastCopyDetail ?? "-")")
            return left == "FF0000" && right == "0000FF" && mid == "D1D1D6" && e.closed
                && rep.pixelsWide == Int(e.board.width * 2) && rep.pixelsHigh == Int(e.board.height * 2)
                && e.c.lastCopyDetail == "이미지 합치기 · \(Int(e.board.width)) × \(Int(e.board.height))"
        }
        check("이미지 없이 Enter → 복사 안 하고 창 유지") { e in
            press(e, kVK_Return, "\r")
            return e.output.data(forType: .png) == nil && !e.closed
        }
        check("분할선 드래그 → 왼쪽 칸이 30% 너비로") { e in
            let b = e.board
            let target = CGPoint(x: b.minX + b.width * 0.3, y: b.midY)
            e.v.mouseDown(with: mouse(e, .leftMouseDown, CGPoint(x: b.midX, y: b.midY)))
            e.v.mouseDragged(with: mouse(e, .leftMouseDragged, CGPoint(x: b.minX + b.width * 0.4, y: b.midY)))
            e.v.mouseDragged(with: mouse(e, .leftMouseDragged, target))
            e.v.mouseUp(with: mouse(e, .leftMouseUp, target))
            return abs(e.paneRect(1).width - b.width * 0.3) < 1 && e.v.images.isEmpty
        }
        check("선을 끝까지 밀어도 칸은 40pt 남음") { e in
            let b = e.board
            e.v.mouseDown(with: mouse(e, .leftMouseDown, CGPoint(x: b.midX, y: b.midY)))
            e.v.mouseDragged(with: mouse(e, .leftMouseDragged, CGPoint(x: b.minX - 200, y: b.midY)))
            e.v.mouseUp(with: mouse(e, .leftMouseUp, CGPoint(x: b.minX - 200, y: b.midY)))
            return abs(e.paneRect(1).width - 40) < 1
        }
        check("V 세로선·H 가로선 추가 → 4칸, 빈 칸 Delete → 3칸, ⌘Z(ㅋ) → 다시 4칸") { e in
            click(e, CGPoint(x: e.paneRect(2).midX, y: e.paneRect(2).midY))      // 오른쪽 칸 선택
            press(e, kVK_ANSI_V, "ㅍ")                                           // 오른쪽을 좌우로
            press(e, kVK_ANSI_H, "ㅗ")                                           // 새 칸을 위아래로
            let four = e.v.layout.leafIDs.count == 4
            let hasHorizontal = e.v.layout.resolve(in: e.board).dividers.contains { !$0.vertical }
            press(e, kVK_Delete, "")
            let three = e.v.layout.leafIDs.count == 3
            press(e, kVK_ANSI_Z, "ㅋ", cmd: true)
            return four && hasHorizontal && three && e.v.layout.leafIDs.count == 4
        }
        check("이미지 있는 칸 Delete → 이미지만 비움(칸 유지)") { e in
            putImage(e, red); press(e, kVK_ANSI_V, "ㅍ", cmd: true)
            click(e, CGPoint(x: e.paneRect(1).midX, y: e.paneRect(1).midY))
            press(e, kVK_Delete, "")
            return e.v.images.isEmpty && e.v.layout.leafIDs.count == 2
        }
        check("세로선 버튼과 같은 동작: 3칸에 3장 넣고 복사하면 세 색 다 보임") { e in
            click(e, CGPoint(x: e.paneRect(2).midX, y: e.paneRect(2).midY))
            e.v.splitSelected(vertical: true)
            e.v.insert([red, blue, green], startingAt: 1)
            press(e, kVK_ANSI_KeypadEnter, "\u{3}")
            guard let rep = e.outputRep() else { return false }
            return hexAt(rep, 0.25, 0.5) == "FF0000" && hexAt(rep, 0.62, 0.5) == "0000FF" && hexAt(rep, 0.88, 0.5) == "00CC00"
        }
        check("여러 장을 한 칸에 놓으면 그 칸부터 빈 칸 순서로") { e in
            e.v.insert([red, blue], startingAt: 2)
            return e.v.images[2]?.width == 400 && e.v.images[1]?.width == 300
        }
        check("이미지 있는 칸 더블클릭 → 복사") { e in
            e.v.insert([red], startingAt: 1)
            click(e, CGPoint(x: e.paneRect(1).midX, y: e.paneRect(1).midY), clicks: 1)
            e.v.mouseDown(with: mouse(e, .leftMouseDown, CGPoint(x: e.paneRect(1).midX, y: e.paneRect(1).midY), clicks: 2))
            return e.outputRep() != nil && e.closed
        }
        check("큰 이미지는 원본 해상도 유지(배율 올림)") { e in
            e.v.insert([solid(2400, 1200, 1, 0, 0)], startingAt: 1)
            let s = CombineRenderer.outputScale(layout: e.v.layout, images: e.v.images, size: e.board.size, minScale: 2)
            let want = min(4, 2400 / e.paneRect(1).width)
            return abs(s - want) < 0.01 && s > 2
        }
        check("파일 끌어다 놓기·선택: 파일 경로에서 원본 크기로 읽음") { e in
            let file = URL(fileURLWithPath: NSTemporaryDirectory() + "capturepie-combine-test.png")
            try? NSBitmapImageRep(cgImage: blue).representation(using: .png, properties: [:])?.write(to: file)
            let pb = NSPasteboard(name: .init("capturepie.combine.drop.\(UUID().uuidString)"))
            pb.clearContents()
            pb.writeObjects([file as NSURL])
            let imgs = ImageLoader.images(from: pb)
            return imgs.count == 1 && imgs[0].width == 300 && imgs[0].height == 400
        }

        check("실제로 띄우면 화면 가운데·키 입력 받음, ESC 로 닫힘") { e in
            e.c.show()
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            let f = e.c.panel.frame, vis = e.c.panel.screen?.visibleFrame ?? .zero
            let shown = e.c.panel.isVisible && e.c.panel.firstResponder === e.v
                && abs(f.midX - vis.midX) < 2 && abs(f.midY - vis.midY) < 2
            press(e, kVK_Escape, "\u{1b}")
            return shown && !e.c.panel.isVisible && e.closed
        }

        // 화면 모양 확인용 그림: 두 칸 채운 상태와 빈 상태
        let e = Env()
        e.v.insert([red, blue], startingAt: 1)
        click(e, CGPoint(x: e.paneRect(2).midX, y: e.paneRect(2).midY))
        e.v.splitSelected(vertical: false)
        if let content = e.c.panel.contentView, let bmp = content.bitmapImageRepForCachingDisplay(in: content.bounds) {
            content.cacheDisplay(in: content.bounds, to: bmp)
            try? bmp.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(outDir)/combine-ui.png"))
            print("      → \(outDir)/combine-ui.png")
        }
        let empty = Env()
        if let content = empty.c.panel.contentView, let bmp = content.bitmapImageRepForCachingDisplay(in: content.bounds) {
            content.cacheDisplay(in: content.bounds, to: bmp)
            try? bmp.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(outDir)/combine-empty.png"))
        }
        return failures
    }
}
