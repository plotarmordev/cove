import Foundation

enum IslandStyle: String, CaseIterable, Identifiable {
    case automatic = "Automatic", oled = "OLED pill", notch = "Classic notch", floating = "Floating"
    var id: Self { self }
}

struct IslandCalibration: Equatable {
    var style: IslandStyle = .automatic
    var x = 0
    var y = 0 // Positive moves the pill down.
    var width = 0
}

struct IslandScreen {
    let frame: CGRect
    let safeTop: CGFloat
    let left: CGRect?
    let right: CGRect?
    let scale: CGFloat
    let isPROLED: Bool

    var cameraGap: CGRect? {
        guard safeTop > 0, let left, let right, !left.isEmpty, !right.isEmpty,
              left.maxX < right.minX, left.maxX > frame.minX, right.minX < frame.maxX else { return nil }
        return CGRect(x: left.maxX, y: frame.maxY - safeTop, width: right.minX - left.maxX, height: safeTop)
    }
}

struct IslandGeometry: Equatable {
    let style: IslandStyle
    let closed: CGRect
    let open: CGRect
    let cameraKeepOut: CGRect?
    let headerHeight: CGFloat
    let previewHeight: CGFloat
    let stage: CGRect
    let headerClearance: CGFloat
    let topInset: CGFloat
    let hairline: CGFloat

    init(screen: IslandScreen, calibration: IslandCalibration) {
        let gap = screen.cameraGap
        if calibration.style != .automatic { style = calibration.style }
        else if screen.isPROLED { style = .oled }
        else if gap != nil || screen.safeTop > 0 { style = .notch }
        else { style = .floating }

        let frame = screen.frame
        let classic = style == .notch
        let gapWidth = gap?.width ?? Theme.cameraWidth
        let oledClearance = max(Theme.oledMinCameraClearance,
                                (gap?.width ?? Theme.oledCameraGapFallback) + Theme.oledCameraBuffer)
        let keepOutWidth = classic ? gapWidth : style == .oled ? oledClearance : Theme.cameraWidth
        let cameraCenter = classic ? gap?.midX ?? frame.midX : frame.midX
        let depth = classic ? max(screen.safeTop, Theme.collapsedHeight) : Theme.collapsedHeight
        let shift = style == .floating ? 0 : abs(CGFloat(calibration.x))
        let baseWidth = switch style {
        case .oled: keepOutWidth + 2 * Theme.oledWingWidth
        case .notch: gapWidth + 104
        default: Theme.collapsedWidth
        }
        let maxWidth = frame.width - 16
        let minWing = style == .oled ? Theme.oledMinWingWidth : 42
        let minimumWidth = keepOutWidth + 2 * (minWing + shift)
        let width = min(maxWidth, max(minimumWidth, baseWidth + CGFloat(calibration.width)))
        let openWidth = min(maxWidth, max(width, Theme.expandedWidth))
        let scale = screen.scale
        func aligned(_ value: CGFloat) -> CGFloat { (value * scale).rounded() / scale }
        let preferredX = cameraCenter + CGFloat(calibration.x)
        let center = aligned(min(frame.maxX - openWidth / 2 - 8, max(frame.minX + openWidth / 2 + 8, preferredX)))
        let gapAbove = max(classic ? 0 : 1, (classic ? 0 : Theme.topGap) + CGFloat(calibration.y))
        let top = aligned(frame.maxY - gapAbove)
        let header = max(Theme.headerHeight, depth)
        previewHeight = (openWidth - 2 * Theme.textInset) / Theme.previewAspect
        let openHeight = Theme.expandedHeight + header - Theme.headerHeight + Theme.previewTopGap + previewHeight
        closed = CGRect(x: center - width / 2, y: top - depth, width: width, height: depth)
        open = CGRect(x: center - openWidth / 2, y: top - openHeight, width: openWidth, height: openHeight)
        switch style {
        case .oled:
            cameraKeepOut = CGRect(x: cameraCenter - keepOutWidth / 2,
                                   y: frame.maxY - Theme.topGap - Theme.cameraTop - Theme.cameraHeight,
                                   width: keepOutWidth, height: Theme.cameraHeight)
        case .notch:
            cameraKeepOut = gap ?? CGRect(x: cameraCenter - gapWidth / 2, y: frame.maxY - depth,
                                          width: gapWidth, height: depth)
        default:
            cameraKeepOut = nil
        }
        headerClearance = cameraKeepOut.map { $0.width + 2 * abs(center - $0.midX) } ?? Theme.cameraWidth
        headerHeight = header
        topInset = frame.maxY - top
        stage = CGRect(x: open.minX - Theme.shadowPadX, y: open.minY - Theme.shadowPadBottom,
                       width: openWidth + 2 * Theme.shadowPadX,
                       height: frame.maxY - open.minY + Theme.shadowPadBottom)
        hairline = 1 / scale
    }
}
