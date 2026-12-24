import AppKit

/// 창 캡처(⌥7)용: 지금 화면에 보이는 일반 창들의 자리.
/// 창 이름은 읽지 않으므로 화면 기록 권한과 상관없이 자리(bounds)만 쓴다.
enum WindowFinder {
    /// 이보다 작은 창(툴팁·작은 패널 조각)은 고르지 않는다
    static let minSide: CGFloat = 40

    /// 보이는 일반 창(맨 앞 것부터)을 Cocoa 전역 좌표(주 화면 좌하단 원점)로. 우리 앱 창은 뺀다.
    static func visibleWindows(excludingPID pid: pid_t = getpid()) -> [CGRect] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return [] }
        let primaryHeight = NSScreen.screens.first { $0.frame.origin == .zero }?.frame.height
            ?? NSScreen.screens.first?.frame.height ?? 0
        return list.compactMap { info -> CGRect? in
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  (info[kCGWindowOwnerPID as String] as? pid_t) != pid,
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let dict = info[kCGWindowBounds as String] as? NSDictionary,
                  let cg = CGRect(dictionaryRepresentation: dict),
                  cg.width >= minSide, cg.height >= minSide
            else { return nil }
            return cocoaRect(fromCG: cg, primaryHeight: primaryHeight)
        }
    }

    /// p(Cocoa 전역 좌표)를 덮고 있는 맨 앞 일반 창의 앱. 우리 앱 창은 뺀다.
    static func owner(at p: CGPoint) -> pid_t? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return nil }
        let top = NSScreen.screens.first { $0.frame.origin == .zero }?.frame.height ?? NSScreen.screens.first?.frame.height ?? 0
        for info in list {
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != getpid(),
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let dict = info[kCGWindowBounds as String] as? NSDictionary, let cg = CGRect(dictionaryRepresentation: dict),
                  cg.width >= minSide, cg.height >= minSide, cocoaRect(fromCG: cg, primaryHeight: top).contains(p) else { continue }
            return pid
        }
        return nil
    }

    /// CoreGraphics 전역 좌표(주 화면 좌상단 원점, 아래로 +)를 Cocoa 전역 좌표(좌하단 원점, 위로 +)로
    static func cocoaRect(fromCG r: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
    }

    /// p 를 덮고 있는 맨 앞 창. rects 는 앞에서 뒤 순서.
    static func topmost(at p: CGPoint, in rects: [CGRect]) -> CGRect? {
        rects.first { $0.contains(p) }
    }
}
