import SwiftUI

/// A single, silent entrance. The middle seven bars echo Lowkey's app icon.
struct WelcomeWaveform: View {
    var showsAppIcon = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false

    private static let left: [CGFloat] = [4, 5, 9, 7, 14, 24, 16, 10, 20, 32, 19, 10]
    private static let right: [CGFloat] = [12, 20, 34, 24, 14, 8, 18, 13, 8, 10, 5, 4]

    var body: some View {
        HStack(spacing: showsAppIcon ? 8 : 5) {
            bars(Self.left, opacity: 0.62)
            if showsAppIcon {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 76, height: 76)
            } else {
                bars([14, 28, 44, 60, 38, 24, 18], opacity: 1)
            }
            bars(Self.right, opacity: 0.62)
        }
        .foregroundStyle(Color.accentColor.gradient)
        .mask(LinearGradient(colors: [.clear, .black, .black, .clear],
                             startPoint: .leading, endPoint: .trailing))
        .accessibilityHidden(true)
        .onAppear { appeared = true }
    }

    private func bars(_ heights: [CGFloat], opacity: Double) -> some View {
        HStack(spacing: 4) {
            ForEach(heights.indices, id: \.self) { index in
                Capsule()
                    .frame(width: 4, height: heights[index])
                    .scaleEffect(y: appeared || reduceMotion ? 1 : 0.12)
                    .animation(reduceMotion ? nil : .smooth(duration: 0.36).delay(Double(index) * 0.015),
                               value: appeared)
            }
        }
        .opacity(opacity)
    }
}
