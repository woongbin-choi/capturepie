import AppKit
import WebKit

/// `CapturePie --selftest-scroll <폴더> 웹` : 왼쪽 메뉴는 가만히 있고 본문만 굴러가는 웹페이지(떠 있는 그림·버튼 포함)를
/// 굴리는 자리마다 그림으로 떠서 잇기 엔진에 넣고, 떠 있는 것을 뺀 페이지를 이어 만든 정답과 본문을 비교한다.
/// 화면을 찍지 않으므로 화면 기록 권한이 없어도 되고 다른 창이 섞이지 않는다.
@MainActor
enum ScrollWebSelfTest {
    static let side = 180, viewW = 800, viewH = 600, bar = 40

    static func page() -> String {
        var rows = ""
        for d in 1...14 {
            rows += "<h3>▼ 12월 \(d)일 기록</h3><p class=s>■ 확인할 일</p>"
            for k in 0..<(2 + d % 4) {
                rows += "<p><i class=\(k % 3 == 1 ? "on" : "off")></i>작업-\(1500 + d * 13 + k) : <code>화면 \(d)-\(k)의 '목록' → '설정' 칸에서 \(k * 7 + d)번째 값을 바꾸면 저장되지 않는 문제 확인하고 다시 시험하기</code></p>"
            }
            rows += "<div style='height:\(30 + d % 3 * 25)px'></div><p class=s>■ 메모</p><p>→ v2.\(d).\(d % 5) 기능 개발 진행</p>"
        }
        var menu = ""
        for i in 0..<16 { menu += "<div class=m>◆ 왼쪽 메뉴 \(i)</div>" }
        return """
        <html><head><meta charset=utf-8><style>
        body{margin:0;font:14px -apple-system;overflow:hidden;background:#fff}
        #n{position:fixed;left:0;top:0;width:\(side)px;height:100%;background:#f7f7f5;box-sizing:border-box;border-right:1px solid #e4e4e0;padding:52px 12px 12px}
        .m{height:32px;color:#555}
        #b{position:fixed;left:\(side)px;top:\(bar)px;right:0;bottom:0;overflow-y:scroll}
        #b::-webkit-scrollbar{display:none}
        #c{padding:30px 150px 30px 60px} p{margin:9px 0;line-height:21px} .s{font-weight:600}
        code{color:#d44;background:#f3f3f2;border-radius:4px;padding:2px 4px;font:12px Menlo}
        i{display:inline-block;width:12px;height:12px;border:1px solid #333;margin-right:8px} i.on{background:#2a7de1}
        #cat{position:fixed;right:40px;top:150px;width:64px;height:64px;border-radius:32px;background:repeating-linear-gradient(45deg,#fa8,#fa8 6px,#433 6px,#433 12px)}
        #q{position:fixed;right:20px;bottom:16px;width:30px;height:30px;border-radius:15px;border:1px solid #bbb;text-align:center;line-height:30px;background:#fff}
        #t{position:fixed;left:0;top:0;right:0;height:\(bar)px;background:#eccfc8;line-height:\(bar)px;padding-left:20px}
        #sn,#sb{position:fixed;width:7px;border-radius:4px;background:#999}
        #sn{left:\(side - 10)px;top:60px;height:150px} #sb{right:2px;top:44px;height:90px}
        .k{position:fixed;bottom:0;width:14px;height:14px}
        </style></head><body><div id=n>\(menu)</div><div id=b><div id=c>\(rows)</div></div><div id=cat></div><div id=q>?</div><div id=t>창 제목 <span id=e>편집 중</span></div><div id=sn></div><div id=sb></div>
        <div class=k style='left:0;background:radial-gradient(circle at 14px 0,transparent 13px,#311 14px)'></div>
        <div class=k style='right:0;background:radial-gradient(circle at 0 0,transparent 13px,#311 14px)'></div></body></html>
        """
    }

    static func run(dir: String) async -> Int32 {
        var failures: Int32 = 0
        func report(_ ok: Bool, _ name: String) {
            if !ok { failures += 1 }
            print("\(ok ? "PASS" : "FAIL") 웹 스크롤 \(name)")
        }
        _ = NSApplication.shared
        let win = NSWindow(contentRect: CGRect(x: 0, y: 0, width: viewW, height: viewH), styleMask: [.borderless], backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: viewW, height: viewH))
        win.contentView = web
        web.loadHTMLString(page(), baseURL: nil)
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        func js(_ code: String) async -> Double { ((try? await web.evaluateJavaScript(code)) as? NSNumber)?.doubleValue ?? 0 }
        func shot(_ y: Double) async -> ScrollFrame? {
            _ = await js("document.getElementById('b').scrollTop=\(y);0")
            let c = WKSnapshotConfiguration()
            c.afterScreenUpdates = true
            guard let im = try? await web.takeSnapshot(configuration: c),
                  let cg = im.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
            return ScrollFrame(image: cg)
        }
        let total = Int(await js("document.getElementById('b').scrollHeight")), viewB = viewH - bar, end = Double(total - viewB)
        guard end > 1000, let first = await shot(0) else { print("FAIL 웹 스크롤 시험 페이지 준비"); return 1 }
        let W = first.width, H = first.height, k = H / viewH

        // 손으로 굴리듯 빨라졌다 느려졌다 하며 끝까지. 소수 자리 위치도 지나고, 가끔 메뉴에 마우스가 올라가고, 아래쪽이 덜 그려진 장도 섞인다
        let st = ScrollChain(width: W, height: H, maxHeight: 100_000)
        _ = st.add(first)
        var pos = 0.0, n = 0, lost = 0, prev = first
        func show(_ id: String, _ on: Bool) async { _ = await js("document.getElementById('\(id)').style.visibility='\(on ? "visible" : "hidden")';0") }
        // 굴리기 전에 메뉴 쪽 스크롤 막대가 사라지고, 본문 막대는 굴리는 동안 나타났다 사라졌다 한다
        await show("sn", false)
        if let f = await shot(0) { _ = st.add(f) }
        // 맨 위에서 더 당겨 페이지 전체(메뉴 포함)가 출렁였다 돌아온다. 이때 메뉴를 본문으로 잘못 배우면 안 된다
        for e in [6, 18, 30, 22, 9, 3, 0] {
            var g = first
            for r in (bar * k)..<H {
                let q = max(bar * k, r - e)
                g.pixels.replaceSubrange((r * W * 4)..<((r + 1) * W * 4), with: first.pixels[(q * W * 4)..<((q + 1) * W * 4)])
            }
            _ = st.add(g)
        }
        while pos < end {
            n += 1
            // 멈추기 직전처럼 1~3화소씩만 가는 장도 많다
            pos = min(end, pos + 0.5 + 75 * pow(abs(sin(Double(n) / 9)), 3))
            _ = await js("document.getElementById('sb').style.top='\(Double(bar) + 4 + pos / end * 400)px';0")
            if n % 11 == 0 { await show("sb", n % 2 == 0) }
            // 마우스가 메뉴 위를 지나면 메뉴 막대가 나타났다가 흐려지며 사라진다
            if n % 10 < 5 {
                await show("sn", n % 10 < 4)
                _ = await js("document.getElementById('sn').style.opacity=\([1, 1, 0.6, 0.3, 0][n % 10]);0")
            }
            if n % 7 == 0 { _ = await js("document.querySelectorAll('.m')[\(n % 16)].style.background='\(n % 2 == 0 ? "#dde" : "")';0") }
            if n % 5 == 0 { _ = await js("document.getElementById('cat').style.transform='translateY(\(n % 10 * 3)px) rotate(\(n * 9)deg)';0") }   // 움직이는 그림
            guard var fr = await shot(pos) else { print("FAIL 웹 스크롤 장 만들기"); return 1 }
            let whole = fr
            if n % 3 == 0, pos < end {
                // 본문 아래쪽 40~160pt 에 직전 장의 그림이 남아 있다
                for r in (H - (40 + n * 37 % 121) * k)..<H {
                    // 브라우저는 네모 타일로 나눠 그린다: 가로로도 일부만 남는다
                    let x0 = side + 40 + n * 53 % 200
                    let a = (r * W + x0 * k) * 4, b = (r * W + (x0 + 128) * k) * 4
                    fr.pixels.replaceSubrange(a..<b, with: prev.pixels[a..<b])
                }
            }
            prev = whole
            if st.add(fr) == .lost { lost += 1 }
            // 다른 창이 잠깐 앞에 나왔다 들어간 장: 메뉴 칸까지 전부 바뀐다
            if n % 45 == 0 {
                var other = fr
                for r in 0..<H { for x in 0..<W { let i = (r * W + x) * 4, v: UInt8 = (r / 9 + x / 13) % 3 == 0 ? 60 : 235; other.pixels[i] = v; other.pixels[i + 1] = v; other.pixels[i + 2] = v } }
                _ = st.add(other)
                _ = st.add(fr)
            }
        }
        // 다 내린 뒤: 막대가 사라지고 창 제목 줄이 바뀐다
        prev = first
        for i in 0..<3 {
            if i == 0 { await show("sb", true) } else if i == 1 { await show("sb", false) } else { _ = await js("document.getElementById('e').textContent='방금 편집함 ···';0") }
            if let f = await shot(end) { _ = st.add(f) }
        }
        let gaps = st.gaps
        let img = st.finish()
        report(img != nil && gaps == 0 && lost == 0, "끝까지 이어짐 (\(n)장, 놓침 \(lost))")
        guard let img, let f = ScrollFrame(image: img) else { return failures + 1 }
        if let png = NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:]) {
            try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("scroll-web.png"))
        }

        // 정답: 떠 있는 것을 치우고 한 화면씩
        _ = await js("document.getElementById('cat').remove();document.getElementById('q').remove();0")
        let full = total + bar
        var want = [UInt8](repeating: 0, count: W * full * k * 4)
        want.replaceSubrange(0..<(bar * k * W * 4), with: first.pixels[0..<(bar * k * W * 4)])
        var y = 0
        while true {
            let top = min(y, total - viewB)
            guard let g = await shot(Double(top)) else { return failures + 1 }
            want.replaceSubrange(((top + bar) * k * W * 4)..<((top + viewH) * k * W * 4), with: g.pixels[(bar * k * W * 4)...])
            if top == total - viewB { break }
            y += viewB
        }
        report(f.height == full * k, "높이 \(f.height) (기대 \(full * k))")
        let rows = min(f.height, full * k), x0 = (side + 2) * k, x1 = (viewW - 110) * k
        var badRows = 0, menuRows = 0
        var badList: [Int] = []
        for r in 0..<rows {
            var bad = 0
            for x in x0..<x1 {
                let i = (r * W + x) * 4
                if abs(Int(f.pixels[i]) - Int(want[i])) + abs(Int(f.pixels[i + 1]) - Int(want[i + 1])) + abs(Int(f.pixels[i + 2]) - Int(want[i + 2])) > 60 { bad += 1 }
            }
            if bad > 0 { badRows += 1; badList.append(r) }
            // 첫 화면 아래의 왼쪽 메뉴 자리에 글자가 남았는지
            // 맨 끝 14pt 는 창의 둥근 모서리라 뺀다
            if r >= H, r < f.height - 14 * k, (0..<(side - 4) * k).contains(where: { f.pixels[(r * W + $0) * 4] < 180 }) { menuRows += 1 }
        }
        report(badRows == 0, "본문 글자가 깨지지 않음 (깨진 줄 \(badRows) / \(rows)\(badList.isEmpty ? "" : ", \(badList[0])~\(badList[badList.count - 1])"))")
        report(menuRows == 0, "왼쪽 메뉴는 처음 한 번만 (되풀이된 줄 \(menuRows))")
        return failures
    }

    // MARK: 표

    /// 줄 높이가 모두 같고 체크박스·상태·이름이 되풀이되는 표(이슈 목록). 몇 줄 어긋나도 비슷해 보여서 가장 헷갈리는 화면이다.
    /// 위쪽 막대 일부가 바뀌고, 줄에 마우스가 올라가고, 새로 드러난 줄은 늦게 그려진다. jump: 한 번에 가장 크게 넘기는 양(본문 높이 비율)
    static func table(dir: String, jump: Double) async -> Int32 {
        var failures: Int32 = 0
        func report(_ ok: Bool, _ name: String) {
            if !ok { failures += 1 }
            print("\(ok ? "PASS" : "FAIL") 표 스크롤(\(Int(jump * 100))%) \(name)")
        }
        let w = 1100, h = 620, head = 150, foot = 24, side = 130, count = 219
        let words = ["관리자", "페이지", "정책", "설정", "도우미", "차단", "로그", "검사", "수정", "추가", "오류", "표시", "인쇄", "파일", "메뉴", "화면", "저장", "조회"]
        let names = ["김하나", "이두리", "박세찬", "최네모"], colors = ["#a63", "#37a", "#583", "#a3a"]
        var rows = "", rng = ScrollSelfTest.Rng(11)
        for r in 0..<count {
            // 진짜 이슈처럼 줄마다 제목이 다르다
            let title = (0..<(4 + r * 7 % 9)).map { _ in words[Int(rng.next() % UInt64(words.count))] }.joined(separator: " ")
            rows += "<div class=r><b class=c></b><i style='background:\(["#d43", "#38d", "#4a3"][r * 3 % 7 % 3])'></i><a>AB-\(15900 - r * 3)</a><span class=t>\(title)</span>"
                + "<u style='background:\(colors[r % 4])'></u><span class=n>\(names[r % 4])</span><span class=p>︿ 중요</span><em>닫힘 ⌄</em><span class=d>2026년 12월 \(28 - r / 9)일 오후 \(1 + r * 5 % 11):\(10 + r * 17 % 49)</span></div>"
        }
        let html = """
        <html><head><meta charset=utf-8><style>
        body{margin:0;font:12px -apple-system;overflow:hidden;background:#fff}
        #h{position:fixed;left:0;top:0;right:0;height:\(head)px;background:#fff;border-bottom:1px solid #ccc;box-sizing:border-box}
        #h1{height:60px;background:#d9c3bd;line-height:60px;padding-left:20px} #h2{font:600 18px -apple-system;padding:14px 0 0 \(side + 20)px}
        #h3{position:absolute;bottom:6px;left:\(side + 20)px}
        #s{position:fixed;left:0;top:\(head)px;bottom:0;width:\(side)px;border-right:1px solid #ddd;box-sizing:border-box;padding:10px;line-height:26px}
        #f{position:fixed;left:\(side)px;right:0;bottom:0;height:\(foot)px;background:#fafafa;border-top:1px solid #ccc;box-sizing:border-box;text-align:center;line-height:22px}
        #b{position:fixed;left:\(side)px;top:\(head)px;right:0;bottom:\(foot)px;overflow-y:scroll} #b::-webkit-scrollbar{display:none}
        .r{height:30px;line-height:29px;border-bottom:1px solid #ddd;box-sizing:border-box;position:relative;white-space:nowrap;overflow:hidden}
        .r>*{position:absolute;top:0} .c{left:10px;top:8px!important;width:11px;height:11px;border:1px solid #777;border-radius:2px}
        i{left:38px;top:9px!important;width:11px;height:11px} a{left:55px;color:#15c;text-decoration:line-through} .t{left:120px;width:370px;overflow:hidden}
        u{left:510px;top:6px!important;width:17px;height:17px;border-radius:9px} .n{left:535px} .p{left:610px;color:#c33} em{left:680px;top:6px!important;font-style:normal;background:#bd8;border-radius:3px;padding:0 5px;line-height:17px} .d{left:750px}
        </style></head><body><div id=b><div>\(rows)</div></div><div id=h><div id=h1>← → https://example.test/issues/?filter=1234 <span id=x>·</span></div><div id=h2>시험용 할 일 목록(76)</div><div id=h3>유형 키 요약 담당자 보고자 상태 만듦</div></div><div id=s>추천<br>최근 항목<br>별표 표시됨<br>필터<br>모든 업무<br>대시보드</div><div id=f>219 중 219</div></body></html>
        """
        let win = NSWindow(contentRect: CGRect(x: 0, y: 0, width: w, height: h), styleMask: [.borderless], backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: w, height: h))
        win.contentView = web
        web.loadHTMLString(html, baseURL: nil)
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        func js(_ code: String) async -> Double { ((try? await web.evaluateJavaScript(code + ";0")) as? NSNumber)?.doubleValue ?? 0 }
        func shot(_ y: Int) async -> ScrollFrame? {
            _ = await js("document.getElementById('b').scrollTop=\(y)")
            let c = WKSnapshotConfiguration()
            c.afterScreenUpdates = true
            guard let im = try? await web.takeSnapshot(configuration: c), let cg = im.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
            return ScrollFrame(image: cg)
        }
        let viewB = h - head - foot, end = count * 30 - viewB
        guard let first = await shot(0) else { print("FAIL 표 준비"); return 1 }
        let W = first.width, H = first.height, k = H / h
        let st = ScrollChain(width: W, height: H, maxHeight: 100_000)
        _ = st.add(first)
        var y = 0, n = 0, lost = 0
        while y < end {
            n += 1
            y = min(end, y + 1 + Int(Double(viewB) * jump * pow(abs(sin(Double(n) / 6)), 2)))
            if n % 4 == 0 { _ = await js("document.getElementById('x').textContent='\(n % 8 == 0 ? "불러오는 중 ◐" : "·")'") }
            if n % 5 == 0 { _ = await js("document.querySelectorAll('.r').forEach((e,i)=>e.style.background=i==\((y + 200) / 30)?'#e4e5e8':'')") }
            guard var f = await shot(y) else { return 1 }
            let whole = f
            // 새로 드러난 줄 몇 개는 글자가 아직 없다
            if n % 3 != 0 {
                for r in ((h - foot - 30 - n * 13 % 70) * k)..<((h - foot) * k) {
                    let a = (r * W + (side + 32) * k) * 4
                    for i in a..<(a + 460 * k * 4) { f.pixels[i] = 255 }
                }
            }
            if st.add(f) == .lost { lost += 1 }
            if n % 6 == 0 { _ = st.add(whole) }
        }
        _ = await js("document.querySelectorAll('.r').forEach(e=>e.style.background='')")
        if let f = await shot(end) { _ = st.add(f) }
        let gaps = st.gaps
        guard let img = st.finish(), let g = ScrollFrame(image: img) else { return 1 }
        if let png = NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:]) {
            try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("scroll-table-\(Int(jump * 100)).png"))
        }
        var want = [UInt8](first.pixels[0..<(head * k * W * 4)])
        want.reserveCapacity(W * (head + count * 30 + foot) * k * 4)
        var top = 0
        while top < count * 30 {
            let at = min(top, end)
            guard let f = await shot(at) else { return 1 }
            want += f.pixels[((head + top - at) * k * W * 4)..<((h - foot) * k * W * 4)]
            top = at + viewB
        }
        let full = (head + count * 30 + foot) * k
        if jump > 1 {
            // 한 화면보다 많이 건너뛰면 빠진 자리가 생긴다: 멈추지 않고 끝까지 가고, 옆 메뉴는 그래도 한 번만
            report(gaps > 0 && g.height < full + gaps * 48, "놓쳐도 끝까지 이어 감 (\(gaps)곳 빠짐, 높이 \(g.height) / 원본 \(full))")
            // 빨강 값으로 본다: 빠진 자리 띠의 주황 점선은 메뉴가 아니다
            let menu = (H..<(g.height - 14 * k)).filter { r in (0..<(side - 4) * k).contains { g.pixels[(r * W + $0) * 4 + 2] < 100 } }.count
            report(menu == 0, "빠진 자리가 있어도 왼쪽 메뉴는 처음 한 번만 (되풀이된 줄 \(menu))")
            return failures
        }
        report(lost == 0 && gaps == 0, "끝까지 이어짐 (\(n)장, 놓침 \(lost))")
        report(g.height == full, "높이 \(g.height) (기대 \(full))")
        var bad: [Int] = []
        for r in 0..<min(g.height, (head + count * 30) * k) where r >= head * k {
            for x in stride(from: (side + 2) * k, to: W, by: 1) {
                let i = (r * W + x) * 4
                if abs(Int(g.pixels[i]) - Int(want[i])) + abs(Int(g.pixels[i + 1]) - Int(want[i + 1])) + abs(Int(g.pixels[i + 2]) - Int(want[i + 2])) > 120 { bad.append(r); break }
            }
        }
        report(bad.isEmpty, "글자가 깨지거나 겹치지 않음 (깨진 줄 \(bad.count)\(bad.isEmpty ? "" : ", \(bad[0])~\(bad[bad.count - 1])"))")
        return failures
    }

    // MARK: 4K 표

    /// 4K 화면 전체를 찍는 이슈 목록: 브라우저 탭에서 표시가 계속 돌고(위쪽 막대 맨 위가 장마다 바뀜), 손가락으로 튕기듯 굴린다.
    /// 한 장을 잇는 데 걸린 시간만큼 화면이 더 굴러가므로, 느리면 그만큼 크게 건너뛴다. 빠지는 곳은 있어도 되지만 없던 줄을 만들면 안 된다.
    /// speed: 튕긴 순간의 빠르기(pt/초)
    static func bigTable(dir: String, speed: Double) async -> Int32 {
        var failures: Int32 = 0
        func report(_ ok: Bool, _ name: String) {
            if !ok { failures += 1 }
            print("\(ok ? "PASS" : "FAIL") 4K 표(\(Int(speed))pt/초) \(name)")
        }
        let w = 1920, h = 1050, head = 326, side = 240, count = 170
        let words = ["관리자", "페이지", "정책", "설정", "도우미", "차단", "로그", "검사", "수정", "추가", "오류", "표시", "인쇄", "파일", "메뉴", "화면", "저장", "조회"]
        let starts = ["[앱-시험] 관리자 페이지의 ", "[앱-시험 둘] 왼쪽 화면의 ", "[도구] ", "", "[앱-시험] 오른쪽 화면에서 "]
        let names = ["김하나", "이두리", "박세찬", "최네모", "정다섯"], colors = ["#a63", "#37a", "#583", "#a3a", "#222"]
        var rows = "", rng = ScrollSelfTest.Rng(23)
        func pick(_ n: Int) -> Int { Int(rng.next() % UInt64(n)) }
        for r in 0..<count {
            let title = starts[pick(5)] + (0..<(3 + pick(14))).map { _ in words[pick(words.count)] }.joined(separator: " ")
            let a = pick(5), b = pick(5)
            rows += "<div class=r><b class=c></b><i style='background:\(["#d43", "#d43", "#38d", "#4a3"][pick(4)])'></i><a>AB-\(15960 - r * 3)</a><span class=t>\(title)</span>"
                + "<u style='background:\(colors[a])'></u><span class=n>\(names[a])</span><u style='left:935px;background:\(colors[b])'></u><span class=n style='left:960px'>\(names[b])</span>"
                + "<span class=p>︿ 중요(S)</span><em>닫힘 ⌄</em><span class=e>완료</span><span class=d>2026년 12월 \(21 - r / 9)일 오후 \(1 + pick(11)):\(10 + pick(49))</span><span class=d style='left:1500px'>2026년 12월 21일 오전 10:\(10 + pick(49))</span></div>"
        }
        let html = """
        <html><head><meta charset=utf-8><style>
        body{margin:0;font:12px -apple-system;overflow:hidden;background:#fff}
        #h{position:fixed;left:0;top:0;right:0;height:\(head)px;background:#fff;border-bottom:1px solid #ccc;box-sizing:border-box}
        #h1{height:120px;background:#e9d3cd} #tab{position:absolute;left:150px;top:8px;width:210px;height:26px;border-radius:8px;background:#f7e5e0;line-height:26px;padding-left:30px}
        #x{position:absolute;left:158px;top:14px;width:14px;height:14px;border-radius:7px;border:3px solid #37a;border-top-color:#fff;box-sizing:border-box}
        #h2{font:600 18px -apple-system;padding:60px 0 0 \(side + 20)px} #h3{position:absolute;bottom:6px;left:\(side + 60)px}
        #s{position:fixed;left:0;top:120px;bottom:0;width:\(side)px;border-right:1px solid #ddd;box-sizing:border-box;padding:30px 16px;line-height:24px;background:#fff}
        #b{position:fixed;left:\(side + 18)px;top:\(head)px;right:20px;bottom:0;overflow-y:scroll} #b::-webkit-scrollbar{display:none}
        #q{position:fixed;right:22px;top:\(head + 4)px;width:8px;height:160px;border-radius:4px;background:#999}
        .r{height:30px;line-height:29px;border-bottom:1px solid #ddd;box-sizing:border-box;position:relative;white-space:nowrap;overflow:hidden}
        .r>*{position:absolute;top:0} .c{left:10px;top:9px!important;width:11px;height:11px;border:1px solid #777;border-radius:2px}
        i{left:38px;top:9px!important;width:11px;height:11px} a{left:52px;color:#15c;text-decoration:line-through} .t{left:115px;width:650px;overflow:hidden}
        u{left:787px;top:6px!important;width:17px;height:17px;border-radius:9px} .n{left:810px} .p{left:1070px;color:#c33} em{left:1170px;top:6px!important;font-style:normal;background:#bd8;border-radius:3px;padding:0 5px;line-height:17px} .e{left:1270px} .d{left:1350px}
        </style></head><body><div id=b><div>\(rows)</div></div><div id=h><div id=h1><div id=tab>시험용 할 일 목록</div><div id=x></div></div><div id=h2>시험용 할 일 목록(76)</div><div id=h3>업무 담당자 보고자 우선 순위 상태 해결 만듦 업데이트</div></div><div id=s>\((0..<20).map { "◆ 필터 \($0)" }.joined(separator: "<br>"))</div><div id=q></div></body></html>
        """
        let win = NSWindow(contentRect: CGRect(x: 0, y: 0, width: w, height: h), styleMask: [.borderless], backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: w, height: h))
        win.contentView = web
        web.loadHTMLString(html, baseURL: nil)
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        func js(_ code: String) async -> Double { ((try? await web.evaluateJavaScript(code + ";0")) as? NSNumber)?.doubleValue ?? 0 }
        func shot(_ y: Int) async -> ScrollFrame? {
            _ = await js("document.getElementById('b').scrollTop=\(y)")
            let c = WKSnapshotConfiguration()
            c.afterScreenUpdates = true
            guard let im = try? await web.takeSnapshot(configuration: c), let cg = im.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
            return ScrollFrame(image: cg)
        }
        let viewB = h - head, end = count * 30 - viewB
        guard let first = await shot(0) else { print("FAIL 4K 표 준비"); return 1 }
        let W = first.width, H = first.height, k = H / h
        let st = ScrollChain(width: W, height: H, maxHeight: 100_000)
        // 튕기고 0.7초 쉬기를 되풀이. 0.05초마다 한 장이 오고, 잇는 동안 온 장은 QUEUE 장까지 쌓인다
        func place(_ t: Double) -> Int { let n = floor(t / 0.7), u = t / 0.7 - n; return min(end, Int((n + 1 - pow(1 - u, 3)) * speed * 0.7 / 3)) }
        var clock = 0.0, spent = 0.0, worst = 0.0, n = 0
        var waiting: [(ScrollFrame)] = []
        func work() {
            let f = waiting.removeFirst(), t0 = CFAbsoluteTimeGetCurrent()
            _ = st.add(f)
            let t = CFAbsoluteTimeGetCurrent() - t0
            worst = max(worst, t); spent += t; busyUntil = max(busyUntil, clock) + t
        }
        var busyUntil = 0.0
        while true {
            n += 1
            let y = place(clock)
            _ = await js("document.getElementById('x').style.transform='rotate(\(n * 40)deg)';document.getElementById('q').style.top='\(head + 4 + y * 500 / end)px'")
            if n % 3 == 0 { _ = await js("document.querySelectorAll('.r').forEach((e,i)=>e.style.background=i==\((y + 400) / 30)?'#e4e5e8':'')") }
            guard var f = await shot(y) else { return 1 }
            if n % 3 != 0, y < end {
                // 새로 드러난 줄은 제목이 아직 없다
                for r in ((h - 60 - n * 31 % 200) * k)..<H {
                    let a = (r * W + (side + 130) * k) * 4
                    for i in a..<(a + 660 * k * 4) { f.pixels[i] = 255 }
                }
            }
            if waiting.count < ScrollGrabber.queueLimit { waiting.append(f) } else { waiting[waiting.count - 1] = f }
            while !waiting.isEmpty, busyUntil <= clock { work() }
            if y >= end { break }
            clock += 0.05
        }
        while !waiting.isEmpty { work() }
        _ = await js("document.querySelectorAll('.r').forEach(e=>e.style.background='')")
        if let f = await shot(end) { _ = st.add(f) }
        let gaps = st.gaps
        let t0 = CFAbsoluteTimeGetCurrent()
        guard let img = st.finish(), let g = ScrollFrame(image: img) else { return 1 }
        print("  \(n)장, 한 장 평균 \(Int(spent / Double(n) * 1000))ms 최대 \(Int(worst * 1000))ms, 마무리 \(Int((CFAbsoluteTimeGetCurrent() - t0) * 1000))ms, 빠진 곳 \(gaps), 높이 \(g.height) / \((head + count * 30) * k)")
        if let png = NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:]) {
            try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("scroll-4k-\(Int(speed)).png"))
        }
        // 정답 줄(표 한 줄의 가운데 20pt)마다 번호를 붙이고, 결과의 줄이 정답 어느 줄과 똑같은지 센다
        func sum(_ p: [UInt8], _ r: Int) -> [UInt8] {
            stride(from: (side + 60) * k, to: (w - 60) * k, by: 3).map { x in p[(r * W + x) * 4 + 1] < 128 ? 1 : 0 }
        }
        var known: [[UInt8]: Int] = [:], hollows = Set<[UInt8]>()
        func hollow(_ s: [UInt8]) -> [UInt8] {
            var b = s
            for i in (70 * k / 3)..<(min(b.count, 732 * k / 3)) { b[i] = 0 }
            return b
        }
        let blank = [UInt8](repeating: 0, count: stride(from: (side + 60) * k, to: (w - 60) * k, by: 3).underestimatedCount)
        // 마우스가 올라가 회색이 된 줄도 정답이다
        for tint in ["", "#e4e5e8"] {
            _ = await js("document.querySelectorAll('.r').forEach(e=>e.style.background='\(tint)')")
            var top = 0
            while top < count * 30 {
                let at = min(top, end)
                guard let f = await shot(at) else { return 1 }
                for r in ((head + top - at) * k)..<(h * k) {
                    // 여러 줄에 똑같이 나오는 모양(체크박스 테두리만 있는 줄)은 차례를 따지지 않는다: -1
                    let s = sum(f.pixels, r), q = (r - head * k + at * k) / (30 * k)
                    known[s] = known[s] == nil || known[s] == q ? q : -1
                    // 제목이 덜 그려진 채 한 번만 보인 줄(깨진 건 아니지만 비어 있다)
                    let bare = hollow(s)
                    if bare != s, bare != blank { hollows.insert(bare) }
                }
                top = at + viewB
            }
        }
        var broken = 0, empty = 0, seen = Set<Int>(), back = 0, last = -1
        // 깨진 줄이 표의 어디쯤인지(pt)
        var places: [Int] = []
        for r in (head * k)..<g.height {
            let s = sum(g.pixels, r)
            if s == blank { continue }
            if known[s] == nil, hollows.contains(s) { empty += 1; continue }
            guard let q = known[s] else { broken += 1; if places.last != r / (15 * k) * 15 { places.append(r / (15 * k) * 15) }; continue }
            guard q >= 0 else { continue }
            seen.insert(q)
            if q < last - 1 { back += 1 }
            last = q
        }
        let mark = gaps * 48
        // 마우스가 올라갔던 회색 배경이 줄 끝에 몇 화소 남는 것(글자는 온전)은 표 반 줄까지 봐준다
        report(broken <= mark + 15 * k, "없던 줄이 생기지 않음 (깨진 줄 \(broken)\(broken > mark ? " \(places.prefix(12))pt" : ""), 빠짐 표시 \(mark))")
        report(back == 0, "차례가 뒤집히거나 되풀이되지 않음 (\(back))")
        report(gaps > 0 || seen.count == count, "빠짐 표시 없이는 모든 줄이 있음 (\(seen.count) / \(count), 빠진 곳 \(gaps))")
        // 아주 빠르면 덜 그려진 채 한 장에만 찍힌 줄이 있어 채울 내용이 없다: 수만 알린다
        report(speed > 8000 || gaps > 0 || empty == 0, "제목이 빈 줄이 남지 않음 (\(empty))")
        return failures
    }
}
