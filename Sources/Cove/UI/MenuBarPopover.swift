import AppKit
import SwiftUI

// First-class Menu Bar mode: the same sleek dark live-preview surface as the
// expanded island, anchored below the Cove status item.
struct MenuBarPopoverContent: View {
    let island: IslandController
    let layout: IslandGeometry
    let close: @MainActor () -> Void

    var body: some View {
        IslandDetail(island: island, layout: layout, onStatusTap: close)
            .background(Theme.oled)
            .preferredColorScheme(.dark)
    }
}

enum MenuBarIcon {
    /// Crisp monochrome Cove Alcove silhouette matching the app icon and Dynamic Island mark,
    /// with a subtle green status badge while a VM is running.
    static func make(running: Bool, dark: Bool) -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: true) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            let markRect = rect.insetBy(dx: 0.75, dy: 0.75)
            let path = CoveAlcoveGeometry.cgPath(in: markRect)

            if running {
                let ink = dark
                    ? NSColor.white.withAlphaComponent(0.96)
                    : NSColor.black.withAlphaComponent(0.86)
                ctx.addPath(path)
                ctx.setFillColor(ink.cgColor)
                ctx.fillPath()

                let dotRect = CGRect(x: rect.maxX - 5.2, y: rect.maxY - 5.6, width: 4.8, height: 4.8)
                let cutout = dotRect.insetBy(dx: -1.1, dy: -1.1)
                ctx.saveGState()
                ctx.setBlendMode(.clear)
                ctx.fillEllipse(in: cutout)
                ctx.restoreGState()

                ctx.setFillColor(NSColor.systemGreen.cgColor)
                ctx.fillEllipse(in: dotRect)
            } else {
                ctx.addPath(path)
                ctx.setFillColor(NSColor.black.cgColor)
                ctx.fillPath()
            }
            return true
        }
        image.isTemplate = !running
        return image
    }

    @MainActor
    static var menuBarIsDark: Bool {
        NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }
}
