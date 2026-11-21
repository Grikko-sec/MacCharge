import SwiftUI

/// Opaque backgrounds preserve contrast while matching the observed native UI.
enum ReferenceStyle {
    static func background(_ scheme: ColorScheme) -> LinearGradient {
        LinearGradient(colors: scheme == .dark ? [Color(white: 0.11), Color(white: 0.20)] :
            [Color(white: 0.97), Color(white: 0.91)], startPoint: .top, endPoint: .bottom)
    }
    static func sidebar(_ scheme: ColorScheme) -> LinearGradient {
        LinearGradient(colors: scheme == .dark ? [Color(white: 0.14), Color(white: 0.19)] :
            [Color(white: 0.93), Color(white: 0.88)], startPoint: .top, endPoint: .bottom)
    }
    static func card(_ scheme: ColorScheme) -> LinearGradient {
        LinearGradient(colors: scheme == .dark ? [Color(white: 0.19), Color(white: 0.22)] : [.white, Color(white: 0.96)],
                       startPoint: .top, endPoint: .bottom)
    }
}
struct ReferenceCard<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    let content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }
    var body: some View {
        content.padding(13).frame(maxWidth: .infinity, alignment: .topLeading)
            .background(ReferenceStyle.card(scheme), in: RoundedRectangle(cornerRadius: 20))
            .shadow(color: .black.opacity(scheme == .dark ? 0.24 : 0.08), radius: 8, y: 4)
    }
}
struct ReferenceSessionChart: View {
    let samples: [BatterySessionSample]
    let value: KeyPath<BatterySessionSample, Double?>
    let tint: Color
    var fixedRange: ClosedRange<Double>?
    var limit: Double?
    var height: CGFloat = 155
    var decorated = true
    var showsScale = false
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        GeometryReader { geometry in
            let segments = SessionSeries.segments(samples, value: value)
            let values = samples.compactMap { $0[keyPath: value] }.filter(\.isFinite)
            let low = fixedRange?.lowerBound ?? ((values.min() ?? 0) - 1)
            let high = fixedRange?.upperBound ?? ((values.max() ?? 1) + 1)
            let span = max(1, high - low)
            let start = samples.first?.timestamp ?? Date()
            let duration = max(5, samples.last?.timestamp.timeIntervalSince(start) ?? 5)
            let rect = geometry.size
            let left: CGFloat = showsScale ? 30 : 0
            let width = max(1, rect.width - left)
            ZStack {
                Path { path in
                    for fraction in [0.1, 0.5, 0.9] {
                        path.move(to: CGPoint(x: left, y: rect.height * fraction))
                        path.addLine(to: CGPoint(x: rect.width, y: rect.height * fraction))
                    }
                }.stroke(Color.secondary.opacity(0.15), lineWidth: 1)
                if !segments.isEmpty {
                    ForEach(Array(segments.enumerated()), id: \.offset) { _, segment in
                        let points = segment.map { sample in
                            CGPoint(x: left + sample.timestamp.timeIntervalSince(start) / duration * width,
                                y: rect.height * (1 - min(1, max(0, (sample[keyPath: value]! - low) / span))))
                        }
                        Path { path in
                            guard let first = points.first, let last = points.last else { return }
                            path.move(to: CGPoint(x: first.x, y: rect.height))
                            points.forEach { path.addLine(to: $0) }
                            path.addLine(to: CGPoint(x: last.x, y: rect.height)); path.closeSubpath()
                        }.fill(LinearGradient(colors: [tint.opacity(0.30), tint.opacity(0.02)], startPoint: .top, endPoint: .bottom))
                        Path { path in
                            guard let first = points.first else { return }
                            path.move(to: first); points.dropFirst().forEach { path.addLine(to: $0) }
                        }.stroke(tint, style: StrokeStyle(lineWidth: 2, lineJoin: .round))
                    }
                } else {
                    Text(values.isEmpty ? "N/A · 제공된 데이터 없음" : "세션 데이터 수집 중")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if showsScale {
                    HStack {
                        VStack(alignment: .trailing) {
                            Text(high.formatted(.number.precision(.fractionLength(0...1))))
                            Spacer(minLength: 0)
                            Text(low.formatted(.number.precision(.fractionLength(0...1))))
                        }.font(.system(size: 9)).monospacedDigit().foregroundStyle(.secondary).frame(width: 25)
                        Spacer()
                    }
                }
                if let limit, limit >= low, limit <= high {
                    Path { path in
                        let y = rect.height * (1 - (limit - low) / span)
                        path.move(to: CGPoint(x: left, y: y)); path.addLine(to: CGPoint(x: rect.width, y: y))
                    }.stroke(Color.orange.opacity(0.65), style: StrokeStyle(lineWidth: 1.5, dash: [7, 5]))
                }
            }
        }
        .frame(height: height)
        .background {
            if decorated { RoundedRectangle(cornerRadius: 20).fill(ReferenceStyle.card(scheme)) }
        }
        .clipShape(RoundedRectangle(cornerRadius: decorated ? 20 : 4))
        .shadow(color: decorated ? .black.opacity(scheme == .dark ? 0.20 : 0.07) : .clear, radius: 8, y: 4)
        .accessibilityLabel("실제 세션 데이터 그래프 · \(samples.count)개 수집")
    }
}
