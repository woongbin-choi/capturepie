import AppKit
import ApplicationServices

/// 자동 스크롤로 굴릴 앱(틀 가운데 아래에 있는 창의 앱).
/// macOS 27.3 부터는 앱마다 따로 허용받을 수 있어, Mac 전체 제어를 허용하지 않아도 그 앱만 굴릴 수 있다.
struct ScrollTarget: Equatable {
    var pid: pid_t
    var bundleID: String?
    var name: String

    /// p: Cocoa 전역 좌표
    static func at(_ p: CGPoint) -> ScrollTarget? {
        guard let pid = WindowFinder.owner(at: p), let app = NSRunningApplication(processIdentifier: pid) else { return nil }
        return ScrollTarget(pid: pid, bundleID: app.bundleIdentifier, name: app.localizedName ?? "이 앱")
    }
}

@MainActor
enum ScrollPermission {
    enum Level { case none, app, all }

    private static let promptKey = "AXTrustedCheckOptionPrompt"

    static func level(for target: ScrollTarget?) -> Level {
        if CGPreflightPostEventAccess() { return .all }
        if #available(macOS 27.3, *) {
            if trusted(kAXTrustedCheckTargetAllApplications as String) { return .all }
            if let id = target?.bundleID, trusted(id) { return .app }
        }
        return .none
    }

    /// 설정 창에 보일 상태: 한 앱이라도 허용됐는지
    static var any: Bool { CGPreflightPostEventAccess() || AXIsProcessTrusted() }

    /// 허용을 청한다. macOS 27.2 까지는 시스템 창이 뜬다.
    /// 27.3 부터는 보조 기술 자격(com.apple.developer.assistive-technology)이 없는 앱에는 창이 뜨지 않으므로(기록에 notEntitled)
    /// 부른 뒤에 직접 켜는 길을 안내해야 한다.
    static func request(for target: ScrollTarget?) {
        var options: [String: Any] = [promptKey: true]
        if #available(macOS 27.3, *), let id = target?.bundleID {
            options[kAXTrustedCheckOptionTargetBundleIdentifier as String] = id
        }
        _ = AXIsProcessTrustedWithOptions(options as CFDictionary)
    }

    private static var watch: Timer?

    /// 설정을 연 뒤 5분 동안 허용됐는지 살펴 한 번 알린다.
    static func waitForGrant(_ target: ScrollTarget?, from before: Level, done: @escaping @MainActor () -> Void) {
        watch?.invalidate()
        let end = Date().addingTimeInterval(300)
        watch = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { _ in
            MainActor.assumeIsolated {
                let now = level(for: target), granted = now != before && now != .none
                guard granted || Date() > end else { return }
                watch?.invalidate()
                watch = nil
                if granted { done() }
            }
        }
    }

    @available(macOS 27.3, *)
    private static func trusted(_ id: String) -> Bool {
        AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionTargetBundleIdentifier as String: id] as CFDictionary)
    }

    /// 시스템 설정에서 부르는 이름
    static var paneName: String {
        if #available(macOS 27.3, *) { return "시스템 및 앱 보호 기능 오버라이드" }
        return "손쉬운 사용"
    }
}

/// 한 앱만 허용받았을 때 쓰는 방법: 휠 신호 대신 그 창의 세로 스크롤 막대를 옮긴다.
@MainActor
final class ScrollBarDriver {
    private let area: AXUIElement
    private let bar: AXUIElement
    private var offset: CGFloat
    private var range: CGFloat
    private var ticks = 0

    /// point: CoreGraphics 전역 좌표(좌상단 원점). 옮길 수 있는 스크롤 막대가 없으면 nil.
    init?(pid: pid_t, point: CGPoint) {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &hit) == .success else { return nil }
        var next = hit
        for _ in 0..<60 {
            guard let e = next else { break }
            if Self.string(e, kAXRoleAttribute) == kAXScrollAreaRole, let bar = Self.element(e, kAXVerticalScrollBarAttribute),
               let range = Self.range(of: e), let value = Self.number(bar) {
                var settable = DarwinBoolean(false)
                if AXUIElementIsAttributeSettable(bar, kAXValueAttribute as CFString, &settable) == .success, settable.boolValue {
                    (self.area, self.bar, self.range, self.offset) = (e, bar, range, value * range)
                    return
                }
            }
            next = Self.element(e, kAXParentAttribute)
        }
        return nil
    }

    func scroll(by d: CGFloat) {
        ticks += 1
        // 굴리는 동안 늘어나는 페이지: 가끔 길이를 다시 잰다
        if ticks % 30 == 0, let r = Self.range(of: area) { range = r }
        offset = min(offset + d, range)
        AXUIElementSetAttributeValue(bar, kAXValueAttribute as CFString, NSNumber(value: Double(offset / range)))
    }

    /// 굴릴 수 있는 길이 = 내용 높이 - 보이는 높이
    private static func range(of area: AXUIElement) -> CGFloat? {
        guard let view = height(area) else { return nil }
        var v: CFTypeRef?
        var tall = height(area, "AXContentSize") ?? 0
        if tall <= view, AXUIElementCopyAttributeValue(area, kAXContentsAttribute as CFString, &v) == .success {
            tall = (v as? [AXUIElement])?.compactMap { height($0) }.max() ?? 0
        }
        return tall > view + 1 ? tall - view : nil
    }

    private static func height(_ e: AXUIElement, _ key: String = kAXSizeAttribute) -> CGFloat? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, key as CFString, &v) == .success, let v,
              CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var s = CGSize.zero
        return AXValueGetValue(v as! AXValue, .cgSize, &s) ? s.height : nil
    }

    private static func element(_ e: AXUIElement, _ key: String) -> AXUIElement? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, key as CFString, &v) == .success, let v,
              CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }

    private static func string(_ e: AXUIElement, _ key: String) -> String? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, key as CFString, &v) == .success ? v as? String : nil
    }

    private static func number(_ e: AXUIElement) -> CGFloat? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, kAXValueAttribute as CFString, &v) == .success else { return nil }
        return (v as? NSNumber).map { CGFloat($0.doubleValue) }
    }
}
