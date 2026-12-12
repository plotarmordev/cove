import Foundation
import Testing
@testable import Cove

private func display(proLED: Bool, cutout: Bool, offset: CGFloat = 0, scale: CGFloat = 2,
                     cutoutDepth: CGFloat = 36) -> IslandScreen {
    let frame = CGRect(x: offset, y: 120, width: 1512, height: 982)
    let top = frame.maxY - cutoutDepth
    return IslandScreen(frame: frame, safeTop: cutout ? cutoutDepth : 0,
                        left: cutout ? CGRect(x: offset, y: top, width: 726.5, height: cutoutDepth) : nil,
                        right: cutout ? CGRect(x: offset + 785.5, y: top, width: 726.5, height: cutoutDepth) : nil,
                        scale: scale, isPROLED: proLED)
}

@Test func oledUsesTheSameTopCenterAndCameraClearanceInBothStates() throws {
    let screen = display(proLED: true, cutout: true, offset: -1512)
    let geometry = IslandGeometry(screen: screen, calibration: .init())
    let keepOut = try #require(geometry.cameraKeepOut)
    #expect(geometry.style == .oled)
    #expect(geometry.closed.midX == screen.frame.midX)
    #expect(geometry.closed.maxY == screen.frame.maxY - 6)
    #expect(geometry.closed.size == CGSize(width: 137, height: 36))
    // Compact jewel-like pill: 136-140 pt on the 59 pt OLED camera gap.
    #expect(geometry.closed.width >= 136 && geometry.closed.width <= 140)
    #expect(geometry.previewHeight == 217.5)
    #expect(geometry.open.size == CGSize(width: 384, height: 369.5))
    #expect(geometry.open.maxY == geometry.closed.maxY && geometry.open.midX == geometry.closed.midX)
    #expect(keepOut.size == CGSize(width: 71, height: 22))
    #expect(geometry.closed.maxY - keepOut.maxY == 7)
    #expect(keepOut.minX - geometry.closed.minX == 33)
    #expect(geometry.closed.maxX - keepOut.maxX == 33)
    // Generous outer breathing room & concentric corner geometry.
    #expect(Theme.oledEdgeInset >= 14)
    #expect(Theme.oledWingWidth - Theme.oledGlyphWidth - Theme.oledEdgeInset >= 4)
    #expect(Theme.textInset == Theme.dockInset)
    #expect(Theme.expandedRadius == Theme.controlRadius + Theme.dockInset)
    #expect(geometry.open.contains(keepOut) && geometry.closed.contains(keepOut))
    #expect(geometry.hairline == 0.5)
    #expect(geometry.stage.size == CGSize(width: 496, height: 443.5))
    #expect(geometry.stage.contains(geometry.open) && geometry.stage.contains(geometry.closed))
}

@Test func classicUsesMeasuredNotchWhileExternalFloatsAtTheDisplayEdge() throws {
    let screen = display(proLED: false, cutout: true, cutoutDepth: 48)
    let classic = IslandGeometry(screen: screen, calibration: .init())
    let gap = try #require(screen.cameraGap)
    #expect(classic.style == .notch)
    #expect(classic.closed.midX == gap.midX && classic.closed.maxY == screen.frame.maxY)
    #expect(classic.closed.contains(gap))
    #expect(classic.headerHeight == Theme.headerHeight)
    #expect(classic.open.height == 369.5)
    let external = IslandGeometry(screen: display(proLED: false, cutout: false, offset: -1512, scale: 1),
                                  calibration: .init())
    #expect(external.style == .floating)
    #expect(external.closed.midX == -756)
    #expect(external.closed.maxY == 1096)
    #expect(external.hairline == 1)
}

@Test func oledDoesNotDependOnAuxiliaryAreasAndManualModesOverrideAutomatic() {
    let screen = display(proLED: true, cutout: false)
    let oled = IslandGeometry(screen: screen, calibration: .init())
    #expect(oled.style == .oled)
    #expect(oled.closed.midX == 756 && oled.closed.maxY == 1096)
    let floating = IslandGeometry(screen: screen, calibration: .init(style: .floating))
    #expect(floating.closed.width == 264 && floating.open == oled.open)
    #expect(floating.cameraKeepOut == nil)
    let forcedOLED = IslandGeometry(screen: display(proLED: false, cutout: true), calibration: .init(style: .oled))
    #expect(forcedOLED.closed == oled.closed && forcedOLED.cameraKeepOut == oled.cameraKeepOut)
}

@Test func calibrationAppliesInOnePointStepsAndPreservesAVisibleFloatingGap() {
    let screen = display(proLED: true, cutout: true)
    let standard = IslandGeometry(screen: screen, calibration: .init())
    let calibrated = IslandGeometry(screen: screen, calibration: .init(x: 1, y: 1, width: 1))
    #expect(calibrated.closed.midX == standard.closed.midX + 1)
    #expect(calibrated.closed.maxY == standard.closed.maxY - 1)
    #expect(calibrated.closed.width == standard.closed.width + 1)
    #expect(calibrated.open.midX == calibrated.closed.midX)
    #expect(calibrated.headerClearance == 73)
    let top = IslandGeometry(screen: screen, calibration: .init(x: 20, y: -15, width: -20))
    #expect(top.closed.maxY == screen.frame.maxY - 1)
    let right = top.closed.midX + top.headerClearance / 2
    let left = top.closed.midX - top.headerClearance / 2
    #expect(left <= standard.cameraKeepOut!.minX)
    #expect(right >= standard.cameraKeepOut!.maxX)
    #expect((top.closed.width - top.headerClearance) / 2 == 29)
    let notch = IslandGeometry(screen: screen, calibration: .init(style: .notch, y: -15))
    #expect(notch.closed.maxY == screen.frame.maxY)
}

@Test func ramIsFormattedInDecimalGB() {
    #expect(Theme.decimalGB(8_200_000_000) == "8.2 GB")
    #expect(Theme.decimalGB(1_000_000_000) == "1.0 GB")
}
