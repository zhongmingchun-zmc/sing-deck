import SwiftUI

/// 轻量实时流量曲线，使用真实采样值绘制。
struct TrafficChart: View {
    let values: [Int64]
    let tint: Color

    var body: some View {
        GeometryReader { geometry in
            let points = normalizedPoints(in: geometry.size)
            ZStack {
                RoundedRectangle(cornerRadius: AppRadius.control, style: .continuous)
                    .fill(Color.appBackground.opacity(0.38))

                if points.count > 1 {
                    areaPath(points: points, height: geometry.size.height)
                        .fill(
                            LinearGradient(
                                colors: [tint.opacity(0.2), tint.opacity(0.01)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                    linePath(points: points)
                        .stroke(
                            tint,
                            style: StrokeStyle(
                                lineWidth: 1.6,
                                lineCap: .round,
                                lineJoin: .round
                            )
                        )
                } else {
                    Path { path in
                        let y = geometry.size.height - 1
                        path.move(to: CGPoint(x: 0, y: y))
                        path.addLine(to: CGPoint(x: geometry.size.width, y: y))
                    }
                    .stroke(
                        Color.appSeparator,
                        style: StrokeStyle(lineWidth: 1, dash: [3, 3])
                    )
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: AppRadius.control, style: .continuous))
        .accessibilityHidden(true)
    }

    private func normalizedPoints(in size: CGSize) -> [CGPoint] {
        guard !values.isEmpty, size.width > 0, size.height > 0 else { return [] }

        let maximum = max(Double(values.max() ?? 0), 1)
        let stepX = size.width / CGFloat(max(values.count - 1, 1))
        let usableHeight = max(size.height - 2, 1)

        return values.enumerated().map { index, value in
            let x = CGFloat(index) * stepX
            let ratio = CGFloat(Double(value) / maximum)
            let y = 1 + usableHeight * (1 - ratio)
            return CGPoint(x: x, y: y)
        }
    }

    private func linePath(points: [CGPoint]) -> Path {
        var path = Path()
        guard let first = points.first else { return path }
        path.move(to: first)
        for point in points.dropFirst() {
            path.addLine(to: point)
        }
        return path
    }

    private func areaPath(points: [CGPoint], height: CGFloat) -> Path {
        var path = linePath(points: points)
        guard let last = points.last, let first = points.first else { return path }
        path.addLine(to: CGPoint(x: last.x, y: height))
        path.addLine(to: CGPoint(x: first.x, y: height))
        path.closeSubpath()
        return path
    }
}
