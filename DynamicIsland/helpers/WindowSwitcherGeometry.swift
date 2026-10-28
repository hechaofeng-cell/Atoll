import AppKit

/// Uses AltTab's Appearance, TileView and TilesView measurements. The native
/// panel and SwiftUI cards consume this same result, so neither can stretch it.
struct WindowSwitcherGeometry {
    struct Item {
        var size: CGSize
        var applicationOnly: Bool
    }
    var panelSize: CGSize
    var contentSize: CGSize
    var viewportHeight: CGFloat
    var frames: [CGRect]
    var imageSizes: [CGSize]
    var rows: [[Int]]
    var fontSize: CGFloat
    var iconSize: CGFloat
    var padding: CGFloat
    var cornerRadius: CGFloat
    var cellCornerRadius: CGFloat
    static let searchHeight: CGFloat = 30
    static let searchReservedHeight: CGFloat = 40

    static func compute(items: [Item], screenSize: CGSize, physicalWidth: Double? = nil,
                        modern: Bool = true) -> Self {
        let padding: CGFloat = modern ? 28 : 18
        let widthFraction = WindowSwitcherAppearance.comfortableWidth(physicalWidth)
        let widthMax = max(120, (screenSize.width * widthFraction - 2 * padding).rounded())
        let heightMax = max(100, (screenSize.height * 0.8 - 2 * padding).rounded())
        let viewportMax = max(60, heightMax - searchReservedHeight)
        let panelRatio = screenSize.width * widthFraction / (screenSize.height * 0.8)
        let horizontal = screenSize.width >= screenSize.height
        var result: Self!
        _ = WindowSwitcherTileGridLayout.firstSizeThatFits([0, 1, 2], heightMax: viewportMax) { size in
            let rows: CGFloat = horizontal ? [3, 4, 5][size] : [6, 7, 8][size]
            let icon: CGFloat = [28, 26, 16][size]
            let font: CGFloat = [16, 14, 13][size]
            let labelHeight = ceil(NSFont.systemFont(ofSize: font, weight: .medium).boundingRectForFont.height)
            let (minRatio, maxRatio) = WindowSwitcherAppearance.goodValuesForThumbnailsWidthMinMax(panelRatio, rows)
            let tileHeight = ((heightMax - 1) / rows - 1).rounded()
            let imageMax = CGSize(width: max(1, widthMax * maxRatio - 2 - 24),
                                  height: max(1, tileHeight - 24 - 5 - icon))
            let images = items.map { item -> CGSize in
                guard !item.applicationOnly else { return CGSize(width: 56, height: 56) }
                let scale = min(1, imageMax.width / max(1, item.size.width), imageMax.height / max(1, item.size.height))
                return CGSize(width: (item.size.width * scale).rounded(), height: (item.size.height * scale).rounded())
            }
            let widths: [CGFloat] = items.indices.map { index in
                items[index].applicationOnly ? 120 : max(images[index].width + 24, widthMax * minRatio - 2).rounded()
            }
            let appHeight = 24 + max(icon, labelHeight) + 5 + 56 + 12
            let applications = Set(items.indices.filter { items[$0].applicationOnly })
            let layout = WindowSwitcherTileGridLayout.computeSections(.init(widths: widths, tileHeight: tileHeight,
                widthMax: widthMax, padding: 1), applications: applications, applicationHeight: appHeight,
                headerHeight: labelHeight + 14)
            let contentWidth = max(min(layout.maxX, widthMax), min(widthMax, 320))
            let contentHeight = items.isEmpty ? 100 : layout.maxY
            let offsets = WindowSwitcherTileGridLayout.centeringOffsets(rowWidths: layout.rows.map { row in row.map { widths[$0] } },
                padding: 1, within: contentWidth)
            var frames = items.indices.map { index in CGRect(origin: layout.origins[index],
                size: CGSize(width: widths[index], height: items[index].applicationOnly ? appHeight : tileHeight)) }
            for (rowIndex, row) in layout.rows.enumerated() {
                for index in row { frames[index].origin.x += offsets[rowIndex] }
            }
            result = Self(panelSize: CGSize(width: contentWidth + 2 * padding,
                height: min(contentHeight, viewportMax) + 2 * padding + searchReservedHeight),
                contentSize: CGSize(width: contentWidth, height: contentHeight), viewportHeight: min(contentHeight, viewportMax),
                frames: frames, imageSizes: images, rows: layout.rows, fontSize: font, iconSize: icon,
                padding: padding, cornerRadius: modern ? 43 : 23, cellCornerRadius: modern ? 18 : 10)
            return contentHeight
        }
        return result
    }
}
