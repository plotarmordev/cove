import AppKit
import CoreText
import SwiftUI

enum Theme {
    private static func rgb(_ hex: UInt32) -> Color {
        Color(.sRGB, red: Double(hex >> 16) / 255,
              green: Double((hex >> 8) & 255) / 255, blue: Double(hex & 255) / 255)
    }

    static let oled = rgb(0x000000)
    static let label = rgb(0xF2F2F7)
    static let icon = rgb(0xF5F5F7)
    static let value = Color.white.opacity(0.95)
    static let muted = Color.white.opacity(0.72)
    static let highContrastMuted = Color.white.opacity(0.82)
    static let separator = Color.white.opacity(0.42)
    static let green = rgb(0x30D158)
    static let stopped = rgb(0x515967)
    static let amber = rgb(0xFFB84F)
    static let control = Color.white.opacity(0.12)
    static let controlHover = Color.white.opacity(0.17)
    static let controlBorder = Color.white.opacity(0.16)
    static let settings = Color.white.opacity(0.92)
    static let stopHover = rgb(0xFF6961)
    static let hairline = Color.white.opacity(0.08)
    static let collapsedRim = Color.white.opacity(0.14)
    static let expandedRimTop = Color.white.opacity(0.22)
    static let expandedRimBottom = Color.white.opacity(0.12)

    static let topGap: CGFloat = 6
    static let cameraWidth: CGFloat = 76
    static let oledCameraBuffer: CGFloat = 12
    static let oledCameraGapFallback: CGFloat = 59
    static let oledMinCameraClearance: CGFloat = 71
    static let oledEdgeInset: CGFloat = 14
    static let oledGlyphWidth: CGFloat = 15
    static let oledInnerPad: CGFloat = 4
    static let oledWingWidth: CGFloat = oledEdgeInset + oledGlyphWidth + oledInnerPad
    static let oledMinWingWidth: CGFloat = oledEdgeInset + oledGlyphWidth
    static let cameraHeight: CGFloat = 22
    static let cameraTop: CGFloat = 7
    static let collapsedWidth: CGFloat = 264
    static let collapsedHeight: CGFloat = 36
    static let collapsedRadius: CGFloat = 18
    static let expandedWidth: CGFloat = 384
    static let expandedRadius: CGFloat = 28
    static let classicTopRadius: CGFloat = 4
    static let shadowPadX: CGFloat = 56
    static let shadowPadBottom: CGFloat = 68

    static let headerHeight: CGFloat = 50
    static let headerGlyphSize: CGFloat = 16
    static let headerTitleGap: CGFloat = 7
    static let previewTopGap: CGFloat = 4
    static let previewAspect: CGFloat = 16 / 10
    static let previewRadius: CGFloat = 12
    static let telemetryTopGap: CGFloat = 12
    static let telemetryHeight: CGFloat = 18
    static let textInset: CGFloat = 18
    static let dockInset: CGFloat = 18
    static let dockTopGap: CGFloat = 12
    static let controlHeight: CGFloat = 38
    static let controlRadius = expandedRadius - dockInset
    static let controlGap: CGFloat = 8
    static let settingsWidth: CGFloat = 38
    static let dotSize: CGFloat = 6
    static let expandedHeight: CGFloat = headerHeight + telemetryTopGap + telemetryHeight + dockTopGap + controlHeight + dockInset

    static let title: Font = {
        let system = NSFont.systemFont(ofSize: 14, weight: .semibold)
        // Keep the 14 pt size while selecting the display optical cut.
        let descriptor = system.fontDescriptor.addingAttributes([
            NSFontDescriptor.AttributeName(rawValue: kCTFontOpticalSizeAttribute as String): 20
        ])
        return Font(NSFont(descriptor: descriptor, size: 14) ?? system)
    }()
    static let status = Font.system(size: 12, weight: .medium)
    static let telemetry = Font.system(size: 12, design: .monospaced).monospacedDigit()

    static let expandSpring = Animation.spring(response: 0.38, dampingFraction: 0.82)
    static let collapseSpring = Animation.spring(response: 0.30, dampingFraction: 0.88)
    static let reducedMotion = Animation.easeInOut(duration: 0.18)
    static let statusMotion = Animation.easeInOut(duration: 0.22)
    static let hoverDelay: Duration = .milliseconds(120)
    static let exitDelay: Duration = .milliseconds(220)

    static func decimalGB(_ bytes: UInt64) -> String {
        String(format: "%.1f GB", Double(bytes) / 1_000_000_000)
    }
}
