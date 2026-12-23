import AppKit

/// `CapturePie --selftest-scroll <폴더>` : 긴 문서를 담은 창을 실제 화면에 띄우고 조금씩 굴리면서
/// ScreenCaptureKit 으로 찍어 이은 결과가 문서와 같은지 본다. 화면 기록 권한이 있어야 한다.
enum ScrollLiveSelfTest {
    /// 그림을 화소 그대로(배율만큼 줄인 point 크기로) 그리는 뒤집힌 뷰
    final class DocView: NSView {
        let image: CGImage
        let scale: CGFloat
        init(image: CGImage, scale: CGFloat) {
            self.image = image
            self.scale = scale
            super.init(frame: CGRect(x: 0, y: 0, width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale))
        }
        required init?(coder: NSCoder) { fatalError() }
        override var isFlipped: Bool { true }
        override func draw(_ dirtyRect: NSRect) {
            guard let ctx = NSGraphicsContext.current?.cgContext else { return }
            ctx.interpolationQuality = .none
            ctx.saveGState()
            ctx.translateBy(x: 0, y: bounds.height)
            ctx.scaleBy(x: 1, y: -1)
            ctx.draw(image, in: bounds)
            ctx.restoreGState()
        }
    }

    @MainActor
    static func run(dir: String) async -> Int32 {
        _ = NSApplication.shared
        var failures: Int32 = 0
        func report(_ ok: Bool, _ name: String) {
            if !ok { failures += 1 }
            print("\(ok ? "PASS" : "FAIL") 실제 스크롤 \(name)")
        }
        guard let screen = NSScreen.main else { print("FAIL 실제 스크롤 화면 없음"); return 1 }
        let scale = screen.backingScaleFactor
        let viewPt = CGSize(width: 500, height: 420)
        let docPx = (w: Int(viewPt.width * scale), h: Int(2400 * scale))
        guard let doc = ScrollSelfTest.makeDoc(width: docPx.w, height: docPx.h, seed: 21),
              let docImage = ScrollStitcher.image(doc.pixels, width: docPx.w, height: docPx.h) else {
            print("FAIL 실제 스크롤 문서 만들기"); return 1
        }
        let v = screen.visibleFrame
        let frame = CGRect(x: v.midX - viewPt.width / 2, y: v.midY - viewPt.height / 2, width: viewPt.width, height: viewPt.height).integral
        let win = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        win.setFrame(frame, display: false)   // screen: 을 주면 좌표가 그 화면 기준이 되어 보조 모니터에서 어긋난다
        win.level = .screenSaver
        win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        win.isReleasedWhenClosed = false
        let scroll = NSScrollView(frame: CGRect(origin: .zero, size: viewPt))
        scroll.hasVerticalScroller = false
        scroll.drawsBackground = true
        scroll.backgroundColor = .white
        scroll.documentView = DocView(image: docImage, scale: scale)
        win.contentView = scroll
        win.orderFrontRegardless()
        try? await Task.sleep(nanoseconds: 400_000_000)

        let grabber = ScrollGrabber()
        var outcomes: [ScrollStitcher.Outcome] = []
        grabber.onProgress = { outcomes.append($0.outcome) }
        let local = frame.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY)
        do {
            try await grabber.start(displayID: screen.displayID, rect: local, screenSize: screen.frame.size, scale: scale,
                                    maxPoints: 20_000, excludeSelf: false)
        } catch {
            win.close()
            print("FAIL 실제 스크롤 시작: \(error.localizedDescription)")
            return 1
        }
        try? await Task.sleep(nanoseconds: 300_000_000)
        // 한 번에 120pt 씩, 중간에 한 번 위로 되돌린다
        let maxY = 2400 - viewPt.height
        var y: CGFloat = 0
        var path: [CGFloat] = []
        while y < 1500 { y += 120; path.append(y) }
        path += [1300, 1200, 1400, 1600, 1750]
        for p in path {
            scroll.contentView.scroll(to: CGPoint(x: 0, y: min(p, maxY)))
            scroll.reflectScrolledClipView(scroll.contentView)
            try? await Task.sleep(nanoseconds: 180_000_000)
        }
        try? await Task.sleep(nanoseconds: 300_000_000)
        let (img, gaps) = await grabber.finish()
        win.close()

        let last = min(1750, maxY)
        let wantH = Int((viewPt.height + last) * scale)
        report(img != nil && gaps == 0, "결과 만들어짐, 끊기지 않음")
        report(!outcomes.contains(.lost), "놓친 장 없음 (\(outcomes.count)번 처리)")
        guard let img, let f = ScrollFrame(image: img) else { return failures + 1 }
        report(f.width == docPx.w && abs(f.height - wantH) <= 2, "크기 \(f.width)×\(f.height) (기대 \(docPx.w)×\(wantH))")
        // 문서와 화소 비교(화면 색 변환으로 조금 다를 수 있어 여유를 둔다)
        let rows = min(f.height, wantH, docPx.h)
        var bad = 0
        for i in stride(from: 0, to: rows * docPx.w * 4, by: 4) {
            for c in 0..<3 where abs(Int(f.pixels[i + c]) - Int(doc.pixels[i + c])) > 8 { bad += 1; break }
        }
        report(bad * 100 <= rows * docPx.w, "문서와 같음 (다른 화소 \(bad) / \(rows * docPx.w))")
        if let png = NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:]) {
            try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("scroll-live.png"))
        }
        // 눈으로 확인용: 막대(세 상태)와 미리보기
        func snap(_ view: NSView, _ name: String) {
            view.layoutSubtreeIfNeeded()
            guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
            view.cacheDisplay(in: view.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name))
        }
        let bar = ScrollBarView(frame: CGRect(x: 0, y: 0, width: 500, height: 44))
        bar.wantsLayer = true
        bar.layer?.backgroundColor = NSColor(white: 0.07, alpha: 1).cgColor
        bar.state = .framing(hotkey: "⌥9"); snap(bar, "scroll-bar-1.png")
        bar.state = .capturing(points: 2170, gaps: 0, lost: false); snap(bar, "scroll-bar-2.png")
        bar.state = .capturing(points: 2170, gaps: 1, lost: true); snap(bar, "scroll-bar-3.png")
        let st = ScrollStitcher(width: f.width, height: f.height, maxHeight: 100_000, thumbWidth: 100)
        _ = st.add(f)
        let pv = ScrollPreviewView(frame: CGRect(x: 0, y: 0, width: 112, height: 420))
        pv.image = st.thumbnail()
        snap(pv, "scroll-preview.png")
        return failures
    }
}
