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
    /// 마지막으로 막을 어떻게 뺐는지 (속도 측정용)
    @MainActor static var lastExcludeMode = ""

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
    /// excludingOverlay: 미리 띄운 오버레이(우리 앱 창)를 빼고 찍는다. 오버레이가 아닌 우리 창
    /// (합치기·설정 창, 메뉴바 아이콘)은 평소처럼 찍히도록 예외로 둔다.
    static func captureAll(excludingOverlay: Bool = false) async throws -> [ScreenShot] {
        var content = try await content()
        let screens = NSScreen.screens
        if screens.contains(where: { s in !content.displays.contains { $0.displayID == s.displayID } }) {
            content = try await self.content(refresh: true)   // 목록이 낡았으면 한 번 새로 받는다
        }
        var selfApp: SCRunningApplication?
        var keepWindows: [SCWindow] = []
        if excludingOverlay {
            let pid = ProcessInfo.processInfo.processIdentifier
            // 메뉴바 아이콘 창은 목록에 없을 수 있어 새로 받을 이유로 치지 않는다.
            // 메뉴바 아이콘 창의 windowNumber 는 CGWindowID 범위를 넘을 수 있어 exactly 로 걸러낸다(그냥 바꾸면 앱이 죽는다).
            let keep = NSApp.windows.filter { $0.isVisible && !($0 is OverlayWindow) }
            let keepIDs = Set(keep.compactMap { CGWindowID(exactly: $0.windowNumber) })
            let mustIDs = Set(keep.filter { !String(describing: type(of: $0)).contains("StatusBar") }
                .compactMap { CGWindowID(exactly: $0.windowNumber) })
            func resolve(_ c: SCShareableContent) -> Bool {
                selfApp = c.applications.first { $0.processID == pid }
                keepWindows = c.windows.filter { keepIDs.contains($0.windowID) }
                return selfApp != nil && mustIDs.isSubset(of: Set(keepWindows.map(\.windowID)))
            }
            if !resolve(content) {
                content = try await self.content(refresh: true)   // 우리 앱·창이 목록에 없으면 새로 받는다
                _ = resolve(content)
            }
            lastExcludeMode = selfApp != nil ? "앱 제외" : "막 숨김"
        }
        // 그래도 우리 앱을 못 찾으면 찍는 동안만 막을 투명하게 해서 막이 찍히지 않게 한다
        let hidden = excludingOverlay && selfApp == nil
            ? NSApp.windows.filter { $0 is OverlayWindow && $0.isVisible && $0.alphaValue > 0 } : []
        hidden.forEach { $0.alphaValue = 0 }
        defer { hidden.forEach { $0.alphaValue = 1 } }
        if !hidden.isEmpty { try? await Task.sleep(nanoseconds: 20_000_000) }   // 창서버에 반영될 시간
        var jobs: [(index: Int, filter: SCContentFilter, cfg: SCStreamConfiguration)] = []
        for (i, screen) in screens.enumerated() {
            guard let display = content.displays.first(where: { $0.displayID == screen.displayID }) else { continue }
            let cfg = SCStreamConfiguration()
            let scale = screen.backingScaleFactor
            cfg.width = Int(screen.frame.width * scale)
            cfg.height = Int(screen.frame.height * scale)
            cfg.showsCursor = false
            cfg.captureResolution = .best
            let filter = selfApp.map { SCContentFilter(display: display, excludingApplications: [$0], exceptingWindows: keepWindows) }
                ?? SCContentFilter(display: display, excludingWindows: [])
            jobs.append((i, filter, cfg))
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
    /// clip 을 잘랐을 때 결과 이미지가 차지하는 자리
    static func box(of clip: CGPath, in screenSize: CGSize) -> CGRect {
        clip.boundingBoxOfPath.intersection(CGRect(origin: .zero, size: screenSize)).integral
    }

    /// 회전한 그림처럼 화면의 일부(rect)에 놓인 image 를 clip 으로 잘랐을 때의 자리. 픽셀 경계에 맞춰 다시 그려도 흐려지지 않는다.
    static func box(of clip: CGPath, image: CGImage, in rect: CGRect) -> CGRect {
        let s = CGFloat(image.width) / rect.width, r = clip.boundingBoxOfPath.intersection(rect)
        guard !r.isNull else { return r }
        // 좌표 계산의 미세한 오차로 한 픽셀이 더 붙지 않게 조금 봐준다
        let x0 = ((r.minX - rect.minX) * s + 0.01).rounded(.down), x1 = ((r.maxX - rect.minX) * s - 0.01).rounded(.up)
        let y0 = ((r.minY - rect.minY) * s + 0.01).rounded(.down), y1 = ((r.maxY - rect.minY) * s - 0.01).rounded(.up)
        return CGRect(x: rect.minX + x0 / s, y: rect.minY + y0 / s, width: (x1 - x0) / s, height: (y1 - y0) / s)
    }

    /// 왼쪽(반시계)으로 90° 돌린 그림. 픽셀을 그대로 옮겨 여러 번 돌려도 화질이 그대로다.
    static func rotatedLeft(_ image: CGImage) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: image.height, height: image.width, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .none
        ctx.concatenate(CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: CGFloat(image.height), ty: 0))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return ctx.makeImage()
    }

    /// 화면 이미지에서 clip 모양만 잘라 강조선을 합성한다. 좌표는 화면 point(좌하단 원점).
    /// imageRect: 그림이 화면 전체가 아니라 일부에 놓였을 때(회전한 뒤) 그 자리.
    static func render(screenImage: CGImage, screenSize: CGSize, imageRect: CGRect? = nil, clip: CGPath,
                       strokes: [Stroke], fillWhite: Bool, watermark: Watermark? = nil) -> CGImage? {
        let area = imageRect ?? CGRect(origin: .zero, size: screenSize)
        let scale = CGFloat(screenImage.width) / area.width
        let bbox = imageRect.map { box(of: clip, image: screenImage, in: $0) } ?? box(of: clip, in: screenSize)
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
        ctx.draw(screenImage, in: area)
        Annotations.draw(strokes, in: ctx)
        watermark?.draw(in: ctx, area: bbox, shape: clip, scale: scale)
        return ctx.makeImage()
    }
}

enum CaptureFile {
    /// PNG 로 저장한다. 같은 이름이 있으면 덮어쓰지 않고 뒤에 번호를 붙인다. 저장한 자리를 돌려준다.
    static func save(_ image: CGImage, pointScale: CGFloat, in folder: URL, date: Date = Date()) throws -> URL {
        guard let png = ClipboardWriter.rep(image, pointScale: pointScale).representation(using: .png, properties: [:]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let first = ScreenRecorder.newFileURL(date: date, in: folder, ext: "png")
        for n in 1...99 {
            let url = n == 1 ? first : folder.appendingPathComponent("\(first.deletingPathExtension().lastPathComponent) (\(n)).png")
            do {
                try png.write(to: url, options: .withoutOverwriting)
                return url
            } catch CocoaError.fileWriteFileExists { continue }
        }
        throw CocoaError(.fileWriteFileExists)
    }
}

enum ClipboardWriter {
    /// 크기 정보에 Retina 배율을 담아, 열거나 붙였을 때 화면에서 보던 크기로 나오게 한다.
    static func rep(_ image: CGImage, pointScale: CGFloat) -> NSBitmapImageRep {
        let rep = NSBitmapImageRep(cgImage: image)
        rep.size = NSSize(width: CGFloat(image.width) / pointScale, height: CGFloat(image.height) / pointScale)
        return rep
    }

    /// PNG + TIFF 를 함께 올린다(앱마다 읽는 형식이 달라서). pointScale 은 Retina 배율.
    static func write(_ image: CGImage, pointScale: CGFloat, to pb: NSPasteboard = .general) {
        let rep = rep(image, pointScale: pointScale)
        pb.clearContents()
        if let png = rep.representation(using: .png, properties: [:]) { pb.setData(png, forType: .png) }
        if let tiff = rep.tiffRepresentation { pb.setData(tiff, forType: .tiff) }
    }
}
