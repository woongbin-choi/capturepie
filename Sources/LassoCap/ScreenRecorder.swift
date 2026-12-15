import AppKit
import AVFoundation
import ScreenCaptureKit

/// 녹화 영역·출력 크기 계산 (화면 없이 검증할 수 있게 따로 둔다)
enum RecordGeometry {
    /// H.264 가 무리 없이 받는 최대 크기. 이보다 크면 비율을 지켜 줄인다(5K 화면 전체 등).
    static let maxPixels = CGSize(width: 3840, height: 2160)

    /// 화면 안 영역(point, 좌하단 원점) → ScreenCaptureKit sourceRect(point, 좌상단 원점). 화면 밖은 잘라낸다.
    static func sourceRect(_ r: CGRect, displaySize: CGSize) -> CGRect {
        let c = r.intersection(CGRect(origin: .zero, size: displaySize)).integral
        guard !c.isNull else { return .zero }
        return CGRect(x: c.minX, y: displaySize.height - c.maxY, width: c.width, height: c.height)
    }

    /// 영상 픽셀 크기: Retina 배율을 곱하고, 최대 크기 안으로 줄이고, 짝수로 맞춘다(H.264 요구).
    static func outputSize(points: CGSize, scale: CGFloat, max: CGSize = maxPixels) -> (width: Int, height: Int) {
        var w = points.width * scale, h = points.height * scale
        let fit = min(1, max.width / w, max.height / h)
        w *= fit; h *= fit
        func even(_ v: CGFloat) -> Int { Swift.max(2, Int(v / 2) * 2) }
        return (even(w), even(h))
    }

    /// "0:07", "1:05"
    static func clock(_ t: TimeInterval) -> String {
        let s = Swift.max(0, Int(t))
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

enum RecordError: LocalizedError {
    case noDisplay, writer(String), tooSmall
    var errorDescription: String? {
        switch self {
        case .noDisplay: return "녹화할 화면을 찾지 못했습니다."
        case .writer(let m): return "영상 파일을 만들지 못했습니다. (\(m))"
        case .tooSmall: return "녹화 영역이 너무 작습니다."
        }
    }
}

/// 화면 일부를 MP4(H.264, 30fps, 소리 없음)로 녹화한다. 우리 앱 창(녹화 테두리·알림)은 영상에서 뺀다.
final class ScreenRecorder: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    static let shared = ScreenRecorder()
    /// 이 시간이 지나면 앱이 알아서 멈춘다
    static let maxDuration: TimeInterval = 120

    /// 영상 쓰기는 이 큐에서만 만진다(스트림 콜백도 이 큐로 온다)
    private let queue = DispatchQueue(label: "lassocap.record")
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var sessionStarted = false
    private var lastPTS = CMTime.invalid
    private var fileURL: URL?
    private var frames = 0

    // 아래 셋은 메인 스레드에서만 만진다
    private var stream: SCStream?
    private(set) var startDate: Date?
    var isRecording: Bool { startDate != nil }
    /// 녹화가 스스로 끊겼을 때(화면 분리 등) 불린다
    var onUnexpectedStop: ((Error) -> Void)?

    /// 저장 폴더: ~/Movies/LassoCap
    static var folder: URL {
        FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first!
            .appendingPathComponent("LassoCap", isDirectory: true)
    }

    static func newFileURL(date: Date = Date()) -> URL {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return folder.appendingPathComponent("LassoCap \(f.string(from: date)).mp4")
    }

    /// rect: 그 화면 안의 영역(point, 좌하단 원점). screenSize·scale 은 그 화면 것.
    @MainActor
    func start(displayID: CGDirectDisplayID, rect: CGRect, screenSize: CGSize, scale: CGFloat,
               to url: URL = ScreenRecorder.newFileURL()) async throws {
        guard !isRecording else { return }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else { throw RecordError.noDisplay }
        let me = content.applications.first { $0.processID == getpid() }
        let filter = me.map { SCContentFilter(display: display, excludingApplications: [$0], exceptingWindows: []) }
            ?? SCContentFilter(display: display, excludingWindows: [])

        let source = RecordGeometry.sourceRect(rect, displaySize: screenSize)
        guard source.width >= 16, source.height >= 16 else { throw RecordError.tooSmall }
        let size = RecordGeometry.outputSize(points: source.size, scale: scale)
        let cfg = SCStreamConfiguration()
        cfg.sourceRect = source
        cfg.width = size.width
        cfg.height = size.height
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        cfg.showsCursor = true
        cfg.pixelFormat = kCVPixelFormatType_32BGRA
        cfg.queueDepth = 6

        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: url)
        let writer: AVAssetWriter
        do { writer = try AVAssetWriter(outputURL: url, fileType: .mp4) } catch { throw RecordError.writer(error.localizedDescription) }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: size.width,
            AVVideoHeightKey: size.height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: max(2_000_000, size.width * size.height * 3),
                AVVideoExpectedSourceFrameRateKey: 30,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
            ],
        ])
        input.expectsMediaDataInRealTime = true
        guard writer.canAdd(input) else { throw RecordError.writer("입력 추가 실패") }
        writer.add(input)
        guard writer.startWriting() else { throw RecordError.writer(writer.error?.localizedDescription ?? "시작 실패") }

        queue.sync {
            self.writer = writer
            self.input = input
            self.sessionStarted = false
            self.lastPTS = .invalid
            self.fileURL = url
            self.frames = 0
        }
        let stream = SCStream(filter: filter, configuration: cfg, delegate: self)
        do {
            try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
            try await stream.startCapture()
        } catch {
            queue.sync { self.writer?.cancelWriting(); self.writer = nil; self.input = nil }
            try? FileManager.default.removeItem(at: url)
            throw error
        }
        self.stream = stream
        startDate = Date()
    }

    /// 멈추고 파일을 마무리한다. 한 프레임도 못 받았으면 nil.
    @MainActor
    func stop() async -> (url: URL, duration: TimeInterval, frames: Int)? {
        guard let stream else { return nil }
        self.stream = nil
        let began = startDate ?? Date()
        startDate = nil
        try? await stream.stopCapture()
        let elapsed = Date().timeIntervalSince(began)
        let state = queue.sync { () -> (AVAssetWriter?, AVAssetWriterInput?, Bool, CMTime, URL?, Int) in
            defer { self.writer = nil; self.input = nil; self.fileURL = nil }
            return (self.writer, self.input, self.sessionStarted, self.lastPTS, self.fileURL, self.frames)
        }
        guard let writer = state.0, let input = state.1, let url = state.4 else { return nil }
        guard state.2, state.3.isValid else {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        // 화면이 멈춰 있으면 새 프레임이 오지 않는다. 누른 시각까지 마지막 화면을 이어 영상 길이를 맞춘다.
        let now = CMClockGetTime(CMClockGetHostTimeClock())
        let gap = CMTimeGetSeconds(CMTimeSubtract(now, state.3))
        let end = gap >= 0 && gap < ScreenRecorder.maxDuration + 10 ? now : state.3
        input.markAsFinished()
        writer.endSession(atSourceTime: end)
        await writer.finishWriting()
        guard writer.status == .completed else {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        return (url, elapsed, state.5)
    }

    // MARK: SCStreamOutput / SCStreamDelegate (queue 위에서 불림)

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sb.isValid, let writer, let input, writer.status == .writing else { return }
        // 화면이 그대로면 '빈' 프레임이 온다. 실제 그림이 있는 프레임만 쓴다.
        guard let atts = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = atts.first?[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sb)
        if !sessionStarted {
            writer.startSession(atSourceTime: pts)
            sessionStarted = true
        }
        if input.isReadyForMoreMediaData, input.append(sb) {
            lastPTS = pts
            frames += 1
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        Task { @MainActor in self.onUnexpectedStop?(error) }
    }
}

/// 녹화 중인 영역을 둘러싸는 빨간 점선. 우리 앱 창이라 영상에는 찍히지 않고,
/// OverlayWindow 를 이어받아 녹화 중에 찍는 캡처에도 남지 않는다. 마우스는 그대로 통과한다.
final class RecordBorderWindow: OverlayWindow {
    static let inset: CGFloat = 3

    /// frame: 녹화 영역(전역 Cocoa 좌표)
    static func show(around frame: CGRect) -> RecordBorderWindow {
        let f = frame.insetBy(dx: -inset, dy: -inset)
        let w = RecordBorderWindow(contentRect: f, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = false
        w.ignoresMouseEvents = true
        w.level = .statusBar
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        w.isReleasedWhenClosed = false
        w.animationBehavior = .none
        w.contentView = BorderView(frame: NSRect(origin: .zero, size: f.size))
        w.orderFrontRegardless()
        return w
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    private final class BorderView: NSView {
        override func draw(_ dirtyRect: NSRect) {
            let p = NSBezierPath(rect: bounds.insetBy(dx: 1.5, dy: 1.5))
            p.lineWidth = 2
            NSColor(white: 0, alpha: 0.5).setStroke()
            p.stroke()
            p.setLineDash([8, 5], count: 2, phase: 0)
            NSColor(srgbRed: 1, green: 0.2, blue: 0.2, alpha: 1).setStroke()
            p.stroke()
        }
    }
}
