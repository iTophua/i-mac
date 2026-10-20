import SwiftUI

/// 迷你曲线（渐变面积填充 + 1.5pt 描边）
struct Sparkline: View {
    let values: [Double]

    var body: some View {
        Canvas { context, size in
            guard values.count > 1 else { return }
            let stepX = size.width / CGFloat(values.count - 1)
            func point(_ index: Int) -> CGPoint {
                CGPoint(
                    x: CGFloat(index) * stepX,
                    y: size.height * (1 - max(0.02, min(1, values[index])))
                )
            }

            // 面积
            var area = Path()
            area.move(to: CGPoint(x: 0, y: size.height))
            for index in 0..<values.count {
                area.addLine(to: point(index))
            }
            area.addLine(to: CGPoint(x: size.width, y: size.height))
            area.closeSubpath()

            // 曲线
            var line = Path()
            line.move(to: point(0))
            for index in 1..<values.count {
                line.addLine(to: point(index))
            }

            context.stroke(
                line,
                with: .linearGradient(
                    Gradient(colors: [Color.accentColor, Color.accentColor.opacity(0.55)]),
                    startPoint: .zero,
                    endPoint: CGPoint(x: size.width, y: 0)
                ),
                lineWidth: 1.5
            )
            context.fill(
                area,
                with: .linearGradient(
                    Gradient(colors: [Color.accentColor.opacity(0.35), Color.accentColor.opacity(0.02)]),
                    startPoint: .zero,
                    endPoint: CGPoint(x: 0, y: size.height)
                )
            )
        }
    }
}
