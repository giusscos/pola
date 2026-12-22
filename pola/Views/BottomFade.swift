import SwiftUI

extension View {
    /// Fades scrolling content into `color` above buttons pinned to the bottom, instead of cutting it off.
    func bottomFade(_ color: Color, height: CGFloat = 40) -> some View {
        frame(maxWidth: .infinity)
            .padding(.top, height)
            .background {
                VStack(spacing: 0) {
                    // The clear end is the same color: fading from `.clear` would pass through gray.
                    LinearGradient(colors: [color.opacity(0), color], startPoint: .top, endPoint: .bottom)
                        .frame(height: height)
                    color
                }
                .ignoresSafeArea()
                .allowsHitTesting(false)
            }
    }
}
