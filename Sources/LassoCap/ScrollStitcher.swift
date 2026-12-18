import CoreGraphics
import Foundation

/// 스크롤 캡처에 들어오는 한 장(BGRA 8비트, 한 줄 = width*4 바이트, 위가 0번 줄).
struct ScrollFrame {
    let width: Int
    let height: Int
    var pixels: [UInt8]

    init(width: Int, height: Int, pixels: [UInt8]) {
        precondition(pixels.count == width * height * 4)
        self.width = width
        self.height = height
        self.pixels = pixels
    }

    /// 테스트·미리보기용: CGImage 를 BGRA 로 옮긴다.
    init?(image: CGImage) {
        let w = image.width, h = image.height
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        let ok = buf.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return nil }
        self.init(width: w, height: h, pixels: buf)
    }
}

/// 사용자가 굴리는 동안 들어오는 장들을 겹친 부분으로 맞춰 긴 그림 한 장으로 잇는다.
///
/// - 장마다 줄 특징(줄 해시·줄 밝기 묶음)을 만들고, 기준 장(마지막으로 맞춘 장)과 비교해 세로 이동량을 찾는다.
/// - 두 장에서 같은 자리에 같은 줄이 남아 있으면 고정 머리글·바닥글로 보고 비교에서 뺀다.
///   머리글은 첫 장에 한 번, 바닥글은 마지막 장에서 한 번만 들어간다.
/// - 위로 되돌려 굴리면 붙이지 않고 위치만 따라간다. 다시 내려와 새 줄이 나오면 그때 붙인다.
/// - 맞는 곳을 못 찾으면(너무 빨리 굴림) 그 장은 버리고 기준 장을 그대로 둔다.
final class ScrollStitcher {
    enum Outcome: Equatable {
        case started          // 첫 장
        case appended(Int)    // 새로 붙은 줄 수
        case moved            // 맞췄지만 새 줄 없음(위로 굴림·제자리 근처)
        case unchanged        // 화면이 그대로
        case lost             // 맞는 곳을 못 찾음(너무 빠름 등)
        case full             // 최대 높이에 닿음
    }

    let width: Int
    let height: Int
    let maxHeight: Int
    /// 비교에 쓰는 가로 표본 수
    private let samples: Int
    private let sampleXs: [Int]

    /// 이어진 결과(BGRA). 맨 끝 바닥글은 finish 에서 붙인다.
    private(set) var rows = 0
    private var buffer: [UInt8] = []

    private var reference: ScrollFrame?
    private var refHashes: [UInt64] = []
    private var refProfile: [UInt8] = []
    /// 기준 장에서 여기까지(줄 번호, 기준 장 기준) 결과에 들어갔다. 위로 굴리면 장 높이보다 커질 수 있다.
    private var committedEnd = 0
    private var lastShift = 0
    private(set) var isFull = false
    /// 마지막으로 들어온 장을 못 맞춘 채다(이대로 끝내면 그 뒤는 빠진다)
    private(set) var isLost = false
    /// 찍는 동안 놓친 적이 있는 횟수(다시 이어졌어도 센다)
    private(set) var lostCount = 0
    /// 결과 줄마다의 해시(놓쳤을 때 결과 아랫부분과 다시 맞추는 데 쓴다)
    private var resultHashes: [UInt64] = []

    // 화면에 떠 있는 것(스티커·고정 버튼·채팅 아이콘 등): 내용은 움직이는데 화면 같은 자리에 남는 화소.
    // 결과에 그런 화소가 섞여 들어가면, 나중 장에서 그 내용이 가려지지 않은 자리에 오면 그걸로 바꿔 넣는다.
    /// 화면 화소마다 '떠 있음' 표시(장 크기)
    private var floating: [UInt8] = []
    /// 화면 줄마다 떠 있는 화소가 하나라도 있는지
    private var floatingRow: [Bool] = []
    /// 결과 줄마다 그 줄을 가져온 화면 줄(-1: 머리글·바닥글처럼 다시 채울 일이 없는 줄)
    private var sourceRow: [Int32] = []
    /// 떠 있는 것으로 찾은 화소 수(확인용)
    private(set) var floatingPixels = 0
    /// 뒤 내용으로 바꿔 넣은 화소 수(확인용)
    private(set) var restoredPixels = 0
    /// 직전 비교에서 찾은 고정 머리글·바닥글 줄 수(확인용)
    private(set) var lastBands = (top: 0, bottom: 0)

    /// 미리보기: 가로를 줄인 결과
    let thumbWidth: Int
    private(set) var thumbRows = 0
    private var thumb: [UInt8] = []
    private var thumbScale: Double { Double(thumbWidth) / Double(width) }

    init(width: Int, height: Int, maxHeight: Int, thumbWidth: Int = 120) {
        self.width = width
        self.height = height
        self.maxHeight = max(maxHeight, height)
        self.thumbWidth = max(1, min(thumbWidth, width))
        // 오른쪽 끝(스크롤 막대 자리)은 덜 믿을 만해서 표본에서 뺀다
        let usable = max(1, width - max(0, width / 40))
        let n = min(160, usable)
        samples = n
        sampleXs = (0..<n).map { $0 * usable / n + (usable / n) / 2 }
        buffer.reserveCapacity(min(self.maxHeight, height * 6) * width * 4)
        floating = [UInt8](repeating: 0, count: width * height)
        floatingRow = [Bool](repeating: false, count: height)
    }

    // MARK: 넣기

    @discardableResult
    func add(_ frame: ScrollFrame) -> Outcome {
        guard frame.width == width, frame.height == height else { return .lost }
        if isFull { return .full }
        let hashes = rowHashes(frame)
        let profile = rowProfile(frame)
        guard let ref = reference else {
            isLost = false
            reference = frame
            refHashes = hashes
            refProfile = profile
            committedEnd = 0
            return .started
        }

        // 1) 같은 자리에 그대로인 줄: 위에서부터, 아래에서부터
        func same(_ r: Int) -> Bool { hashes[r] == refHashes[r] || rowsAlike(frame, ref, r) }
        var top = 0
        while top < height, same(top) { top += 1 }
        if top == height { isLost = false; return .unchanged }
        var bottom = 0
        while bottom < height - top, same(height - 1 - bottom) { bottom += 1 }
        let content = height - top - bottom
        // 바뀐 곳이 아주 조금이면(깜박이는 커서·작은 애니메이션) 스크롤이 아니다
        if content < max(4, height / 50) { isLost = false; return .unchanged }

        // 2) 세로 이동량 찾기. 직전 장과 안 맞으면 지금까지 이어진 결과의 아랫부분과 맞춰 본다
        //    (너무 빨리 내렸다가 되돌아오거나, 목록이 다시 그려져 직전 장이 쓸모없어졌을 때)
        guard let shift = findShift(hashes: hashes, profile: profile, top: top, bottom: bottom, frame: frame, ref: ref) else {
            if let d = matchTail(hashes: hashes, frame: frame, lo: top, hi: height - bottom) {
                return attach(frame, hashes: hashes, profile: profile, resultShift: d, top: top, bottom: bottom)
            }
            if !isLost { lostCount += 1 }
            isLost = true
            return .lost
        }
        isLost = false
        if shift == 0 { return .unchanged }

        lastBands = (top, bottom)
        let bodyEnd = height - bottom
        if rows == 0 {
            // 첫 장: 바닥글 위까지 넣는다(머리글은 여기서 한 번)
            appendRows(ref, from: 0, to: bodyEnd, refillFrom: top)
            committedEnd = bodyEnd
        }
        // 기준 장 줄 committedEnd = 새 장 줄 committedEnd - shift
        let from = committedEnd - shift
        let offset = rows - from          // 결과 줄 = 새 장 줄 + offset
        var appended = 0
        if from < bodyEnd {
            let start = max(from, top)
            appended = appendRows(frame, from: start, to: bodyEnd)
            committedEnd = start + appended
        } else {
            committedEnd = from
        }
        markFloating(frame, ref, shift: shift, lo: top, hi: bodyEnd)
        restoreFloating(frame, offset: offset, lo: top, hi: bodyEnd)
        reference = frame
        refHashes = hashes
        refProfile = profile
        lastShift = shift
        if isFull { return .full }
        return appended > 0 ? .appended(appended) : .moved
    }

    /// 결과 줄 r + d 가 새 장 줄 r 과 같다고 맞춘 뒤 새 줄을 붙이고 이 장을 기준으로 삼는다.
    private func attach(_ frame: ScrollFrame, hashes: [UInt64], profile: [UInt8], resultShift d: Int, top: Int, bottom: Int) -> Outcome {
        isLost = false
        lastBands = (top, bottom)
        let bodyEnd = height - bottom
        // 결과 끝(rows)은 새 장 줄 rows - d
        let from = rows - d
        let offset = d
        var appended = 0
        if from < bodyEnd {
            let start = max(from, top)
            appended = appendRows(frame, from: start, to: bodyEnd)
            committedEnd = start + appended
        } else {
            committedEnd = from
        }
        restoreFloating(frame, offset: offset, lo: top, hi: bodyEnd)
        reference = frame
        refHashes = hashes
        refProfile = profile
        lastShift = 0
        if isFull { return .full }
        return appended > 0 ? .appended(appended) : .moved
    }

    /// 새 장의 [lo, hi) 줄을 결과의 아랫부분(장 높이의 4배까지)과 맞춘다. 결과 줄 = 새 장 줄 + d.
    private func matchTail(hashes: [UInt64], frame: ScrollFrame, lo: Int, hi: Int) -> Int? {
        guard rows > 0, hi - lo > 16 else { return nil }
        let tailLo = max(0, rows - height * 4)
        var index: [UInt64: Int] = [:]
        var dup = Set<UInt64>()
        for q in tailLo..<rows {
            let h = resultHashes[q]
            if index[h] != nil { dup.insert(h) } else { index[h] = q }
        }
        var votes: [Int: Int] = [:]
        for r in lo..<hi {
            let h = hashes[r]
            guard !dup.contains(h), let q = index[h] else { continue }
            votes[q - r, default: 0] += 1
        }
        // 표가 많은 것부터, 같으면 결과 끝에 가까운 것
        let candidates = votes.filter { $0.value >= 3 }.sorted { a, b in a.value != b.value ? a.value > b.value : a.key > b.key }
            .prefix(4).map(\.key)
        let minOverlap = max(8, min(48, (hi - lo) / 5))
        var best: (d: Int, cost: Double)?
        for d in candidates {
            // 겹치는 새 장 줄: r 이 [lo, hi) 이고 r + d 가 [tailLo, rows)
            let a = max(lo, tailLo - d), b = min(hi, rows - d)
            guard b - a >= minOverlap else { continue }
            let c = Self.cost(frame.pixels, buffer, rows: a..<b, shift: d, width: width, xs: sampleXs)
            if best == nil || c < best!.cost { best = (d, c) }
        }
        guard let b = best, b.cost <= 3.0 else { return nil }
        let a = max(lo, tailLo - b.d), e = min(hi, rows - b.d)
        guard a < e, Set(hashes[a..<e]).count >= 3 else { return nil }
        return b.d
    }

    /// 끝내기: 마지막 장에서 아직 안 넣은 아래쪽(바닥글 포함)을 붙여 한 장으로.
    func finish() -> CGImage? {
        guard let ref = reference else { return nil }
        if rows == 0 {
            appendRows(ref, from: 0, to: height, ignoreLimit: true, refillFrom: height)
        } else {
            // 위로 되돌린 채 끝나도 바닥글은 한 번 넣는다
            appendRows(ref, from: max(0, min(committedEnd, height - lastBands.bottom)), to: height, ignoreLimit: true, refillFrom: height)
        }
        return Self.image(buffer, width: width, height: rows)
    }

    /// 지금까지 이어진 모양(가로를 줄인 것)
    func thumbnail() -> CGImage? {
        guard thumbRows > 0 else {
            return reference.flatMap { r in Self.image(Self.scaleDown(r.pixels, width: width, rows: height, to: thumbWidth), width: thumbWidth,
                                                         height: max(1, Int(Double(height) * thumbScale))) }
        }
        return Self.image(thumb, width: thumbWidth, height: thumbRows)
    }

    // MARK: 이동량

    private func findShift(hashes: [UInt64], profile: [UInt8], top: Int, bottom: Int, frame: ScrollFrame, ref: ScrollFrame) -> Int? {
        let lo = top, hi = height - bottom          // 비교할 줄 범위 [lo, hi)
        let span = hi - lo
        let minOverlap = max(8, min(48, span / 5))
        guard span > minOverlap else { return nil }

        // 2-1) 줄 해시 투표: 기준 장에서 한 번만 나오는 '특이한' 줄끼리 짝짓기
        var refIndex: [UInt64: Int] = [:]
        var dup = Set<UInt64>()
        for r in lo..<hi {
            let h = refHashes[r]
            if refIndex[h] != nil { dup.insert(h) } else { refIndex[h] = r }
        }
        var votes: [Int: Int] = [:]
        for r in lo..<hi {
            let h = hashes[r]
            guard !dup.contains(h), let rr = refIndex[h] else { continue }
            let d = rr - r
            if d != 0 { votes[d, default: 0] += 1 }
        }
        var candidates = votes.filter { $0.value >= 2 }.sorted { a, b in
            a.value != b.value ? a.value > b.value : abs(a.key - lastShift) < abs(b.key - lastShift)
        }.prefix(4).map(\.key)

        // 2-2) 해시로 안 되면(미세한 색 차이·흐린 글자) 줄 밝기 묶음으로 전부 훑는다
        if candidates.isEmpty {
            candidates = coarseSearch(profile: profile, lo: lo, hi: hi, minOverlap: minOverlap)
        }
        var best: (d: Int, cost: Double)?
        for d in candidates {
            guard abs(d) <= span - minOverlap else { continue }
            let c = cost(frame, ref, shift: d, lo: lo, hi: hi)
            if best == nil || c < best!.cost { best = (d, c) }
        }
        guard let b = best, b.cost <= 3.0 else { return nil }
        // 겹친 곳이 전부 빈 줄(무늬 없음)이면 얼마나 움직였는지 알 수 없다
        guard informative(hashes, shift: b.d, lo: lo, hi: hi) else { return nil }
        return b.d
    }

    /// 줄 밝기 묶음(가로 16칸 평균)을 모든 이동량에 대해 비교해 가장 잘 맞는 몇 개를 돌려준다.
    private func coarseSearch(profile: [UInt8], lo: Int, hi: Int, minOverlap: Int) -> [Int] {
        let span = hi - lo
        var scored: [(Int, Int)] = []
        let step = span > 600 ? 2 : 1
        for d in stride(from: -(span - minOverlap), through: span - minOverlap, by: 1) where d != 0 {
            // 새 장 줄 r 은 기준 장 줄 r + d
            let a = max(lo, lo - d), b = min(hi, hi - d)
            guard b - a >= minOverlap else { continue }
            var sum = 0, n = 0
            var r = a
            while r < b {
                let p = r * 16, q = (r + d) * 16
                for k in 0..<16 { sum += abs(Int(profile[p + k]) - Int(refProfile[q + k])) }
                n += 16
                r += step
            }
            scored.append((d, sum * 64 / max(1, n)))
        }
        return scored.sorted { $0.1 < $1.1 }.prefix(4).map(\.0)
    }

    /// 이동량 d 로 겹쳤을 때 표본 화소의 평균 차이(0~255). 줄의 15%까지는 크게 달라도 봐준다. 줄마다 가로 칸 2개도 뺀다(움직이는 그림, 그림자가 생기는 머리글 등).
    private func cost(_ f: ScrollFrame, _ ref: ScrollFrame, shift d: Int, lo: Int, hi: Int) -> Double {
        let a = max(lo, lo - d), b = min(hi, hi - d)
        guard b > a else { return .infinity }
        return Self.cost(f.pixels, ref.pixels, rows: a..<b, shift: d, width: width, xs: sampleXs)
    }

    /// 화소 배열 둘(한 줄 = width*4)에서 f 의 줄 r 과 ref 의 줄 r + d 를 비교한 평균 차이
    private static func cost(_ fpx: [UInt8], _ rpx: [UInt8], rows: Range<Int>, shift d: Int, width: Int, xs: [Int]) -> Double {
        guard !rows.isEmpty else { return .infinity }
        var rowCosts: [Int] = []
        rowCosts.reserveCapacity(rows.count)
        fpx.withUnsafeBufferPointer { fp in
            rpx.withUnsafeBufferPointer { rp in
                // 가로를 8칸으로 나눠 가장 안 맞는 2칸은 뺀다(화면 한쪽에 떠 있는 스티커·버튼이 비교를 망치지 않게)
                let groups = 8
                var g = [Int](repeating: 0, count: groups)
                for r in rows {
                    let p = r * width * 4, q = (r + d) * width * 4
                    for k in 0..<groups { g[k] = 0 }
                    for (n, x) in xs.enumerated() {
                        let i = p + x * 4, j = q + x * 4
                        g[n * groups / xs.count] += abs(Int(fp[i]) - Int(rp[j])) + abs(Int(fp[i + 1]) - Int(rp[j + 1])) + abs(Int(fp[i + 2]) - Int(rp[j + 2]))
                    }
                    g.sort()
                    rowCosts.append(g[0..<(groups - 2)].reduce(0, +))
                }
            }
        }
        rowCosts.sort()
        let keep = max(1, rowCosts.count - rowCosts.count * 15 / 100)
        let total = rowCosts.prefix(keep).reduce(0, +)
        return Double(total) / Double(keep * (xs.count * 6 / 8) * 3)
    }

    /// 같은 자리의 두 줄이 거의 같은지(색 보정·흐림으로 화소가 조금 흔들려도 같다고 본다)
    private func rowsAlike(_ f: ScrollFrame, _ ref: ScrollFrame, _ r: Int) -> Bool {
        let p = r * width * 4
        var s = 0, worst = 0
        for x in sampleXs {
            let i = p + x * 4
            let d = abs(Int(f.pixels[i]) - Int(ref.pixels[i])) + abs(Int(f.pixels[i + 1]) - Int(ref.pixels[i + 1]))
                + abs(Int(f.pixels[i + 2]) - Int(ref.pixels[i + 2]))
            s += d
            worst = max(worst, d)
        }
        return worst <= 24 && s <= samples * 3 * 2
    }

    /// 겹친 부분에 무늬(서로 다른 줄)가 있는지
    private func informative(_ hs: [UInt64], shift d: Int, lo: Int, hi: Int) -> Bool {
        let a = max(lo, lo - d), b = min(hi, hi - d)
        guard b > a else { return false }
        return Set(hs[a..<b]).count >= 3
    }

    // MARK: 줄 특징

    private func rowHash(_ px: [UInt8], row r: Int) -> UInt64 {
        var h: UInt64 = 0xcbf29ce484222325
        let base = r * width * 4
        for x in sampleXs {
            let i = base + x * 4
            let v = UInt64(px[i] >> 2) | UInt64(px[i + 1] >> 2) << 8 | UInt64(px[i + 2] >> 2) << 16
            h = (h ^ v) &* 0x100000001b3
        }
        return h
    }

    private func rowHashes(_ f: ScrollFrame) -> [UInt64] {
        var out = [UInt64](repeating: 0, count: height)
        f.pixels.withUnsafeBufferPointer { p in
            for r in 0..<height {
                var h: UInt64 = 0xcbf29ce484222325
                let base = r * width * 4
                for x in sampleXs {
                    let i = base + x * 4
                    // 아래 2비트는 버려 미세한 차이에 덜 흔들리게
                    let v = UInt64(p[i] >> 2) | UInt64(p[i + 1] >> 2) << 8 | UInt64(p[i + 2] >> 2) << 16
                    h = (h ^ v) &* 0x100000001b3
                }
                out[r] = h
            }
        }
        return out
    }

    private func rowProfile(_ f: ScrollFrame) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: height * 16)
        let cell = max(1, samples / 16)
        f.pixels.withUnsafeBufferPointer { p in
            for r in 0..<height {
                let base = r * width * 4
                for k in 0..<16 {
                    var s = 0, n = 0
                    for t in 0..<cell {
                        let si = k * cell + t
                        guard si < samples else { break }
                        let i = base + sampleXs[si] * 4
                        s += Int(p[i]) + Int(p[i + 1]) * 2 + Int(p[i + 2])
                        n += 4
                    }
                    out[r * 16 + k] = UInt8(n > 0 ? s / n : 0)
                }
            }
        }
        return out
    }

    // MARK: 결과 쌓기

    @discardableResult
    /// refillFrom: 이 화면 줄부터만 나중에 떠 있는 것을 걷어낼 수 있다(그 위는 머리글, 끝내기 때 붙이는 줄은 다음 장이 없다).
    private func appendRows(_ f: ScrollFrame, from: Int, to: Int, ignoreLimit: Bool = false, refillFrom: Int = 0) -> Int {
        var n = max(0, min(to, height) - max(0, from))
        guard n > 0 else { return 0 }
        if !ignoreLimit, rows + n >= maxHeight {
            n = max(0, maxHeight - rows)
            isFull = true
        }
        guard n > 0 else { return 0 }
        let stride = width * 4
        let start = max(0, from) * stride
        buffer.append(contentsOf: f.pixels[start..<(start + n * stride)])
        for r in max(0, from)..<(max(0, from) + n) {
            resultHashes.append(rowHash(f.pixels, row: r))
            sourceRow.append(r >= refillFrom ? Int32(r) : -1)
        }
        rows += n
        growThumb(f, from: max(0, from), count: n)
        return n
    }

    // MARK: 떠 있는 것 걷어내기

    /// 내용은 shift 만큼 움직였는데(새 장 줄 r = 기준 장 줄 r + shift) 화면 같은 자리 화소는 그대로고
    /// 움직인 내용과는 다르면, 그 화소는 화면에 떠 있는 것이다. 가장자리까지 덮게 둘레 3화소를 함께 표시한다.
    private func markFloating(_ f: ScrollFrame, _ ref: ScrollFrame, shift d: Int, lo: Int, hi: Int) {
        // 화면 자리 r 에서 두 장이 같은데, 내용이 옮겨 간 자리와는 다르면 떠 있는 것.
        // 새 장 줄 r 의 내용은 기준 장 줄 r + d 에 있었고, 기준 장 줄 r 의 내용은 새 장 줄 r - d 로 갔다.
        // 둘 중 비교할 수 있는 쪽 어디서든 다르면 표시한다(그래야 새 줄이 붙는 아래쪽도 잡힌다).
        guard lo < hi, d != 0 else { return }
        let before = floatingPixels
        let w = width, h = height, pad = 3
        func diff(_ a: UnsafeBufferPointer<UInt8>, _ i: Int, _ b: UnsafeBufferPointer<UInt8>, _ j: Int) -> Int {
            abs(Int(a[i]) - Int(b[j])) + abs(Int(a[i + 1]) - Int(b[j + 1])) + abs(Int(a[i + 2]) - Int(b[j + 2]))
        }
        f.pixels.withUnsafeBufferPointer { fp in
            ref.pixels.withUnsafeBufferPointer { rp in
                floating.withUnsafeMutableBufferPointer { fl in
                    var r = lo
                    while r < hi {
                        let up = r + d, down = r - d
                        let hasUp = up >= lo && up < hi, hasDown = down >= lo && down < hi
                        if hasUp || hasDown {
                            let p = r * w * 4
                            var x = 0
                            while x < w {
                                let i = p + x * 4
                                if diff(fp, i, rp, i) <= 12 {
                                    // 비교 상대도 제자리에 멈춰 있으면(그게 떠 있는 것일 수 있다) 증거로 쓰지 않는다
                                    let u = up * w * 4 + x * 4, v = down * w * 4 + x * 4
                                    let moved = (hasUp && diff(fp, u, rp, u) > 12 && diff(fp, i, rp, u) >= 48)
                                        || (hasDown && diff(fp, v, rp, v) > 12 && diff(rp, i, fp, v) >= 48)
                                    if moved {
                                        for rr in max(0, r - pad)...min(h - 1, r + pad) {
                                            floatingRow[rr] = true
                                            for xx in max(0, x - pad)...min(w - 1, x + pad) where fl[rr * w + xx] == 0 {
                                                fl[rr * w + xx] = 1
                                                floatingPixels += 1
                                            }
                                        }
                                    }
                                }
                                x += 2
                            }
                        }
                        r += 2
                    }
                }
            }
        }
        if floatingPixels > before { fillFloatingGaps() }
    }

    /// 떠 있는 것 안쪽인데 비교 증거가 없어 빠진 틈(위아래 내용이 둘 다 빈 배경일 때 생김)을 메운다.
    /// 같은 열·같은 줄에서 표시 사이가 16화소 이하면 그 사이도 떠 있는 것으로 본다.
    private func fillFloatingGaps() {
        let w = width, h = height, gap = 16
        floating.withUnsafeMutableBufferPointer { fl in
            // 세로
            for x in 0..<w {
                var last = -1
                for r in 0..<h where fl[r * w + x] != 0 {
                    if last >= 0, r - last > 1, r - last <= gap {
                        for rr in (last + 1)..<r { fl[rr * w + x] = 1; floatingRow[rr] = true; floatingPixels += 1 }
                    }
                    last = r
                }
            }
            // 가로
            for r in 0..<h where floatingRow[r] {
                var last = -1
                for x in 0..<w where fl[r * w + x] != 0 {
                    if last >= 0, x - last > 1, x - last <= gap {
                        for xx in (last + 1)..<x { fl[r * w + xx] = 1; floatingPixels += 1 }
                    }
                    last = x
                }
            }
        }
    }

    /// 결과 줄 중 이 장에 보이는 줄([lo, hi), 결과 줄 = 장 줄 + offset)에서, 처음 가져올 때 떠 있는 것에 가렸던 화소를
    /// 이 장에서 가려지지 않았으면 이 장 화소로 바꾼다.
    private func restoreFloating(_ f: ScrollFrame, offset: Int, lo: Int, hi: Int) {
        guard floatingPixels > 0 else { return }
        let w = width
        for s in lo..<hi {
            let q = s + offset
            guard q >= 0, q < rows else { continue }
            let src = Int(sourceRow[q])
            guard src >= 0, src != s, floatingRow[src] else { continue }
            var changed = false
            for x in 0..<w where floating[src * w + x] != 0 && floating[s * w + x] == 0 {
                let i = (s * w + x) * 4, o = (q * w + x) * 4
                buffer[o] = f.pixels[i]; buffer[o + 1] = f.pixels[i + 1]; buffer[o + 2] = f.pixels[i + 2]; buffer[o + 3] = f.pixels[i + 3]
                restoredPixels += 1
                changed = true
            }
            // 출처 줄은 그대로 둔다: 표시가 장마다 늘어나니, 보이는 동안 다음 장들이 빈틈을 마저 채운다
            if changed { resultHashes[q] = rowHash(buffer, row: q) }
        }
    }

    /// 미리보기 줄을 결과가 자란 만큼만 만든다(가까운 화소를 고르는 단순 축소)
    private func growThumb(_ f: ScrollFrame, from: Int, count: Int) {
        let s = thumbScale
        let target = Int(Double(rows) * s)
        guard target > thumbRows else { return }
        let firstResultRow = rows - count
        var add = [UInt8](repeating: 0, count: (target - thumbRows) * thumbWidth * 4)
        var k = 0
        for j in thumbRows..<target {
            let resultRow = min(rows - 1, Int(Double(j) / s))
            // 이번에 붙인 줄이면 새 장에서, 아니면 이미 쌓인 결과에서 읽는다
            let src: Int
            if resultRow >= firstResultRow {
                src = (from + resultRow - firstResultRow) * width * 4
                for x in 0..<thumbWidth {
                    let sx = min(width - 1, Int(Double(x) / s)) * 4
                    add[k] = f.pixels[src + sx]; add[k + 1] = f.pixels[src + sx + 1]
                    add[k + 2] = f.pixels[src + sx + 2]; add[k + 3] = 255
                    k += 4
                }
            } else {
                src = resultRow * width * 4
                for x in 0..<thumbWidth {
                    let sx = min(width - 1, Int(Double(x) / s)) * 4
                    add[k] = buffer[src + sx]; add[k + 1] = buffer[src + sx + 1]
                    add[k + 2] = buffer[src + sx + 2]; add[k + 3] = 255
                    k += 4
                }
            }
        }
        thumb.append(contentsOf: add)
        thumbRows = target
    }

    private static func scaleDown(_ px: [UInt8], width: Int, rows: Int, to tw: Int) -> [UInt8] {
        let s = Double(tw) / Double(width)
        let th = max(1, Int(Double(rows) * s))
        var out = [UInt8](repeating: 255, count: th * tw * 4)
        for j in 0..<th {
            let sr = min(rows - 1, Int(Double(j) / s)) * width * 4
            for x in 0..<tw {
                let sx = min(width - 1, Int(Double(x) / s)) * 4, o = (j * tw + x) * 4
                out[o] = px[sr + sx]; out[o + 1] = px[sr + sx + 1]; out[o + 2] = px[sr + sx + 2]
            }
        }
        return out
    }

    static func image(_ px: [UInt8], width: Int, height: Int) -> CGImage? {
        guard width > 0, height > 0, px.count >= width * height * 4,
              let provider = CGDataProvider(data: Data(px[0..<(width * height * 4)]) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
