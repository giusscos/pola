import SwiftUI

/// The caption style every print uses unless it has its own, with a print that shows the result.
struct CaptionSettingsView: View {
    @AppStorage("polaroidFont") private var fontRaw: String = PolaroidFont.handwriting.rawValue
    @AppStorage("polaroidFontWeight") private var weightRaw: String = PolaroidFontWeight.regular.rawValue

    private var font: PolaroidFont { PolaroidFont(rawValue: fontRaw) ?? .handwriting }
    private var weight: PolaroidFontWeight { PolaroidFontWeight(rawValue: weightRaw) ?? .regular }

    var body: some View {
        Form {
            Section {
                PolaroidPhotoCell(
                    image: UIImage(named: "filter_reference"),
                    caption: NSLocalizedString("A day to remember", comment: "Sample caption in Settings"),
                    timestamp: .now,
                    fontScale: 1.4
                )
                .aspectRatio(FrameFormat.classic.frameAspect, contentMode: .fit)
                .frame(maxWidth: 220)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .listRowBackground(Color.clear)
            }

            Section("Font") {
                ForEach(PolaroidFont.allCases, id: \.rawValue) { option in
                    Button { fontRaw = option.rawValue } label: {
                        HStack {
                            Text(verbatim: option.displayName)
                                .font(option.swiftUIFont(size: 18, weight: weight))
                                .foregroundStyle(Color(.label))
                            Spacer()
                            if option == font {
                                Image(systemName: "checkmark")
                                    .fontWeight(.semibold)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .accessibilityAddTraits(option == font ? .isSelected : [])
                }
            }

            Section {
                Picker("Font Weight", selection: $weightRaw) {
                    ForEach(PolaroidFontWeight.allCases, id: \.rawValue) { option in
                        Text(verbatim: option.displayName).tag(option.rawValue)
                    }
                }
                .pickerStyle(.segmented)
                .disabled(font == .handwriting)
            } header: {
                Text("Font Weight")
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    if font == .handwriting {
                        Text("Handwriting comes in one weight.")
                    }
                    Text("To change a single print, open it in the library and tap Edit.")
                }
            }
        }
        .navigationTitle("Caption Style")
        .navigationBarTitleDisplayMode(.inline)
    }
}

#Preview {
    NavigationStack { CaptionSettingsView() }
}
