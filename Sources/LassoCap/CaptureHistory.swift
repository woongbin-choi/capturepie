import AppKit

extension NSScreen {
    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID) ?? 0
    }
}

/// 마지막으로 잡은 영역 (⇧6 같은 영역 다시 캡처용). 좌표는 그 화면의 point(좌하단 원점).
struct CaptureRegion {
    let displayID: CGDirectDisplayID
    let path: CGPath
    let shape: ShapeKind
}

/// 복사한 이미지 한 장. 메모리를 아끼려고 PNG 로 들고 있다.
struct CaptureRecord {
    let id = UUID()
    let png: Data
    let pixelSize: CGSize
    let scale: CGFloat
    let title: String
    let date: Date

    var image: CGImage? { NSBitmapImageRep(data: png)?.cgImage }
    var detail: String {
        "\(title) · \(Int((pixelSize.width / scale).rounded())) × \(Int((pixelSize.height / scale).rounded()))"
    }
}

/// 최근에 복사한 캡처 기록. 앱을 끄면 사라진다(디스크에 남기지 않음).
final class CaptureHistory {
    static let shared = CaptureHistory()
    static let limit = 10

    private(set) var items: [CaptureRecord] = []   // 최신이 앞
    private(set) var lastRegion: CaptureRegion?
    /// lastRegion 으로 찍은 결과(⇧6 의 '전' 이미지)
    private(set) var lastRegionRecord: CaptureRecord?

    init() {}

    @discardableResult
    func add(_ image: CGImage, scale: CGFloat, title: String, region: CaptureRegion? = nil, date: Date = Date()) -> CaptureRecord? {
        let rep = NSBitmapImageRep(cgImage: image)
        guard let png = rep.representation(using: .png, properties: [:]) else { return nil }
        let rec = CaptureRecord(png: png, pixelSize: CGSize(width: image.width, height: image.height),
                                scale: scale, title: title, date: date)
        items.insert(rec, at: 0)
        if items.count > CaptureHistory.limit { items.removeLast(items.count - CaptureHistory.limit) }
        if let region {
            lastRegion = region
            lastRegionRecord = rec
        }
        return rec
    }

    func record(id: UUID) -> CaptureRecord? { items.first { $0.id == id } }

    func clear() {
        items.removeAll()
        lastRegion = nil
        lastRegionRecord = nil
    }

    /// 메뉴에 쓰는 작은 미리보기 (높이 36pt, 너비는 비율대로 최대 96pt)
    static func thumbnail(_ rec: CaptureRecord) -> NSImage? {
        guard let img = rec.image else { return nil }
        let w = rec.pixelSize.width, h = rec.pixelSize.height
        guard w > 0, h > 0 else { return nil }
        let th: CGFloat = 36
        let tw = min(96, max(20, th * w / h))
        return NSImage(size: NSSize(width: tw, height: th), flipped: false) { r in
            let fit = min(r.width / w, r.height / h)
            let dw = w * fit, dh = h * fit
            let dst = NSRect(x: (r.width - dw) / 2, y: (r.height - dh) / 2, width: dw, height: dh)
            NSGraphicsContext.current?.imageInterpolation = .high
            NSImage(cgImage: img, size: .zero).draw(in: dst)
            NSColor(white: 0.5, alpha: 0.5).setStroke()
            NSBezierPath(rect: dst.insetBy(dx: 0.25, dy: 0.25)).stroke()
            return true
        }
    }

    static func timeLabel(_ d: Date, now: Date = Date()) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ko_KR")
        f.dateFormat = Calendar.current.isDate(d, inSameDayAs: now) ? "HH:mm" : "M/d HH:mm"
        return f.string(from: d)
    }
}
