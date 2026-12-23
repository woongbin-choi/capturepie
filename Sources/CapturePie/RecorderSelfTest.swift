import AppKit
import AVFoundation

/// 녹화 창 검증: 자리 계산, 틀 끌기·크기 조절, 녹화 중 상태, 목록 읽기·복사. 화면은 실제로 녹화하지 않는다.
enum RecorderSelfTest {
    static func run(outDir: String) -> Int {
        var failures = 0
        func check(_ name: String, _ ok: Bool) {
            if !ok { failures += 1 }
            print("\(ok ? "PASS" : "FAIL") 녹화 창 \(name)")
        }
        func spin(_ seconds: TimeInterval, until done: () -> Bool) {
            let end = Date().addingTimeInterval(seconds)
            while !done(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        }

        // MARK: 계산
        let f = CGRect(x: 100, y: 100, width: 400, height: 300)
        check("오른쪽 아래 모서리를 끌면 왼쪽 위는 그대로",
              RecorderLayout.resize(f, edges: [.right, .bottom], by: CGSize(width: 50, height: -40)) == CGRect(x: 100, y: 60, width: 450, height: 340))
        check("최소 크기에서 멈추고 반대쪽이 밀리지 않음",
              RecorderLayout.resize(f, edges: [.left, .top], by: CGSize(width: 900, height: -900)) == CGRect(x: 380, y: 100, width: 120, height: 80))
        check("가장자리 판정", RecorderLayout.edges(at: CGPoint(x: 3, y: 3), in: f.size) == [.left, .bottom]
              && RecorderLayout.edges(at: CGPoint(x: 200, y: 298), in: f.size) == .top
              && RecorderLayout.edges(at: CGPoint(x: 200, y: 150), in: f.size).isEmpty)
        let screens = [CGRect(x: 0, y: 0, width: 1000, height: 800), CGRect(x: 1000, y: 0, width: 1000, height: 800)]
        check("많이 걸친 화면을 고름, 화면 밖이면 없음",
              RecorderLayout.screenIndex(for: CGRect(x: 900, y: 100, width: 400, height: 300), screens: screens) == 1
              && RecorderLayout.screenIndex(for: CGRect(x: 5000, y: 0, width: 100, height: 100), screens: screens) == nil)
        let below = RecorderLayout.controlFrame(glass: CGRect(x: 100, y: 300, width: 500, height: 300), height: 128, visible: screens[0])
        let full = RecorderLayout.controlFrame(glass: screens[0], height: 128, visible: screens[0])
        check("버튼 막대는 틀 바로 아래, 화면 전체를 덮으면 화면 안쪽",
              below == CGRect(x: 100, y: 172, width: 500, height: 128) && full == CGRect(x: 220, y: 0, width: 560, height: 128))
        let moved = RecorderLayout.initialFrame(saved: CGRect(x: 1200, y: 200, width: 500, height: 300), visible: screens[0], controlHeight: 128)
        check("지난번 자리가 다른 화면이면 같은 크기로 이 화면에",
              moved.size == CGSize(width: 500, height: 300) && screens[0].contains(moved)
              && RecorderLayout.initialFrame(saved: f, visible: screens[0], controlHeight: 128) == f)

        // MARK: 목록 (임시 폴더에 짧은 영상을 만들어 쓴다)
        let dir = URL(fileURLWithPath: outDir).appendingPathComponent("clips", isDirectory: true)
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let names = ["LassoCap A.mp4", "CapturePie B.mp4", "CapturePie C.mp4"]
        for (i, n) in names.enumerated() {
            let u = dir.appendingPathComponent(n)
            makeClip(u, color: [NSColor.systemBlue, .systemOrange, .systemPurple][i], seconds: i + 2)
            try? FileManager.default.setAttributes([.creationDate: Date(timeIntervalSince1970: 1_000_000 + Double(i) * 60)], ofItemAtPath: u.path)
        }
        for n in ["휴가.mp4", "CapturePie 메모.txt"] { try? Data("x".utf8).write(to: dir.appendingPathComponent(n)) }
        check("우리 녹화만 최근 것부터(예전 이름 LassoCap 도)", (try? RecordedClips.list(in: dir).map(\.lastPathComponent)) == names.reversed())

        let pb = NSPasteboard(name: NSPasteboard.Name("CapturePieRecorderTest"))
        defer { pb.releaseGlobally() }
        let rc = RecorderController(folder: dir, pasteboard: pb, defaults: nil)
        rc.list.showsToast = false
        guard let screen = NSScreen.screens.first else { print("FAIL 녹화 창 화면 없음"); return failures + 1 }
        let v = screen.visibleFrame
        let start = CGRect(x: v.minX + 80, y: v.minY + 240, width: 640, height: 320).integral
        rc.setGlassFrame(start)
        rc.list.reload()
        spin(5) { rc.list.thumbs.count == 3 && rc.list.thumbs.allSatisfy { $0.image != nil } }
        check("목록에 썸네일 3개", rc.list.thumbs.count == 3 && rc.list.thumbs.allSatisfy { $0.image != nil })

        func click(_ view: NSView, _ type: NSEvent.EventType, clicks: Int = 1) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil), modifierFlags: [],
                               timestamp: 0, windowNumber: view.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)!
        }
        if let t = rc.list.thumbs.first {
            t.mouseDown(with: click(t, .leftMouseDown)); t.mouseUp(with: click(t, .leftMouseUp))
            let got = pb.readObjects(forClasses: [NSURL.self]) as? [URL]
            check("썸네일 클릭하면 그 파일이 클립보드에", got?.first?.lastPathComponent == "CapturePie C.mp4")
        }
        save(rc, outDir, "recorder-idle.png")

        // MARK: 틀과 녹화 상태
        let region = rc.region()
        check("녹화 영역 = 틀 자리(화면 안 좌표)",
              region?.rect == start.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY) && region?.screen == screen)
        check("버튼 막대가 틀 바로 아래에 붙음", abs(rc.control.frame.maxY - start.minY) < 1)
        let xb = rc.glassView.closeButton
        let corner = RecorderLayout.edges(at: CGPoint(x: xb.frame.maxX - 1, y: xb.frame.maxY - 1), in: rc.glassView.bounds.size)
        check("틀 오른쪽 위 닫기 버튼이 클릭을 받고 크기 조절 자리는 비켜남",
              rc.glassView.hitTest(CGPoint(x: xb.frame.midX, y: xb.frame.midY)) === xb && corner.isEmpty
              && xb.frame.maxX > rc.glassView.bounds.maxX - 20 && xb.frame.maxY > rc.glassView.bounds.maxY - 20)
        var pressed = 0
        rc.onRecordButton = { pressed += 1 }
        rc.bar.recordButton.performClick(nil)
        check("빨간 버튼이 녹화를 부름", pressed == 1)
        rc.setRecording(true)
        rc.setClock("0:07")
        let locked = rc.glass.ignoresMouseEvents && rc.list.isHidden && rc.bar.closeButton.isHidden && xb.isHidden
            && rc.control.frame.height == RecorderController.barHeight && abs(rc.control.frame.maxY - start.minY) < 1
        check("녹화 중: 틀은 마우스 통과, 목록·닫기 숨김", locked)
        save(rc, outDir, "recorder-recording.png")
        rc.setRecording(false)
        check("멈추면 원래대로", !xb.isHidden && !rc.glass.ignoresMouseEvents && !rc.list.isHidden && rc.glass.frame == start)
        rc.list.onDragging?(true)
        let through = rc.glass.ignoresMouseEvents && rc.glass.alphaValue == 0
        rc.list.onDragging?(false)
        check("목록에서 끄는 동안만 틀이 비켜남", through && !rc.glass.ignoresMouseEvents && rc.glass.alphaValue == 1)

        rc.glass.orderFrontRegardless(); rc.control.orderFrontRegardless()
        let shown = rc.isVisible
        xb.performClick(nil)
        check("닫기 버튼을 누르면 녹화 창이 닫힘", shown && !rc.glass.isVisible && !rc.control.isVisible)
        rc.setGlassFrame(CGRect(origin: start.origin, size: RecorderLayout.minGlass))
        save(rc, outDir, "recorder-min.png")

        // 틀을 화면 가득 키우면 버튼 막대가 틀과 겹친다
        rc.setGlassFrame(v)
        let bar = rc.control.frame
        check("틀이 커서 겹쳐도 버튼이 틀보다 위, 화면 안, 크기 표시는 안 가림",
              rc.control.level.rawValue > rc.glass.level.rawValue && v.contains(bar) && bar.maxX < v.maxX - 120)
        save(rc, outDir, "recorder-full.png")
        rc.setRecording(true)
        check("겹친 채 녹화 중에도 멈춤 버튼이 화면 안", v.contains(rc.control.frame)
              && rc.control.level.rawValue > rc.glass.level.rawValue)
        rc.setRecording(false)
        rc.list.apply(.failure(CocoaError(.fileReadNoPermission)))
        check("폴더를 못 읽으면 목록이 비고 죽지 않음", rc.list.thumbs.isEmpty)
        return failures
    }

    /// 창 두 개를 회색 바탕에 겹쳐 그려 눈으로 확인할 그림을 남긴다
    private static func save(_ rc: RecorderController, _ dir: String, _ name: String) {
        let all = rc.glass.frame.union(rc.control.frame).insetBy(dx: -20, dy: -20)
        let img = NSImage(size: all.size)
        img.lockFocus()
        NSColor(white: 0.85, alpha: 1).setFill()
        CGRect(origin: .zero, size: all.size).fill()
        for w in [rc.glass, rc.control] {
            guard let v = w.contentView else { continue }
            v.layoutSubtreeIfNeeded()
            guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { continue }
            v.cacheDisplay(in: v.bounds, to: rep)
            rep.draw(in: w.frame.offsetBy(dx: -all.minX, dy: -all.minY), from: .zero, operation: .sourceOver, fraction: 1,
                     respectFlipped: false, hints: nil)
        }
        img.unlockFocus()
        if let t = img.tiffRepresentation, let png = NSBitmapImageRep(data: t)?.representation(using: .png, properties: [:]) {
            try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name))
        }
    }

    /// 단색 MP4
    private static func makeClip(_ url: URL, color: NSColor, seconds: Int) {
        guard let w = try? AVAssetWriter(outputURL: url, fileType: .mp4) else { return }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 320, AVVideoHeightKey: 200])
        let ad = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        w.add(input)
        w.startWriting()
        w.startSession(atSourceTime: .zero)
        var pb: CVPixelBuffer?
        CVPixelBufferCreate(nil, 320, 200, kCVPixelFormatType_32BGRA, nil, &pb)
        if let pb {
            CVPixelBufferLockBaseAddress(pb, [])
            let ctx = CGContext(data: CVPixelBufferGetBaseAddress(pb), width: 320, height: 200, bitsPerComponent: 8,
                                bytesPerRow: CVPixelBufferGetBytesPerRow(pb), space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            ctx?.setFillColor(color.cgColor)
            ctx?.fill(CGRect(x: 0, y: 0, width: 320, height: 200))
            CVPixelBufferUnlockBaseAddress(pb, [])
            ad.append(pb, withPresentationTime: .zero)
        }
        input.markAsFinished()
        w.endSession(atSourceTime: CMTime(value: CMTimeValue(seconds), timescale: 1))
        let sem = DispatchSemaphore(value: 0)
        w.finishWriting { sem.signal() }
        sem.wait()
    }
}
