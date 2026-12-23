import AppKit
import CryptoKit

/// GitHub Releases 의 최신 버전 정보
struct ReleaseInfo: Equatable {
    var version: String      // "0.3.0"
    var notes: String
    var dmgURL: URL
    var sha256: String?      // GitHub 가 주는 파일 해시(있으면 내려받은 파일과 대조)
    var pageURL: URL
}

enum UpdateError: LocalizedError {
    case network(String)
    case badResponse
    case noDMG
    case checksum
    case badBundle(String)
    case notWritable(String)
    case notInstalled
    case tool(String)

    var errorDescription: String? {
        switch self {
        case .network(let m): return "GitHub 에 연결하지 못했습니다. (\(m))"
        case .badResponse: return "릴리스 정보를 읽지 못했습니다."
        case .noDMG: return "릴리스에 CapturePie.dmg 가 없습니다."
        case .checksum: return "내려받은 파일이 손상됐습니다(해시 불일치). 다시 시도해 주세요."
        case .badBundle(let m): return "내려받은 앱이 올바르지 않습니다: \(m)"
        case .notWritable(let p): return "\(p) 에 쓸 권한이 없습니다. 관리자 계정으로 하거나 DMG 로 직접 설치해 주세요."
        case .notInstalled: return "DMG 안에서 바로 실행 중입니다. Applications 폴더로 옮긴 뒤 업데이트해 주세요."
        case .tool(let m): return m
        }
    }
}

/// 새 버전 확인 → 내려받기 → 검증 → 앱 교체 → 다시 실행.
/// 별도 프레임워크 없이 GitHub Releases 와 hdiutil 만 쓴다.
@MainActor
final class Updater {
    static let shared = Updater()
    static let changed = Notification.Name("CapturePieUpdaterChanged")
    nonisolated static let latestAPI = URL(string: "https://api.github.com/repos/woongbin-choi/capturepie/releases/latest")!
    nonisolated static let releasesPage = URL(string: "https://github.com/woongbin-choi/capturepie/releases")!
    /// 앱 이름은 CapturePie 로 바뀌었지만 번들 ID 는 그대로 둔다. 바꾸면 화면 기록 권한과 설정이 끊긴다.
    nonisolated static let bundleID = "com.lassocap.app"
    /// 릴리스 파일과 그 안의 앱 이름. 앞의 것을 먼저 찾고, 없으면 예전 이름(0.4.20 까지)을 쓴다.
    nonisolated static let appNames = ["CapturePie", "LassoCap"]

    enum State: Equatable {
        case idle
        case checking
        case upToDate
        case available(ReleaseInfo)
        case installing(String)
        case failed(String)
    }

    private(set) var state: State = .idle {
        didSet { NotificationCenter.default.post(name: Updater.changed, object: self) }
    }

    var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
    }

    var available: ReleaseInfo? {
        if case .available(let r) = state { return r }
        return nil
    }

    private var timer: Timer?

    /// 켜져 있으면 앱을 켤 때마다 한 번(몇 초 뒤), 이후 실행 중에는 하루에 한 번 확인한다.
    /// 새 버전 여부는 저장하지 않으므로, 켤 때 확인을 건너뛰면 재실행 뒤 업데이트 표시가 사라진다.
    func startAutomaticChecks() {
        timer?.invalidate()
        guard Settings.shared.autoCheckUpdates else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in self?.checkIfDue(atLaunch: true) }
        timer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { _ in
            Task { @MainActor in Updater.shared.checkIfDue(atLaunch: false) }
        }
    }

    private func checkIfDue(atLaunch: Bool) {
        guard Settings.shared.autoCheckUpdates,
              Self.shouldCheck(atLaunch: atLaunch, lastCheck: Settings.shared.lastUpdateCheck, now: Date(),
                               alreadyFound: available != nil) else { return }
        Task { await check(userInitiated: false) }
    }

    /// 자동 확인을 할 때인지: 켤 때는 항상, 실행 중에는 마지막 확인 뒤 23시간이 지났을 때만(이미 찾았으면 안 함).
    nonisolated static func shouldCheck(atLaunch: Bool, lastCheck: Date?, now: Date, alreadyFound: Bool) -> Bool {
        if atLaunch { return true }
        if alreadyFound { return false }
        guard let lastCheck else { return true }
        return now.timeIntervalSince(lastCheck) >= 23 * 3600
    }

    func check(userInitiated: Bool) async {
        if case .installing = state { return }
        state = .checking
        do {
            let r = try await Self.fetchLatest()
            Settings.shared.lastUpdateCheck = Date()
            if Self.isNewer(r.version, than: currentVersion) {
                state = .available(r)
                // 자동 확인으로 처음 찾은 버전이면 화면 아래에 한 번 알려 준다
                if !userInitiated, Settings.shared.lastAnnouncedVersion != r.version {
                    Settings.shared.lastAnnouncedVersion = r.version
                    CopyToast.show(title: "새 버전 \(r.version)", detail: "메뉴바 아이콘 → 업데이트", symbol: "arrow.down")
                }
            } else {
                state = .upToDate
            }
        } catch {
            state = userInitiated ? .failed(error.localizedDescription) : .idle
        }
    }

    /// 내려받아 교체하고 앱을 다시 실행한다. 실패하면 지금 앱은 그대로 남는다.
    func install(_ r: ReleaseInfo) async {
        let target = Bundle.main.bundleURL
        do {
            try Self.checkInstallable(target)
            state = .installing("내려받는 중…")
            let dmg = try await Self.download(r.dmgURL)
            if let sha = r.sha256 { try Self.verify(dmg, sha256: sha) }
            state = .installing("확인하는 중…")
            let staged = try await Task.detached {
                try Self.stage(dmg: dmg, nextTo: target, expectVersion: r.version)
            }.value
            state = .installing("다시 실행하는 중…")
            try Self.swapAfterExit(pid: ProcessInfo.processInfo.processIdentifier, staged: staged, target: target, relaunch: true)
            NSApp.terminate(nil)
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    // MARK: 단계별 (테스트에서 각각 부른다)

    /// "0.10.0" > "0.9.1" 처럼 숫자 단위로 비교. 앞의 v 는 무시.
    nonisolated static func isNewer(_ a: String, than b: String) -> Bool {
        func parts(_ s: String) -> [Int] {
            s.trimmingCharacters(in: CharacterSet(charactersIn: "vV ")).split(separator: ".").map { Int($0.prefix(while: \.isNumber)) ?? 0 }
        }
        let x = parts(a), y = parts(b)
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        return false
    }

    nonisolated static func parse(_ data: Data) throws -> ReleaseInfo {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = obj["tag_name"] as? String,
              let page = (obj["html_url"] as? String).flatMap(URL.init(string:)) else { throw UpdateError.badResponse }
        let assets = obj["assets"] as? [[String: Any]] ?? []
        guard let dmg = appNames.lazy.compactMap({ n in assets.first { ($0["name"] as? String) == "\(n).dmg" } }).first,
              let url = (dmg["browser_download_url"] as? String).flatMap(URL.init(string:)) else { throw UpdateError.noDMG }
        let digest = (dmg["digest"] as? String).flatMap { $0.hasPrefix("sha256:") ? String($0.dropFirst(7)) : nil }
        let version = tag.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
        return ReleaseInfo(version: version, notes: obj["body"] as? String ?? "", dmgURL: url, sha256: digest, pageURL: page)
    }

    nonisolated static func fetchLatest() async throws -> ReleaseInfo {
        var req = URLRequest(url: latestAPI, timeoutInterval: 15)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("CapturePie-Updater", forHTTPHeaderField: "User-Agent")
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw UpdateError.badResponse }
            return try parse(data)
        } catch let e as UpdateError {
            throw e
        } catch {
            throw UpdateError.network(error.localizedDescription)
        }
    }

    nonisolated static func download(_ url: URL) async throws -> URL {
        do {
            let (tmp, resp) = try await URLSession.shared.download(from: url)
            guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw UpdateError.badResponse }
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("capturepie-update-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let dest = dir.appendingPathComponent("CapturePie.dmg")
            try FileManager.default.moveItem(at: tmp, to: dest)
            return dest
        } catch let e as UpdateError {
            throw e
        } catch {
            throw UpdateError.network(error.localizedDescription)
        }
    }

    nonisolated static func verify(_ file: URL, sha256: String) throws {
        let data = try Data(contentsOf: file)
        let hex = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard hex == sha256.lowercased() else { throw UpdateError.checksum }
    }

    /// 지금 앱 자리를 바꿀 수 있는지: DMG·임시 격리 경로에서 실행 중이 아니고, 폴더에 쓸 수 있어야 한다.
    nonisolated static func checkInstallable(_ target: URL) throws {
        let path = target.path
        if path.hasPrefix("/Volumes/") || path.contains("/AppTranslocation/") { throw UpdateError.notInstalled }
        let parent = target.deletingLastPathComponent().path
        guard FileManager.default.isWritableFile(atPath: parent) else { throw UpdateError.notWritable(parent) }
    }

    /// DMG 를 열어 앱을 검사한 뒤 target 과 같은 폴더에 숨김 이름으로 복사해 둔다(같은 디스크라 교체가 한 번에 된다).
    nonisolated static func stage(dmg: URL, nextTo target: URL, expectVersion: String) throws -> URL {
        let mount = dmg.deletingLastPathComponent().appendingPathComponent("mnt")
        try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
        try run("/usr/bin/hdiutil", ["attach", dmg.path, "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", mount.path])
        defer { _ = try? run("/usr/bin/hdiutil", ["detach", mount.path, "-force"]) }

        let apps = appNames.map { mount.appendingPathComponent("\($0).app") }
        let app = apps.first { FileManager.default.fileExists(atPath: $0.path) } ?? apps[0]
        guard let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")) else {
            throw UpdateError.badBundle("CapturePie.app 을 찾지 못함")
        }
        guard info["CFBundleIdentifier"] as? String == bundleID else { throw UpdateError.badBundle("번들 ID 가 다름") }
        guard info["CFBundleShortVersionString"] as? String == expectVersion else {
            throw UpdateError.badBundle("버전이 \(expectVersion) 가 아님")
        }
        do {
            try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path])
        } catch {
            throw UpdateError.badBundle("서명 확인 실패")
        }
        let staged = target.deletingLastPathComponent().appendingPathComponent(".CapturePie-update-\(UUID().uuidString).app")
        try run("/usr/bin/ditto", [app.path, staged.path])
        return staged
    }

    /// pid 가 끝나길 기다렸다가 target 을 staged 로 바꾸고(실패하면 원래대로) 필요하면 다시 연다.
    /// 앱이 종료된 뒤에도 돌아야 하므로 별도 셸 프로세스로 띄운다. 띄운 프로세스를 돌려준다.
    @discardableResult
    nonisolated static func swapAfterExit(pid: Int32, staged: URL, target: URL, relaunch: Bool) throws -> Process {
        let backup = target.deletingLastPathComponent().appendingPathComponent(".CapturePie-old-\(UUID().uuidString).app")
        let script = """
        while kill -0 "$1" 2>/dev/null; do sleep 0.2; done
        mv "$3" "$4" || { rm -rf "$2"; exit 1; }
        if mv "$2" "$3"; then rm -rf "$4"; else mv "$4" "$3"; exit 1; fi
        xattr -dr com.apple.quarantine "$3" 2>/dev/null
        if [ "$5" = 1 ]; then open "$3"; fi
        """
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", script, "capturepie-swap", String(pid), staged.path, target.path, backup.path, relaunch ? "1" : "0"]
        try p.run()
        return p
    }

    @discardableResult
    nonisolated static func run(_ tool: String, _ args: [String]) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = out
        try p.run()
        p.waitUntilExit()
        let text = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        guard p.terminationStatus == 0 else {
            throw UpdateError.tool("\(URL(fileURLWithPath: tool).lastPathComponent) 실패: \(text.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        return text
    }
}
