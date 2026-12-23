import AppKit
import Carbon.HIToolbox

/// 워터마크 설정을 처음 값에서 시험하고, 끝나면 되돌린다.
struct WatermarkBackup {
    private static let names = ["auto", "kind", "text", "logo", "spot", "size", "opacity", "gap", "color"].map { "watermark." + $0 }
    private let saved: [(String, Any?)]

    init() {
        saved = Self.names.map { ($0, UserDefaults.standard.object(forKey: $0)) }
        Self.names.forEach(UserDefaults.standard.removeObject)
    }

    func restore() { saved.forEach { UserDefaults.standard.set($0.1, forKey: $0.0) } }
}

enum WatermarkSelfTest {
    private static func pixels(_ img: CGImage) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: img.width * img.height * 4)
        out.withUnsafeMutableBytes { p in
            let ctx = CGContext(data: p.baseAddress, width: img.width, height: img.height, bitsPerComponent: 8, bytesPerRow: img.width * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            ctx?.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
        }
        return out
    }

    /// 두 그림이 다른 자리(픽셀, 좌하단 원점). 같으면 nil.
    private static func changed(_ a: CGImage, _ b: CGImage) -> CGRect? {
        guard a.width == b.width, a.height == b.height else { return .infinite }
        let p = pixels(a), q = pixels(b), w = a.width, h = a.height
        var minX = w, maxX = -1, minY = h, maxY = -1
        for y in 0..<h { for x in 0..<w {
            let i = (y * w + x) * 4
            if (0..<4).contains(where: { abs(Int(p[i + $0]) - Int(q[i + $0])) > 3 }) {
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, h - 1 - y); maxY = max(maxY, h - 1 - y)
            }
        } }
        return maxX < 0 ? nil : CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
    }

    private static func save(_ img: CGImage?, _ path: String) {
        guard let img else { return }
        try? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }

    private static func logoFile(_ outDir: String) -> URL {
        let img = StylePreview.render(CGSize(width: 600, height: 300)) { ctx in
            ctx.setFillColor(red: 1, green: 0.3, blue: 0.1, alpha: 1)
            ctx.fillEllipse(in: CGRect(x: 0, y: 0, width: 600, height: 300))
        }
        let url = URL(fileURLWithPath: "\(outDir)/watermark-logo.png")
        save(img, url.path)
        return url
    }

    static func run(screen: CGImage, size: CGSize, scale: CGFloat, outDir: String) -> Int {
        var failures = 0
        func check(_ name: String, _ ok: Bool) {
            if !ok { failures += 1 }
            print("\(ok ? "PASS" : "FAIL") 워터마크 \(name)")
        }
        let backup = WatermarkBackup(), s = Settings.shared
        defer { backup.restore() }

        // MARK: 설정값
        let first = s.watermark
        check("처음엔 꺼져 있고, 켜도 글자가 비면 안 들어감", !first.auto && !first.active && {
            var w = first; w.auto = true; w.text = "  "
            return !w.active && w.stamped(screen, scale: scale) === screen
        }())
        var w = Watermark()
        (w.auto, w.text, w.spot, w.size, w.opacity, w.gap, w.colorHex) = (true, "© CapturePie", .tile, 20, 0.5, 80, "FF2626")
        s.watermark = w
        let back = s.watermark
        check("고른 값이 저장됨", back.active && back.text == w.text && back.spot == .tile && back.size == 20 && back.opacity == 0.5 && back.gap == 80 && back.colorHex == "FF2626")
        let when = Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 3, day: 7, hour: 9, minute: 5))!
        check("날짜와 시각 자리가 채워짐", { var t = w; t.text = "초안 {날짜} {시각}"; return t.filled(at: when) == "초안 2026-03-07 09:05" }())

        // MARK: 자리
        let rect = CGPath(rect: CGRect(x: 100, y: 100, width: 400, height: 300), transform: nil)
        func render(_ clip: CGPath, _ mark: Watermark?, white: Bool = true) -> CGImage? {
            Cropper.render(screenImage: screen, screenSize: size, clip: clip, strokes: [], fillWhite: white, watermark: mark)
        }
        guard let plain = render(rect, nil) else { return failures + 1 }
        let center = CGPoint(x: plain.width / 2, y: plain.height / 2)
        var spots = true
        for spot in Watermark.Spot.allCases {
            w.spot = spot
            guard let img = render(rect, w), let d = changed(plain, img) else { spots = false; continue }
            save(img, "\(outDir)/watermark-\(spot.rawValue).png")
            let left = d.maxX < center.x, right = d.minX > center.x, low = d.maxY < center.y, high = d.minY > center.y
            switch spot {
            case .topLeft: spots = spots && left && high
            case .topRight: spots = spots && right && high
            case .bottomLeft: spots = spots && left && low
            case .bottomRight: spots = spots && right && low
            case .center: spots = spots && abs(d.midX - center.x) < 6 && abs(d.midY - center.y) < 10
            case .tile: spots = spots && d.width > CGFloat(plain.width) * 0.95 && d.height > CGFloat(plain.height) * 0.95
            }
        }
        check("여섯 자리에 맞게 놓임", spots)
        w.spot = .bottomRight
        w.colorHex = "FFFFFF"
        let oval = CGPath(ellipseIn: CGRect(x: 100, y: 100, width: 400, height: 300), transform: nil)
        let markSize = CGSize(width: 110, height: 28), r = w.frame(for: markSize, in: CGRect(x: 100, y: 100, width: 400, height: 300), shape: oval)
        let corners = [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.maxX, y: r.maxY)]
        check("원으로 잘라도 잘리지 않게 안쪽으로 들어옴", r.width == markSize.width && r.midX > 300 && r.midY < 250 && corners.allSatisfy { oval.contains($0) })
        save(render(oval, w, white: false), "\(outDir)/watermark-ellipse.png")
        let tiny = w.frame(for: markSize, in: CGRect(x: 0, y: 0, width: 60, height: 30), shape: nil)
        check("작은 캡처에서는 줄어듦", tiny.width < 60 && tiny.height < 30 && CGRect(x: 0, y: 0, width: 60, height: 30).contains(tiny))
        check("흰 글자가 흰 화면에서도 보임", {
            guard let blank = StylePreview.render(CGSize(width: 200, height: 100), { $0.setFillColor(gray: 1, alpha: 1); $0.fill(CGRect(x: 0, y: 0, width: 200, height: 100)) }) else { return false }
            return changed(blank, w.stamped(blank, scale: 2)) != nil
        }())

        // MARK: 로고
        s.watermarkLogo = Watermark.logoData(from: logoFile(outDir))
        var l = s.watermark
        (l.kind, l.spot, l.opacity) = (.logo, .topLeft, 1)
        check("로고는 800px 이하로 줄여 저장하고 비율을 지킴", l.logo?.width == 800 && l.logo?.height == 400 && l.active)
        let logoShot = render(rect, l)
        save(logoShot, "\(outDir)/watermark-with-logo.png")
        check("로고가 들어감", { logoShot.flatMap { changed(plain, $0) }.map { abs($0.width / $0.height - 2) < 0.1 && $0.maxX < center.x } ?? false }())
        let junk = URL(fileURLWithPath: "\(outDir)/watermark-junk.png")
        try? Data("그림 아님".utf8).write(to: junk)
        check("그림이 아닌 파일은 받지 않음", Watermark.logoData(from: junk) == nil)

        // MARK: 긴 그림
        let p3 = CGContext(data: nil, width: 1600, height: 20_000, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.displayP3)!,
                           bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        p3.setFillColor(CGColor(colorSpace: CGColorSpace(name: CGColorSpace.displayP3)!, components: [1, 0, 0, 1])!)
        p3.fill(CGRect(x: 0, y: 0, width: 1600, height: 20_000))
        let long = p3.makeImage()!
        w.spot = .tile
        let begin = Date(), stamped = w.stamped(long, scale: 2), took = Date().timeIntervalSince(begin)
        check("긴 스크롤 그림도 크기와 색공간 그대로 (\(Int(took * 1000))ms)", stamped !== long && stamped.width == 1600 && stamped.height == 20_000
              && stamped.colorSpace?.name == CGColorSpace.displayP3 && took < 3)

        // MARK: 캡처 화면
        (w.spot, w.opacity) = (.bottomRight, 0.6)
        s.watermark = w
        func overlay(_ body: (OverlayView, NSWindow, (UInt16) -> Void) -> Void) -> CGImage? {
            let pb = NSPasteboard(name: NSPasteboard.Name("CapturePieWatermarkTest"))
            pb.clearContents()
            defer { pb.releaseGlobally() }
            let win = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: true)
            let v = OverlayView(frame: NSRect(origin: .zero, size: size), image: screen, scale: scale, shape: .rectangle)
            win.contentView = v
            let oc = OverlayController(shots: [], shape: .rectangle, previousApp: nil)
            (oc.pasteboard, oc.showsToast, oc.history) = (pb, false, nil)
            oc.attachForTesting(v)
            body(v, win) { code in
                v.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: win.windowNumber, context: nil,
                                                 characters: "ㅕ", charactersIgnoringModifiers: "ㅕ", isARepeat: false, keyCode: code)!)
            }
            return pb.data(forType: .png).flatMap { NSBitmapImageRep(data: $0)?.cgImage }
        }
        func draw(_ v: OverlayView, _ name: String? = nil) {
            guard let bmp = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
            v.cacheDisplay(in: v.bounds, to: bmp)
            if let name { try? bmp.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(outDir)/\(name)")) }
        }
        func click(_ v: OverlayView, _ win: NSWindow, _ p: CGPoint) {
            for t in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let e = NSEvent.mouseEvent(with: t, location: p, modifierFlags: [], timestamp: 0, windowNumber: win.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
                t == .leftMouseDown ? v.mouseDown(with: e) : v.mouseUp(with: e)
            }
        }
        let u = UInt16(kVK_ANSI_U), enter = UInt16(kVK_Return), one = UInt16(kVK_ANSI_1)
        let auto = overlay { v, _, key in v.preselect(rect, shape: .rectangle); draw(v, "watermark-overlay-on.png"); key(enter) }
        check("켜 두면 Enter 복사에 저절로 들어감", auto.flatMap { changed(plain, $0) }.map { $0.minX > center.x && $0.maxY < center.y } ?? false)
        let off = overlay { v, _, key in v.preselect(rect, shape: .rectangle); key(u); draw(v, "watermark-overlay-off.png"); key(enter) }
        check("U(한글 상태) 를 누르면 그 장에만 빠짐", off.map { changed(plain, $0) == nil } ?? false && s.watermark.active)
        var clicked = false
        let byMouse = overlay { v, win, key in
            v.preselect(rect, shape: .rectangle); draw(v)
            guard let r = v.watermarkRect else { return }
            click(v, win, CGPoint(x: r.midX, y: r.midY)); let once = v.watermarkOn
            click(v, win, CGPoint(x: r.midX, y: r.midY)); clicked = !once && v.watermarkOn && v.strokes.isEmpty
            click(v, win, CGPoint(x: r.midX, y: r.midY)); key(enter)
        }
        check("막대 단추로 빼고 다시 넣기", clicked && byMouse.map { changed(plain, $0) == nil } ?? false)
        let full = overlay { _, _, key in key(one) }, fullOff = overlay { _, _, key in key(u); key(one) }
        check("전체 화면 복사에도 들어가고, 먼저 U 를 누르면 빠짐", full.map { changed(screen, $0) != nil } ?? false && fullOff.map { changed(screen, $0) == nil } ?? false)
        s.watermark.auto = false
        var hidden = false
        let none = overlay { v, _, key in v.preselect(rect, shape: .rectangle); draw(v); hidden = v.watermarkRect == nil; key(u); key(enter) }
        check("꺼 두면 단추도 없고 U 를 눌러도 안 들어감", hidden && none.map { changed(plain, $0) == nil } ?? false)
        check("단추가 붙어도 막대가 설정 카드 안",
              ToolbarLayout(toolCount: AnnotationTool.slots.count, showsPattern: true, colorCount: 4, showsWatermark: true).width <= 708)

        // MARK: 스크롤 캡처 막대
        let bar = ScrollBarView(frame: CGRect(x: 0, y: 0, width: 500, height: 44))
        let before = bar.watermarkOn
        bar.offerWatermark(true)
        bar.layoutSubtreeIfNeeded()
        let offered = bar.watermarkOn && bar.bounds.contains(bar.watermarkBox.frame)
        if let bmp = bar.bitmapImageRepForCachingDisplay(in: bar.bounds) {
            bar.cacheDisplay(in: bar.bounds, to: bmp)
            try? bmp.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(outDir)/watermark-scroll-bar.png"))
        }
        bar.watermarkBox.performClick(nil)
        check("스크롤 캡처 막대에서 이번만 빼기", !before && offered && !bar.watermarkOn)
        return failures
    }

    /// 설정 창의 워터마크 칸. SettingsSelfTest 가 띄운 창에서 돌린다.
    @MainActor
    static func settings(_ m: SettingsModel, click: (CGFloat, CGFloat) -> Void, sideY: CGFloat, shot: (String) -> Void, selectAll: () -> Int) -> Int {
        var failures = 0
        func check(_ name: String, _ ok: Bool) {
            if !ok { failures += 1 }
            print("\(ok ? "PASS" : "FAIL") 설정 \(name)")
        }
        let backup = WatermarkBackup()
        defer { backup.restore(); m.styleTool = .box }
        m.styleTool = .box
        click(100, sideY)
        check("옆 목록에서 워터마크를 누르면 열림", m.styleWatermark)
        shot("settings-watermark-empty.png")
        m.bind(\.watermark.auto).wrappedValue = true
        shot("settings-watermark-need.png")
        m.bind(\.watermark.text).wrappedValue = "© 홍길동 {날짜}"
        shot("settings-watermark-text.png")
        check("켜고 글자를 적으면 막대에 단추가 생김", m.toolbarLayout.showsWatermark && Settings.shared.watermark.active)
        click(600, 340)
        check("글자 칸을 누르고 ⌘A 하면 모두 골라짐(메뉴 없는 앱)", selectAll() == "© 홍길동 {날짜}".utf16.count)
        m.bind(\.watermark.spot).wrappedValue = .tile
        shot("settings-watermark-tile.png")
        m.setLogo(from: logoFile(NSTemporaryDirectory()))
        m.bind(\.watermark.kind).wrappedValue = .logo
        shot("settings-watermark-logo.png")
        check("로고를 고르면 저장됨", !m.logoRefused && Settings.shared.watermark.logo != nil)
        m.styleTool = .pen
        check("도구를 누르면 워터마크 칸이 닫힘", !m.styleWatermark)
        return failures
    }
}
