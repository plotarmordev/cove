import CoreGraphics
import SwiftUI

/// Exact mathematical geometry for the Cove Alcove glyph (5:4 rounded vessel with a top Dynamic
/// Island bay), shared by the Menu Bar icon, Dynamic Island, Onboarding, and Settings so the
/// monochrome glyph is identical everywhere inside the app.
enum CoveAlcoveGeometry {
    /// Canonical SVG viewBox (`0...100` in top-left-origin coordinates).
    static let viewBoxSize: CGFloat = 100
    static let left: CGFloat = 8.0
    static let right: CGFloat = 92.0
    static let top: CGFloat = 14.1703
    static let bottom: CGFloat = 81.3703
    static let bayLeft: CGFloat = 29.0
    static let bayRight: CGFloat = 71.0
    static let bayBottom: CGFloat = 39.3703
    static let outerRadius: CGFloat = 12.6
    static let lipRadius: CGFloat = 4.2
    static let bayRadius: CGFloat = 8.4

    /// Builds the exact closed Alcove silhouette scaled uniformly and centered inside `rect`
    /// (in top-left-origin coordinates, matching SwiftUI `Canvas`/`Path` and flipped `NSImage`).
    static func cgPath(in rect: CGRect) -> CGPath {
        let side = min(rect.width, rect.height)
        let s = side / viewBoxSize
        let ox = rect.minX + (rect.width - side) / 2
        let oy = rect.minY + (rect.height - side) / 2
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: ox + x * s, y: oy + y * s)
        }

        let path = CGMutablePath()
        // Start after the outer top-left corner; all 8 corners are exact 90° quarter-circle arcs.
        path.move(to: p(left + outerRadius, top))
        path.addArc(tangent1End: p(bayLeft, top), tangent2End: p(bayLeft, bayBottom), radius: lipRadius * s)
        path.addArc(tangent1End: p(bayLeft, bayBottom), tangent2End: p(bayRight, bayBottom), radius: bayRadius * s)
        path.addArc(tangent1End: p(bayRight, bayBottom), tangent2End: p(bayRight, top), radius: bayRadius * s)
        path.addArc(tangent1End: p(bayRight, top), tangent2End: p(right, top), radius: lipRadius * s)
        path.addArc(tangent1End: p(right, top), tangent2End: p(right, bottom), radius: outerRadius * s)
        path.addArc(tangent1End: p(right, bottom), tangent2End: p(left, bottom), radius: outerRadius * s)
        path.addArc(tangent1End: p(left, bottom), tangent2End: p(left, top), radius: outerRadius * s)
        path.addArc(tangent1End: p(left, top), tangent2End: p(bayLeft, top), radius: outerRadius * s)
        path.closeSubpath()
        return path
    }
}

/// Crisp monochrome Alcove glyph used across Cove's in-app dark UI surfaces.
struct CoveAlcoveMark: View {
    var color: Color = Theme.icon

    var body: some View {
        Canvas { context, size in
            let rect = CGRect(origin: .zero, size: size)
            context.fill(Path(CoveAlcoveGeometry.cgPath(in: rect)), with: .color(color))
        }
        .accessibilityHidden(true)
    }
}
