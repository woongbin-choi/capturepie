import AppKit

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
    private(set) var maxHeight: Int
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

    // 세로 띠: 화면을 가로로 여러 띠로 나눠 띠마다 줄 해시를 만든다. 가만히 있는 옆 메뉴나 떠 있는 그림이 있어도
    // 움직인 띠끼리만 비교하면 본문이 얼마나 움직였는지 정확히 나온다.
    private static let strips = 24
    private let stripXs: [[Int]]
    private var refStrips: [UInt64] = []
    /// 본문 띠: 제자리에 있던 장보다 함께 움직인 장이 많은 띠
    private var mainStrips = [Bool](repeating: false, count: ScrollStitcher.strips)
    private var stripMoved = [Int](repeating: 0, count: ScrollStitcher.strips)
    private var stripStill = [Int](repeating: 0, count: ScrollStitcher.strips)

    // 옆에 가만히 있는 칸(옆 메뉴 등)을 한 번만 남기는 데 쓴다
    private var firstFrame: ScrollFrame?
    /// 화면 열마다, 본문과 함께 움직인 장 수와 제자리에 가만히 있던 장 수. 화소가 아니라 장으로 세어
    /// 한두 장의 엉뚱한 변화(막대가 사라짐, 창이 바뀜)가 전체를 뒤집지 못하게 한다.
    private var movedFrames: [Int32]
    private var stillFrames: [Int32]
    /// 화면 줄마다 본문 띠가 움직인 장 수와 제자리였던 장 수
    private var rowMoved: [Int32]
    private var rowStill: [Int32]
    /// 최근에 맞춘 장들의 위·아래 고정 띠 높이(보정하기 전, 본 그대로)
    private var recentBands: [(top: Int, bottom: Int)] = []
    /// 짝마다 찾은 바닥글 높이 중 가장 작은 것(우연히 같았던 빈 줄이 빠진 진짜 바닥글)
    private var trueBottom = Int.max
    /// 놓친 뒤 새로 연 구간: 첫 줄보다 위로 올라가면 그 줄도 위에 붙인다(첫 구간은 시작한 자리가 맨 위다)
    var growsUp = false
    /// 앞 구간에서 이미 알아낸 고정 띠 높이를 물려받는다
    func inherit(_ o: ScrollStitcher) { if let b = o.usualBands { recentBands = Array(repeating: b, count: 3) } }
    /// 지금까지 맞춘 장 수
    private(set) var matched = 0
    /// 방금 장에서 위에 붙은 줄 수
    private(set) var grewUp = 0
    /// 위로 붙일 때 정한 머리글 높이
    private(set) var headRows: Int?

    // 화면에 떠 있는 것(스티커·고정 버튼 등): 내용은 움직이는데 화면 같은 자리에 남는 화소. 표시된 화소는 아래 투표에서 빠진다.
    /// 화면 화소마다 '떠 있음' 표시(장 크기)
    private var floating: [UInt8] = []
    /// 화소마다(짝수 자리만) 떠 있어 보인 정도(위아래 두 쪽 다 다른 짝 3, 한쪽만 다른 짝 1). 그 자리가 바뀌면 0 으로 돌아간다
    private var floatEvidence: [UInt8] = []
    /// 화면 줄마다 떠 있는 화소가 하나라도 있는지
    private var floatingRow: [Bool] = []

    /// 결과 화소마다 지금 값에 동의한 장 수(다른 값이 오면 줄어든다). 같은 내용이 굴러가는 동안 여러 장에 찍히므로,
    /// 한두 장에서만 그 위에 있던 것(떠 있는 스티커·버튼, 브라우저가 덜 그린 타일)은 여기서 진다.
    private var support: [UInt8] = []
    /// 여러 장을 견줘 바로잡은 화소 수(확인용)
    private(set) var correctedPixels = 0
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
        let per = max(4, min(320, usable) / Self.strips)
        stripXs = (0..<Self.strips).map { k in
            let a = usable * k / Self.strips, b = max(a + 1, usable * (k + 1) / Self.strips)
            return (0..<per).map { min(usable - 1, a + (b - a) * $0 / per) }
        }
        movedFrames = [Int32](repeating: 0, count: width)
        rowMoved = [Int32](repeating: 0, count: height)
        rowStill = rowMoved
        stillFrames = [Int32](repeating: 0, count: width)
        floating = [UInt8](repeating: 0, count: width * height)
        floatEvidence = [UInt8](repeating: 0, count: width * height)
        floatingRow = [Bool](repeating: false, count: height)
        buffer.reserveCapacity(min(self.maxHeight, height * 6) * width * 4)
    }

    // MARK: 넣기

    @discardableResult
    func add(_ frame: ScrollFrame) -> Outcome {
        guard frame.width == width, frame.height == height else { return .lost }
        if isFull { return .full }
        let hashes = rowHashes(frame)
        let profile = rowProfile(frame)
        let strips = stripHashes(frame.pixels, rows: 0..<height)
        guard let ref = reference else {
            isLost = false
            reference = frame
            refHashes = hashes
            refProfile = profile
            refStrips = strips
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
        let seenTop = top, seenBottom = bottom
        // 고정 막대 안이 잠깐 바뀐 장(불러오는 중 표시, 주소 바뀜)에서는 띠가 얇게 나와 막대가 본문에 섞인다. 최근 장들의 가운데 값보다 얇으면 그 값을 쓴다
        if recentBands.count >= 3 {
            let t = recentBands.map(\.top).sorted()[recentBands.count / 2], b = recentBands.map(\.bottom).sorted()[recentBands.count / 2]
            if height - max(top, t) - max(bottom, b) >= height / 4 { top = max(top, t); bottom = max(bottom, b) }
        }
        let content = height - top - bottom
        // 바뀐 곳이 아주 조금이면(깜박이는 커서·작은 애니메이션) 스크롤이 아니다
        if content < max(4, height / 50) { return settleInPlace(frame, hashes: hashes, profile: profile, strips: strips, top: top, bottom: bottom) }

        // 2) 세로 이동량을 먼저 찾는다. 이동으로 잘 설명되지 않을 때만 제자리에서 바뀐 장인지 본다
        //    (거꾸로 하면 조금 굴린 장을 제자리로 보고 그만큼의 줄을 잃는다)
        let found = findShift(strips: strips, profile: profile, top: top, bottom: bottom, frame: frame, ref: ref)
        if rows > 0, found == nil {
            let t = min(top, lastBands.top), b = min(bottom, lastBands.bottom)
            // 본문은 제자리인데 옆 칸이나 일부만 바뀌었거나(메뉴에 마우스 올림, 덜 그린 곳을 마저 그림), 본문 띠는 한 줄도 안 바뀌었다
            if bodyStayed(strips, lo: t, hi: height - b) || bodyUntouched(strips, lo: top, hi: height - bottom) {
                return settleInPlace(frame, hashes: hashes, profile: profile, strips: strips, top: top, bottom: bottom)
            }
        }

        // 3) 직전 장과 안 맞으면 지금까지 이어진 결과의 아랫부분과 맞춰 본다
        //    (너무 빨리 내렸다가 되돌아오거나, 목록이 다시 그려져 직전 장이 쓸모없어졌을 때)
        guard let shift = found else {
            if let d = match(strips: strips, frame: frame, lo: top, hi: height - bottom, in: max(0, rows - height * 4)..<rows) {
                return attach(frame, hashes: hashes, profile: profile, strips: strips, resultShift: d, top: max(top, usualBands?.top ?? 0), bottom: bottom)
            }
            if !isLost { lostCount += 1 }
            isLost = true
            return .lost
        }
        // 고정 막대 안이 장마다 바뀌면(탭에서 도는 표시) 위에서부터 같은 줄만 세서는 막대를 못 알아본다. 본문이 움직인 범위로 다시 정한다
        var bandTop = seenTop, bandBottom = seenBottom
        if let body = movingBody(strips, shift: shift) {
            var a = body.lowerBound, b = body.upperBound
            while a > seenTop, !same(a - 1) { a -= 1 }
            while b < height - seenBottom, !same(b) { b += 1 }
            bandTop = max(bandTop, a)
            bandBottom = max(bandBottom, height - b)
            // 아래쪽은 덜 그려져 안 움직인 듯 보일 수 있어, 여러 장에서 되풀이될 때(가운데 값)만 믿는다
            top = max(top, a)
        }
        learnStrips(strips, shift: shift, lo: top, hi: height - bottom)
        recentBands.append((bandTop, bandBottom))
        if recentBands.count > 9 { recentBands.removeFirst() }
        matched += 1
        isLost = false

        lastBands = (top, bottom)
        let bodyEnd = height - bottom
        if rows == 0 {
            // 첫 장: 바닥글 위까지 넣는다(머리글은 여기서 한 번)
            appendRows(ref, from: 0, to: bodyEnd)
            committedEnd = bodyEnd
            firstFrame = ref
        }
        trueBottom = min(trueBottom, seenBottom)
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
        blend(frame, shift: shift, offset: offset, lo: top, hi: bodyEnd - appended, bodyEnd: bodyEnd)
        grewUp = growsUp && offset < 0 ? prependRows(frame, count: -offset, bodyEnd: bodyEnd) : 0
        reference = frame
        refHashes = hashes
        refProfile = profile
        refStrips = strips
        lastShift = shift
        if isFull { return .full }
        return appended > 0 ? .appended(appended) : .moved
    }

    /// 움직이지 않았는데 일부가 바뀐 장(덜 그려졌던 곳이 마저 그려짐 등): 바뀐 화소를 옮겨 적고 이 장을 기준으로 삼는다.
    private func settleInPlace(_ frame: ScrollFrame, hashes: [UInt64], profile: [UInt8], strips: [UInt64], top: Int, bottom: Int) -> Outcome {
        isLost = false
        if rows > 0, let ref = reference { repaint(frame, ref, offset: rows - committedEnd, lo: top, hi: height - bottom) }
        reference = frame
        refHashes = hashes
        refProfile = profile
        refStrips = strips
        return .unchanged
    }

    /// 결과 줄 r + d 가 새 장 줄 r 과 같다고 맞춘 뒤 새 줄을 붙이고 이 장을 기준으로 삼는다.
    private func attach(_ frame: ScrollFrame, hashes: [UInt64], profile: [UInt8], strips: [UInt64], resultShift d: Int, top: Int, bottom: Int) -> Outcome {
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
        blend(frame, shift: nil, offset: offset, lo: top, hi: bodyEnd - appended, bodyEnd: bodyEnd)
        reference = frame
        refHashes = hashes
        refProfile = profile
        refStrips = strips
        lastShift = 0
        if isFull { return .full }
        return appended > 0 ? .appended(appended) : .moved
    }

    /// 이미 이어진 줄이 이 장에도 보이면(결과 줄 = 장 줄 + offset) 화소마다 표를 더한다.
    /// 같으면 지금 값이 굳어지고, 다르면 약해지다가 남은 표가 하나뿐이면 새 값으로 바뀐다. 덜 믿을 화소는 이렇게 다룬다:
    /// - 바닥 쪽 1/3: 브라우저가 아직 덜 그렸을 수 있어 같아도 굳히지 않는다.
    /// - 위쪽 1/8: 못 알아본 고정 머리글일 수 있어 달라도 바꾸지 않는다(본문과 함께 움직이는 걸 여러 번 본 줄부터는 믿는다).
    /// - 떠 있는 것으로 표시된 화소: 표를 던지지 않는다. 직전 장에서 가려져 있던 값이면 그 표도 없던 것으로 한다.
    /// shift: 직전 장에서 이만큼 아래 줄에 있었다(결과와 바로 맞춘 장이면 nil)
    private func blend(_ f: ScrollFrame, shift: Int?, offset: Int, lo: Int, hi: Int, bodyEnd: Int) {
        let a = max(lo, -offset), b = min(hi, rows - offset), w = width
        guard a < b else { return }
        // 본문과 함께 움직인 게 확인된 줄이 나오면 거기부터는 다 본문이다(머리글은 위에만 있다)
        var headEnd = lo
        let headMax = lo + (bodyEnd - lo) / 8
        while headEnd < headMax {
            if rowMoved[headEnd] >= 2, !(headEnd..<min(height, headEnd + 12)).contains(where: { rowStill[$0] >= rowMoved[$0] && rowStill[$0] > 0 }) { break }
            headEnd += 1
        }
        let settledEnd = bodyEnd - (bodyEnd - lo) / 3
        // 줄끼리는 서로 상관이 없어 여러 코어에 나눠 맡긴다
        let chunk = max(32, (b - a + 7) / 8)
        var fixed = 0
        f.pixels.withUnsafeBufferPointer { p in
            buffer.withUnsafeMutableBufferPointer { o in
                support.withUnsafeMutableBufferPointer { v in
                    floating.withUnsafeBufferPointer { m in
                        nonisolated(unsafe) let p = p, o = o, v = v, m = m, me = self
                        fixed = Self.parallel((b - a + chunk - 1) / chunk) { c -> Int in
                        var fixed = 0
                        for r in (a + c * chunk)..<min(b, a + (c + 1) * chunk) {
                            var i = r * w * 4, j = (r + offset) * w * 4, k = (r + offset) * w
                            let now = me.floatingRow[r] ? r * w : -1
                            var before = -1
                            if let shift, r + shift >= 0, r + shift < me.height, me.floatingRow[r + shift] { before = (r + shift) * w }
                            for x in 0..<w {
                                defer { i += 4; j += 4; k += 1 }
                                if now >= 0, m[now + x] != 0 { continue }
                                if before >= 0, m[before + x] != 0, v[k] == 1 { v[k] = 0 }
                                let d = abs(Int(p[i]) - Int(o[j])) + abs(Int(p[i + 1]) - Int(o[j + 1])) + abs(Int(p[i + 2]) - Int(o[j + 2]))
                                if d <= 12 {
                                    if r < settledEnd { if v[k] < 250 { v[k] += 1 } } else if v[k] == 0 { v[k] = 1 }
                                } else if r >= headEnd {
                                    if v[k] <= 1 {
                                        o[j] = p[i]; o[j + 1] = p[i + 1]; o[j + 2] = p[i + 2]
                                        v[k] = 1
                                        fixed += 1
                                    } else {
                                        v[k] -= 1
                                    }
                                }
                            }
                        }
                        return fixed
                        }.reduce(0, +)
                    }
                }
            }
        }
        correctedPixels += fixed
    }

    /// 제자리에서 다시 그려진 화소: 아직 굳지 않은 자리면 새 값으로 바꾼다(멈춘 화면이 가장 믿을 만하다).
    private func repaint(_ f: ScrollFrame, _ ref: ScrollFrame, offset: Int, lo: Int, hi: Int) {
        let a = max(lo, -offset), b = min(hi, rows - offset)
        guard a < b else { return }
        for r in a..<b {
            for x in 0..<width {
                let i = (r * width + x) * 4, k = (r + offset) * width + x, j = k * 4
                let changed = f.pixels[i] != ref.pixels[i] || f.pixels[i + 1] != ref.pixels[i + 1] || f.pixels[i + 2] != ref.pixels[i + 2]
                guard changed ? support[k] <= 2 : support[k] <= 1 && floating[r * width + x] == 0 else { continue }
                buffer[j] = f.pixels[i]; buffer[j + 1] = f.pixels[i + 1]; buffer[j + 2] = f.pixels[i + 2]
                support[k] = 1
            }
        }
    }

    /// 새 장의 [lo, hi) 줄을 결과의 span 줄들과 맞춘다. 결과 줄 = 새 장 줄 + d.
    private func match(strips: [UInt64], frame: ScrollFrame, lo: Int, hi: Int, in span: Range<Int>, need: Double = 0.75) -> Int? {
        guard rows > 0, hi - lo > 16 else { return nil }
        let tailLo = span.lowerBound, tailHi = span.upperBound
        let tail = stripHashes(buffer, rows: span)
        let use = (0..<Self.strips).filter { mainStrips[$0] }
        guard !use.isEmpty else { return nil }
        var votes: [Int: Int] = [:]
        vote(use, new: strips, newRows: lo..<hi, old: tail, oldRows: 0..<(tailHi - tailLo), oldBase: tailLo, into: &votes)
        // 표가 많은 것부터, 같으면 결과 끝에 가까운 것
        let most = votes.values.max() ?? 0
        let candidates = votes.filter { $0.value >= 3 && $0.value * 8 >= most }.sorted { a, b in a.value != b.value ? a.value > b.value : a.key > b.key }
            .prefix(10).map(\.key)
        let minOverlap = max(8, min(48, (hi - lo) / 5))
        var best: (d: Int, score: Double)?
        let scores = Self.parallel(candidates.count) { i -> Double in
            // 겹치는 새 장 줄: r 이 [lo, hi) 이고 r + d 가 [tailLo, tailHi)
            let d = candidates[i], a = max(lo, tailLo - d), b = min(hi, tailHi - d)
            return b - a >= minOverlap ? agreement(frame.pixels, buffer, still: nil, rows: a..<b, shift: d, strips: use) : -1
        }
        for (d, c) in zip(candidates, scores) where c >= 0 {
            if best == nil || c > best!.score { best = (d, c) }
        }
        guard let b = best, b.score >= need else { return nil }
        return b.d
    }

    /// 끝내기: 마지막 장에서 아직 안 넣은 아래쪽(바닥글 포함)을 붙여 한 장으로.
    /// gapRows: '여기 일부 빠짐' 띠를 그릴 줄(gapHeight 만큼 비워 둔 자리)
    func finish(gapRows: [Int] = [], gapHeight: Int = 0) -> CGImage? {
        guard let ref = reference else { return nil }
        if rows == 0 {
            appendRows(ref, from: 0, to: height, ignoreLimit: true)
        } else {
            // 위로 되돌린 채 끝나도 바닥글은 한 번 넣는다. 직전 비교의 바닥 띠는 위쪽만 조금 바뀐 장에서 커질 수 있어
            // 지금까지 본 가장 작은 띠를 쓴다(아니면 마지막 화면이 통째로 한 번 더 붙는다)
            appendRows(ref, from: max(0, min(committedEnd, height - min(trueBottom, height))), to: height, ignoreLimit: true)
        }
        keepSidesOnce()
        for r in gapRows { drawGap(at: r, height: gapHeight) }
        return Self.image(buffer, width: width, height: rows)
    }

    /// 본문은 움직이는데 끝까지 가만히 있던 왼쪽·오른쪽 칸(옆 메뉴, 스크롤 막대, 떠 있는 버튼)은 첫 화면 모습으로 한 번만 두고,
    /// 그 아래는 그 칸의 바탕색으로 채운다. 화면 높이마다 같은 메뉴가 되풀이되지 않게 한다.
    private func keepSidesOnce() {
        guard let first = firstFrame, rows > height, trueBottom < height else { return }
        // 짝수 열만 셌다. 가장 많이 움직인 자리 한가운데서 양옆으로 나가다가, 줄곧 가만히 있던 칸을 만나면 멈춘다
        let half = width / 2
        guard half > 6 else { return }
        let total = (0..<half).reduce(0) { $0 + Int(movedFrames[$1 * 2]) }
        guard total > 0 else { return }
        var sum = 0, center = 0
        while center < half - 1 {
            sum += Int(movedFrames[center * 2])
            if sum * 2 >= total { break }
            center += 1
        }
        func wall(_ j: Int) -> Bool { stillFrames[j * 2] >= 2 && stillFrames[j * 2] > movedFrames[j * 2] * 2 }
        let peak = movedFrames.max() ?? 0
        func body(_ j: Int) -> Bool { movedFrames[j * 2] >= 2 && movedFrames[j * 2] * 5 >= peak && movedFrames[j * 2] > stillFrames[j * 2] }
        // 본문 글자 위에 떠 있는 그림은 벽이 아니다: 그 너머에 본문이 또 있으면 계속 나간다
        func bodyBeyond(_ j: Int, _ step: Int) -> Bool {
            var t = j, run = 0
            while t >= 0, t < half {
                run = body(t) ? run + 1 : max(0, run - 1)
                if run >= 4 { return true }
                t += step
            }
            return false
        }
        func edge(_ step: Int) -> Int {
            var last = center, j = center
            while j >= 0, j < half {
                // 한두 열만 튀는 것에 속지 않게 가까운 6열 중 3열이 가만히 있어야 칸으로 본다
                if wall(j), (0..<6).filter({ let t = j + $0 * step; return t >= 0 && t < half && wall(t) }).count >= 3, !bodyBeyond(j, step) { break }
                if movedFrames[j * 2] > 0 { last = j }
                j += step
            }
            return last
        }
        let l = edge(-1) * 2, r = edge(1) * 2 + 1
        // 글자 가장자리의 옅은 화소까지 본문에 남긴다
        let left = max(0, l - 4), right = min(width, r + 5)
        let firstEnd = height - trueBottom, fillEnd = rows - trueBottom
        var fills = [UInt32](repeating: 0, count: width)
        for x in Array(0..<left) + Array(right..<width) {
            // 바탕색: 첫 화면 그 열에서 가장 많은 색
            var counts: [UInt32: Int] = [:]
            for y in 0..<firstEnd {
                let i = (y * width + x) * 4
                let c = UInt32(first.pixels[i]) | UInt32(first.pixels[i + 1]) << 8 | UInt32(first.pixels[i + 2]) << 16
                counts[c, default: 0] += 1
                buffer[i] = first.pixels[i]; buffer[i + 1] = first.pixels[i + 1]; buffer[i + 2] = first.pixels[i + 2]
            }
            guard let c = counts.max(by: { $0.value != $1.value ? $0.value < $1.value : $0.key < $1.key })?.key else { continue }
            fills[x] = c
            for y in firstEnd..<max(firstEnd, fillEnd) {
                let i = (y * width + x) * 4
                buffer[i] = UInt8(c & 255); buffer[i + 1] = UInt8(c >> 8 & 255); buffer[i + 2] = UInt8(c >> 16 & 255)
            }
        }
        // 창 전체를 찍으면 둥근 모서리 밖 바탕화면이 첫 화면 끝에 검은 조각으로 남는다. 양끝에서 바탕색을 만날 때까지 채운다
        func fillCorner(_ xs: [Int]) {
            guard let edge = xs.first else { return }
            func plain(_ y: Int, _ x: Int) -> Bool {
                let i = (y * width + x) * 4, c = fills[x]
                return abs(Int(buffer[i]) - Int(c & 255)) + abs(Int(buffer[i + 1]) - Int(c >> 8 & 255)) + abs(Int(buffer[i + 2]) - Int(c >> 16 & 255)) <= 12
            }
            var top = firstEnd
            while top > 0, !plain(top - 1, edge) { top -= 1 }
            guard firstEnd - top <= height / 16 else { return }
            for y in top..<firstEnd {
                for x in xs {
                    if plain(y, x) { break }
                    let i = (y * width + x) * 4, c = fills[x]
                    buffer[i] = UInt8(c & 255); buffer[i + 1] = UInt8(c >> 8 & 255); buffer[i + 2] = UInt8(c >> 16 & 255)
                }
            }
        }
        fillCorner(Array(0..<left))
        fillCorner(Array(right..<width).reversed())
    }

    /// 지금까지 이어진 모양(가로를 줄인 것)
    func thumbnail() -> CGImage? {
        guard thumbRows > 0 else {
            return reference.flatMap { r in Self.image(Self.scaleDown(r.pixels, width: width, rows: height, to: thumbWidth), width: thumbWidth,
                                                         height: max(1, Int(Double(height) * thumbScale))) }
        }
        return Self.image(thumb, width: thumbWidth, height: thumbRows)
    }

    func thumbPixels() -> [UInt8] {
        if thumbRows > 0 { return Array(thumb.prefix(thumbRows * thumbWidth * 4)) }
        return reference.map { Self.scaleDown($0.pixels, width: width, rows: height, to: thumbWidth) } ?? []
    }

    // MARK: 구간 잇기(ScrollChain 이 쓴다)

    /// 첫 줄보다 위로 올라가 새로 보인 count 줄을 머리글 바로 아래에 끼운다. 끼운 줄 수를 돌려준다
    private func prependRows(_ f: ScrollFrame, count: Int, bodyEnd: Int) -> Int {
        let t = headRows ?? usualBands?.top ?? 0
        headRows = t
        guard count <= bodyEnd - t else { return 0 }
        guard rows + count < maxHeight else { isFull = true; return 0 }
        let stride = width * 4
        buffer.insert(contentsOf: f.pixels[(t * stride)..<((t + count) * stride)], at: t * stride)
        support.insert(contentsOf: repeatElement(1, count: count * width), at: t * width)
        rows += count
        thumb.removeAll(keepingCapacity: true)
        thumbRows = 0
        growThumb(f, from: 0, count: 0)
        return count
    }

    /// 결과 줄 = 지금 화면 줄 + viewOffset
    var viewOffset: Int { rows - committedEnd }

    func limit(_ h: Int) { maxHeight = h }

    /// 여러 장에서 본 고정 띠 높이(가운데 값)
    var usualBands: (top: Int, bottom: Int)? {
        guard !recentBands.isEmpty else { return nil }
        let m = recentBands.count / 2
        return (recentBands.map(\.top).sorted()[m], recentBands.map(\.bottom).sorted()[m])
    }

    /// 두 구간의 화면에서 같은 자리에 똑같이 있는 위·아래 띠(각각 화면의 1/3 까지)
    func commonBands(with o: ScrollStitcher) -> (top: Int, bottom: Int) {
        guard reference != nil, o.reference != nil else { return (0, 0) }
        var t = 0, b = 0
        while t < height / 3, refHashes[t] == o.refHashes[t] { t += 1 }
        while b < height / 3, refHashes[height - 1 - b] == o.refHashes[height - 1 - b] { b += 1 }
        return (t, b)
    }

    /// 이 장이 이미 이어 둔 곳에 맞으면 그 자리에서 다시 잇는다. everywhere: 끝부분만이 아니라 결과 전체에서 찾는다
    func resume(_ f: ScrollFrame, everywhere: Bool) -> Bool {
        guard rows > 0 else { return add(f) != .lost }
        let strips = stripHashes(f.pixels, rows: 0..<height), b = usualBands ?? lastBands
        let span = (everywhere ? 0 : max(0, rows - height * 4))..<rows
        guard let d = match(strips: strips, frame: f, lo: b.top, hi: height - b.bottom, in: span, need: 0.85) else { return false }
        _ = attach(f, hashes: rowHashes(f), profile: rowProfile(f), strips: strips, resultShift: d, top: b.top, bottom: b.bottom)
        return true
    }

    /// 이 장이 결과의 첫머리(화면 3개 높이)와 맞으면 결과 줄 - 장 줄
    func locateHead(_ f: ScrollFrame) -> Int? {
        let b = usualBands ?? lastBands
        return match(strips: stripHashes(f.pixels, rows: 0..<height), frame: f, lo: b.top, hi: height - b.bottom,
                     in: 0..<min(rows, height * 3), need: 0.85)
    }

    /// 한 장뿐이면 그 장을 결과로 넣는다
    func settleSingle(bottom: Int) {
        guard rows == 0, let ref = reference else { return }
        appendRows(ref, from: 0, to: height - bottom, ignoreLimit: true)
        committedEnd = height - bottom
        firstFrame = ref
        trueBottom = bottom
    }

    /// 다른 구간의 결과를 from 줄부터 뒤에 붙인다. gap: 사이에 비워 둘 줄 수, moveView: 지금 화면도 그 구간 것으로 바꾼다
    func absorb(_ o: ScrollStitcher, from: Int, gap: Int = 0, moveView: Bool) {
        let a = min(max(0, from), o.rows)
        buffer.append(contentsOf: repeatElement(255, count: gap * width * 4))
        support.append(contentsOf: repeatElement(250, count: gap * width))
        buffer.append(contentsOf: o.buffer[(a * width * 4)...])
        support.append(contentsOf: o.support[(a * width)...])
        rows += gap + o.rows - a
        for x in 0..<width { movedFrames[x] += o.movedFrames[x]; stillFrames[x] += o.stillFrames[x] }
        trueBottom = min(trueBottom, o.trueBottom)
        if moveView {
            reference = o.reference
            refHashes = o.refHashes
            refProfile = o.refProfile
            refStrips = o.refStrips
            committedEnd = o.committedEnd
            if recentBands.isEmpty { recentBands = o.recentBands }
        } else {
            committedEnd += gap + o.rows - a
        }
        if let ref = reference { growThumb(ref, from: 0, count: 0) }
    }

    /// 빠진 자리 띠: 옅은 바탕, 양옆 점선, 가운데 글
    private func drawGap(at r: Int, height g: Int) {
        guard g > 0, r >= 0, r + g <= rows else { return }
        buffer.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(data: raw.baseAddress! + r * width * 4, width: width, height: g, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return }
            let w = CGFloat(width), h = CGFloat(g)
            ctx.setFillColor(CGColor(srgbRed: 1, green: 0.96, blue: 0.88, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            let color = NSColor(srgbRed: 0.72, green: 0.42, blue: 0.05, alpha: 1)
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: "여기 일부 빠짐", attributes: [
                .font: NSFont.systemFont(ofSize: h * 0.46, weight: .medium), .foregroundColor: color]))
            let tb = CTLineGetBoundsWithOptions(line, .useOpticalBounds), pad = h * 0.6
            ctx.textPosition = CGPoint(x: (w - tb.width) / 2, y: (h - tb.height) / 2 - tb.minY)
            CTLineDraw(line, ctx)
            ctx.setStrokeColor(color.withAlphaComponent(0.6).cgColor)
            ctx.setLineWidth(max(1, h / 24))
            ctx.setLineDash(phase: 0, lengths: [h * 0.25, h * 0.17])
            for (x0, x1) in [(pad, (w - tb.width) / 2 - pad), ((w + tb.width) / 2 + pad, w - pad)] where x1 > x0 {
                ctx.move(to: CGPoint(x: x0, y: h / 2))
                ctx.addLine(to: CGPoint(x: x1, y: h / 2))
            }
            ctx.strokePath()
        }
    }

    // MARK: 이동량

    private func findShift(strips: [UInt64], profile: [UInt8], top: Int, bottom: Int, frame: ScrollFrame, ref: ScrollFrame) -> Int? {
        let lo = top, hi = height - bottom          // 비교할 줄 범위 [lo, hi)
        let span = hi - lo, n = Self.strips
        let minOverlap = max(8, min(48, span / 5))
        guard span > minOverlap else { return nil }

        // 바뀐 띠만 본다(가만히 있는 옆 메뉴는 빠진다). 줄곧 제자리였던 띠는 이번에 바뀌었어도 본문이 아니다
        let active = (0..<n).filter { k in stripStill[k] <= stripMoved[k] && (lo..<hi).contains { strips[$0 * n + k] != refStrips[$0 * n + k] } }
        guard !active.isEmpty else { return nil }

        // 띠마다 '한 번만 나오는' 줄끼리 짝지어 이동량에 투표
        var votes: [Int: Int] = [:]
        vote(active, new: strips, newRows: lo..<hi, old: refStrips, oldRows: lo..<hi, oldBase: 0, into: &votes)
        votes[0] = nil
        // 표가 비슷한 후보끼리만 겨룬다. 비슷한 문단이 되풀이되면 조금만 겹치는 엉뚱한 자리가 화소로는 더 잘 맞을 수 있다
        let most = votes.values.max() ?? 0
        var candidates = votes.filter { $0.value >= 2 && $0.value * 8 >= most }.sorted { a, b in
            a.value != b.value ? a.value > b.value : abs(a.key - lastShift) < abs(b.key - lastShift)
        }.prefix(10).map(\.key)
        var found = bestShift(candidates, frame, ref, lo: lo, hi: hi, minOverlap: minOverlap, strips: active, need: 0.75)
        // 해시로 안 되면(미세한 색 차이·흐린 글자) 줄 밝기 묶음으로 전부 훑고, 그 둘레 한두 줄까지 본다
        if found == nil {
            candidates = coarseSearch(profile: profile, lo: lo, hi: hi, minOverlap: minOverlap)
            candidates = Array(Set(candidates.flatMap { d in (-2...2).map { d + $0 } })).filter { $0 != 0 }.sorted()
            found = bestShift(candidates, frame, ref, lo: lo, hi: hi, minOverlap: minOverlap, strips: active, need: 0.93)
        }
        return found
    }

    /// 띠마다 무늬 있는 줄이 이 이동량만큼 움직였는지, 제자리에 남았는지 세어 다수로 본문 띠를 정한다
    private func learnStrips(_ strips: [UInt64], shift d: Int, lo: Int, hi: Int) {
        let n = Self.strips
        for k in 0..<n {
            var moved = 0, still = 0
            for r in max(lo, lo - d, 1)..<max(max(lo, lo - d, 1), min(hi, hi - d)) {
                let h = strips[r * n + k]
                guard h != strips[(r - 1) * n + k] else { continue }
                let there = h == refStrips[(r + d) * n + k], here = h == refStrips[r * n + k]
                if there && !here { moved += 1 } else if here && !there { still += 1 }
            }
            if moved >= 3, moved > still { stripMoved[k] += 1 } else if still > moved { stripStill[k] += 1 }
            mainStrips[k] = stripMoved[k] > stripStill[k]
        }
        for r in max(lo, lo - d, 1)..<max(max(lo, lo - d, 1), min(hi, hi - d)) {
            var moved = 0, still = 0
            for k in 0..<n where mainStrips[k] && strips[r * n + k] != strips[(r - 1) * n + k] {
                let h = strips[r * n + k], there = h == refStrips[(r + d) * n + k], here = h == refStrips[r * n + k]
                if there && !here { moved += 1 } else if here && !there { still += 1 }
            }
            if moved > still { rowMoved[r] += 1 } else if still > moved { rowStill[r] += 1 }
        }
    }

    /// 화면 전체에서 이 이동량으로 움직인 줄(+1)과 제자리에 남은 줄(-1)을 세어, 합이 가장 큰 이어진 범위를 본문으로 본다.
    private func movingBody(_ strips: [UInt64], shift d: Int) -> Range<Int>? {
        let n = Self.strips
        // 줄·띠마다: 움직임 1, 제자리 -1, 모름 0. 위아래로 무늬가 바뀌는 자리만 증거가 된다
        var cell = [Int8](repeating: 0, count: height * n), total = [Int](repeating: 0, count: n)
        for r in 1..<height {
            for k in 0..<n {
                let now = strips[r * n + k], was = refStrips[r * n + k]
                let inkNow = now != strips[(r - 1) * n + k], inkWas = was != refStrips[(r - 1) * n + k]
                guard inkNow || inkWas else { continue }
                let from = r + d, to = r - d
                if now == was {
                    cell[r * n + k] = -1
                } else if (inkNow && from >= 0 && from < height && now == refStrips[from * n + k])
                            || (inkWas && to >= 0 && to < height && was == strips[to * n + k]) {
                    cell[r * n + k] = 1
                } else { continue }
                total[k] += Int(cell[r * n + k])
            }
        }
        // 떠 있는 그림이나 옆 메뉴가 있는 띠는 빼고, 본문과 함께 움직인 띠끼리만 센다
        let use = (0..<n).filter { total[$0] > 0 && stripStill[$0] <= stripMoved[$0] }
        var best = 0, bestRange = 0..<0, sum = 0, start = 0
        var kind = [Int](repeating: 0, count: height)
        for r in 1..<height {
            let v = use.reduce(0) { $0 + Int(cell[r * n + $1]) }.signum()
            kind[r] = v
            if sum <= 0, v > 0 { sum = 0; start = r }
            sum += v
            if sum > best { best = sum; bestRange = start..<(r + 1) }
        }
        guard best >= 8 else { return nil }
        // 바깥쪽이 정말 제자리인지: 멈춘 줄이 넉넉하고 움직인 줄이 거의 없어야 고정 막대다. 아니면 본문의 비슷한 줄이 우연히 겹친 것
        func fixed(_ rs: Range<Int>) -> Bool {
            let still = rs.reduce(0) { $0 + (kind[$1] < 0 ? 1 : 0) }, moved = rs.reduce(0) { $0 + (kind[$1] > 0 ? 1 : 0) }
            // 고정 막대는 표시 하나가 도는 정도를 빼면 거의 모든 줄이 통째로 같다
            let alike = rs.reduce(0) { a, r in a + (use.allSatisfy { strips[r * n + $0] == refStrips[r * n + $0] } ? 1 : 0) }
            return still >= 4 && still >= moved * 6 && alike * 4 >= rs.count * 3
        }
        return (fixed(0..<bestRange.lowerBound) ? bestRange.lowerBound : 0)..<(fixed(bestRange.upperBound..<height) ? bestRange.upperBound : height)
    }

    /// 본문 띠가 하나도 안 바뀌었는지
    private func bodyUntouched(_ strips: [UInt64], lo: Int, hi: Int) -> Bool {
        let n = Self.strips, main = (0..<n).filter { mainStrips[$0] }
        return !main.isEmpty && !(lo..<hi).contains { r in main.contains { strips[r * n + $0] != refStrips[r * n + $0] } }
    }

    private func bestShift(_ ds: [Int], _ f: ScrollFrame, _ ref: ScrollFrame, lo: Int, hi: Int, minOverlap: Int, strips: [Int], need: Double) -> Int? {
        var best: (d: Int, score: Double, rank: Double)?
        let span = Double(hi - lo)
        let ds = ds.filter { abs($0) <= hi - lo - minOverlap }
        let scores = Self.parallel(ds.count) { i in
            agreement(f.pixels, ref.pixels, still: ref.pixels, rows: max(lo, lo - ds[i])..<min(hi, hi - ds[i]), shift: ds[i], strips: strips)
        }
        for (d, c) in zip(ds, scores) {
            // 점수가 비슷하면 많이 겹치는 쪽
            let rank = c - 0.05 * Double(abs(d)) / span
            if best == nil || rank > best!.rank { best = (d, c, rank) }
        }
        guard let b = best, b.score >= need else { return nil }
        return b.d
    }

    /// 0..<n 을 여러 코어에 나눠 계산해 차례대로 돌려준다
    private static func parallel<T>(_ n: Int, _ f: (Int) -> T) -> [T] {
        if n < 2 { return (0..<n).map(f) }
        var out = [T?](repeating: nil, count: n)
        out.withUnsafeMutableBufferPointer { p in
            nonisolated(unsafe) let q = p, g = f
            DispatchQueue.concurrentPerform(iterations: n) { q[$0] = g($0) }
        }
        return out.map { $0! }
    }

    /// 띠마다 옛 줄들 가운데 한 번만 나오는 해시와 새 줄을 짝지어, 이동량(옛 줄 - 새 줄)에 표를 준다.
    private func vote(_ use: [Int], new: [UInt64], newRows: Range<Int>, old: [UInt64], oldRows: Range<Int>, oldBase: Int, into votes: inout [Int: Int]) {
        let n = Self.strips
        let parts = Self.parallel(use.count) { u -> [Int: Int] in
            let k = use[u]
            var votes: [Int: Int] = [:]
            var index: [UInt64: Int] = [:]          // -1: 여러 번 나옴
            index.reserveCapacity(oldRows.count)
            for q in oldRows {
                let h = old[q * n + k]
                index[h] = index[h] == nil ? q : -1
            }
            for r in newRows {
                if let q = index[new[r * n + k]], q >= 0 { votes[q + oldBase - r, default: 0] += 1 }
            }
            return votes
        }
        for p in parts { votes.merge(p, uniquingKeysWith: +) }
    }

    /// 새 장 줄 r 과 상대 줄 r + d 가 얼마나 맞는지(0~1). 빈 바탕끼리 맞는 건 증거가 안 되므로 무늬가 있는 줄만 센다.
    /// still(직전 장)이 있으면 그중 제자리에서 바뀐 줄만.
    /// 화소가 비슷한지가 아니라 띠의 한 줄이 통째로 같은지 본다: 다른 글자끼리도 흰 바탕은 절반 넘게 겹치기 때문이다.
    /// 띠마다 따로 채점해, 줄마다 똑같은 칸(체크박스·상태)이 다 맞아도 제목 칸이 틀리면 0 을 준다(표에서 몇 줄 어긋난 자리).
    private func agreement(_ fpx: [UInt8], _ opx: [UInt8], still: [UInt8]?, rows rs: Range<Int>, shift d: Int, strips: [Int]) -> Double {
        var evidence = 0, matched = 0.0, seen = 0, right = 0, blank = 0
        for k in strips {
            // 양쪽에서 본다: 새 장의 글자가 상대에 있는지, 상대의 글자가 새 장에 있는지. 한쪽이 덜 그려졌으면 다른 쪽이 맞는다
            let a = inkRows(fpx, opx, rows: rs, shift: d, strip: k, changed: still != nil)
            let b = inkRows(opx, fpx, rows: (rs.lowerBound + d)..<(rs.upperBound + d), shift: -d, strip: k, changed: still != nil)
            let sa = a.total >= 4 ? Double(a.hit) / Double(a.total) : 0, sb = b.total >= 4 ? Double(b.hit) / Double(b.total) : 0
            let n = max(a.total, b.total)
            guard n >= 4 else { continue }
            // 한쪽에만 글자가 있는 띠(제목이 아직 안 그려짐)는 맞는지 틀린지 알 수 없다
            if still == nil, min(a.total, b.total) < 4 { blank += 1; continue }
            let c = max(sa, sb)
            evidence += n
            matched += c * Double(n)
            seen += 1
            if c >= 0.35 { right += 1 }
        }
        guard evidence >= 8, right * 10 >= seen * 8 else { return 0 }
        let score = matched / Double(evidence)
        // 모르는 띠가 많으면 나머지가 거의 완전히 같고 증거도 넉넉해야 믿는다
        if blank * 5 > seen + blank, score < 0.95 || evidence < 200 { return 0 }
        return score
    }

    /// 한 띠에서 a 의 무늬 있는 줄이 b 의 d 줄 옆에 똑같이 있는 수. changed 면 제자리에서 바뀐 줄만.
    private func inkRows(_ apx: [UInt8], _ bpx: [UInt8], rows rs: Range<Int>, shift d: Int, strip k: Int, changed: Bool) -> (total: Int, hit: Int) {
        var total = 0, hit = 0
        let w = width, xs = stripXs[k]
        apx.withUnsafeBufferPointer { a in
            bpx.withUnsafeBufferPointer { b in
                func far(_ p: UnsafeBufferPointer<UInt8>, _ i: Int, _ q: UnsafeBufferPointer<UInt8>, _ j: Int) -> Bool {
                    abs(Int(p[i]) - Int(q[j])) + abs(Int(p[i + 1]) - Int(q[j + 1])) + abs(Int(p[i + 2]) - Int(q[j + 2])) > 36
                }
                for r in stride(from: rs.lowerBound, to: rs.upperBound, by: rs.count > 1200 ? 3 : rs.count > 600 ? 2 : 1) {
                    let p = r * w * 4, q = (r + d) * w * 4
                    var ink = false, moved = !changed, same = true, last = -1
                    for x in xs {
                        let i = p + x * 4
                        // 가로로 무늬가 있는 줄만: 줄 전체가 한 색인 가로줄은 표마다 똑같다
                        if !ink, last >= 0, far(a, i, a, last) { ink = true }
                        if !moved, far(a, i, b, i) { moved = true }
                        if same, far(a, i, b, q + x * 4) { same = false }
                        last = i
                    }
                    guard ink, moved else { continue }
                    total += 1
                    if same { hit += 1 }
                }
            }
        }
        return (total, hit)
    }

    /// 본문의 무늬 있는 줄 대부분이 본문 띠 전체에서 제자리 그대로인지.
    /// 줄 단위로 모든 띠를 함께 봐서, 똑같은 칸만 그대로인 표(정확히 몇 줄 굴러감)에 속지 않는다.
    private func bodyStayed(_ strips: [UInt64], lo: Int, hi: Int) -> Bool {
        let n = Self.strips, main = (0..<n).filter { mainStrips[$0] }
        guard !main.isEmpty, lo + 1 < hi else { return false }
        var total = 0, same = 0
        for r in (lo + 1)..<hi where main.contains(where: { refStrips[r * n + $0] != refStrips[(r - 1) * n + $0] }) {
            total += 1
            if main.allSatisfy({ strips[r * n + $0] == refStrips[r * n + $0] }) { same += 1 }
        }
        return total >= 8 && same * 10 >= total * 6
    }

    /// 줄 밝기 묶음(가로 16칸 평균)을 모든 이동량에 대해 비교해 가장 잘 맞는 몇 개를 돌려준다.
    private func coarseSearch(profile: [UInt8], lo: Int, hi: Int, minOverlap: Int) -> [Int] {
        let span = hi - lo
        let step = span > 600 ? 2 : 1, reach = span - minOverlap, chunk = 64
        let scored = Self.parallel((2 * reach + chunk) / chunk) { c -> [(Int, Int)] in
            var scored: [(Int, Int)] = []
            for d in (c * chunk - reach)..<min((c + 1) * chunk - reach, reach + 1) where d != 0 {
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
            return scored
        }.flatMap { $0 }
        return scored.sorted { $0.1 < $1.1 }.prefix(4).map(\.0)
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

    // MARK: 줄 특징

    /// 줄마다 띠별 해시([줄 * strips + 띠], 범위의 첫 줄이 0번)
    private func stripHashes(_ px: [UInt8], rows rs: Range<Int>) -> [UInt64] {
        let n = Self.strips, chunk = 256
        let parts = Self.parallel((rs.count + chunk - 1) / chunk) { c -> [UInt64] in
        let from = rs.lowerBound + c * chunk, count = min(chunk, rs.upperBound - from)
        var out = [UInt64](repeating: 0, count: count * n)
        px.withUnsafeBufferPointer { p in
            for j in 0..<count {
                let base = (from + j) * width * 4
                for k in 0..<n {
                    var h: UInt64 = 0xcbf29ce484222325
                    for x in stripXs[k] {
                        let i = base + x * 4
                        let v = UInt64(p[i] >> 2) | UInt64(p[i + 1] >> 2) << 8 | UInt64(p[i + 2] >> 2) << 16
                        h = (h ^ v) &* 0x100000001b3
                    }
                    out[j * n + k] = h
                }
            }
        }
        return out
        }
        return parts.flatMap { $0 }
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
    private func appendRows(_ f: ScrollFrame, from: Int, to: Int, ignoreLimit: Bool = false) -> Int {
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
        support.append(contentsOf: repeatElement(1, count: n * width))
        rows += n
        growThumb(f, from: max(0, from), count: n)
        return n
    }

    /// 내용은 shift 만큼 움직였는데(새 장 줄 r = 기준 장 줄 r + shift) 화면 같은 자리 화소는 그대로고
    /// 움직인 내용과는 다르면, 그 화소는 화면에 떠 있는 것이다.
    private func markFloating(_ f: ScrollFrame, _ ref: ScrollFrame, shift d: Int, lo: Int, hi: Int) {
        // 화면 자리 r 에서 두 장이 같은데, 내용이 옮겨 간 자리와는 다르면 떠 있는 것.
        // 새 장 줄 r 의 내용은 기준 장 줄 r + d 에 있었고, 기준 장 줄 r 의 내용은 새 장 줄 r - d 로 갔다.
        // 둘 중 비교할 수 있는 쪽 어디서든 다르면 표시한다(그래야 새 줄이 붙는 아래쪽도 잡힌다).
        guard lo < hi, d != 0 else { return }
        let w = width
        // 바닥 가까이는 덜 그려진 타일이 잠깐 제자리에 남아 떠 있는 것처럼 보이므로 여러 짝에서 확인한다
        let sure = hi - (hi - lo) / 3
        var dirty = false
        func diff(_ a: UnsafeBufferPointer<UInt8>, _ i: Int, _ b: UnsafeBufferPointer<UInt8>, _ j: Int) -> Int {
            abs(Int(a[i]) - Int(b[j])) + abs(Int(a[i + 1]) - Int(b[j + 1])) + abs(Int(a[i + 2]) - Int(b[j + 2]))
        }
        f.pixels.withUnsafeBufferPointer { fp in
            ref.pixels.withUnsafeBufferPointer { rp in
                floatEvidence.withUnsafeMutableBufferPointer { ev in
                    var r = lo + lo % 2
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
                                    let byUp = hasUp && diff(fp, u, rp, u) > 12 && diff(fp, i, rp, u) >= 48
                                    let byDown = hasDown && diff(fp, v, rp, v) > 12 && diff(rp, i, fp, v) >= 48
                                    // 위아래 두 쪽 다 다르면 확실하다. 한쪽만 다르면 그쪽 내용이 바뀐 것(줄에 마우스를 올려 배경이 바뀜)이거나
                                    // 덜 그려진 것일 수 있어 약한 증거로만 쌓고, 내용과 잘 맞는 장이 오면 도로 뺀다
                                    let e = ev[r * w + x]
                                    if byUp && byDown {
                                        if e < 9 { ev[r * w + x] = min(9, e + 3); dirty = true }
                                    } else if byUp || byDown {
                                        if e < 9 { ev[r * w + x] = e + 1; dirty = true }
                                    } else if e > 0, e < 3 { ev[r * w + x] = e - 1 }
                                } else if diff(fp, i, rp, i) >= 48 {
                                    if ev[r * w + x] != 0 { ev[r * w + x] = 0; dirty = true }
                                }
                                x += 2
                            }
                        }
                        r += 2
                    }
                }
            }
        }
        if dirty { rebuildFloating(sure: sure) }
        countColumns(f, ref, shift: d, lo: lo, hi: hi)
    }

    /// 열마다 이 장에서 본문과 함께 움직였는지, 가만히 있었는지. 빈 바탕은 어디에나 맞으므로 위아래로 색이 바뀌는 자리만 본다.
    private func countColumns(_ f: ScrollFrame, _ ref: ScrollFrame, shift d: Int, lo: Int, hi: Int) {
        let w = width, a = max(lo, lo - d, 1), b = min(hi, hi - d)
        guard a < b else { return }
        var moved = [Int32](repeating: 0, count: w), still = moved
        f.pixels.withUnsafeBufferPointer { fp in
            ref.pixels.withUnsafeBufferPointer { rp in
                func near(_ i: Int, _ j: Int) -> Bool {
                    abs(Int(fp[i]) - Int(rp[j])) + abs(Int(fp[i + 1]) - Int(rp[j + 1])) + abs(Int(fp[i + 2]) - Int(rp[j + 2])) <= 24
                }
                for r in a..<b {
                    for x in stride(from: 0, to: w, by: 2) {
                        let i = (r * w + x) * 4, u = i - w * 4
                        guard abs(Int(fp[i]) - Int(fp[u])) + abs(Int(fp[i + 1]) - Int(fp[u + 1])) + abs(Int(fp[i + 2]) - Int(fp[u + 2])) >= 48 else { continue }
                        let here = near(i, i), there = near(i, i + d * w * 4)
                        if there && !here { moved[x] += 1 } else if here && !there { still[x] += 1 }
                    }
                }
            }
        }
        for x in stride(from: 0, to: w, by: 2) {
            if moved[x] > still[x] { movedFrames[x] += 1 } else if still[x] > moved[x] { stillFrames[x] += 1 }
        }
    }

    /// 모인 증거로 '떠 있음' 표시를 다시 만든다. 가장자리까지 덮게 둘레 3화소를 함께 표시한다.
    private func rebuildFloating(sure: Int) {
        let w = width, h = height, pad = 3
        for r in 0..<h where floatingRow[r] {
            floatingRow[r] = false
            for x in 0..<w { floating[r * w + x] = 0 }
        }
        // 비슷한 줄이 되풀이되는 표에서는 다른 글자끼리 우연히 겹친 화소가 흩어져 나온다. 둘레 3x3 표본 중 절반은 같이 떠 있어야 믿는다
        func dense(_ ev: UnsafeBufferPointer<UInt8>, _ r: Int, _ x: Int, _ need: UInt8) -> Bool {
            var c = 0
            for rr in stride(from: r - 2, through: r + 2, by: 2) where rr >= 0 && rr < h {
                for xx in stride(from: x - 2, through: x + 2, by: 2) where xx >= 0 && xx < w && ev[rr * w + xx] >= need { c += 1 }
            }
            return c >= 5
        }
        floatEvidence.withUnsafeBufferPointer { ev in
            floating.withUnsafeMutableBufferPointer { fl in
                for r in stride(from: 0, to: h, by: 2) {
                    let need: UInt8 = r < sure ? 3 : 9
                    for x in stride(from: 0, to: w, by: 2) where ev[r * w + x] >= need && dense(ev, r, x, need) {
                        for rr in max(0, r - pad)...min(h - 1, r + pad) {
                            floatingRow[rr] = true
                            for xx in max(0, x - pad)...min(w - 1, x + pad) where fl[rr * w + xx] == 0 {
                                fl[rr * w + xx] = 1
                            }
                        }
                    }
                }
            }
        }
        fillFloatingGaps()
    }

    /// 떠 있는 것 안쪽인데 비교 증거가 없어 빠진 틈(위아래 내용이 둘 다 빈 배경일 때 생김)을 메운다.
    /// 같은 열·같은 줄에서 표시 사이가 16화소 이하면 그 사이도 떠 있는 것으로 본다.
    private func fillFloatingGaps() {
        let w = width, h = height, gap = 16
        floating.withUnsafeMutableBufferPointer { fl in
            // 세로(줄 순서로 훑으며 열마다 마지막 표시 줄을 기억)
            var last = [Int](repeating: -1, count: w)
            for r in 0..<h where floatingRow[r] {
                for x in 0..<w where fl[r * w + x] != 0 {
                    let l = last[x]
                    if l >= 0, r - l > 1, r - l <= gap {
                        for rr in (l + 1)..<r where fl[rr * w + x] == 0 { fl[rr * w + x] = 1; floatingRow[rr] = true }
                    }
                    last[x] = r
                }
            }
            // 가로
            for r in 0..<h where floatingRow[r] {
                var last = -1
                for x in 0..<w where fl[r * w + x] != 0 {
                    if last >= 0, x - last > 1, x - last <= gap {
                        for xx in (last + 1)..<x { fl[r * w + xx] = 1 }
                    }
                    last = x
                }
            }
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
