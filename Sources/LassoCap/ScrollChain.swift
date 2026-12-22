import CoreGraphics
import Foundation

/// 놓쳐도 멈추지 않는 잇기. 맞는 곳을 못 찾으면 거기서부터 새 구간을 열어 계속 잇고,
/// 되돌아가 두 구간이 만나면 하나로 합친다. 끝까지 못 만난 구간 사이에는 '여기 일부 빠짐' 띠를 넣는다.
final class ScrollChain {
    let width: Int
    let height: Int
    private let maxHeight: Int
    private let gapHeight: Int
    /// 위에서 아래 순서의 구간들. 한 장뿐인 구간(rows == 0)은 아직 이어지지 않은 것
    private var parts: [ScrollStitcher]
    /// 지금 화면이 속한 구간
    private var active = 0
    private(set) var isFull = false

    init(width: Int, height: Int, maxHeight: Int, gapHeight: Int = 48) {
        self.width = width
        self.height = height
        self.maxHeight = max(maxHeight, height)
        self.gapHeight = gapHeight
        parts = [ScrollStitcher(width: width, height: height, maxHeight: maxHeight)]
    }

    /// 빠진 곳 수
    var gaps: Int { parts.count - 1 }
    /// 지금까지 이어진 줄 수(빠진 자리 띠는 빼고)
    var rows: Int { max(height, parts.reduce(0) { $0 + $1.rows }) }

    /// lost: 방금 끊겨 새 구간이 막 열렸다(아직 그 구간에서 이어진 장이 없다)
    @discardableResult
    func add(_ f: ScrollFrame) -> ScrollStitcher.Outcome {
        guard f.width == width, f.height == height else { return .lost }
        if isFull { return .full }
        let cur = parts[active]
        cur.limit(max(height, maxHeight - parts.reduce(0) { $0 + $1.rows } + cur.rows))
        let o = cur.add(f)
        if o == .full { isFull = true; return .full }
        if o != .lost {
            guard cur.rows > 0 else { return active > 0 ? .lost : o }
            joinAbove(f)
            if case .appended = o { joinBelow(f) }
            return o
        }
        // 이미 이어 둔 어딘가로 돌아온 것인지 먼저 전부 찾아본다
        for i in parts.indices.reversed() where i != active || cur.rows > 0 {
            guard parts[i].resume(f, everywhere: true) else { continue }
            let found = parts[i]
            // 한 장뿐이던 구간은 스쳐 간 화면(다른 창이 잠깐 앞에 나옴, 굴리는 도중)이다
            parts = parts.enumerated().filter { $0.offset == 0 || $0.element.rows > 0 || $0.element === found }.map(\.element)
            active = parts.firstIndex { $0 === found } ?? 0
            joinBelow(f)
            return .moved
        }
        let fresh = ScrollStitcher(width: width, height: height, maxHeight: maxHeight)
        fresh.growsUp = true
        fresh.inherit(cur)
        _ = fresh.add(f)
        if cur.rows == 0, active > 0 {
            parts[active] = fresh
        } else {
            active += 1
            parts.insert(fresh, at: active)
        }
        return .lost
    }

    /// 지금 구간이 위로 자랐거나 막 열렸으면(끊긴 장 하나만 못 알아본 것일 수 있다) 윗구간 끝과 만나는지 본다
    private func joinAbove(_ f: ScrollFrame) {
        let cur = parts[active]
        guard active > 0, cur.grewUp > 0 || cur.viewOffset < 0 || cur.matched <= 3 else { return }
        let up = parts[active - 1]
        guard up.resume(f, everywhere: false), up.rows > 0 else { return }
        let from = up.rows - (up.viewOffset - cur.viewOffset)
        active -= 1
        // 사이가 남았으면(중간에 못 붙인 장이 있음) 윗구간을 이어 가다가 아래에서 만난다
        guard from >= head(cur, after: up) else { return }
        up.absorb(cur, from: from, moveView: false)
        parts.remove(at: active + 1)
    }

    /// 새 줄이 붙어 아랫구간의 첫머리에 닿았으면 합친다
    private func joinBelow(_ f: ScrollFrame) {
        guard active + 1 < parts.count else { return }
        let cur = parts[active], next = parts[active + 1]
        guard cur.rows > 0, next.rows > 0, let d = next.locateHead(f) else { return }
        let from = cur.rows - (cur.viewOffset - d)
        guard from >= head(next, after: cur) else { return }
        cur.absorb(next, from: from, moveView: false)
        parts.remove(at: active + 1)
    }

    /// b 의 결과에서 머리글이 차지하는 줄 수(합칠 때 뺀다)
    private func head(_ b: ScrollStitcher, after a: ScrollStitcher) -> Int { b.headRows ?? bands(a, b).top }

    private func bands(_ a: ScrollStitcher, _ b: ScrollStitcher) -> (top: Int, bottom: Int) {
        a.usualBands ?? b.usualBands ?? a.commonBands(with: b)
    }

    func finish() -> CGImage? {
        let base = parts[0]
        var marks: [Int] = []
        for p in parts.dropFirst() {
            let b = bands(base, p)
            base.settleSingle(bottom: b.bottom)
            p.settleSingle(bottom: b.bottom)
            marks.append(base.rows)
            base.absorb(p, from: p.headRows ?? b.top, gap: gapHeight, moveView: true)
        }
        parts = [base]
        active = 0
        return base.finish(gapRows: marks, gapHeight: gapHeight)
    }

    /// 구간들을 위에서 아래로 쌓은 미리보기. 빠진 자리는 주황 줄
    func thumbnail() -> CGImage? {
        guard parts.count > 1 else { return parts[0].thumbnail() }
        let w = parts[0].thumbWidth
        var px: [UInt8] = []
        for (i, p) in parts.enumerated() {
            if i > 0 { for _ in 0..<(w * 3) { px += [51, 153, 255, 255] } }
            px += p.thumbPixels()
        }
        return ScrollStitcher.image(px, width: w, height: px.count / (w * 4))
    }
}
