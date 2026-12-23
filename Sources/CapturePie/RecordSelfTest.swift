import AppKit
import AVFoundation

/// `CapturePie --selftest-record <폴더>` : 주 화면 가운데를 실제로 2초 녹화하고, 만들어진 MP4 의 길이·크기·코덱을 확인한다.
/// 화면 기록 권한이 있어야 하므로 기본 셀프테스트와 따로 둔다.
enum RecordSelfTest {
    @MainActor
    static func run(dir: String) async -> Int32 {
        _ = NSApplication.shared
        var failures: Int32 = 0
        func report(_ ok: Bool, _ name: String) {
            if !ok { failures += 1 }
            print("\(ok ? "PASS" : "FAIL") 녹화 \(name)")
        }
        guard let screen = NSScreen.main else { print("FAIL 녹화 화면 없음"); return 1 }
        let rect = CGRect(x: 100, y: 100, width: 401, height: 301)   // 홀수 → 짝수로 맞춰지는지도 본다
        let url = URL(fileURLWithPath: dir).appendingPathComponent("record-test.mp4")

        // 화면이 바뀌도록 영역 위에 깜빡이는 창을 띄운다(우리 앱 창은 영상에서 빠지므로 '바뀌는 화면'은 아니지만,
        // 화면이 그대로여도 멈춘 시각까지 길이가 채워지는지 함께 확인된다)
        do {
            try await ScreenRecorder.shared.start(displayID: screen.displayID, rect: rect, screenSize: screen.frame.size,
                                                  scale: screen.backingScaleFactor, to: url)
        } catch {
            print("FAIL 녹화 시작: \(error.localizedDescription)")
            return 1
        }
        report(ScreenRecorder.shared.isRecording, "시작하면 녹화 중 상태")
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        let result = await ScreenRecorder.shared.stop()
        report(!ScreenRecorder.shared.isRecording, "멈추면 녹화 중 아님")
        guard let result else { print("FAIL 녹화 파일이 만들어지지 않음"); return failures + 1 }
        report(result.url == url && FileManager.default.fileExists(atPath: url.path), "파일 생성 \(url.lastPathComponent)")

        let asset = AVURLAsset(url: url)
        let duration = (try? await asset.load(.duration)).map(CMTimeGetSeconds) ?? 0
        report(duration > 1.5 && duration < 3.0, String(format: "영상 길이 %.2f초(약 2초)", duration))
        let track = try? await asset.loadTracks(withMediaType: .video).first
        let size = (try? await track?.load(.naturalSize)) ?? .zero
        let want = RecordGeometry.outputSize(points: rect.size, scale: screen.backingScaleFactor)
        report(Int(size.width) == want.width && Int(size.height) == want.height,
               "크기 \(Int(size.width))×\(Int(size.height)) (기대 \(want.width)×\(want.height))")
        let audio = (try? await asset.loadTracks(withMediaType: .audio)) ?? []
        report(audio.isEmpty, "소리 트랙 없음")
        let codec = (try? await track?.load(.formatDescriptions))?.first.map { CMFormatDescriptionGetMediaSubType($0) }
        report(codec == kCMVideoCodecType_H264, "H.264 코덱")
        report(await ScreenRecorder.shared.stop() == nil, "두 번 멈춰도 안전")
        // 눈으로 확인용: 1초 지점 그림
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        if let img = try? await gen.image(at: CMTime(seconds: 1, preferredTimescale: 600)).image,
           let png = NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:]) {
            try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("record-frame.png"))
            report(img.width == want.width, "1초 지점 그림 읽힘 (record-frame.png)")
        } else {
            report(false, "1초 지점 그림 읽힘")
        }
        print("frames=\(result.frames) duration=\(result.duration)")
        return failures
    }
}
