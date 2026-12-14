import AppKit
import ScreenCaptureKit

/// `open LassoCap.app --args --bench-capture <파일>` : 단축키→오버레이 구간별 시간을 재서 파일로 남기고 종료한다.
/// 화면 기록 권한은 앱 번들에 걸려 있으므로 번들로 실행해야 한다.
enum CaptureBench {
    @MainActor
    static func run(out: String) async {
        var lines: [String] = []
        func ms(_ a: CFAbsoluteTime, _ b: CFAbsoluteTime) -> String { String(format: "%.0fms", (b - a) * 1000) }
        let c0 = CFAbsoluteTimeGetCurrent()
        _ = try? await ScreenGrabber.captureAll()
        lines.append("앱 켠 뒤 첫 captureAll \(ms(c0, CFAbsoluteTimeGetCurrent()))")
        try? await Task.sleep(nanoseconds: 300_000_000)
        for i in 1...6 {
            let t0 = CFAbsoluteTimeGetCurrent()
            guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) else {
                lines.append("권한 없음"); break
            }
            let t1 = CFAbsoluteTimeGetCurrent()
            var per: [String] = []
            for screen in NSScreen.screens {
                guard let d = content.displays.first(where: { $0.displayID == screen.displayID }) else { continue }
                let cfg = SCStreamConfiguration()
                cfg.width = Int(screen.frame.width * screen.backingScaleFactor)
                cfg.height = Int(screen.frame.height * screen.backingScaleFactor)
                cfg.showsCursor = false
                cfg.captureResolution = .best
                let s = CFAbsoluteTimeGetCurrent()
                _ = try? await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(display: d, excludingWindows: []), configuration: cfg)
                per.append("\(cfg.width)x\(cfg.height) \(ms(s, CFAbsoluteTimeGetCurrent()))")
            }
            let t2 = CFAbsoluteTimeGetCurrent()
            let shots = (try? await ScreenGrabber.captureAll()) ?? []
            let t3 = CFAbsoluteTimeGetCurrent()
            let oc = OverlayController(shots: shots, shape: .rectangle, previousApp: nil)
            oc.show()
            NSApp.windows.forEach { $0.displayIfNeeded() }
            let t4 = CFAbsoluteTimeGetCurrent()
            oc.close()
            lines.append("#\(i) 목록 \(ms(t0, t1)) · 순서대로 찍기 \(ms(t1, t2)) [\(per.joined(separator: ", "))] · captureAll \(ms(t2, t3)) · 오버레이 표시 \(ms(t3, t4))")
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
        try? lines.joined(separator: "\n").write(toFile: out, atomically: true, encoding: .utf8)
        NSApp.terminate(nil)
    }
}
