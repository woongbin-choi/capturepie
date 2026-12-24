import CoreGraphics
import Foundation

/// 캡처 모양. 새 모양은 이 프로토콜을 구현하고 ShapeKind 에 연결하면 된다.
protocol CaptureShape {
    /// start/current: 드래그 시작·현재 점, points: 드래그 경로 전체, constrained: ⇧ 비율 고정.
    func path(start: CGPoint, current: CGPoint, points: [CGPoint], constrained: Bool) -> CGPath
}

extension ShapeKind {
    var shape: CaptureShape {
        switch self {
        case .fullscreen, .rectangle, .combine, .recapture, .window, .record, .scroll, .recent: return RectangleShape()   // 전체 화면은 오버레이를 거치지 않아 실제로 쓰이지 않는다
        case .ellipse: return EllipseShape()
        case .freeform: return FreeformShape()
        }
    }
}

/// 드래그 두 점으로 만든 사각형. square 면 가로=세로.
func dragRect(_ a: CGPoint, _ b: CGPoint, square: Bool) -> CGRect {
    var dx = b.x - a.x, dy = b.y - a.y
    if square {
        let m = max(abs(dx), abs(dy))
        dx = dx < 0 ? -m : m
        dy = dy < 0 ? -m : m
    }
    return CGRect(x: min(a.x, a.x + dx), y: min(a.y, a.y + dy), width: abs(dx), height: abs(dy))
}

struct RectangleShape: CaptureShape {
    func path(start: CGPoint, current: CGPoint, points: [CGPoint], constrained: Bool) -> CGPath {
        CGPath(rect: dragRect(start, current, square: constrained), transform: nil)
    }
}

struct EllipseShape: CaptureShape {
    func path(start: CGPoint, current: CGPoint, points: [CGPoint], constrained: Bool) -> CGPath {
        CGPath(ellipseIn: dragRect(start, current, square: constrained), transform: nil)
    }
}

/// 마우스가 지나간 길 그대로(부드럽게), 놓으면 시작점으로 닫힌다.
/// 끝점이 시작점 근처(snapDistance 안)면 이음매 없이 매끈하게 닫고, 멀면 직선으로 닫는다.
struct FreeformShape: CaptureShape {
    static let snapDistance: CGFloat = 24

    static func isNearStart(_ points: [CGPoint]) -> Bool {
        guard points.count >= 3, let a = points.first, let b = points.last else { return false }
        return hypot(b.x - a.x, b.y - a.y) < snapDistance
    }

    func path(start: CGPoint, current: CGPoint, points: [CGPoint], constrained: Bool) -> CGPath {
        if FreeformShape.isNearStart(points) {
            // 시작점 근처의 마지막 점들은 겹치므로 버리고 순환 곡선으로 닫는다
            var pts = points
            while pts.count > 3, let a = pts.first, let b = pts.last,
                  hypot(b.x - a.x, b.y - a.y) < FreeformShape.snapDistance / 2 {
                pts.removeLast()
            }
            return smoothClosedPath(pts)
        }
        return smoothPath(points, closed: true)
    }
}

/// 점 목록을 고리처럼 이어 시작·끝 이음매까지 부드러운 닫힌 곡선을 만든다.
func smoothClosedPath(_ pts: [CGPoint]) -> CGPath {
    guard pts.count >= 3 else { return smoothPath(pts, closed: true) }
    func mid(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }
    let n = pts.count
    let p = CGMutablePath()
    p.move(to: mid(pts[n - 1], pts[0]))
    for i in 0..<n {
        p.addQuadCurve(to: mid(pts[i], pts[(i + 1) % n]), control: pts[i])
    }
    p.closeSubpath()
    return p
}

/// 점 목록을 이차 곡선으로 이어 부드러운 경로를 만든다.
func smoothPath(_ pts: [CGPoint], closed: Bool) -> CGPath {
    let p = CGMutablePath()
    guard let first = pts.first else { return p }
    p.move(to: first)
    if pts.count < 3 {
        pts.dropFirst().forEach { p.addLine(to: $0) }
    } else {
        for i in 1..<(pts.count - 1) {
            let mid = CGPoint(x: (pts[i].x + pts[i + 1].x) / 2, y: (pts[i].y + pts[i + 1].y) / 2)
            p.addQuadCurve(to: mid, control: pts[i])
        }
        p.addLine(to: pts[pts.count - 1])
    }
    if closed { p.closeSubpath() }
    return p
}

