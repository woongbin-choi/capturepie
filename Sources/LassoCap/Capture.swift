import AppKit
import ScreenCaptureKit

struct ScreenShot {
    let screen: NSScreen
    let image: CGImage
}

enum ScreenGrabber {
    /// 디스플레이 목록은 모니터 연결이 바뀔 때만 다시 받는다 (매번 받으면 20~40ms).
    @MainActor private static var cachedContent: SCShareableContent?
    @MainActor private static var observer: NSObjectProtocol?

    @MainActor
    private static func content(refresh: Bool = false) async throws -> SCShareableContent {
        if observer == nil {
            observer = NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { cachedContent = nil }
            }
        }
        if !refresh, let c = cachedContent { return c }
        let c = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        cachedContent = c
        return c
    }

    /// 앱을 켤 때 미리 받아 두어 첫 캡처도 빠르게
    @MainActor
    static func warmUp() {
        Task { @MainActor in _ = try? await content() }
    }

    /// 모든 디스플레이를 지금 상태로 찍는다. 디스플레이마다 동시에 찍는다. 화면 기록 권한이 없으면 throw.
    @MainActor
    static func captureAll() async throws -> [ScreenShot] {
        var content = try await content()
        let screens = NSScreen.screens
        if screens.contains(where: { s in !content.displays.contains { $0.displayID == s.displayID } }) {
            content = try await self.content(refresh: true)   // 목록이 낡았으면 한 번 새로 받는다
        }
        var jobs: [(index: Int, filter: SCContentFilter, cfg: SCStreamConfiguration)] = []
        for (i, screen) in screens.enumerated() {
            guard let display = content.displays.first(where: { $0.displayID == screen.displayID }) else { continue }
            let cfg = SCStreamConfiguration()
            let scale = screen.backingScaleFactor
            cfg.width = Int(screen.frame.width * scale)
            cfg.height = Int(screen.frame.height * scale)
            cfg.showsCursor = false
            cfg.captureResolution = .best
            jobs.append((i, SCContentFilter(display: display, excludingWindows: []), cfg))
        }
        let images = try await withThrowingTaskGroup(of: (Int, CGImage).self) { group in
            for job in jobs {
                let (i, filter, cfg) = job
                group.addTask { (i, try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)) }
            }
            var out: [Int: CGImage] = [:]
            for try await (i, img) in group { out[i] = img }
            return out
        }
        return screens.indices.compactMap { i in images[i].map { ScreenShot(screen: screens[i], image: $0) } }
    }
}

enum Cropper {
    /// 화면 이미지에서 clip 모양만 잘라 강조선을 합성한다. 좌표는 화면 point(좌하단 원점).
    static func render(screenImage: CGImage, screenSize: CGSize, clip: CGPath,
                       strokes: [Stroke], fillWhite: Bool) -> CGImage? {
        let scale = CGFloat(screenImage.width) / screenSize.width
        let bbox = clip.boundingBoxOfPath
            .intersection(CGRect(origin: .zero, size: screenSize))
            .integral
        guard !bbox.isNull, bbox.width >= 1, bbox.height >= 1 else { return nil }
        let w = Int((bbox.width * scale).rounded())
        let h = Int((bbox.height * scale).rounded())
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        ctx.interpolationQuality = .high
        if fillWhite {
            ctx.setFillColor(CGColor(gray: 1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        }
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: -bbox.minX, y: -bbox.minY)
        ctx.addPath(clip)
        ctx.clip()
        ctx.draw(screenImage, in: CGRect(origin: .zero, size: screenSize))
        Annotations.draw(strokes, in: ctx)
        return ctx.makeImage()
    }
}

enum ClipboardWriter {
    /// PNG + TIFF 를 함께 올린다(앱마다 읽는 형식이 달라서). pointScale 은 Retina 배율.
    static func write(_ image: CGImage, pointScale: CGFloat, to pb: NSPasteboard = .general) {
        let rep = NSBitmapImageRep(cgImage: image)
        rep.size = NSSize(width: CGFloat(image.width) / pointScale, height: CGFloat(image.height) / pointScale)
        pb.clearContents()
        if let png = rep.representation(using: .png, properties: [:]) { pb.setData(png, forType: .png) }
        if let tiff = rep.tiffRepresentation { pb.setData(tiff, forType: .tiff) }
    }
}
