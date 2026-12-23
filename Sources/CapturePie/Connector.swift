import CoreGraphics
import Foundation

/// 선·화살표가 무엇과 이어져 있는지. 도형을 옮기면 이걸로 선을 다시 긋는다.
struct Link {
    /// 이어진 도형의 Stroke.id. 붙지 않은 끝은 nil.
    var from: UUID?
    var to: UUID?
    /// 지금 양 끝의 자리
    var a: CGPoint
    var b: CGPoint
    var pattern: LinePattern
    var arrowStyle: ArrowStyle
    /// 양쪽 다 도형에 붙었으면 직각으로 꺾어 잇는다
    var elbow: Bool { from != nil && to != nil }
}

/// 두 도형을 가로·세로 선만으로 잇는 길 찾기
enum Connector {
    /// 가운데가 이 정도만 어긋났으면 자잘하게 꺾지 않고 곧게 잇는다
    static let straightenWithin: CGFloat = 8
    /// 한 번 꺾을 때마다 길이가 이만큼 늘어난 것으로 친다
    static let bendCost: CGFloat = 15

    /// a 의 변 가운데에서 b 의 변 가운데까지. stub 은 도형에서 나와 처음 꺾기까지의 최소 길이.
    /// 변 16쌍마다 가능한 꺾임을 만들어 보고, 두 도형을 가로지르지 않는 것 중 가장 짧고 덜 꺾이는 길을 고른다.
    static func route(_ a: CGRect, _ b: CGRect, stub: CGFloat) -> [CGPoint] {
        let gapX = max(b.minX - a.maxX, a.minX - b.maxX), gapY = max(b.minY - a.maxY, a.minY - b.maxY)
        if gapX > 0, abs(a.midY - b.midY) <= straightenWithin {
            let y = (a.midY + b.midY) / 2
            return a.midX < b.midX ? [CGPoint(x: a.maxX, y: y), CGPoint(x: b.minX, y: y)] : [CGPoint(x: a.minX, y: y), CGPoint(x: b.maxX, y: y)]
        }
        if gapY > 0, abs(a.midX - b.midX) <= straightenWithin {
            let x = (a.midX + b.midX) / 2
            return a.midY < b.midY ? [CGPoint(x: x, y: a.maxY), CGPoint(x: x, y: b.minY)] : [CGPoint(x: x, y: a.minY), CGPoint(x: x, y: b.maxY)]
        }
        // 틈이 좁으면 그 절반까지만 나와서 꺾는다
        let sx = gapX > 0 ? min(stub, gapX / 2) : stub, sy = gapY > 0 ? min(stub, gapY / 2) : stub
        let all = a.union(b)
        var best: [CGPoint]?, lowest = CGFloat.infinity
        for (p0, p1) in exits(a, sx, sy) {
            for (q0, q1) in exits(b, sx, sy) {
                var middles: [[CGPoint]] = []
                for x in [(p1.x + q1.x) / 2, all.minX - stub, all.maxX + stub] { middles.append([CGPoint(x: x, y: p1.y), CGPoint(x: x, y: q1.y)]) }
                for y in [(p1.y + q1.y) / 2, all.minY - stub, all.maxY + stub] { middles.append([CGPoint(x: p1.x, y: y), CGPoint(x: q1.x, y: y)]) }
                middles.append([CGPoint(x: q1.x, y: p1.y)])
                middles.append([CGPoint(x: p1.x, y: q1.y)])
                for m in middles {
                    guard let path = simplified([p0, p1] + m + [q1, q0]), !crosses(path, a), !crosses(path, b) else { continue }
                    let length = zip(path, path.dropFirst()).reduce(0) { $0 + abs($1.0.x - $1.1.x) + abs($1.0.y - $1.1.y) }
                    let cost = length + CGFloat(path.count - 2) * bendCost
                    if cost < lowest - 0.5 { (best, lowest) = (path, cost) }
                }
            }
        }
        // 도형이 겹쳐 길이 없으면 가장 가까운 변 가운데끼리 곧게
        return best ?? Annotations.nearest(Annotations.anchors(of: a), Annotations.anchors(of: b))
    }

    /// 네 변의 가운데와, 거기서 바깥으로 조금 나온 자리
    private static func exits(_ r: CGRect, _ sx: CGFloat, _ sy: CGFloat) -> [(CGPoint, CGPoint)] {
        let out = [CGVector(dx: 0, dy: sy), CGVector(dx: 0, dy: -sy), CGVector(dx: -sx, dy: 0), CGVector(dx: sx, dy: 0)]
        return zip(Annotations.anchors(of: r), out).map { ($0, CGPoint(x: $0.x + $1.dx, y: $0.y + $1.dy)) }
    }

    /// 겹친 점과 한 줄로 이어지는 점을 뺀다. 왔던 길로 되돌아가거나 비스듬하면 nil.
    private static func simplified(_ points: [CGPoint]) -> [CGPoint]? {
        var out: [CGPoint] = []
        for p in points {
            guard let last = out.last else { out.append(p); continue }
            let d = CGVector(dx: p.x - last.x, dy: p.y - last.y)
            if abs(d.dx) < 0.01, abs(d.dy) < 0.01 { continue }
            guard abs(d.dx) < 0.01 || abs(d.dy) < 0.01 else { return nil }
            if out.count > 1 {
                let before = out[out.count - 2]
                let c = CGVector(dx: last.x - before.x, dy: last.y - before.y)
                let dot = c.dx * d.dx + c.dy * d.dy
                if dot < -0.01 { return nil }
                if dot > 0.01 { out.removeLast() }
            }
            out.append(p)
        }
        return out.count > 1 ? out : nil
    }

    private static func crosses(_ path: [CGPoint], _ r: CGRect) -> Bool {
        guard r.width > 2, r.height > 2 else { return false }
        let inner = r.insetBy(dx: 1, dy: 1)
        return zip(path, path.dropFirst()).contains { p, q in
            min(p.x, q.x) < inner.maxX && max(p.x, q.x) > inner.minX && min(p.y, q.y) < inner.maxY && max(p.y, q.y) > inner.minY
        }
    }

    /// 꺾이는 곳을 살짝 둥글린 선
    static func path(_ points: [CGPoint], radius: CGFloat = 8) -> CGPath {
        let p = CGMutablePath()
        guard let first = points.first, let last = points.last else { return p }
        p.move(to: first)
        for i in points.indices.dropFirst().dropLast() {
            let before = points[i - 1], c = points[i], after = points[i + 1]
            let room = min(hypot(c.x - before.x, c.y - before.y), hypot(after.x - c.x, after.y - c.y)) / 2
            p.addArc(tangent1End: c, tangent2End: after, radius: min(radius, room))
        }
        p.addLine(to: last)
        return p
    }
}
