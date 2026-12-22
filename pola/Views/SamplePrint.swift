import SwiftUI

/// An example print for the paywall and onboarding. Unlike `PolaroidPhotoCell` it ignores the
/// person's own settings, and never carries the logo.
struct SamplePrint: View {
    var image: UIImage?
    var caption: String
    var width: CGFloat
    var aspect: CGFloat = 3.0 / 4.0
    var paper: Color = .white
    var ink: Color = .black.opacity(0.65)
    var font: PolaroidFont = .handwriting
    var dateStamp: String?
    /// 0 is fresh out of the camera, 1 is fully developed.
    var development: Double = 1

    /// How wide a classic print is at a given height.
    static func width(forHeight height: CGFloat) -> CGFloat { height / (0.26 + 0.9 / 0.75) }

    var body: some View {
        let margin = width * 0.05
        let photoWidth = width - margin * 2
        VStack(spacing: 0) {
            Color(white: 0.13)
                .overlay {
                    if let image {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                            .saturation(development)
                            .blur(radius: (1 - development) * 6)
                            .opacity(development)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if let dateStamp {
                        Text(verbatim: dateStamp)
                            .font(.system(size: width * 0.09, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Color(red: 1.0, green: 0.55, blue: 0.15))
                            .shadow(color: .orange.opacity(0.7), radius: 3)
                            .padding(width * 0.05)
                    }
                }
                .frame(width: photoWidth, height: photoWidth / aspect)
                .clipped(antialiased: true)
                .padding(.top, margin)

            Text(verbatim: caption)
                .font(font.swiftUIFont(size: width * 0.105))
                .foregroundStyle(ink)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .padding(.horizontal, margin)
                .frame(height: width * 0.21)
        }
        .frame(width: width)
        .background(paper)
    }
}
