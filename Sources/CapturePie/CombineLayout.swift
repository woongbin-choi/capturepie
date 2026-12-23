import AppKit
import ImageIO

/// 이미지 합치기의 칸 배치. 칸을 둘로 나누는 이진 트리.
/// vertical = 세로 분할선(왼쪽 a · 오른쪽 b), 아니면 가로 분할선(위 a · 아래 b).
indirect enum PaneNode: Equatable {
    case leaf(Int)
    case split(vertical: Bool, ratio: CGFloat, a: PaneNode, b: PaneNode)
}

/// 분할선 하나. path 는 루트에서 이 분할까지 내려간 방향(false=a, true=b).
struct PaneDivider: Equatable {
    var path: [Bool]
    var vertical: Bool
    /// 선의 위치(세로선이면 x, 가로선이면 y)
    var position: CGFloat
    /// 이 선이 나누는 영역
    var parent: CGRect

    /// 그릴 선 / 마우스로 잡는 범위
    var line: CGRect {
        vertical ? CGRect(x: position - 1, y: parent.minY, width: 2, height: parent.height)
                 : CGRect(x: parent.minX, y: position - 1, width: parent.width, height: 2)
    }
    var hitRect: CGRect { line.insetBy(dx: vertical ? -5 : 0, dy: vertical ? 0 : -5) }
}

struct PaneLayout: Equatable {
    /// 기본: 직사각형 가운데 세로 분할선 하나 (왼쪽·오른쪽 두 칸)
    var root: PaneNode = .split(vertical: true, ratio: 0.5, a: .leaf(1), b: .leaf(2))
    var nextID = 3

    /// 칸 id 를 왼쪽 위부터 읽는 순서로
    var leafIDs: [Int] { Self.leaves(root) }

    private static func leaves(_ n: PaneNode) -> [Int] {
        switch n {
        case .leaf(let id): return [id]
        case let .split(_, _, a, b): return leaves(a) + leaves(b)
        }
    }

    /// rect 안에서 각 칸의 영역과 분할선. AppKit·CGContext 모두 y 가 위로 커지는 좌표.
    func resolve(in rect: CGRect) -> (panes: [(id: Int, rect: CGRect)], dividers: [PaneDivider]) {
        var panes: [(Int, CGRect)] = []
        var divs: [PaneDivider] = []
        Self.collect(root, rect, [], &panes, &divs)
        return (panes.map { (id: $0.0, rect: $0.1) }, divs)
    }

    private static func collect(_ n: PaneNode, _ r: CGRect, _ path: [Bool],
                                _ panes: inout [(Int, CGRect)], _ divs: inout [PaneDivider]) {
        switch n {
        case .leaf(let id):
            panes.append((id, r))
        case let .split(vertical, ratio, a, b):
            if vertical {
                let x = r.minX + r.width * ratio
                collect(a, CGRect(x: r.minX, y: r.minY, width: x - r.minX, height: r.height), path + [false], &panes, &divs)
                collect(b, CGRect(x: x, y: r.minY, width: r.maxX - x, height: r.height), path + [true], &panes, &divs)
                divs.append(PaneDivider(path: path, vertical: true, position: x, parent: r))
            } else {
                let y = r.maxY - r.height * ratio
                collect(a, CGRect(x: r.minX, y: y, width: r.width, height: r.maxY - y), path + [false], &panes, &divs)
                collect(b, CGRect(x: r.minX, y: r.minY, width: r.width, height: y - r.minY), path + [true], &panes, &divs)
                divs.append(PaneDivider(path: path, vertical: false, position: y, parent: r))
            }
        }
    }

    /// 칸 하나를 반으로 나눈다. 원래 이미지는 왼쪽(위) 칸에 남고, 새 칸 id 를 돌려준다.
    @discardableResult
    mutating func split(_ id: Int, vertical: Bool) -> Int {
        let new = nextID
        nextID += 1
        root = Self.replacing(root, leaf: id, with: .split(vertical: vertical, ratio: 0.5, a: .leaf(id), b: .leaf(new)))
        return new
    }

    /// 칸을 없애고 옆 칸이 그 자리를 차지한다. 칸이 하나뿐이면 아무것도 안 한다.
    @discardableResult
    mutating func remove(_ id: Int) -> Bool {
        guard leafIDs.count > 1, leafIDs.contains(id), let r = Self.removing(root, leaf: id) else { return false }
        root = r
        return true
    }

    mutating func setRatio(path: [Bool], _ ratio: CGFloat) {
        root = Self.settingRatio(root, path[...], ratio)
    }

    private static func replacing(_ n: PaneNode, leaf id: Int, with m: PaneNode) -> PaneNode {
        switch n {
        case .leaf(let i): return i == id ? m : n
        case let .split(v, r, a, b):
            return .split(vertical: v, ratio: r, a: replacing(a, leaf: id, with: m), b: replacing(b, leaf: id, with: m))
        }
    }

    /// 그 칸 자체이면 nil
    private static func removing(_ n: PaneNode, leaf id: Int) -> PaneNode? {
        switch n {
        case .leaf(let i): return i == id ? nil : n
        case let .split(v, r, a, b):
            guard let na = removing(a, leaf: id) else { return b }
            guard let nb = removing(b, leaf: id) else { return a }
            return .split(vertical: v, ratio: r, a: na, b: nb)
        }
    }

    private static func settingRatio(_ n: PaneNode, _ path: ArraySlice<Bool>, _ ratio: CGFloat) -> PaneNode {
        guard case let .split(v, old, a, b) = n else { return n }
        guard let first = path.first else { return .split(vertical: v, ratio: ratio, a: a, b: b) }
        return first ? .split(vertical: v, ratio: old, a: a, b: settingRatio(b, path.dropFirst(), ratio))
                     : .split(vertical: v, ratio: old, a: settingRatio(a, path.dropFirst(), ratio), b: b)
    }
}

/// 칸 배치 + 이미지 → 한 장의 이미지
enum CombineRenderer {
    static let dividerWidth: CGFloat = 2
    static let dividerColor = CGColor(srgbRed: 0.82, green: 0.82, blue: 0.84, alpha: 1)
    /// 결과 이미지 한 변의 최대 픽셀
    static let maxPixels: CGFloat = 8000

    /// 이미지를 비율 유지한 채 칸 안에 꽉 차게(남는 곳은 여백)
    static func fitRect(_ size: CGSize, in r: CGRect) -> CGRect {
        guard size.width > 0, size.height > 0, r.width > 0, r.height > 0 else { return .zero }
        let f = min(r.width / size.width, r.height / size.height)
        let w = size.width * f, h = size.height * f
        return CGRect(x: r.midX - w / 2, y: r.midY - h / 2, width: w, height: h)
    }

    /// 이미지가 원본 해상도 그대로 들어가도록 배율을 정한다(최소 minScale, 최대 4배·8000px).
    static func outputScale(layout: PaneLayout, images: [Int: CGImage], size: CGSize, minScale: CGFloat) -> CGFloat {
        var s = minScale
        for (id, r) in layout.resolve(in: CGRect(origin: .zero, size: size)).panes {
            guard let img = images[id], r.width > 0, r.height > 0 else { continue }
            s = max(s, max(CGFloat(img.width) / r.width, CGFloat(img.height) / r.height))
        }
        s = min(s, 4, maxPixels / max(size.width, size.height, 1))
        return max(s, 1)
    }

    /// size 는 point, scale 배로 그린다. 이미지가 하나도 없으면 nil.
    static func render(layout: PaneLayout, images: [Int: CGImage], size: CGSize, scale: CGFloat) -> CGImage? {
        guard !images.isEmpty, size.width >= 1, size.height >= 1 else { return nil }
        let pw = Int((size.width * scale).rounded()), ph = Int((size.height * scale).rounded())
        guard let ctx = CGContext(data: nil, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.scaleBy(x: CGFloat(pw) / size.width, y: CGFloat(ph) / size.height)
        ctx.interpolationQuality = .high
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(origin: .zero, size: size))
        let (panes, dividers) = layout.resolve(in: CGRect(origin: .zero, size: size))
        for (id, r) in panes {
            guard let img = images[id] else { continue }
            let inner = r.insetBy(dx: dividerWidth / 2, dy: dividerWidth / 2)
            ctx.saveGState()
            ctx.clip(to: inner)
            ctx.draw(img, in: fitRect(CGSize(width: img.width, height: img.height), in: inner))
            ctx.restoreGState()
        }
        ctx.setFillColor(dividerColor)
        for d in dividers { ctx.fill(d.line) }
        return ctx.makeImage()
    }
}

/// 파일·붙여넣기·드래그에서 이미지 읽기
enum ImageLoader {
    /// 사진의 회전 정보까지 반영해서 읽는다
    static func load(_ url: URL) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 12000,
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
            ?? CGImageSourceCreateImageAtIndex(src, 0, nil)
    }

    /// 파일이 여러 개면 전부, 아니면 이미지 데이터 하나
    static func images(from pb: NSPasteboard) -> [CGImage] {
        let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        let fromFiles = urls.compactMap(load)
        if !fromFiles.isEmpty { return fromFiles }
        if let img = NSImage(pasteboard: pb), let cg = bestCGImage(img) { return [cg] }
        return []
    }

    /// 가장 큰 비트맵 표현을 고른다(Retina 캡처가 반 크기로 줄지 않게)
    static func bestCGImage(_ img: NSImage) -> CGImage? {
        let reps = img.representations.compactMap { $0 as? NSBitmapImageRep }
        if let best = reps.max(by: { $0.pixelsWide * $0.pixelsHigh < $1.pixelsWide * $1.pixelsHigh }), let cg = best.cgImage {
            return cg
        }
        return img.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    static var readableTypes: [NSPasteboard.PasteboardType] {
        [.fileURL] + NSImage.imageTypes.map { NSPasteboard.PasteboardType($0) }
    }
}
