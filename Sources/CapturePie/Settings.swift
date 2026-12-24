import AppKit
import Carbon.HIToolbox

/// 단축키로 여는 기능. 순서가 기본 단축키 숫자(1~9, 열 번째는 0)다. 순서를 바꾸면 저장된 단축키 이전(migrateV2toV3)이 틀어지니 새 기능은 끝에 붙인다.
/// fullscreen 은 영역 지정 없이 마우스가 있는 화면 전체를 바로 복사하고,
/// combine 은 캡처가 아니라 이미지 여러 장을 칸에 넣어 합치는 창을 연다.
/// recapture 는 마지막에 잡은 영역을 그대로 다시 찍어 이전 캡처와 나란히 합치기 창에 넣는다.
/// window 는 마우스를 올린 창을 밝혀 두었다가 클릭하면 그 창 자리를 잡는다(드래그하면 사각형).
/// record 는 녹화 창을 열고, 다시 누르면 시작, 녹화 중에 누르면 멈춘다.
/// scroll 은 스크롤 캡처 틀을 열고, 다시 누르면 시작, 찍는 중에 누르면 끝내고 복사한다.
/// recent 는 최근 캡처를 크게 보는 창을 연다.
enum ShapeKind: String, CaseIterable, Codable {
    case fullscreen, rectangle, ellipse, freeform, combine, recapture, window, record, scroll, recent

    var title: String {
        switch self {
        case .fullscreen: return "전체 화면"
        case .rectangle: return "사각형"
        case .ellipse: return "원"
        case .freeform: return "자유형"
        case .combine: return "이미지 합치기"
        case .recapture: return "같은 영역 다시 캡처 (전/후 비교)"
        case .window: return "창"
        case .record: return "화면 녹화"
        case .scroll: return "스크롤 캡처"
        case .recent: return "최근 캡처"
        }
    }

    /// 설정 창 원형 칸에 들어가는 짧은 이름
    var shortTitle: String {
        switch self {
        case .combine: return "합치기"
        case .recapture: return "전/후 비교"
        case .scroll: return "스크롤"
        default: return title
        }
    }

    var symbol: String {
        switch self {
        case .fullscreen: return "display"
        case .rectangle: return "rectangle.dashed"
        case .ellipse: return "circle.dashed"
        case .freeform: return "lasso"
        case .combine: return "rectangle.split.2x1"
        case .recapture: return "arrow.triangle.2.circlepath"
        case .window: return "macwindow"
        case .record: return "video"
        case .scroll: return "scroll"
        case .recent: return "clock.arrow.circlepath"
        }
    }

    var summary: String {
        switch self {
        case .fullscreen: return "마우스가 있는 화면을 통째로 복사합니다."
        case .rectangle: return "드래그한 사각형 영역을 복사합니다."
        case .ellipse: return "드래그한 원 모양으로 복사합니다."
        case .freeform: return "손으로 그린 모양 그대로 복사합니다."
        case .combine: return "이미지 여러 장을 칸에 넣어 한 장으로 만듭니다."
        case .recapture: return "마지막에 잡은 영역을 다시 찍어 이전 캡처와 나란히 놓습니다."
        case .window: return "마우스를 올린 창을 클릭해 복사합니다."
        case .record: return "영역을 맞춰 소리 없는 MP4 로 녹화합니다. 다시 누르면 시작과 멈춤입니다."
        case .scroll: return "틀 안을 직접 굴리거나 자동으로 굴려, 긴 화면을 한 장으로 이어 복사합니다."
        case .recent: return "최근에 캡처한 10장을 크게 보고 다시 복사하거나 저장합니다."
        }
    }

    /// 설정 창·안내에 쓰는 이름
    var menuTitle: String { isCaptureShape ? "\(title) 캡처" : title }

    /// 오버레이에서 숫자로 고를 수 있는 캡처 모양인지
    var isCaptureShape: Bool { self != .combine && self != .recapture && self != .record && self != .scroll && self != .recent }

    var digit: Int { ShapeKind.allCases.firstIndex(of: self)! + 1 }

    /// 이 기능의 숫자 키(열 번째는 0)
    var digitKey: Int { digit % 10 }

    static func fromDigit(_ d: Int) -> ShapeKind? {
        guard d >= 1, d <= allCases.count else { return nil }
        return allCases[d - 1]
    }
}

/// 전역 단축키 한 개. modifiers 는 Carbon 비트(cmdKey, shiftKey ...).
struct KeyCombo: Codable, Equatable {
    var keyCode: UInt32
    var modifiers: UInt32
    var keyLabel: String

    var display: String {
        var s = ""
        if modifiers & UInt32(controlKey) != 0 { s += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { s += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { s += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { s += "⌘" }
        return s + keyLabel
    }

    /// 이 키 입력이 이 단축키인지 (키 위치·수정키 기준)
    func matches(_ event: NSEvent) -> Bool {
        let mods = KeyCombo.carbonModifiers(from: event.modifierFlags.intersection(.deviceIndependentFlagsMask))
        return keyCode == UInt32(event.keyCode) && modifiers == mods
    }

    func sameKeys(as other: KeyCombo) -> Bool {
        keyCode == other.keyCode && modifiers == other.modifiers
    }

    static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var m: UInt32 = 0
        if flags.contains(.command) { m |= UInt32(cmdKey) }
        if flags.contains(.shift) { m |= UInt32(shiftKey) }
        if flags.contains(.option) { m |= UInt32(optionKey) }
        if flags.contains(.control) { m |= UInt32(controlKey) }
        return m
    }

    /// 수정키를 뺀 키 자체의 표시 이름 (⇧1 이 "!", ⌥1 이 "¡" 로 보이지 않게).
    static func label(for event: NSEvent) -> String {
        let special: [UInt16: String] = [
            49: "Space", 36: "↩", 76: "⌤", 48: "⇥", 51: "⌫", 117: "⌦", 53: "⎋",
            123: "←", 124: "→", 125: "↓", 126: "↑", 115: "↖", 119: "↘", 116: "⇞", 121: "⇟",
            122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6",
            98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12",
        ]
        if let s = special[event.keyCode] { return s }
        return asciiLabel(keyCode: event.keyCode) ?? "Key\(event.keyCode)"
    }

    /// 키 위치를 영문 자판 기준 글자로 바꾼다. 한글 입력 상태에서도 "ㅁ" 가 아니라 "A" 로 보이게.
    static func asciiLabel(keyCode: UInt16) -> String? {
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        var deadKeys: UInt32 = 0
        var chars = [UniChar](repeating: 0, count: 4)
        var length = 0
        let st = data.withUnsafeBytes { buf -> OSStatus in
            guard let layout = buf.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return -1 }
            return UCKeyTranslate(layout, keyCode, UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                                  OptionBits(kUCKeyTranslateNoDeadKeysBit), &deadKeys, 4, &length, &chars)
        }
        guard st == noErr, length > 0 else { return nil }
        return String(utf16CodeUnits: chars, count: length).uppercased()
    }
}

/// UserDefaults 에 저장되는 사용자 설정.
final class Settings {
    static let shared = Settings()
    private let d = UserDefaults.standard

    /// 기본값: ⌥1 전체 화면 · ⌥2 사각형 · ⌥3 원 · ⌥4 자유형 · ⌥5 합치기 · ⌥6 전/후 비교 · ⌥7 창 · ⌥8 화면 녹화 · ⌥9 스크롤 캡처 · ⌥0 최근 캡처.
    /// ⌥(윈도우 배열 키보드의 Alt)+숫자는 거의 안 쓰는 특수문자(¡ ™ £ ¢ ∞ §)만 막는다.
    static let defaultHotkeys: [ShapeKind: KeyCombo] = [
        .fullscreen: KeyCombo(keyCode: UInt32(kVK_ANSI_1), modifiers: UInt32(optionKey), keyLabel: "1"),
        .rectangle: KeyCombo(keyCode: UInt32(kVK_ANSI_2), modifiers: UInt32(optionKey), keyLabel: "2"),
        .ellipse: KeyCombo(keyCode: UInt32(kVK_ANSI_3), modifiers: UInt32(optionKey), keyLabel: "3"),
        .freeform: KeyCombo(keyCode: UInt32(kVK_ANSI_4), modifiers: UInt32(optionKey), keyLabel: "4"),
        .combine: KeyCombo(keyCode: UInt32(kVK_ANSI_5), modifiers: UInt32(optionKey), keyLabel: "5"),
        .recapture: KeyCombo(keyCode: UInt32(kVK_ANSI_6), modifiers: UInt32(optionKey), keyLabel: "6"),
        .window: KeyCombo(keyCode: UInt32(kVK_ANSI_7), modifiers: UInt32(optionKey), keyLabel: "7"),
        .record: KeyCombo(keyCode: UInt32(kVK_ANSI_8), modifiers: UInt32(optionKey), keyLabel: "8"),
        .scroll: KeyCombo(keyCode: UInt32(kVK_ANSI_9), modifiers: UInt32(optionKey), keyLabel: "9"),
        .recent: KeyCombo(keyCode: UInt32(kVK_ANSI_0), modifiers: UInt32(optionKey), keyLabel: "0"),
    ]

    /// 저장된 단축키 형식 버전.
    /// 1 이하: 0.1.0(사각형=⇧1, 삼각형 있음) 배치라 새 배치와 겹치므로 통째로 지운다.
    /// 2: ⇧1~6 이 기본값이던 시절. 기본값 그대로인 항목만 지워 ⌥1~6 을 따르게 하고, 직접 바꾼 건 둔다.
    private static let hotkeysVersion = 3

    /// v2 저장값에서 옛 기본값(⇧ + 그 모양의 숫자)과 같은 항목만 뺀다.
    static func migrateV2toV3(saved: [String: KeyCombo]) -> [String: KeyCombo] {
        let digitKeys: [UInt32] = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6].map { UInt32($0) }
        return saved.filter { key, combo in
            guard let kind = ShapeKind(rawValue: key), kind.digit <= digitKeys.count else { return true }
            let old = KeyCombo(keyCode: digitKeys[kind.digit - 1], modifiers: UInt32(shiftKey), keyLabel: "")
            return !combo.sameKeys(as: old)
        }
    }

    private init() {
        let version = d.integer(forKey: "hotkeysVersion")
        if version < 2 {
            d.removeObject(forKey: "hotkeys")
        } else if version == 2, let data = d.data(forKey: "hotkeys"),
                  let saved = try? JSONDecoder().decode([String: KeyCombo].self, from: data) {
            let kept = Settings.migrateV2toV3(saved: saved)
            if kept.isEmpty { d.removeObject(forKey: "hotkeys") }
            else { d.set(try? JSONEncoder().encode(kept), forKey: "hotkeys") }
        }
        if d.object(forKey: "palette") == nil {
            palette = Settings.initialPalette(current: d.string(forKey: "strokeColorHex"))
        }
        if !d.bool(forKey: "wheelRecentAdded") {
            d.set(true, forKey: "wheelRecentAdded")
            if d.object(forKey: "wheelSlots") != nil || d.object(forKey: "wheelCount") != nil {
                (wheelSlots, wheelCount) = Settings.addingRecent(to: wheelSlots, count: wheelCount)
            }
        }
        if version < Settings.hotkeysVersion { d.set(Settings.hotkeysVersion, forKey: "hotkeysVersion") }
    }

    var hotkeys: [ShapeKind: KeyCombo] {
        get {
            var result = Settings.defaultHotkeys
            if let data = d.data(forKey: "hotkeys"),
               let saved = try? JSONDecoder().decode([String: KeyCombo].self, from: data) {
                for (k, v) in saved { if let kind = ShapeKind(rawValue: k) { result[kind] = v } }
                // 나중에 생긴 기능의 기본값이 직접 정해 둔 조합과 겹치면 직접 정한 쪽을 살린다
                for (kind, c) in result where saved[kind.rawValue] == nil && saved.values.contains(where: { $0.sameKeys(as: c) }) { result[kind] = nil }
            }
            return result
        }
        set {
            let raw = Dictionary(uniqueKeysWithValues: newValue.map { ($0.key.rawValue, $0.value) })
            d.set(try? JSONEncoder().encode(raw), forKey: "hotkeys")
        }
    }

    /// 원형 메뉴를 여는 단축키. 기본값 ⌥C(Capture).
    static let defaultWheelHotkey = KeyCombo(keyCode: UInt32(kVK_ANSI_C), modifiers: UInt32(optionKey), keyLabel: "C")

    /// 설정 창에서 바로 고르는 추천 조합. 첫 번째가 기본값이다.
    static let wheelPresets = [
        defaultWheelHotkey,
        KeyCombo(keyCode: UInt32(kVK_ANSI_T), modifiers: UInt32(optionKey), keyLabel: "T"),
        KeyCombo(keyCode: UInt32(kVK_ANSI_T), modifiers: UInt32(cmdKey), keyLabel: "T"),
    ]

    /// 기능 단축키와 겹치면 기능 쪽이 이기고 원형 메뉴는 '없음'이 된다.
    var wheelHotkey: KeyCombo? {
        get {
            let c = d.data(forKey: "wheelHotkey").flatMap { try? JSONDecoder().decode(KeyCombo.self, from: $0) } ?? Settings.defaultWheelHotkey
            return hotkeys.values.contains { $0.sameKeys(as: c) } ? nil : c
        }
        set {
            if let newValue { d.set(try? JSONEncoder().encode(newValue), forKey: "wheelHotkey") }
            else { d.removeObject(forKey: "wheelHotkey") }
        }
    }

    /// 원형 메뉴의 칸 수. 칸 구성은 늘 8칸을 저장하고 앞에서부터 이만큼만 쓴다(줄였다 늘리면 그대로 돌아온다).
    static let wheelCounts = 2...8
    var wheelCount: Int {
        get {
            let n = d.integer(forKey: "wheelCount")
            return Settings.wheelCounts.contains(n) ? n : 8
        }
        set { d.set(newValue, forKey: "wheelCount") }
    }

    /// 처음 구성. 전/후 비교와 스크롤 캡처는 설정에서 끌어다 넣는다.
    static let defaultWheelSlots: [ShapeKind?] = [.fullscreen, .rectangle, .ellipse, .freeform, .combine, .recent, .window, .record]

    /// 직접 꾸민 원에 '최근 캡처'를 한 번 넣어 준다. 보이는 빈 칸이 있으면 거기에, 없으면 한 칸 늘린다. 8칸이 다 찼으면 그대로 둔다.
    static func addingRecent(to slots: [ShapeKind?], count: Int) -> ([ShapeKind?], Int) {
        guard !slots.prefix(count).contains(.recent) else { return (slots, count) }
        var s = slots, n = count
        guard let i = s.prefix(n).firstIndex(of: nil) ?? (n < 8 ? n : nil) else { return (slots, count) }
        if i == n { n += 1 }
        // 숨어 있던 칸의 기능은 다른 숨은 빈 칸으로 옮겨, 칸을 늘리면 다시 나오게 한다
        let pushed = s[i]
        if let old = s.firstIndex(of: .recent) { s[old] = nil }
        s[i] = .recent
        if let pushed, pushed != .recent, let free = s.lastIndex(of: nil), free >= n { s[free] = pushed }
        return (s, n)
    }
    /// 맨 위부터 시계 방향(2칸이면 왼쪽·오른쪽). nil 은 빈 칸이고, 같은 기능은 한 칸에만 있다.
    var wheelSlots: [ShapeKind?] {
        get {
            guard let raw = d.stringArray(forKey: "wheelSlots") else { return Settings.defaultWheelSlots }
            var seen = Set<ShapeKind>()
            return (0..<8).map { i in
                guard raw.indices.contains(i), let k = ShapeKind(rawValue: raw[i]), seen.insert(k).inserted else { return nil }
                return k
            }
        }
        set { d.set(newValue.map { $0?.rawValue ?? "" }, forKey: "wheelSlots") }
    }

    func resetHotkeys() {
        d.removeObject(forKey: "hotkeys")
        wheelHotkey = nil
    }

    /// 하루 한 번 새 버전 확인 (기본 켬)
    var autoCheckUpdates: Bool {
        get { d.object(forKey: "autoCheckUpdates") as? Bool ?? true }
        set { d.set(newValue, forKey: "autoCheckUpdates") }
    }

    var lastUpdateCheck: Date? {
        get { d.object(forKey: "lastUpdateCheck") as? Date }
        set { d.set(newValue, forKey: "lastUpdateCheck") }
    }

    /// 자동 확인으로 이미 알려 준 버전 (같은 버전을 매번 알리지 않게)
    var lastAnnouncedVersion: String? {
        get { d.string(forKey: "lastAnnouncedVersion") }
        set { d.set(newValue, forKey: "lastAnnouncedVersion") }
    }

    var hotkeysPaused: Bool {
        get { d.bool(forKey: "hotkeysPaused") }
        set { d.set(newValue, forKey: "hotkeysPaused") }
    }

    /// 캡처 팔레트의 내 색 4칸(RRGGBB). 순서대로 오버레이에서 숫자 1~4 로 고르고, 설정 창에서 바꾼다.
    static let defaultPalette = ["FF2626", "FFD600", "22C55E", "2F7BFF"]

    /// 색이 8개이던 때 쓰던 색이 4칸에 없으면 1번 칸에 넣어 잃지 않게 한다.
    static func initialPalette(current: String?) -> [String] {
        var p = defaultPalette
        if let current = current?.uppercased(), !p.contains(current) { p[0] = current }
        return p
    }

    var palette: [String] {
        get {
            let saved = d.stringArray(forKey: "palette") ?? []
            return saved.count == Settings.defaultPalette.count ? saved : Settings.defaultPalette
        }
        set { d.set(newValue.map { $0.uppercased() }, forKey: "palette") }
    }

    /// 한 칸의 색을 바꾼다. 지금 쓰는 색이 그 칸이면 같이 바뀐다.
    func setPaletteColor(_ hex: String, at i: Int) {
        var p = palette
        guard p.indices.contains(i) else { return }
        let wasCurrent = p[i] == strokeColorHex
        p[i] = hex.uppercased()
        palette = p
        if wasCurrent || !p.contains(strokeColorHex) { strokeColorHex = hex }
    }

    var arrowStyle: ArrowStyle {
        get { d.string(forKey: "arrowStyle").flatMap(ArrowStyle.init(rawValue:)) ?? .filled }
        set { d.set(newValue.rawValue, forKey: "arrowStyle") }
    }

    /// 저장된 이름을 값으로. 없거나 모르는 이름이면 nil.
    private func choice<T: RawRepresentable>(_ key: String) -> T? where T.RawValue == String { d.string(forKey: key).flatMap(T.init(rawValue:)) }

    /// 도구마다 따로 두는 선 종류(도형끼리는 함께). 캡처 중 F 로 바꾼 값도 여기에 남는다.
    /// 도구별로 나누기 전에 고른 값이 있으면 그것부터 시작한다.
    subscript(pattern tool: AnnotationTool) -> LinePattern {
        get { choice("linePattern.\(tool.slot.rawValue)") ?? choice("linePattern") ?? .solid }
        set { d.set(newValue.rawValue, forKey: "linePattern.\(tool.slot.rawValue)") }
    }

    /// 도구마다 따로 두는 선 굵기
    subscript(weight tool: AnnotationTool) -> LineWeight {
        get { choice("lineWeight.\(tool.slot.rawValue)") ?? choice("lineWeight") ?? .normal }
        set { d.set(newValue.rawValue, forKey: "lineWeight.\(tool.slot.rawValue)") }
    }

    /// 번호·스탬프 크기
    subscript(markSize tool: AnnotationTool) -> MarkSize {
        get { choice("markSize.\(tool.rawValue)") ?? .normal }
        set { d.set(newValue.rawValue, forKey: "markSize.\(tool.rawValue)") }
    }

    var fillStyle: FillStyle {
        get { choice("fillStyle") ?? .none }
        set { d.set(newValue.rawValue, forKey: "fillStyle") }
    }

    var stampKind: StampKind {
        get { choice("stampKind") ?? .check }
        set { d.set(newValue.rawValue, forKey: "stampKind") }
    }

    var spotShape: SpotShape {
        get { choice("spotShape") ?? .box }
        set { d.set(newValue.rawValue, forKey: "spotShape") }
    }

    /// 집중 조명 바깥을 어둡게 하는 정도
    static let spotDimRange: ClosedRange<Double> = 0.3...0.85
    var spotDim: Double {
        get { clamped("spotDim", Settings.spotDimRange, or: 0.55) }
        set { d.set(newValue, forKey: "spotDim") }
    }

    /// 흐림 정도(point). 더 약하면 가린 글자가 읽힐 수 있어 막는다.
    static let blurRange: ClosedRange<Double> = 8...24
    var blurRadius: Double {
        get { clamped("blurRadius", Settings.blurRange, or: 12) }
        set { d.set(newValue, forKey: "blurRadius") }
    }

    private func clamped(_ key: String, _ range: ClosedRange<Double>, or initial: Double) -> Double {
        min(max(d.object(forKey: key) as? Double ?? initial, range.lowerBound), range.upperBound)
    }

    /// 도형 칸에서 마지막에 쓴 도형
    var shapeTool: AnnotationTool {
        get { choice("shapeTool").flatMap { $0.isShape ? $0 : nil } ?? .box }
        set { d.set(newValue.rawValue, forKey: "shapeTool") }
    }

    /// 모자이크 한 칸 크기(point). 10 보다 작으면 가린 글자가 읽힐 수 있어 막는다.
    static let mosaicRange: ClosedRange<Double> = 10...30
    var mosaicBlock: Double {
        get {
            clamped("mosaicBlock", Settings.mosaicRange, or: Settings.mosaicRange.lowerBound)
        }
        set { d.set(newValue, forKey: "mosaicBlock") }
    }

    /// 강조 브러시 색(RRGGBB). 마지막으로 쓴 색이 다음 캡처의 기본값이 된다.
    var strokeColorHex: String {
        get { d.string(forKey: "strokeColorHex") ?? "FF2626" }
        set { d.set(newValue.uppercased(), forKey: "strokeColorHex") }
    }

    var strokeColor: CGColor { Settings.color(hex: strokeColorHex) }

    /// 글자 도구의 글꼴·굵기·크기. 캡처 중에 고른 값이 다음 캡처에도 이어진다.
    var textStyle: TextStyle {
        get {
            var s = TextStyle()
            if let f = d.string(forKey: "textFace").flatMap(TextFace.init(rawValue:)), TextFace.available.contains(f) { s.face = f }
            if let w = d.string(forKey: "textWeight").flatMap(TextWeight.init(rawValue:)) { s.weight = w }
            let size = CGFloat(d.double(forKey: "textSize"))
            if TextStyle.sizes.contains(size) { s.size = size }
            return s
        }
        set {
            d.set(newValue.face.rawValue, forKey: "textFace")
            d.set(newValue.weight.rawValue, forKey: "textWeight")
            d.set(Double(newValue.size), forKey: "textSize")
        }
    }

    /// 스탬프·흐림·집중 조명이 생기기 전부터 있던 칸
    private static let firstSlots: [AnnotationTool] = [.move, .erase, .pen, .box, .arrow, .text, .mosaic, .number, .line, .highlighter]

    /// 캡처 툴바에 보일 칸과 순서. 겹치거나 모르는 이름은 버리고, 그리는 도구가 하나도 없으면 처음 구성으로 본다.
    /// 처음 구성은 저장하지 않는다. 툴바를 바꾼 사람에게도 저장한 뒤에 생긴 도구는 맨 뒤에 붙여 보여 준다.
    var toolbarTools: [AnnotationTool] {
        get {
            var seen = Set<AnnotationTool>()
            let tools = (d.stringArray(forKey: "toolbarTools") ?? []).compactMap(AnnotationTool.init(rawValue:)).map(\.slot).filter { seen.insert($0).inserted }
            guard tools.contains(where: \.draws) else { return AnnotationTool.slots }
            let known = d.stringArray(forKey: "toolbarKnown")?.compactMap(AnnotationTool.init(rawValue:)) ?? Settings.firstSlots
            return tools + AnnotationTool.slots.filter { !known.contains($0) && !seen.contains($0) }
        }
        set {
            if newValue == AnnotationTool.slots { d.removeObject(forKey: "toolbarTools") }
            else { d.set(newValue.map(\.rawValue), forKey: "toolbarTools") }
            d.set(AnnotationTool.slots.map(\.rawValue), forKey: "toolbarKnown")
        }
    }

    /// 캡처 툴바에 선 종류(F)를 둘지
    var toolbarPattern: Bool {
        get { d.object(forKey: "toolbarPattern") as? Bool ?? true }
        set { d.set(newValue, forKey: "toolbarPattern") }
    }

    /// 마지막에 쓴 강조 도구 (기본: 네모). 툴바에서 뺀 도구면 남은 것 중 첫 번째 그리는 도구.
    var annotationTool: AnnotationTool {
        get {
            // 이동·지우개는 그려 둔 게 없을 때 시작하면 헷갈리므로 기억하지 않는다
            let t = d.string(forKey: "annotationTool").flatMap(AnnotationTool.init(rawValue:)) ?? .box
            let tools = toolbarTools
            if t.draws, tools.contains(t.slot) { return t }
            return tools.contains(.box) ? .box : tools.first(where: \.draws) ?? .box
        }
        set { d.set(newValue.rawValue, forKey: "annotationTool") }
    }

    static func color(hex: String) -> CGColor {
        let v = UInt32(hex, radix: 16) ?? 0xFF2626
        return CGColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255,
                       green: CGFloat((v >> 8) & 0xFF) / 255,
                       blue: CGFloat(v & 0xFF) / 255, alpha: 1)
    }

    static func hex(from color: NSColor) -> String {
        let c = color.usingColorSpace(.sRGB) ?? .red
        let r = Int((c.redComponent * 255).rounded()), g = Int((c.greenComponent * 255).rounded()),
            b = Int((c.blueComponent * 255).rounded())
        return String(format: "%02X%02X%02X", r, g, b)
    }

    // MARK: 워터마크

    /// 저장된 로고와 그것을 푼 그림(그릴 때마다 다시 풀지 않게)
    private var logoCache: (data: Data, image: CGImage)?

    /// 로고 그림(PNG). 원본 파일이 아니라 줄인 사본을 넣어 둔다.
    var watermarkLogo: Data? {
        get { d.data(forKey: "watermark.logo") }
        set { d.set(newValue, forKey: "watermark.logo") }
    }

    /// 로고는 watermarkLogo 로 바꾼다. 여기에 넣은 logo 는 저장하지 않는다.
    var watermark: Watermark {
        get {
            var w = Watermark()
            w.auto = d.bool(forKey: "watermark.auto")
            w.kind = choice("watermark.kind") ?? w.kind
            w.text = d.string(forKey: "watermark.text") ?? w.text
            w.spot = choice("watermark.spot") ?? w.spot
            w.size = clamped("watermark.size", Watermark.sizeRange, or: w.size)
            w.opacity = clamped("watermark.opacity", Watermark.opacityRange, or: w.opacity)
            w.gap = clamped("watermark.gap", Watermark.gapRange, or: w.gap)
            w.colorHex = d.string(forKey: "watermark.color") ?? w.colorHex
            if let data = watermarkLogo {
                if logoCache?.data != data { logoCache = NSBitmapImageRep(data: data)?.cgImage.map { (data, $0) } }
                w.logo = logoCache?.image
            }
            return w
        }
        set {
            d.set(newValue.auto, forKey: "watermark.auto")
            d.set(newValue.kind.rawValue, forKey: "watermark.kind")
            d.set(newValue.text, forKey: "watermark.text")
            d.set(newValue.spot.rawValue, forKey: "watermark.spot")
            d.set(newValue.size, forKey: "watermark.size")
            d.set(newValue.opacity, forKey: "watermark.opacity")
            d.set(newValue.gap, forKey: "watermark.gap")
            d.set(newValue.colorHex, forKey: "watermark.color")
        }
    }

    /// 모양 바깥(사각 bounding box 안)을 흰색으로 채울지. 끄면 투명 PNG.
    var fillWhite: Bool {
        get { d.object(forKey: "fillWhite") == nil ? true : d.bool(forKey: "fillWhite") }
        set { d.set(newValue, forKey: "fillWhite") }
    }
}
