import AppKit
import Carbon.HIToolbox

/// 캡처 막대 오른쪽 단추: 회전·자르기·버리기·완료(바탕화면 저장). 저장은 임시 폴더에 한다.
enum EditSelfTest {
    private struct Bitmap: Equatable {
        var w: Int, h: Int, px: [UInt8]
        init(_ img: CGImage) {
            (w, h) = (img.width, img.height)
            px = [UInt8](repeating: 0, count: w * h * 4)
            px.withUnsafeMutableBytes { p in
                CGContext(data: p.baseAddress, width: img.width, height: img.height, bitsPerComponent: 8, bytesPerRow: img.width * 4,
                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?
                    .draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
            }
        }
        subscript(x: Int, y: Int) -> [Int] { (0..<3).map { Int(px[(y * w + x) * 4 + $0]) } }
        /// 왼쪽으로 돌린 것 (앱 코드와 따로 계산한다)
        var left: Bitmap {
            var b = self
            (b.w, b.h) = (h, w)
            for y in 0..<b.h { for x in 0..<b.w { for c in 0..<4 { b.px[(y * b.w + x) * 4 + c] = px[(x * w + (w - 1 - y)) * 4 + c] } } }
            return b
        }
        func crop(_ x: Int, _ y: Int, _ cw: Int, _ ch: Int) -> Bitmap {
            var b = self
            (b.w, b.h) = (cw, ch)
            b.px = (y..<y + ch).flatMap { px[(($0 * w + x) * 4)..<(($0 * w + x + cw) * 4)] }
            return b
        }
        func close(_ o: Bitmap, _ d: Int = 3) -> Bool { w == o.w && h == o.h && zip(px, o.px).allSatisfy { abs(Int($0) - Int($1)) <= d } }
        /// o 와 다른 픽셀이 차지하는 자리 (위에서부터)
        func changed(_ o: Bitmap) -> CGRect? {
            guard w == o.w, h == o.h else { return .infinite }
            var r: CGRect?
            for y in 0..<h { for x in 0..<w where zip(self[x, y], o[x, y]).contains(where: { abs($0 - $1) > 6 }) {
                let p = CGRect(x: x, y: y, width: 1, height: 1); r = r?.union(p) ?? p
            } }
            return r
        }
    }

    private final class Rig {
        let v: OverlayView, win: NSWindow, oc: OverlayController, pb: NSPasteboard, history = CaptureHistory()
        var closed = false
        init(_ screen: CGImage, _ size: CGSize, _ scale: CGFloat, _ shape: ShapeKind = .rectangle) {
            pb = NSPasteboard(name: NSPasteboard.Name("CapturePieEditTest-\(UUID().uuidString)"))
            pb.clearContents()
            win = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: true)
            v = OverlayView(frame: NSRect(origin: .zero, size: size), image: screen, scale: scale, shape: shape)
            win.contentView = v
            oc = OverlayController(shots: [], shape: shape, previousApp: nil)
            (oc.pasteboard, oc.showsToast, oc.history) = (pb, false, history)
            oc.attachForTesting(v)
            oc.onClose = { [unowned self] in closed = true }
        }
        deinit { pb.releaseGlobally() }

        func draw(_ path: String? = nil) {
            guard let bmp = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
            v.cacheDisplay(in: v.bounds, to: bmp)
            if let path { try? bmp.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path)) }
        }
        private func mouse(_ t: NSEvent.EventType, _ p: CGPoint, _ clicks: Int = 1) -> NSEvent {
            NSEvent.mouseEvent(with: t, location: p, modifierFlags: [], timestamp: 0, windowNumber: win.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)!
        }
        func drag(_ a: CGPoint, _ b: CGPoint) {
            v.mouseDown(with: mouse(.leftMouseDown, a))
            v.mouseDragged(with: mouse(.leftMouseDragged, CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)))
            v.mouseDragged(with: mouse(.leftMouseDragged, b))
            v.mouseUp(with: mouse(.leftMouseUp, b))
        }
        func click(_ p: CGPoint, _ clicks: Int = 1) { v.mouseDown(with: mouse(.leftMouseDown, p, clicks)); v.mouseUp(with: mouse(.leftMouseUp, p, clicks)) }
        func press(_ a: CaptureAction) {
            draw()
            guard let r = v.actionRect(a) else { print("FAIL 편집 단추 없음 \(a)"); return }
            click(CGPoint(x: r.midX, y: r.midY))
        }
        func key(_ code: Int, _ flags: NSEvent.ModifierFlags = []) {
            v.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: win.windowNumber, context: nil,
                                             characters: "ㅏ", charactersIgnoringModifiers: "ㅏ", isARepeat: false, keyCode: UInt16(code))!)
        }
        func result() -> Bitmap? {
            key(kVK_Return)
            return pb.data(forType: .png).flatMap { NSBitmapImageRep(data: $0)?.cgImage }.map(Bitmap.init)
        }
    }

    static func run(screen fake: CGImage, size: CGSize, scale: CGFloat, outDir: String) -> Int {
        var failures = 0
        func check(_ name: String, _ ok: Bool) {
            if !ok { failures += 1 }
            print("\(ok ? "PASS" : "FAIL") 편집 \(name)")
        }
        let mark = WatermarkBackup(), s = Settings.shared
        let old = (s.annotationTool, s.fillWhite, s.strokeColorHex)
        defer { mark.restore(); (s.annotationTool, s.fillWhite, s.strokeColorHex) = old }
        s.fillWhite = true
        s.annotationTool = .box

        // 돌리거나 한 픽셀만 밀려도 드러나게 자리마다 색이 다른 화면
        let W = Int(size.width * scale), H = Int(size.height * scale)
        var raw = [UInt8](repeating: 255, count: W * H * 4)
        for y in 0..<H { for x in 0..<W {
            let i = (y * W + x) * 4
            raw[i] = UInt8(x * 255 / W); raw[i + 1] = UInt8(y * 255 / H); raw[i + 2] = (x / 3 + y / 5) % 2 == 0 ? 40 : 200
        } }
        let screen = raw.withUnsafeMutableBytes { p in
            CGContext(data: p.baseAddress, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!
        }
        let rect = CGRect(x: 200, y: 150, width: 300, height: 200), area = CGPath(rect: rect, transform: nil)
        func rig(_ path: CGPath? = nil, _ shape: ShapeKind = .rectangle) -> Rig {
            let r = Rig(screen, size, scale, shape)
            r.v.preselect(path ?? area, shape: shape)
            return r
        }
        guard let plain = rig().result() else { print("FAIL 편집 기준 그림"); return failures + 1 }

        // MARK: 회전
        var r = rig(); r.press(.rotate)
        let once = r.result()
        check("회전 단추: 왼쪽으로 90°, 픽셀 그대로", once == plain.left && once?.w == plain.h)
        check("회전해도 ⌥6 이 기억하는 자리는 원래 화면 자리", r.history.lastRegion.map { $0.path.boundingBoxOfPath.insetBy(dx: -0.01, dy: -0.01).contains(rect)
              && abs($0.path.boundingBoxOfPath.width - rect.width) < 0.01 } ?? false)
        r = rig(); (0..<4).forEach { _ in r.key(kVK_ANSI_L) }
        check("L(한글 상태) 네 번이면 처음과 똑같음", r.result() == plain)
        let all = CGPath(rect: CGRect(origin: .zero, size: size), transform: nil)
        r = rig(all); r.press(.rotate)
        let fits = r.v.selection.map { CGRect(x: 0, y: 0, width: size.width, height: size.height - 140).contains($0.boundingBoxOfPath) } ?? false
        check("화면보다 길어지면 줄여 보여 주고 결과는 원래 화질", fits && r.result() == Bitmap(screen).left)
        r = rig(); r.key(kVK_ANSI_W); r.drag(CGPoint(x: 220, y: 170), CGPoint(x: 300, y: 220))
        let drew = r.v.strokes.count == 1; r.key(kVK_ANSI_L)
        let merged = r.v.strokes.isEmpty; r.key(kVK_ANSI_Z, .command)
        let undone = r.v.strokes.count == 1 && r.v.turned == nil && r.v.selection?.boundingBoxOfPath == rect
        let boxed = r.result()
        r = rig(); r.key(kVK_ANSI_W); r.drag(CGPoint(x: 220, y: 170), CGPoint(x: 300, y: 220)); r.key(kVK_ANSI_L)
        check("그린 것도 함께 돌고 ⌘Z 로 되돌아옴", drew && merged && undone && boxed != plain && boxed.map { b in r.result()?.close(b.left) ?? false } ?? false)
        r = rig(); r.key(kVK_ANSI_Y); r.click(CGPoint(x: 260, y: 200)); r.click(CGPoint(x: 320, y: 200)); r.key(kVK_ANSI_L)
        r.click(CGPoint(x: 350, y: 250))
        check("돌린 뒤 번호는 ③ 부터 이어짐", r.v.strokes.last?.text == "3")
        r = rig(all); r.key(kVK_ANSI_L); r.key(kVK_ANSI_T)
        let shown = r.v.selection!.boundingBoxOfPath, base = rig(all); base.key(kVK_ANSI_L)
        let spot = CGRect(x: shown.minX + shown.width * 0.25, y: shown.minY + shown.height * 0.5, width: shown.width * 0.25, height: shown.height * 0.25)
        r.drag(spot.origin, CGPoint(x: spot.maxX, y: spot.maxY))
        if let a = r.result(), let b = base.result(), let c = a.changed(b) {
            let want = CGRect(x: Double(b.w) * 0.25, y: Double(b.h) * 0.25, width: Double(b.w) * 0.25, height: Double(b.h) * 0.25)
            check("줄여 보이는 동안 뭉갠 자리가 결과에서도 같은 자리", want.insetBy(dx: -6, dy: -6).contains(c) && c.width > want.width - 12 && c.height > want.height - 12
                  && zip(a[Int(want.midX), Int(want.midY)], b[Int(want.midX), Int(want.midY)]).prefix(2).allSatisfy { abs($0 - $1) < 25 })
        } else { check("줄여 보이는 동안 모자이크", false) }

        // MARK: 자르기
        r = rig(); r.press(.crop)
        let opened = r.v.crop?.rect == rect
        r.drag(CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.minX + 50, y: rect.maxY - 40))
        r.draw("\(outDir)/edit-crop.png")
        r.drag(CGPoint(x: rect.maxX, y: 200), CGPoint(x: rect.maxX - 30, y: 200))
        r.key(kVK_Return)
        let k = Int(scale), cut = CGRect(x: 250, y: 150, width: 220, height: 160)
        check("모서리와 변을 끌고 Enter 하면 잘리고 아직 복사는 안 됨", opened && r.v.crop == nil && r.v.selection?.boundingBoxOfPath == cut && !r.closed && r.v.strokes.isEmpty)
        check("잘린 결과가 원본의 그 부분", r.result() == plain.crop(50 * k, 40 * k, 220 * k, 160 * k))
        r = rig(); r.key(kVK_ANSI_K); r.drag(CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: 260, y: 200)); r.key(kVK_Escape)
        check("ESC 는 자르기만 취소", r.v.crop == nil && !r.closed && r.v.selection?.boundingBoxOfPath == rect)
        r.key(kVK_ANSI_K); r.drag(CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: 260, y: 200)); r.press(.crop)
        let after = r.v.selection?.boundingBoxOfPath; r.key(kVK_ANSI_Z, .command)
        check("단추를 다시 누르면 적용, ⌘Z 로 되돌리기", after == CGRect(x: 260, y: 200, width: 240, height: 150) && r.v.selection?.boundingBoxOfPath == rect)
        r.key(kVK_ANSI_K); r.drag(CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: -500, y: -500)); r.drag(CGPoint(x: rect.midX, y: rect.midY), CGPoint(x: 5000, y: rect.midY))
        check("처음 캡처한 영역 밖으로는 넓히지도 옮기지도 못함", r.v.crop?.rect == rect)
        r.drag(CGPoint(x: rect.minX, y: rect.midY), CGPoint(x: rect.minX + 100, y: rect.midY)); r.drag(CGPoint(x: 400, y: rect.midY), CGPoint(x: 340, y: rect.midY))
        let moved = r.v.crop?.rect; r.key(kVK_Return)
        r.key(kVK_ANSI_K); r.drag(CGPoint(x: 240, y: rect.midY), CGPoint(x: -500, y: rect.midY)); r.drag(CGPoint(x: 440, y: rect.midY), CGPoint(x: 5000, y: rect.midY))
        check("줄인 틀은 안에서 옮길 수 있고, 다시 열면 처음 영역까지만 되넓어짐", moved == CGRect(x: 240, y: 150, width: 200, height: 200) && r.v.crop?.rect == rect)
        for (name, at) in [("안쪽", CGPoint(x: 400, y: 250)), ("바깥", CGPoint(x: 100, y: 80))] {
            r = rig(); r.press(.crop); r.drag(CGPoint(x: rect.minX, y: 250), CGPoint(x: rect.minX + 100, y: 250))
            r.click(CGPoint(x: rect.minX + 100, y: 250), 2)
            let stays = !r.closed && r.v.crop != nil
            r.click(at); let once = !r.closed; r.click(at, 2)
            let got = r.pb.data(forType: .png).flatMap { NSBitmapImageRep(data: $0)?.cgImage }.map(Bitmap.init)
            check("자르는 중 틀 \(name) 더블클릭: 잘라서 복사하고 닫힘, 틀을 끈 직후 클릭은 아님", stays && once && r.closed && got == plain.crop(100 * k, 0, 200 * k, 200 * k))
        }
        r = rig(CGPath(ellipseIn: rect, transform: nil), .ellipse); r.key(kVK_ANSI_K)
        r.drag(CGPoint(x: rect.maxX, y: rect.midY), CGPoint(x: rect.midX, y: rect.midY)); r.key(kVK_Return)
        r.key(kVK_ANSI_K); r.drag(CGPoint(x: rect.midX, y: 200), CGPoint(x: 5000, y: 200)); let wide = r.v.crop?.rect; r.key(kVK_Escape)
        let half = r.result()
        check("원은 둥근 모양을 지킨 채 잘리고, 다시 열면 원래 크기까지", half?.w == 150 * k && half?.h == 200 * k && half?[2, 2] == [255, 255, 255]
              && half?[150 * k - 4, 6 * k] != [255, 255, 255] && wide.map { abs($0.width - 300) < 0.01 } ?? false)
        r = rig(); r.key(kVK_ANSI_L); let t = r.v.selection!.boundingBoxOfPath
        r.key(kVK_ANSI_K); r.drag(CGPoint(x: t.midX, y: t.maxY), CGPoint(x: t.midX, y: t.maxY - 100)); r.key(kVK_ANSI_L)
        check("돌리고, 자르고, 또 돌리기", r.result() == plain.left.crop(0, 100 * k, 200 * k, 200 * k).left)

        // MARK: 버리기·완료
        r = rig(); r.press(.discard)
        check("쓰레기통: 복사도 기록도 없이 닫힘", r.closed && r.pb.data(forType: .png) == nil && r.history.items.isEmpty)
        let dir = URL(fileURLWithPath: outDir).appendingPathComponent("edit-save", isDirectory: true)
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func save(_ r: Rig, to folder: URL, _ go: () -> Void) -> URL? {
            var got: URL?, done = false
            r.oc.saveFolder = folder
            r.oc.onSaved = { got = $0; done = true }
            go()
            let end = Date().addingTimeInterval(5)
            while !done, Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
            if !done { print("FAIL 편집 저장이 끝나지 않음"); failures += 1 }
            return got
        }
        r = rig(); r.pb.setString("그대로", forType: .string)
        let file = save(r, to: dir) { r.press(.done) }
        let rep = file.flatMap { try? Data(contentsOf: $0) }.flatMap { NSBitmapImageRep(data: $0) }
        check("완료: PNG 로 저장하고 닫힘 (\(file?.lastPathComponent ?? "-"))", r.closed && file?.lastPathComponent.hasPrefix("CapturePie ") == true && file?.pathExtension == "png"
              && rep?.cgImage.map(Bitmap.init) == plain && rep.map { abs($0.size.width - rect.width) < 0.5 } ?? false)
        check("완료: 클립보드는 그대로, 최근 캡처에는 남음", r.pb.string(forType: .string) == "그대로" && r.history.items.count == 1)
        r = rig(); r.key(kVK_ANSI_K); r.drag(CGPoint(x: rect.minX, y: 250), CGPoint(x: rect.minX + 100, y: 250))
        let byKey = save(r, to: dir) { r.key(kVK_ANSI_S, .command) }
        check("⌘S: 자르던 틀까지 적용해 저장", byKey.flatMap { try? Data(contentsOf: $0) }.flatMap { NSBitmapImageRep(data: $0) }?.pixelsWide == 200 * k)
        let now = Date(timeIntervalSince1970: 1_000_000), a = try? CaptureFile.save(fake, pointScale: scale, in: dir, date: now), b = try? CaptureFile.save(fake, pointScale: scale, in: dir, date: now)
        check("같은 이름이면 덮어쓰지 않고 (2)", a != nil && b?.lastPathComponent.hasSuffix(" (2).png") == true && a != b)
        r = rig()
        let lost = save(r, to: dir.appendingPathComponent("없는 폴더")) { r.press(.done) }
        check("저장 못 하면 클립보드에라도 남김", lost == nil && r.pb.data(forType: .png) != nil)

        // MARK: 모습
        let layout = ToolbarLayout(toolCount: AnnotationTool.slots.count, showsPattern: true, colorCount: 4, showsWatermark: true, showsActions: true)
        check("다 붙은 막대 너비 \(Int(layout.width)) 가 작은 화면(1024)에도 들어감", layout.width <= 1000)
        let big = CGSize(width: 1280, height: 800)
        let look = Rig(fake, big, scale)
        look.v.preselect(CGPath(rect: CGRect(x: 300, y: 200, width: 640, height: 360), transform: nil), shape: .rectangle)
        look.key(kVK_ANSI_W); look.drag(CGPoint(x: 360, y: 260), CGPoint(x: 520, y: 360))
        look.draw("\(outDir)/edit-bar.png")
        look.press(.crop); look.drag(CGPoint(x: 300, y: 560), CGPoint(x: 440, y: 480)); look.draw("\(outDir)/edit-bar-crop.png"); look.key(kVK_Escape)
        look.press(.rotate); look.draw("\(outDir)/edit-bar-rotated.png")
        return failures
    }
}
