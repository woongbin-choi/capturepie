import AppKit

/// 자동 스크롤을 언제 끝낼지. 높이가 더 늘지 않으면 페이지 끝으로 본다.
struct AutoScrollWatch {
    enum Verdict: Equatable { case go, ended, stuck }

    /// 이만큼 화면이 그대로면 끝(늦게 불러오는 목록을 기다려 준다)
    static let idle: TimeInterval = 1.8
    /// 화면은 움직이는데(이미 찍은 곳을 지나거나 끝에서 커서가 깜빡임) 높이가 이만큼 그대로여도 끝
    static let noGrowth: TimeInterval = 8

    private var lastMove: TimeInterval
    private var lastGrowth: TimeInterval
    private var moved = false

    init(now: TimeInterval) { (lastMove, lastGrowth) = (now, now) }

    /// 찍은 장을 이은 결과
    mutating func saw(_ o: ScrollStitcher.Outcome, now: TimeInterval) {
        switch o {
        case .appended: (moved, lastMove, lastGrowth) = (true, now, now)
        case .moved: (moved, lastMove) = (true, now)
        case .started, .unchanged, .lost, .full: break
        }
    }

    /// 쉬는 동안(마우스가 틀 밖)은 세지 않는다
    mutating func rest(now: TimeInterval) { (lastMove, lastGrowth) = (now, now) }

    func verdict(now: TimeInterval) -> Verdict {
        guard now - lastMove >= Self.idle || now - lastGrowth >= Self.noGrowth else { return .go }
        return moved ? .ended : .stuck
    }
}

/// 마우스가 있는 자리에 휠 신호를 일정하게 보내 아래로 굴린다.
/// 신호는 마우스 아래 창으로 가므로 마우스가 틀 밖에 있으면 보내지 않고 기다린다. 권한은 ScrollPermission 이 맡는다.
@MainActor
final class AutoScroller {
    enum State { case off, running, waiting }

    /// 틀 높이에 맞춘 빠르기(point/초). 낮은 틀에서 빨리 굴리면 겹치는 곳이 모자라 놓친다.
    static func speed(height: CGFloat) -> CGFloat { min(max(height * 1.2, 120), 900) }

    private(set) var state = State.off { didSet { if state != oldValue { onState?(state) } } }
    var onState: ((State) -> Void)?
    /// 끝까지 굴렸을 때 .ended, 처음부터 안 굴러갔을 때 .stuck
    var onStop: ((AutoScrollWatch.Verdict) -> Void)?
    /// 지금 굴려도 되는 자리에 마우스가 있는지
    var canScroll: () -> Bool = { true }
    /// 아래로 굴릴 화소 수(point). 테스트에서는 바꿔 끼운다.
    var post: (Int32) -> Void = { AutoScroller.wheel($0)?.post(tap: .cghidEventTap) }

    nonisolated static func wheel(_ d: Int32) -> CGEvent? {
        let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -d, wheel2: 0, wheel3: 0)
        e?.flags = []   // 단축키의 ⌥ 를 아직 누르고 있어도 그냥 스크롤로
        return e
    }

    /// 허용받은 만큼에 맞춰 굴리는 방법을 고른다. point: 틀 가운데(CoreGraphics 전역 좌표)
    /// 굴릴 방법이 없으면 false: 앱 하나만 허용받으면 휠 신호를 보낼 수 없어 스크롤 막대가 있는 창만 굴릴 수 있다.
    func aim(at target: ScrollTarget?, level: ScrollPermission.Level, point: CGPoint) -> Bool {
        switch level {
        case .none: return false
        case .all: post = { AutoScroller.wheel($0)?.post(tap: .cghidEventTap) }
        case .app:
            guard let target, let bar = ScrollBarDriver(pid: target.pid, point: point) else { return false }
            post = { bar.scroll(by: CGFloat($0)) }
        }
        return true
    }

    private var timer: Timer?
    private var watch = AutoScrollWatch(now: 0)
    private var speed: CGFloat = 0
    private var last: TimeInterval = 0
    private var rest: CGFloat = 0

    func start(height: CGFloat) {
        stop()
        speed = Self.speed(height: height)
        last = CACurrentMediaTime()
        rest = 0
        watch = AutoScrollWatch(now: last)
        state = .running
        let t = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        state = .off
    }

    func saw(_ o: ScrollStitcher.Outcome) {
        guard state != .off else { return }
        watch.saw(o, now: CACurrentMediaTime())
        if o == .lost { speed = max(speed / 2, 120) }   // 놓쳤으면 천천히
    }

    private func tick() {
        let now = CACurrentMediaTime()
        // 잠깐 밀렸다고 한꺼번에 굴리지 않는다
        let dt = min(now - last, 0.05)
        last = now
        guard canScroll() else {
            watch.rest(now: now)
            state = .waiting
            return
        }
        state = .running
        let v = watch.verdict(now: now)
        if v != .go {
            stop()
            onStop?(v)
            return
        }
        rest += speed * dt
        let d = rest.rounded(.down)
        guard d >= 1 else { return }
        rest -= d
        post(Int32(d))
    }
}
