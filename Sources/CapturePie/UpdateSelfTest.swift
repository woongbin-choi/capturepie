import AppKit

/// 업데이트 기능 테스트.
/// offline: 버전 비교·릴리스 정보 읽기·해시·설치 가능 위치 판단 (네트워크 없이)
/// online: 실제 GitHub 최신 릴리스를 내려받아 가짜 앱 자리에 교체까지 (다시 실행은 하지 않음)
enum UpdateSelfTest {
    static func offline() -> Int {
        var failures = 0
        func check(_ name: String, _ ok: Bool) {
            if !ok { failures += 1 }
            print("\(ok ? "PASS" : "FAIL") 업데이트 \(name)")
        }
        check("버전 비교", Updater.isNewer("0.3.0", than: "0.2.2") && Updater.isNewer("v0.10.0", than: "0.9.9")
              && !Updater.isNewer("0.2.2", than: "0.2.2") && !Updater.isNewer("0.2.1", than: "0.2.10")
              && Updater.isNewer("1.0", than: "0.99.99") && !Updater.isNewer("0.3", than: "0.3.0"))

        let json = """
        {"tag_name":"v0.3.0","html_url":"https://github.com/woongbin-choi/capturepie/releases/tag/v0.3.0","body":"- 합치기",
         "assets":[{"name":"other.zip","browser_download_url":"https://x/other.zip"},
                   {"name":"LassoCap.dmg","browser_download_url":"https://x/LassoCap.dmg","digest":"sha256:000000"},
                   {"name":"CapturePie.dmg","browser_download_url":"https://x/CapturePie.dmg","digest":"sha256:ABCDEF"}]}
        """
        let r = try? Updater.parse(Data(json.utf8))
        check("릴리스 정보 읽기", r?.version == "0.3.0" && r?.dmgURL.absoluteString == "https://x/CapturePie.dmg"
              && r?.sha256 == "ABCDEF" && r?.notes == "- 합치기")
        let oldName = #"{"tag_name":"v0.4.20","html_url":"https://x","assets":[{"name":"LassoCap.dmg","browser_download_url":"https://x/LassoCap.dmg"}]}"#
        check("예전 이름 DMG 만 있는 릴리스도 읽기", (try? Updater.parse(Data(oldName.utf8)))?.dmgURL.absoluteString == "https://x/LassoCap.dmg")
        let noDMG = #"{"tag_name":"v1","html_url":"https://x","assets":[]}"#
        var gotNoDMG = false
        do { _ = try Updater.parse(Data(noDMG.utf8)) } catch UpdateError.noDMG { gotNoDMG = true } catch {}
        check("DMG 없는 릴리스는 거부", gotNoDMG)

        let file = URL(fileURLWithPath: NSTemporaryDirectory() + "capturepie-sha-test.txt")
        try? Data("abc".utf8).write(to: file)
        let good = (try? Updater.verify(file, sha256: "BA7816BF8F01CFEA414140DE5DAE2223B00361A396177A9CB410FF61F20015AD")) != nil
        let bad = (try? Updater.verify(file, sha256: String(repeating: "0", count: 64))) == nil
        check("내려받은 파일 해시 대조(맞음 통과·틀림 거부)", good && bad)

        let inDMG = (try? Updater.checkInstallable(URL(fileURLWithPath: "/Volumes/CapturePie/CapturePie.app"))) == nil
        let readOnly = (try? Updater.checkInstallable(URL(fileURLWithPath: "/System/Applications/CapturePie.app"))) == nil
        let ok = (try? Updater.checkInstallable(URL(fileURLWithPath: NSTemporaryDirectory() + "CapturePie.app"))) != nil
        check("DMG 안·쓰기 불가 폴더면 설치 거부, 쓸 수 있는 폴더는 허용", inDMG && readOnly && ok)
        let now = Date()
        let hourAgo = now.addingTimeInterval(-3600), dayAgo = now.addingTimeInterval(-24 * 3600)
        check("자동 확인 시점: 켤 때는 1시간 전에 확인했어도 다시 확인(재실행 뒤 표시 유지)",
              Updater.shouldCheck(atLaunch: true, lastCheck: hourAgo, now: now, alreadyFound: false))
        check("자동 확인 시점: 실행 중엔 23시간 안 지났으면 건너뜀·지났으면 확인·찾은 뒤엔 안 함",
              !Updater.shouldCheck(atLaunch: false, lastCheck: hourAgo, now: now, alreadyFound: false)
              && Updater.shouldCheck(atLaunch: false, lastCheck: dayAgo, now: now, alreadyFound: false)
              && Updater.shouldCheck(atLaunch: false, lastCheck: nil, now: now, alreadyFound: false)
              && !Updater.shouldCheck(atLaunch: false, lastCheck: dayAgo, now: now, alreadyFound: true))
        return failures
    }

    /// 실제 GitHub 에서 받아 dir 안의 가짜 CapturePie.app 을 교체한다.
    @MainActor
    static func online(dir: String) async -> Int32 {
        func fail(_ m: String) -> Int32 { print("FAIL 업데이트 실제: \(m)"); return 1 }
        let fm = FileManager.default
        let base = URL(fileURLWithPath: dir).appendingPathComponent("Applications")
        try? fm.removeItem(at: base)
        try? fm.createDirectory(at: base, withIntermediateDirectories: true)
        let target = base.appendingPathComponent("CapturePie.app")
        try? fm.createDirectory(at: target.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        try? Data("old".utf8).write(to: target.appendingPathComponent("Contents/OLD"))

        do {
            let r = try await Updater.fetchLatest()
            print("      최신 릴리스 \(r.version), 해시 \(r.sha256 == nil ? "없음" : "있음")")
            try Updater.checkInstallable(target)
            let dmg = try await Updater.download(r.dmgURL)
            if let sha = r.sha256 { try Updater.verify(dmg, sha256: sha) }
            let staged = try Updater.stage(dmg: dmg, nextTo: target, expectVersion: r.version)
            let sleeper = Process()
            sleeper.executableURL = URL(fileURLWithPath: "/bin/sleep")
            sleeper.arguments = ["0.5"]
            try sleeper.run()
            let swap = try Updater.swapAfterExit(pid: sleeper.processIdentifier, staged: staged, target: target, relaunch: false)
            swap.waitUntilExit()
            let info = NSDictionary(contentsOf: target.appendingPathComponent("Contents/Info.plist"))
            let version = info?["CFBundleShortVersionString"] as? String
            let leftovers = (try? fm.contentsOfDirectory(atPath: base.path))?.filter { $0 != "CapturePie.app" } ?? ["?"]
            let oldGone = !fm.fileExists(atPath: target.appendingPathComponent("Contents/OLD").path)
            let signed = (try? Updater.run("/usr/bin/codesign", ["--verify", "--deep", "--strict", target.path])) != nil
            let ok = swap.terminationStatus == 0 && version == r.version && leftovers.isEmpty && oldGone && signed
            print("\(ok ? "PASS" : "FAIL") 업데이트 실제: 받은 \(r.version) 로 교체=\(version ?? "-") 남은 임시파일=\(leftovers) 옛 앱 제거=\(oldGone) 서명=\(signed)")
            return ok ? 0 : 1
        } catch {
            return fail(error.localizedDescription)
        }
    }
}
