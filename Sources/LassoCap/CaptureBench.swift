import AppKit
import ScreenCaptureKit

/// `open LassoCap.app --args --bench-capture <파일>` : 단축키→오버레이 구간별 시간을 재서 파일로 남기고 종료한다.
/// 화면 기록 권한은 앱 번들에 걸려 있으므로 번들로 실행해야 한다.
enum CaptureBench {
    @MainActor
    static func run(out: String) async {
        var lines: [String] = []
        func ms(_ a: CFAbsoluteTime, _ b: CFAbsoluteTime) -> String { String(format: "%.0fms", (b - a) * 1000) }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)   // 실제 앱처럼 메뉴바 아이콘을 둔다
        item.button?.image = NSImage(systemSymbolName: "lasso", accessibilityDescription: nil)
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
            // 새 방식: 막부터 띄우고(우리 창은 빼고) 찍어서 채운다
            let n0 = CFAbsoluteTimeGetCurrent()
            let early = OverlayController(screens: NSScreen.screens, shape: .rectangle, previousApp: nil)
            early.show(activate: false)
            NSApp.windows.forEach { $0.displayIfNeeded() }
            let n1 = CFAbsoluteTimeGetCurrent()
            let shots2 = (try? await ScreenGrabber.captureAll(excludingOverlay: true)) ?? []
            early.fill(shots2)
            NSApp.windows.forEach { $0.displayIfNeeded() }
            let n2 = CFAbsoluteTimeGetCurrent()
            early.close()
            lines.append("#\(i) 목록 \(ms(t0, t1)) · 순서대로 찍기 \(ms(t1, t2)) [\(per.joined(separator: ", "))] · captureAll \(ms(t2, t3)) · 오버레이 표시 \(ms(t3, t4))")
            // 막이 찍혀 들어갔다면 새 방식 화면이 눈에 띄게 어둡다
            func mean(_ img: CGImage?) -> Double {
                guard let img, let ctx = CGContext(data: nil, width: 32, height: 20, bitsPerComponent: 8, bytesPerRow: 128,
                                                   space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                else { return -1 }
                ctx.draw(img, in: CGRect(x: 0, y: 0, width: 32, height: 20))
                let px = ctx.data!.assumingMemoryBound(to: UInt8.self)
                var sum = 0; for k in 0..<(32*20) { sum += Int(px[k*4]) + Int(px[k*4+1]) + Int(px[k*4+2]) }
                return Double(sum) / Double(32*20*3)
            }
            let b1 = mean(shots.first?.image), b2 = mean(shots2.first?.image)
            lines.append("   새 방식: 막 보임 \(ms(n0, n1)) · 화면 채움 \(ms(n0, n2)) [\(ScreenGrabber.lastExcludeMode)] · 밝기 기존 \(String(format: "%.0f", b1)) / 새 \(String(format: "%.0f", b2))")
            // LASSOCAP_BENCH_IDLE=초 : 실제 사용처럼 한동안 쉬었다가 여는 경우를 잰다
            let idle = Double(ProcessInfo.processInfo.environment["LASSOCAP_BENCH_IDLE"] ?? "") ?? 0.3
            try? await Task.sleep(nanoseconds: UInt64(idle * 1_000_000_000))
        }
        try? lines.joined(separator: "\n").write(toFile: out, atomically: true, encoding: .utf8)
        NSApp.terminate(nil)
    }
}

/// `--bench-exclude <파일>` : 우리 앱 창을 캡처에서 빼는 필터가 실제로 먹는지 확인한다.
/// 빨간 패널을 화면 전체에 띄운 채 찍어서 가운데 픽셀이 빨간색인지 본다.
enum ExcludeProbe {
    @MainActor
    static func run(out: String) async {
        var lines: [String] = []
        guard let screen = NSScreen.main else { return }
        let panel = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .screenSaver
        panel.backgroundColor = .red
        panel.isOpaque = true
        panel.orderFrontRegardless()
        panel.displayIfNeeded()
        try? await Task.sleep(nanoseconds: 300_000_000)
        do {
            let t0 = CFAbsoluteTimeGetCurrent()
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            let me = content.applications.first { $0.processID == ProcessInfo.processInfo.processIdentifier }
            lines.append("목록에 우리 앱 있음: \(me != nil) (목록 \(String(format: "%.0f", (CFAbsoluteTimeGetCurrent()-t0)*1000))ms)")
            guard let d = content.displays.first(where: { $0.displayID == screen.displayID }) else { return }
            let cfg = SCStreamConfiguration()
            cfg.width = 400; cfg.height = 250; cfg.showsCursor = false
            func center(_ f: SCContentFilter) async throws -> String {
                let img = try await SCScreenshotManager.captureImage(contentFilter: f, configuration: cfg)
                let rep = NSBitmapImageRep(cgImage: img)
                let c = rep.colorAt(x: img.width / 2, y: img.height / 2)?.usingColorSpace(.sRGB)
                return String(format: "r%.2f g%.2f b%.2f", c?.redComponent ?? -1, c?.greenComponent ?? -1, c?.blueComponent ?? -1)
            }
            lines.append("필터 없음: \(try await center(SCContentFilter(display: d, excludingWindows: [])))")
            if let me {
                lines.append("우리 앱 제외: \(try await center(SCContentFilter(display: d, excludingApplications: [me], exceptingWindows: [])))")
                // 목록을 받은 뒤 새로 만든 창도 빠지는지
                let p2 = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
                p2.level = .screenSaver; p2.backgroundColor = .green; p2.isOpaque = true
                p2.orderFrontRegardless(); p2.displayIfNeeded()
                try? await Task.sleep(nanoseconds: 200_000_000)
                lines.append("목록 뒤 새 창(초록)도 제외: \(try await center(SCContentFilter(display: d, excludingApplications: [me], exceptingWindows: [])))")
                p2.close()
            }
        } catch { lines.append("오류 \(error)") }
        panel.close()
        try? lines.joined(separator: "\n").write(toFile: out, atomically: true, encoding: .utf8)
        NSApp.terminate(nil)
    }
}
