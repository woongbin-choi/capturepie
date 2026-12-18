import AppKit

/// 스크롤 잇기 검증: 가짜 긴 문서를 '화면' 크기로 잘라 굴린 것처럼 넣고, 이어진 결과가 원본과 같은지 본다.
enum ScrollSelfTest {
    static func run(outDir: String) -> Int {
        var failures = 0
        func check(_ name: String, _ ok: Bool, _ note: String = "") {
            if !ok { failures += 1 }
            print("\(ok ? "PASS" : "FAIL") 스크롤 \(name)\(note.isEmpty ? "" : " (\(note))")")
        }
        let W = 600, docH = 5200
        guard let doc = makeDoc(width: W, height: docH, seed: 7) else { print("FAIL 스크롤 문서 만들기"); return 1 }
        let header = solid(width: W, height: 60, bgra: (40, 30, 200)) // 빨간 머리글
        let footer = solid(width: W, height: 40, bgra: (90, 90, 90))
        let view = 600                                                 // 문서가 보이는 높이
        let H = header.count / (W * 4) + view + footer.count / (W * 4) // 700

        func frame(at p: Int, header h: [UInt8]? = nil, jitter: Int = 0, seed: UInt64 = 1) -> ScrollFrame {
            var px = [UInt8]()
            px.reserveCapacity(W * H * 4)
            px += h ?? header
            px += doc.pixels[(p * W * 4)..<((p + view) * W * 4)]
            px += footer
            if jitter > 0 {
                var g = Rng(seed)
                for i in stride(from: 0, to: px.count, by: 4) where g.next() % 3 == 0 {
                    for c in 0..<3 { px[i + c] = UInt8(clamping: Int(px[i + c]) + Int(g.next() % UInt64(2 * jitter + 1)) - jitter) }
                }
            }
            return ScrollFrame(width: W, height: H, pixels: px)
        }
        func expected(to last: Int) -> [UInt8] {
            header + Array(doc.pixels[0..<((last + view) * W * 4)]) + footer
        }
        func same(_ img: CGImage?, _ want: [UInt8], tolerance: Int = 0) -> (Bool, String) {
            guard let img, let f = ScrollFrame(image: img) else { return (false, "결과 없음") }
            let wantH = want.count / (W * 4)
            guard f.width == W, f.height == wantH else { return (false, "높이 \(f.height), 기대 \(wantH)") }
            var bad = 0
            for i in stride(from: 0, to: want.count, by: 4) {
                for c in 0..<3 where abs(Int(f.pixels[i + c]) - Int(want[i + c])) > tolerance { bad += 1; break }
            }
            return (bad * 1000 <= wantH * W, "다른 화소 \(bad)")
        }
        func save(_ img: CGImage?, _ name: String) {
            guard let img, let png = NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:]) else { return }
            try? png.write(to: URL(fileURLWithPath: "\(outDir)/scroll-\(name).png"))
        }

        // 1) 고르게 아래로: 고정 머리글·바닥글은 한 번씩만
        do {
            let s = ScrollStitcher(width: W, height: H, maxHeight: 100_000)
            var p = 0, outs: [ScrollStitcher.Outcome] = []
            outs.append(s.add(frame(at: 0)))
            while p < docH - view { p = min(docH - view, p + 137); outs.append(s.add(frame(at: p))) }
            let img = s.finish()
            let (ok, note) = same(img, expected(to: p))
            check("고르게 아래로 굴리면 원본과 같음", ok, note)
            check("고정 머리글·바닥글을 찾음", s.lastBands.top >= 60 && s.lastBands.bottom >= 40, "\(s.lastBands)")
            check("놓친 장 없음", !outs.contains(.lost))
            save(img, "even")
        }

        // 2) 들쭉날쭉: 제자리·조금·많이·위로 되돌리기·다시 내려가기
        do {
            let s = ScrollStitcher(width: W, height: H, maxHeight: 100_000)
            let steps = [0, 0, 3, 1, 250, 480, -200, -100, 0, 90, 400, 17, -450, 300, 300, 300, 200, 470, 5, 333]
            var p = 0, maxP = 0, lost = 0
            _ = s.add(frame(at: 0))
            for d in steps {
                p = max(0, min(docH - view, p + d)); maxP = max(maxP, p)
                if s.add(frame(at: p)) == .lost { lost += 1 }
            }
            // 위로 되돌린 상태로 끝나면 마지막 장 아래는 이미 들어가 있다
            let (ok, note) = same(s.finish(), expected(to: maxP))
            check("제자리·위로 되돌리기가 섞여도 원본과 같음", ok && lost == 0, "\(note), 놓침 \(lost)")
        }

        // 3) 너무 빨리 굴리면 그 장은 버리고, 조금 되돌리면 다시 이어짐
        do {
            let s = ScrollStitcher(width: W, height: H, maxHeight: 100_000)
            _ = s.add(frame(at: 0))
            _ = s.add(frame(at: 300))
            let jump = s.add(frame(at: 1200))   // 겹친 곳 없음
            let back = s.add(frame(at: 700))    // 300 과 겹침
            _ = s.add(frame(at: 1000))
            let (ok, note) = same(s.finish(), expected(to: 1000))
            check("겹친 곳 없이 건너뛰면 놓침으로 알림", jump == .lost)
            check("되돌려 겹치게 하면 다시 이어지고 결과가 맞음", back != .lost && ok, note)
        }

        // 3-1) 직전 장과 안 겹칠 만큼 위로 되돌아가도, 이어진 결과와 맞춰 다시 붙고 이어서 내려감
        do {
            let s = ScrollStitcher(width: W, height: H, maxHeight: 100_000)
            for p in [0, 300, 600, 900] { _ = s.add(frame(at: p)) }
            let back = s.add(frame(at: 200))   // 직전 장(900~1500)과 겹치지 않음
            var lost = 0
            for p in [500, 800, 1100, 1400, 1700, 2000] where s.add(frame(at: p)) == .lost { lost += 1 }
            let (ok, note) = same(s.finish(), expected(to: 2000))
            check("직전 장과 안 겹쳐도 이어진 결과와 맞춰 다시 붙음", back != .lost && lost == 0 && ok && !s.isLost,
                  "\(back), \(note), 놓침 \(lost)")
        }

        // 3-2) 놓친 채 끝내면 끊김으로 알리고, 그 전까지는 맞게 남음
        do {
            let s = ScrollStitcher(width: W, height: H, maxHeight: 100_000)
            _ = s.add(frame(at: 0)); _ = s.add(frame(at: 300))
            let o1 = s.add(frame(at: 1500)), o2 = s.add(frame(at: 1800))
            let ended = s.isLost
            let (ok, note) = same(s.finish(), expected(to: 300))
            check("놓친 채 끝내면 끊김으로 표시, 앞부분은 맞음", o1 == .lost && o2 == .lost && ended && s.lostCount == 1 && ok, note)
            let r = ScrollStitcher(width: W, height: H, maxHeight: 100_000)
            _ = r.add(frame(at: 0)); _ = r.add(frame(at: 300)); _ = r.add(frame(at: 1500)); _ = r.add(frame(at: 600))
            check("놓쳤다가 다시 이어지면 끊김 아님", !r.isLost && r.lostCount == 1)
        }

        // 3-3) 화면에 떠 있는 것(고양이 스티커 같은 것)은 걷어내고 뒤 내용으로 채움
        do {
            // 장 안 자리(화면 기준)에 늘 같은 그림을 덮는다
            func stamp(_ fr: ScrollFrame, rect: (x: Int, y: Int, w: Int, h: Int)) -> ScrollFrame {
                var px = fr.pixels
                for r in rect.y..<(rect.y + rect.h) {
                    for x in rect.x..<(rect.x + rect.w) {
                        let i = (r * W + x) * 4
                        let ring = ((x - rect.x) / 6 + (r - rect.y) / 6) % 2 == 0
                        px[i] = ring ? 40 : 230; px[i + 1] = ring ? 160 : 90; px[i + 2] = 250; px[i + 3] = 255
                    }
                }
                return ScrollFrame(width: W, height: H, pixels: px)
            }
            // 가운데 오른쪽에 하나
            let mid = (x: 470, y: 300, w: 100, h: 110)
            let s = ScrollStitcher(width: W, height: H, maxHeight: 100_000)
            var p = 0
            _ = s.add(stamp(frame(at: 0), rect: mid))
            while p < 2000 { p += 137; _ = s.add(stamp(frame(at: p), rect: mid)) }
            let midImg = s.finish()
            let (ok, note) = same(midImg, expected(to: p))
            check("가운데 떠 있는 그림은 결과에서 걷어냄", ok && note == "다른 화소 0" && s.floatingPixels > 0, "\(note), 찾은 화소 \(s.floatingPixels)")
            save(midImg, "floating-mid")

            // 아래쪽(새 줄이 붙는 자리)에 걸친 것: 마지막 장 자리만 남고 나머지는 걷어냄
            let low = (x: 460, y: 560, w: 110, h: 70)
            let t = ScrollStitcher(width: W, height: H, maxHeight: 100_000)
            p = 0
            _ = t.add(stamp(frame(at: 0), rect: low))
            while p < 2000 { p += 137; _ = t.add(stamp(frame(at: p), rect: low)) }
            let want = expected(to: p)
            let keep = (60 + p + (low.y - 60) - 4) * W * 4      // 마지막 장에서 그림이 덮은 줄 위까지
            if let img = t.finish(), let f = ScrollFrame(image: img), f.pixels.count == want.count {
                var bad = 0
                for i in stride(from: 0, to: keep, by: 4) where f.pixels[i] != want[i] || f.pixels[i + 1] != want[i + 1] || f.pixels[i + 2] != want[i + 2] { bad += 1 }
                check("아래쪽에 떠 있는 그림도 마지막 장 자리 말고는 걷어냄", bad == 0, "다른 화소 \(bad)")
                save(img, "floating-low")
            } else {
                check("아래쪽에 떠 있는 그림도 마지막 장 자리 말고는 걷어냄", false, "크기 다름")
            }
        }

        // 4) 화면이 그대로면 아무것도 안 붙음
        do {
            let s = ScrollStitcher(width: W, height: H, maxHeight: 100_000)
            _ = s.add(frame(at: 500))
            let o = s.add(frame(at: 500))
            check("화면이 그대로면 그대로", o == .unchanged)
            let (ok, _) = same(s.finish(), header + Array(doc.pixels[(500 * W * 4)..<((1100) * W * 4)]) + footer)
            check("한 장만 찍고 끝내면 그 장 그대로", ok)
        }

        // 5) 머리글 안 시계가 계속 바뀌어도(고정으로 못 잡아도) 본문은 맞게 이어짐
        do {
            let s = ScrollStitcher(width: W, height: H, maxHeight: 100_000)
            var p = 0
            var k = 0
            func clockHeader() -> [UInt8] {
                var h = header
                k += 1
                for r in 20..<40 { for x in (500 + (k % 5) * 10)..<(540 + (k % 5) * 10) { let i = (r * W + x) * 4; h[i] = 255; h[i + 1] = 255; h[i + 2] = 255 } }
                return h
            }
            _ = s.add(frame(at: 0, header: clockHeader()))
            var lost = 0
            while p < 2000 { p += 211; if s.add(frame(at: p, header: clockHeader())) == .lost { lost += 1 } }
            guard let img = s.finish(), let f = ScrollFrame(image: img) else { check("바뀌는 머리글", false); return failures }
            let body = Array(f.pixels[(60 * W * 4)..<((60 + p + view) * W * 4)])
            check("바뀌는 머리글이 있어도 본문이 원본과 같음", lost == 0 && f.height == H + p && body == Array(doc.pixels[0..<((p + view) * W * 4)]),
                  "높이 \(f.height), 놓침 \(lost)")
        }

        // 6) 화소마다 ±2 정도 흔들려도(색 보정·흐린 글자) 이어짐
        do {
            let s = ScrollStitcher(width: W, height: H, maxHeight: 100_000)
            var p = 0, lost = 0, seed: UInt64 = 10
            _ = s.add(frame(at: 0, jitter: 2, seed: seed))
            while p < 1800 { p += 173; seed += 1; if s.add(frame(at: p, jitter: 2, seed: seed)) == .lost { lost += 1 } }
            let (ok, note) = same(s.finish(), expected(to: p), tolerance: 3)
            check("화소가 조금씩 흔들려도 이어짐", ok && lost == 0, "\(note), 놓침 \(lost)")
        }

        // 7) 최대 높이에 닿으면 멈춤
        do {
            let s = ScrollStitcher(width: W, height: H, maxHeight: 1500)
            _ = s.add(frame(at: 0))
            var last: ScrollStitcher.Outcome = .started, p = 0
            while p < 3000, last != .full { p += 200; last = s.add(frame(at: p)) }
            let h = s.finish()?.height ?? 0
            check("최대 높이에 닿으면 full", last == .full && h <= 1500 + H, "높이 \(h)")
        }

        // 8) 미리보기는 결과 비율대로 자람
        do {
            let s = ScrollStitcher(width: W, height: H, maxHeight: 100_000, thumbWidth: 100)
            let t0 = s.thumbnail()
            _ = s.add(frame(at: 0)); _ = s.add(frame(at: 400)); _ = s.add(frame(at: 800))
            let t = s.thumbnail()
            check("미리보기 크기", t0 == nil && t?.width == 100 && abs((t?.height ?? 0) - s.rows / 6) <= 1, "\(t?.height ?? -1) / \(s.rows)")
        }

        // 9) 속도: 레티나 큰 영역(1600x1800) 한 장 처리 시간
        do {
            guard let big = makeDoc(width: 1600, height: 9000, seed: 3) else { return failures + 1 }
            let bh = 1800
            func bf(_ p: Int) -> ScrollFrame { ScrollFrame(width: 1600, height: bh, pixels: Array(big.pixels[(p * 1600 * 4)..<((p + bh) * 1600 * 4)])) }
            let s = ScrollStitcher(width: 1600, height: bh, maxHeight: 100_000)
            _ = s.add(bf(0))
            let frames = (1...12).map { bf($0 * 420) }
            let t = Date()
            var lost = 0
            for f in frames where s.add(f) == .lost { lost += 1 }
            let ms = Date().timeIntervalSince(t) * 1000 / Double(frames.count)
            check("큰 영역 한 장 처리 시간", lost == 0 && ms < 400, String(format: "%.0fms/장", ms))
        }

        // 10) 화면 쪽: 줄 끝 여백이 있는 픽셀 버퍼 옮기기, 미리보기 자리, 막대 안내
        do {
            var pb: CVPixelBuffer?
            CVPixelBufferCreate(nil, 37, 5, kCVPixelFormatType_32BGRA, [kCVPixelBufferBytesPerRowAlignmentKey: 64] as CFDictionary, &pb)
            var ok = false
            if let pb {
                CVPixelBufferLockBaseAddress(pb, [])
                let base = CVPixelBufferGetBaseAddress(pb)!.assumingMemoryBound(to: UInt8.self), bpr = CVPixelBufferGetBytesPerRow(pb)
                for r in 0..<5 { for x in 0..<37 { for c in 0..<4 { base[r * bpr + x * 4 + c] = UInt8((r * 37 + x + c) % 251) } } }
                CVPixelBufferUnlockBaseAddress(pb, [])
                if let f = ScrollGrabber.copy(pb), bpr > 37 * 4, f.width == 37, f.height == 5 {
                    ok = true
                    for r in 0..<5 {
                        for x in 0..<37 {
                            let want = UInt8((r * 37 + x + 2) % 251)
                            if f.pixels[(r * 37 + x) * 4 + 2] != want { ok = false }
                        }
                    }
                }
            }
            check("줄 끝 여백이 있는 화면 버퍼를 빈틈없이 옮김", ok)
            let v = CGRect(x: 0, y: 0, width: 1440, height: 870)
            let right = ScrollLayout.previewFrame(glass: CGRect(x: 100, y: 100, width: 800, height: 600), width: 112, visible: v)
            let left = ScrollLayout.previewFrame(glass: CGRect(x: 600, y: 100, width: 800, height: 600), width: 112, visible: v)
            let inside = ScrollLayout.previewFrame(glass: CGRect(x: 0, y: 0, width: 1440, height: 870), width: 112, visible: v)
            check("미리보기는 틀 오른쪽, 자리 없으면 왼쪽, 그래도 없으면 안쪽",
                  right.minX == 908 && left.maxX == 592 && v.contains(inside) && inside.maxX <= 1440 - 12, "\(right) \(left) \(inside)")
            let bar = ScrollBarView(frame: CGRect(x: 0, y: 0, width: 600, height: 44))
            func text() -> String { (bar.subviews.compactMap { $0 as? NSTextField }.first?.stringValue) ?? "" }
            bar.state = .framing(hotkey: "⌥9"); let t1 = text(), b1 = bar.mainButton.title
            bar.state = .capturing(points: 12345, lost: false); let t2 = text(), b2 = bar.mainButton.title
            bar.state = .capturing(points: 12345, lost: true); let t3 = text()
            check("막대 안내 글", b1 == "시작" && t1.contains("⌥9") && b2 == "완료" && t2.contains("12,345pt") && t3.contains("너무 빨라요"),
                  "\(t1) / \(t2) / \(t3)")
        }
        return failures
    }

    // MARK: 가짜 문서

    struct Rng {
        var s: UInt64
        init(_ seed: UInt64) { s = seed &* 0x9E3779B97F4A7C15 | 1 }
        mutating func next() -> UInt64 { s ^= s << 13; s ^= s >> 7; s ^= s << 17; return s }
        mutating func int(_ r: Range<Int>) -> Int { r.lowerBound + Int(next() % UInt64(r.count)) }
    }

    /// 글줄·색 상자·빈 칸·같은 무늬가 되풀이되는 목록이 섞인 긴 문서
    static func makeDoc(width W: Int, height H: Int, seed: UInt64) -> ScrollFrame? {
        guard let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        var g = Rng(seed)
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
        let u = CGFloat(W) / 600
        var y = 0   // 위에서부터(그릴 때 뒤집는다)
        func rect(_ x: Int, _ yy: Int, _ w: Int, _ h: Int) -> CGRect { CGRect(x: x, y: H - yy - h, width: w, height: h) }
        while y < H {
            switch g.int(0..<10) {
            case 0:   // 빈 칸
                y += g.int(60..<160)
            case 1:   // 색 상자
                let h = g.int(80..<220)
                ctx.setFillColor(red: CGFloat(g.int(0..<255)) / 255, green: CGFloat(g.int(0..<255)) / 255, blue: CGFloat(g.int(0..<255)) / 255, alpha: 1)
                ctx.fill(rect(Int(20 * u) + g.int(0..<40), y, W / 2 + g.int(0..<W / 3), h))
                y += h + 20
            case 2:   // 같은 무늬가 되풀이되는 목록(짧게)
                for _ in 0..<6 {
                    ctx.setFillColor(gray: 0.85, alpha: 1); ctx.fill(rect(Int(16 * u), y, W - Int(32 * u), 40))
                    ctx.setFillColor(gray: 0.3, alpha: 1); ctx.fill(rect(Int(30 * u), y + 14, Int(200 * u), 12))
                    y += 48
                }
            default:  // 글 한 단락
                for _ in 0..<g.int(3..<9) {
                    var x = Int(20 * u)
                    while x < W - Int(60 * u) {
                        let w = g.int(Int(12 * u)..<Int(70 * u))
                        ctx.setFillColor(gray: CGFloat(g.int(5..<45)) / 100, alpha: 1)
                        ctx.fill(rect(x, y + g.int(0..<3), w, g.int(9..<14)))
                        x += w + g.int(Int(5 * u)..<Int(12 * u))
                    }
                    y += g.int(20..<28)
                }
                y += 16
            }
        }
        guard let img = ctx.makeImage() else { return nil }
        return ScrollFrame(image: img)
    }

    static func solid(width: Int, height: Int, bgra: (UInt8, UInt8, UInt8)) -> [UInt8] {
        var px = [UInt8](repeating: 255, count: width * height * 4)
        for i in stride(from: 0, to: px.count, by: 4) { px[i] = bgra.0; px[i + 1] = bgra.1; px[i + 2] = bgra.2 }
        // 머리글에도 글자 같은 무늬
        for r in 10..<min(height - 10, 30) { for x in 20..<min(width, 220) where x % 7 != 0 { let i = (r * width + x) * 4; px[i] = 255; px[i + 1] = 255; px[i + 2] = 255 } }
        return px
    }
}
