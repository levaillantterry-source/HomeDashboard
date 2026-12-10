import CoreGraphics
import Foundation
import simd
import SwiftUI

/// Orbit camera around the house.
struct PlanCamera: Equatable {
    /// Rotation around the vertical axis, in radians.
    var yaw: Double
    /// Elevation above the horizon, in radians (0 = side view, π/2 = straight down).
    var pitch: Double
    var zoom: Double

    static let `default` = PlanCamera(yaw: -.pi / 9, pitch: .pi / 6, zoom: 1)
    static let pitchRange = (Double.pi / 18)...(Double.pi * 4 / 9)
    static let zoomRange = 0.6...3.0
}

/// Perspective projection of the plan (meters, z up) onto the view.
struct PlanProjector {
    let plan: FloorPlan
    let camera: PlanCamera
    let size: CGSize

    /// Point the camera looks at: middle of the house, slightly above the floor.
    let target: SIMD3<Double>
    /// Camera distance and focal length, in meters: far enough for a gentle perspective.
    let distance: Double
    /// Points per meter at the target's depth.
    let scale: Double

    init(plan: FloorPlan, camera: PlanCamera, size: CGSize) {
        self.plan = plan
        self.camera = camera
        self.size = size
        target = SIMD3(plan.width / 2, plan.depth / 2, 0.6)
        distance = 2.2 * max(plan.width, plan.depth)
        // Fit the house's bounding circle, so the zoom stays stable while rotating.
        let radius = hypot(plan.width, plan.depth) / 2 + 0.6
        scale = min(size.width, size.height) / (2 * radius) * camera.zoom
    }

    /// Camera position in plan coordinates.
    var cameraPosition: SIMD3<Double> {
        let local = SIMD3(0, distance * cos(camera.pitch), distance * sin(camera.pitch))
        return rotateBack(local) + target
    }

    /// Distance from the camera along its view axis (larger = further away).
    func depth(_ point: SIMD3<Double>) -> Double {
        let v = view(point)
        return distance - v.y * cos(camera.pitch) - v.z * sin(camera.pitch)
    }

    func project(_ point: SIMD3<Double>) -> CGPoint {
        let v = view(point)
        let depth = distance - v.y * cos(camera.pitch) - v.z * sin(camera.pitch)
        let up = -v.y * sin(camera.pitch) + v.z * cos(camera.pitch)
        let perspective = distance / max(depth, 0.1)
        return CGPoint(x: size.width / 2 + v.x * perspective * scale,
                       y: size.height / 2 - up * perspective * scale)
    }

    func project(_ point: CGPoint, z: Double = 0) -> CGPoint {
        project(SIMD3(point.x, point.y, z))
    }

    /// Size factor of something at `point` compared to the target (perspective).
    func perspectiveScale(at point: SIMD3<Double>) -> Double {
        distance / max(depth(point), 0.1)
    }

    /// Plan point under a screen location, on the horizontal plane at height `z`.
    func planPoint(at screen: CGPoint, z: Double) -> CGPoint? {
        let sx = (screen.x - size.width / 2) / scale
        let up = (size.height / 2 - screen.y) / scale
        let zl = z - target.z
        let sinP = sin(camera.pitch), cosP = cos(camera.pitch)
        let denominator = distance * sinP - up * cosP
        guard abs(denominator) > 1e-6 else { return nil }
        let y = (zl * (distance * cosP + up * sinP) - up * distance) / denominator
        let depth = distance - y * cosP - zl * sinP
        guard depth > 0 else { return nil }
        let x = sx * depth / distance
        let world = rotateBack(SIMD3(x, y, zl)) + target
        return CGPoint(x: world.x, y: world.y)
    }

    /// Plan coordinates relative to the target, rotated by the camera yaw.
    private func view(_ point: SIMD3<Double>) -> SIMD3<Double> {
        let q = point - target
        let c = cos(camera.yaw), s = sin(camera.yaw)
        return SIMD3(q.x * c - q.y * s, q.x * s + q.y * c, q.z)
    }

    private func rotateBack(_ v: SIMD3<Double>) -> SIMD3<Double> {
        let c = cos(camera.yaw), s = sin(camera.yaw)
        return SIMD3(v.x * c + v.y * s, -v.x * s + v.y * c, v.z)
    }
}

/// A flat polygon of the scene.
struct PlanFace {
    let points: [SIMD3<Double>]
    /// Outward normal, used for back-face culling and shading.
    let normal: SIMD3<Double>
    let color: Color
    let opacity: Double
    /// Floors and the base are painted before everything else.
    let isGround: Bool
    /// Walls are drawn almost transparent, with their edges highlighted.
    var isWall = false
}

extension FloorPlan {
    /// Every face of the house for a given camera, including exterior walls cut
    /// on the side facing the camera.
    func faces(cameraPosition: SIMD3<Double>) -> [PlanFace] {
        var faces: [PlanFace] = []
        let center = SIMD2(width / 2, depth / 2)
        let towardsCamera = simd_normalize(SIMD2(cameraPosition.x, cameraPosition.y) - center)

        // Base slab under the house.
        faces += box(CGRect(x: -0.1, y: -0.1, width: width + 0.2, height: depth + 0.2), bottom: -slabThickness, top: 0,
                     color: .gray, opacity: 0.9, isGround: true, includeTop: false)

        for room in rooms {
            faces.append(PlanFace(points: room.outline.map { SIMD3($0.x, $0.y, 0.001) }, normal: SIMD3(0, 0, 1),
                                  color: room.color, opacity: 0.35, isGround: true))
        }

        for flight in stairs {
            let horizontal = flight.rises == .towardLeft || flight.rises == .towardRight
            let length = horizontal ? flight.rect.width : flight.rect.height
            let stepLength = length / Double(flight.steps)
            for step in 0..<flight.steps {
                // Step 0 is the lowest, at the side the flight starts from.
                let offset = Double(step) * stepLength
                let rect: CGRect = switch flight.rises {
                case .towardFront: CGRect(x: flight.rect.minX, y: flight.rect.minY + offset, width: flight.rect.width, height: stepLength)
                case .towardBack: CGRect(x: flight.rect.minX, y: flight.rect.maxY - offset - stepLength, width: flight.rect.width, height: stepLength)
                case .towardRight: CGRect(x: flight.rect.minX + offset, y: flight.rect.minY, width: stepLength, height: flight.rect.height)
                case .towardLeft: CGRect(x: flight.rect.maxX - offset - stepLength, y: flight.rect.minY, width: stepLength, height: flight.rect.height)
                }
                let fraction = flight.steps > 1 ? Double(step) / Double(flight.steps - 1) : 1
                let height = flight.from + (flight.to - flight.from) * fraction
                // Translucent so the steps stay readable whichever side the camera is on.
                faces += box(rect, bottom: flight.base, top: height, color: .brown, opacity: 0.5, isGround: false)
            }
        }

        for item in furniture {
            faces += box(item.rect, bottom: item.bottom, top: item.top, color: item.color, opacity: item.opacity, isGround: false)
        }

        for wall in walls {
            let a = SIMD2<Double>(wall.start.x, wall.start.y), b = SIMD2<Double>(wall.end.x, wall.end.y)
            var normal = simd_normalize(SIMD2(-(b - a).y, (b - a).x))
            if simd_dot(normal, (a + b) / 2 - center) < 0 { normal = -normal }
            let facesCamera = wall.isExterior && simd_dot(normal, towardsCamera) > 0.25
            let height = !wall.isExterior ? PlanWall.interiorHeight : (facesCamera ? PlanWall.cutHeight : PlanWall.exteriorHeight)
            faces += wallFaces(from: a, to: b, height: height)
        }
        return faces
    }

    private func wallFaces(from a: SIMD2<Double>, to b: SIMD2<Double>, height: Double) -> [PlanFace] {
        let direction = simd_normalize(b - a)
        let side = SIMD2(-direction.y, direction.x) * (PlanWall.thickness / 2)
        // Extend slightly so walls overlap at corners.
        let a2 = a - direction * (PlanWall.thickness / 2), b2 = b + direction * (PlanWall.thickness / 2)
        let base = [a2 - side, b2 - side, b2 + side, a2 + side]
        return prism(base: base, bottom: 0, top: height, color: Color(white: 0.92), opacity: 1, isGround: false, includeTop: true)
            .map { PlanFace(points: $0.points, normal: $0.normal, color: $0.color, opacity: $0.opacity, isGround: false, isWall: true) }
    }

    private func box(_ rect: CGRect, bottom: Double, top: Double, color: Color, opacity: Double,
                     isGround: Bool, includeTop: Bool = true) -> [PlanFace] {
        let base = [SIMD2<Double>(rect.minX, rect.minY), SIMD2<Double>(rect.maxX, rect.minY),
                    SIMD2<Double>(rect.maxX, rect.maxY), SIMD2<Double>(rect.minX, rect.maxY)]
        return prism(base: base, bottom: bottom, top: top, color: color, opacity: opacity, isGround: isGround, includeTop: includeTop)
    }

    /// Vertical prism over a convex quad given in any winding order.
    private func prism(base: [SIMD2<Double>], bottom: Double, top: Double, color: Color, opacity: Double,
                       isGround: Bool, includeTop: Bool) -> [PlanFace] {
        let centroid = base.reduce(SIMD2(0, 0), +) / Double(base.count)
        var faces: [PlanFace] = []
        for index in base.indices {
            let a = base[index], b = base[(index + 1) % base.count]
            var normal = simd_normalize(SIMD2(-(b - a).y, (b - a).x))
            if simd_dot(normal, (a + b) / 2 - centroid) < 0 { normal = -normal }
            faces.append(PlanFace(
                points: [SIMD3(a.x, a.y, bottom), SIMD3(b.x, b.y, bottom), SIMD3(b.x, b.y, top), SIMD3(a.x, a.y, top)],
                normal: SIMD3(normal.x, normal.y, 0), color: color, opacity: opacity, isGround: isGround))
        }
        if includeTop {
            faces.append(PlanFace(points: base.map { SIMD3($0.x, $0.y, top) }, normal: SIMD3(0, 0, 1),
                                  color: color, opacity: opacity, isGround: isGround))
        }
        return faces
    }
}
