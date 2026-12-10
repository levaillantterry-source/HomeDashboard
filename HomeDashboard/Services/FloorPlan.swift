import CoreGraphics
import SwiftUI

/// A floor of the house, in meters. Origin at the top-left corner of the plan,
/// x to the right, y downwards (towards the viewer), like the drawing.
struct FloorPlan {
    let name: String
    let width: Double
    let depth: Double
    let rooms: [PlanRoom]
    let walls: [PlanWall]
    let furniture: [PlanBox]
    let stairs: [PlanStairs]
    /// Thickness of the base the floor is drawn on. Upstairs it is thicker, so the stairs
    /// going down can be shown within it (like a cut through the floor) instead of hanging below.
    var slabThickness = 0.25
}

struct PlanRoom: Identifiable {
    let name: String
    /// HomeKit room shown here. Matching ignores case and accents.
    let homeKitRoom: String
    let outline: [CGPoint]
    /// Where the room label goes; accessories are laid out just below it.
    let anchor: CGPoint
    let color: Color
    let showsLabel: Bool

    var id: String { name }

    init(_ name: String, homeKitRoom: String? = nil, outline: [CGPoint], anchor: CGPoint, color: Color, showsLabel: Bool = true) {
        self.name = name
        self.homeKitRoom = homeKitRoom ?? name
        self.outline = outline
        self.anchor = anchor
        self.color = color
        self.showsLabel = showsLabel
    }
}

struct PlanWall {
    let start: CGPoint
    let end: CGPoint
    /// Exterior walls facing the camera are cut low (dollhouse view); the others are full height.
    var isExterior = false

    static let exteriorHeight = 2.5
    static let interiorHeight = 1.4
    static let cutHeight = 0.25
    static let thickness = 0.15
}

/// A volume drawn as a box: furniture, a solid part of the building, a stair landing…
struct PlanBox {
    let rect: CGRect
    var bottom: Double = 0
    let top: Double
    let color: Color
    var opacity: Double = 0.85
}

/// A straight flight of stairs. Heights are relative to this floor, so a flight going down
/// to the floor below (seen from upstairs) has negative heights.
struct PlanStairs {
    /// Direction in which the steps go up.
    enum Direction {
        case towardFront, towardBack, towardLeft, towardRight
    }

    let rect: CGRect
    let steps: Int
    let rises: Direction
    /// Top of the lowest and of the highest step.
    let from: Double
    let to: Double
    /// Bottom of the step blocks.
    var base: Double = 0
}

private func p(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x, y: y) }

extension FloorPlan {
    /// Ground floor, from the hand-drawn plan (salon 7 m wide, house 6 m deep).
    static let groundFloor = FloorPlan(
        name: "Rez-de-chaussée",
        width: 10.7,
        depth: 6,
        rooms: [
            PlanRoom("Salon",
                     outline: [p(0, 0), p(7, 0), p(7, 3.2), p(5.3, 3.2), p(5.3, 6), p(0, 6)],
                     anchor: p(2.8, 2.2), color: .orange),
            PlanRoom("Entrée",
                     outline: [p(7, 0), p(10.7, 0), p(10.7, 1.15), p(7, 1.15)],
                     anchor: p(8.85, 0.45), color: .gray),
            PlanRoom("Cuisine",
                     outline: [p(7, 1.15), p(10.7, 1.15), p(10.7, 3.5), p(7, 3.5)],
                     anchor: p(8.85, 1.75), color: .green),
            PlanRoom("WC",
                     outline: [p(7, 3.5), p(8.7, 3.5), p(8.7, 4.8), p(7, 4.8)],
                     anchor: p(7.85, 3.85), color: .blue),
            PlanRoom("Salle de bain",
                     outline: [p(8.7, 3.5), p(10.7, 3.5), p(10.7, 6), p(7, 6), p(7, 4.8), p(8.7, 4.8)],
                     anchor: p(9.7, 4.0), color: .teal),
            PlanRoom("Escalier",
                     outline: [p(5.3, 3.2), p(7, 3.2), p(7, 6), p(5.3, 6)],
                     anchor: p(6.15, 3.4), color: .brown, showsLabel: false),
        ],
        walls: [
            // Exterior.
            PlanWall(start: p(0, 0), end: p(10.7, 0), isExterior: true),
            PlanWall(start: p(10.7, 0), end: p(10.7, 6), isExterior: true),
            PlanWall(start: p(0, 6), end: p(10.7, 6), isExterior: true),
            PlanWall(start: p(0, 0), end: p(0, 6), isExterior: true),
            // Interior.
            PlanWall(start: p(7, 0), end: p(7, 3.5)),
            // Entrée / cuisine, with a passage near the right wall.
            PlanWall(start: p(7, 1.15), end: p(9.9, 1.15)),
            PlanWall(start: p(7, 3.5), end: p(10.35, 3.5)),
            PlanWall(start: p(7, 3.2), end: p(7, 6)),
            PlanWall(start: p(7, 4.8), end: p(8.7, 4.8)),
            PlanWall(start: p(8.7, 3.5), end: p(8.7, 5.1)),
        ],
        furniture: [],
        // Rises towards the front; continues upstairs (shown cut at mid-height here, like the walls).
        stairs: [PlanStairs(rect: CGRect(x: 5.3, y: 3.2, width: 1.7, height: 2.8), steps: 8, rises: .towardFront,
                            from: 0.175, to: 1.4)]
    )

    /// Upper floor, from the hand-drawn plan (7 × 6 m; the top wall of the bureau is about 5 m,
    /// the rest being the solid part).
    /// The stairs come up from the ground floor: the first flight (the end of the ground-floor
    /// one) rises towards the front, then a landing, then a last flight turning left onto the landing.
    static let upperFloor = FloorPlan(
        name: "Étage",
        width: 7,
        depth: 6,
        rooms: [
            PlanRoom("Bureau",
                     outline: [p(0, 0), p(3.43, 0), p(3.43, 0.75), p(5.04, 0.75), p(5.04, 2), p(0, 2)],
                     anchor: p(1.96, 0.7), color: .indigo),
            PlanRoom("Chambre",
                     outline: [p(0, 2), p(3.08, 2), p(3.08, 6), p(0, 6)],
                     anchor: p(1.54, 3.2), color: .pink),
            PlanRoom("Palier",
                     outline: [p(3.08, 2), p(5.04, 2), p(5.04, 4.3), p(5.81, 4.3), p(5.81, 5.15), p(4.55, 5.15), p(4.55, 6), p(3.08, 6)],
                     anchor: p(4.06, 2.9), color: .gray),
            // Stairwell: open to the floor below.
            PlanRoom("Trémie",
                     outline: [p(5.81, 4.3), p(7, 4.3), p(7, 6), p(4.55, 6), p(4.55, 5.15), p(5.81, 5.15)],
                     anchor: p(6.16, 5.2), color: .black, showsLabel: false),
        ],
        walls: [
            PlanWall(start: p(0, 0), end: p(7, 0), isExterior: true),
            PlanWall(start: p(7, 0), end: p(7, 6), isExterior: true),
            PlanWall(start: p(0, 6), end: p(7, 6), isExterior: true),
            PlanWall(start: p(0, 0), end: p(0, 6), isExterior: true),
            // Bureau / chambre and palier.
            PlanWall(start: p(0, 2), end: p(4.9, 2)),
            // Chambre / palier.
            PlanWall(start: p(3.08, 2.1), end: p(3.08, 6)),
        ],
        furniture: [
            // Hatched part of the plan: solid, full height.
            PlanBox(rect: CGRect(x: 5.04, y: 0, width: 1.96, height: 4.3), top: PlanWall.exteriorHeight, color: .gray, opacity: 0.35),
            PlanBox(rect: CGRect(x: 3.43, y: 0, width: 1.61, height: 0.75), top: PlanWall.exteriorHeight, color: .gray, opacity: 0.35),
            // Stair landing, at the corner where the stairs turn.
            PlanBox(rect: CGRect(x: 5.81, y: 5.15, width: 1.19, height: 0.85), bottom: -0.58, top: -0.27, color: .brown, opacity: 0.6),
        ],
        // Heights compressed into the floor's thickness: the stairs read as going down without
        // sticking out below the drawing.
        stairs: [
            // End of the ground-floor flight (highlighted in yellow on the plan).
            PlanStairs(rect: CGRect(x: 5.81, y: 4.3, width: 1.19, height: 0.85), steps: 3, rises: .towardFront,
                       from: -0.5, to: -0.34, base: -0.58),
            // Last flight, turning left onto the landing.
            PlanStairs(rect: CGRect(x: 4.55, y: 5.15, width: 1.26, height: 0.85), steps: 3, rises: .towardLeft,
                       from: -0.2, to: -0.06, base: -0.58),
        ],
        slabThickness: 0.6
    )

    static let floors = [groundFloor, upperFloor]
}
