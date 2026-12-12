import AppKit
import CoreGraphics
import Testing
@testable import Cove

@Test func alcoveSilhouetteMatchesCanonicalFiveByFourGeometry() {
    let rect = CGRect(x: 0, y: 0, width: 100, height: 100)
    let path = CoveAlcoveGeometry.cgPath(in: rect)
    let bounds = path.boundingBoxOfPath

    #expect(abs(bounds.minX - 8.0) < 0.05)
    #expect(abs(bounds.maxX - 92.0) < 0.05)
    #expect(abs(bounds.minY - 14.1703) < 0.05)
    #expect(abs(bounds.maxY - 81.3703) < 0.05)
    #expect(abs((bounds.width / bounds.height) - 1.25) < 0.005)

    // Vessel body and both top shoulders are inside the filled Alcove silhouette.
    #expect(path.contains(CGPoint(x: 50, y: 60)))
    #expect(path.contains(CGPoint(x: 18, y: 25)))
    #expect(path.contains(CGPoint(x: 82, y: 25)))

    // Top-center Dynamic Island bay and clipped outer corners sit outside the silhouette.
    #expect(!path.contains(CGPoint(x: 50, y: 25)))
    #expect(!path.contains(CGPoint(x: 9, y: 15)))
    #expect(!path.contains(CGPoint(x: 91, y: 15)))
    #expect(!path.contains(CGPoint(x: 9, y: 80)))
    #expect(!path.contains(CGPoint(x: 91, y: 80)))
}

@Test func menuBarIconUsesTemplateWhenIdleAndColorBadgeWhenRunning() {
    let idle = MenuBarIcon.make(running: false, dark: true)
    #expect(idle.isTemplate)
    #expect(idle.size == NSSize(width: 18, height: 18))

    let running = MenuBarIcon.make(running: true, dark: true)
    #expect(!running.isTemplate)
    #expect(running.size == NSSize(width: 18, height: 18))
}
