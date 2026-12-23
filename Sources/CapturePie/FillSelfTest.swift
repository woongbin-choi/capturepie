import AppKit

/// 오버레이를 먼저 띄우고 화면은 나중에 채우는 흐름 검증.
enum FillSelfTest {
    static func run(screen: CGImage) -> Int {
        var failures = 0
        func check(_ name: String, _ ok: Bool) {
            if !ok { failures += 1 }
            print("\(ok ? "PASS" : "FAIL") 미리 띄우기 \(name)")
        }
        guard let main = NSScreen.main else { print("FAIL 미리 띄우기: 화면 없음"); return 1 }
        let pb = NSPasteboard(name: NSPasteboard.Name("CapturePieFillTest"))
        defer { pb.releaseGlobally() }
        func make() -> (OverlayController, OverlayView, CaptureHistory) {
            let oc = OverlayController(screens: [main], shape: .rectangle, previousApp: nil)
            let history = CaptureHistory()
            oc.pasteboard = pb
            oc.showsToast = false
            oc.history = history
            let v = oc.viewsForTesting[0]
            return (oc, v, history)
        }
        let rect = CGPath(rect: CGRect(x: 40, y: 40, width: 120, height: 80), transform: nil)

        // 1) 채우기 전 복사 → 기다렸다가 채운 뒤 복사
        do {
            let (oc, v, history) = make()
            pb.clearContents()
            check("채우기 전에는 화면 없음", !oc.isFilled && v.image == nil)
            v.preselect(rect, shape: .rectangle)
            oc.copy(from: v)
            check("채우기 전 복사는 보류", pb.data(forType: .png) == nil && history.items.isEmpty)
            oc.fill([ScreenShot(screen: main, image: screen)])
            check("채우면 보류한 복사를 이어서 함", pb.data(forType: .png) != nil && history.items.count == 1)
        }
        // 2) 채우기 전에 닫으면 나중에 화면이 와도 아무 일 없음
        do {
            let (oc, v, history) = make()
            pb.clearContents()
            var closed = 0
            oc.onClose = { closed += 1 }
            v.preselect(rect, shape: .rectangle)
            oc.copy(from: v)
            oc.close()
            oc.fill([ScreenShot(screen: main, image: screen)])
            oc.becomeActive()
            check("닫은 뒤 온 화면은 무시", pb.data(forType: .png) == nil && history.items.isEmpty && closed == 1 && v.image == nil)
        }
        // 3) 그 모니터를 못 찍었으면 오버레이를 닫는다
        do {
            let (oc, _, _) = make()
            var closed = 0
            oc.onClose = { closed += 1 }
            oc.fill([])
            check("못 찍은 화면이면 닫힘", closed == 1)
        }
        // 4) 채우기 전 화면은 어두운 막만, 선택 영역은 뚫려 있다
        do {
            let (oc, v, _) = make()
            v.preselect(rect, shape: .rectangle)
            let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds)!
            v.cacheDisplay(in: v.bounds, to: rep)
            let s = rep.size.width > 0 ? CGFloat(rep.pixelsWide) / rep.size.width : 1
            func alpha(_ x: CGFloat, _ y: CGFloat) -> CGFloat {
                rep.colorAt(x: Int(x * s), y: rep.pixelsHigh - 1 - Int(y * s))?.alphaComponent ?? -1
            }
            let outside = alpha(v.bounds.width - 30, v.bounds.height / 2)
            let inside = alpha(100, 80)
            check("채우기 전: 바깥은 반투명 막(\(String(format: "%.2f", outside))), 선택 안은 투명(\(String(format: "%.2f", inside)))",
                  abs(outside - 0.45) < 0.05 && inside < 0.05)
            oc.close()
        }
        return failures
    }
}
