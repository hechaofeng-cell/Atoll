import SwiftUI
import AppKit
import Defaults

/// A bounded panel keeps long detail pages scrollable on laptop displays.
enum StatsPanelLayout {
    static var height: CGFloat { min(780, max(360, (NSScreen.main?.visibleFrame.height ?? 850) - 80)) }
    static let width: CGFloat = 430
}

struct StatsPanelHeader: View {
    let title: String
    let icon: String
    let color: Color
    let close: () -> Void
    var body: some View {
        HStack {
            Image(systemName: icon).foregroundStyle(color).frame(width: 24)
            Spacer()
            Text(title).font(.system(size: 19, weight: .semibold))
            Spacer()
            Button(action: close) { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                .buttonStyle(.plain).accessibilityLabel("Close")
        }.padding(18)
    }
}

struct StatsSectionHeading: View {
    let title: String
    var body: some View {
        HStack(spacing: 12) {
            Rectangle().fill(.secondary.opacity(0.18)).frame(height: 1)
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary).fixedSize()
            Rectangle().fill(.secondary.opacity(0.18)).frame(height: 1)
        }
    }
}

struct StatsHistoryChart: View {
    let values: [Double]
    let color: Color
    var ceiling: Double? = nil
    @Default(.statsUpdateInterval) private var interval
    var body: some View {
        VStack(spacing: 8) {
            GeometryReader { geometry in
                let validValues = values.map { $0.isFinite ? max(0, $0) : 0 }
                let samples = validValues.count == 1 ? validValues + validValues : validValues
                let limit = max(ceiling ?? ((samples.max() ?? 0) * 1.1), 1)
                let points = samples.enumerated().map { index, value in
                    CGPoint(x: geometry.size.width * CGFloat(index) / CGFloat(max(samples.count - 1, 1)),
                            y: geometry.size.height * (1 - CGFloat(min(value / limit, 1))))
                }
                ZStack {
                    ForEach(1..<4) { index in
                        Path { path in
                            let y = geometry.size.height * CGFloat(index) / 4
                            path.move(to: CGPoint(x: 0, y: y))
                            path.addLine(to: CGPoint(x: geometry.size.width, y: y))
                        }.stroke(.secondary.opacity(0.12), style: StrokeStyle(lineWidth: 0.5, dash: [3, 4]))
                    }
                    Path { path in
                        guard let first = points.first, let last = points.last else { return }
                        path.move(to: CGPoint(x: first.x, y: geometry.size.height))
                        for point in points { path.addLine(to: point) }
                        path.addLine(to: CGPoint(x: last.x, y: geometry.size.height))
                        path.closeSubpath()
                    }.fill(LinearGradient(colors: [color.opacity(0.75), color.opacity(0.15)], startPoint: .top, endPoint: .bottom))
                    Path { path in
                        guard let first = points.first else { return }
                        path.move(to: first)
                        for point in points.dropFirst() { path.addLine(to: point) }
                    }.stroke(color, lineWidth: 2)
                }
            }
            .frame(height: 112)
            .background(.primary.opacity(0.025))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            HStack {
                Text("\(Int(Double(max(values.count - 1, 0)) * interval)) s")
                Spacer()
                Text("Now")
            }.font(.caption2).foregroundStyle(.secondary)
        }.accessibilityLabel("Load History")
    }
}

struct StatsHistoryCard: View {
    let values: [Double]
    let color: Color
    var ceiling: Double? = nil
    var secondaryValues: [Double]? = nil
    var secondaryColor: Color = .red
    var body: some View {
        StatsCard(title: String(localized: "Load History")) {
            if let secondaryValues {
                DualQuadrantGraph(positiveData: values, negativeData: secondaryValues,
                                  positiveColor: color, negativeColor: secondaryColor).frame(height: 112)
            } else {
                StatsHistoryChart(values: values, color: color, ceiling: ceiling)
            }
        }
    }
}
