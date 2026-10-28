import CoreGraphics

enum CodexTaskIndicatorLayout {
    static let badgeWidth: CGFloat = 24
    static let outerPadding: CGFloat = 8
    // Reserve both wings so the camera lane remains centred on the screen.
    static let wingInset = badgeWidth + outerPadding * 2

    static func inset(isBuiltIn: Bool) -> CGFloat { isBuiltIn ? 0 : wingInset }

    static func idleSurfaceWidth(physicalWidth: CGFloat, fallbackWidth: CGFloat) -> CGFloat {
        physicalWidth > 0 ? physicalWidth + 4 : fallbackWidth
    }

    static let detachedBadgeSize: CGFloat = 24
    static let fullscreenSurfaceSize = CGSize(width: 24, height: 32)
    static let detachedBadgeGap: CGFloat = 4
    static func detachedBadgeOffset(surfaceWidth: CGFloat) -> CGFloat {
        surfaceWidth / 2 + detachedBadgeGap + detachedBadgeSize / 2
    }

    static func reservedSize(from size: CGSize, isVisible: Bool, isBuiltIn: Bool = false) -> CGSize {
        guard isVisible else { return size }
        return CGSize(width: size.width + inset(isBuiltIn: isBuiltIn) * 2, height: size.height)
    }

}
