import AppKit

let args = CommandLine.arguments
if args.count >= 3, args[1] == "--selftest" {
    exit(SelfTest.run(outDir: args[2], only: Array(args.dropFirst(3))))
}
if args.count >= 3, args[1] == "--app-icon" {
    // make-app.sh 가 앱 아이콘을 만들 때 부른다
    do { try Logo.writeIconSet(to: URL(fileURLWithPath: args[2])); exit(0) } catch { print("아이콘을 만들지 못함: \(error)"); exit(1) }
}
if args.count >= 3, args[1] == "--selftest-update" {
    Task { @MainActor in exit(await UpdateSelfTest.online(dir: args[2])) }
    RunLoop.main.run()
}

if args.count >= 3, args[1] == "--selftest-record" {
    // 실제 화면을 2초 녹화해 파일을 확인한다(화면 기록 권한 필요)
    Task { @MainActor in exit(await RecordSelfTest.run(dir: args[2])) }
    RunLoop.main.run()
}

if args.count >= 3, args[1] == "--selftest-scroll" {
    // 실제 화면에서 창을 굴려 가며 스크롤 캡처를 해 본다(화면 기록 권한 필요, 화면에 3초쯤 창이 뜬다)
    Task { @MainActor in
        // 4K <빠르기>: 4K 화면 전체의 이슈 목록을 그 빠르기(pt/초)로 튕겨 굴림
        // 웹: 옆 메뉴·떠 있는 그림이 있는 페이지, 표 <비율>: 줄이 다 비슷한 표를 한 번에 본문의 그 비율만큼까지 넘김
        if args.contains("웹") { exit(await ScrollWebSelfTest.run(dir: args[2])) }
        if args.contains("표") { exit(await ScrollWebSelfTest.table(dir: args[2], jump: args.last.flatMap(Double.init) ?? 0.3)) }
        if args.contains("자동") { exit(await ScrollLiveSelfTest.auto(dir: args[2])) }
        if args.contains("4K") { exit(await ScrollWebSelfTest.bigTable(dir: args[2], speed: args.last.flatMap(Double.init) ?? 4000)) }
        exit(await ScrollLiveSelfTest.run(dir: args[2]))
    }
    RunLoop.main.run()
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
