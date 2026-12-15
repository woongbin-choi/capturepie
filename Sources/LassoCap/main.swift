import AppKit

let args = CommandLine.arguments
if args.count >= 3, args[1] == "--selftest" {
    exit(SelfTest.run(outDir: args[2]))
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

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
