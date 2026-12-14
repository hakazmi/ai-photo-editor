import SwiftUI

/// Loading placeholder: a glass-tinted shape with a soft highlight sweeping across (static with Reduce Motion).
struct ShimmerPlaceholder: View {
    var cornerRadius: CGFloat = LumoRadius.filterThumb

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var phase: CGFloat = -1

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(LumoColor.glassFill)
            .overlay {
                GeometryReader { geo in
                    LinearGradient(colors: [.clear, LumoColor.shimmerHighlight, .clear], startPoint: .leading, endPoint: .trailing)
                        .frame(width: geo.size.width * 0.8)
                        .offset(x: phase * geo.size.width * 1.4)
                }
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .opacity(reduceMotion ? 0 : 1)
            }
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.linear(duration: 1.2).repeatForever(autoreverses: false)) { phase = 1 }
            }
            .accessibilityHidden(true)
    }
}

#if DEBUG
#Preview("Shimmer") {
    HStack(spacing: 10) {
        ForEach(0..<4, id: \.self) { _ in ShimmerPlaceholder().frame(width: 72, height: 88) }
    }
    .padding()
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(LumoColor.background)
}
#endif
