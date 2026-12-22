import SwiftUI

struct EditPolaroidSheet: View {
    @Bindable var entry: PolaroidEntry
    @Environment(\.dismiss) private var dismiss
    @State private var paywallContext: PaywallContext? = nil

    // Presented from UIKit without the SwiftUI environment, so read the shared instance directly.
    private var premium: PremiumManager { PremiumManager.shared }

    private var colorPickerBinding: Binding<Color> {
        Binding(
            get: {
                if let hex = entry.packColorHex, let c = Color(hex: hex) { return c }
                if let preset = polaPackColors.first(where: { $0.name == entry.packName }) { return preset.color }
                return .white
            },
            set: { entry.packColorHex = $0.hexString }
        )
    }

    var body: some View {
        NavigationStack {
            Form {
                CaptionStyleSection(entry: entry, onLocked: { paywallContext = .feature(.captionStyle) })

                Section {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 12) {
                            swatch(name: nil, color: .white, locked: false)
                            ForEach(polaPackColors) { pack in
                                swatch(name: pack.name, color: pack.color, locked: pack.isLocked(for: premium))
                            }
                        }
                        .padding(.vertical, 6)
                        .padding(.horizontal, 4)
                    }
                    if premium.isPremium {
                        ColorPicker("Custom color", selection: colorPickerBinding, supportsOpacity: false)
                    } else {
                        Button { paywallContext = .feature(.frameColors) } label: {
                            HStack {
                                Text("Custom color")
                                    .foregroundStyle(.primary)
                                Spacer()
                                Image(systemName: "lock.fill")
                                    .foregroundStyle(.secondary)
                                    .font(.caption)
                            }
                        }
                    }
                } header: {
                    Text("Color")
                }

                Section {
                    if premium.isPremium {
                        Picker("Format", selection: $entry.frameFormatRaw) {
                            ForEach(FrameFormat.allCases) { format in
                                Text(LocalizedStringKey(format.displayName)).tag(format.rawValue)
                            }
                        }
                        .pickerStyle(.segmented)
                    } else {
                        Button { paywallContext = .feature(.frameFormats) } label: {
                            HStack {
                                Text(LocalizedStringKey(FrameFormat.classic.displayName))
                                    .foregroundStyle(.primary)
                                Spacer()
                                Text("Square, Wide and Mini sizes")
                                    .foregroundStyle(.secondary)
                                Image(systemName: "lock.fill")
                                    .foregroundStyle(.secondary)
                                    .font(.caption)
                            }
                        }
                    }
                } header: {
                    Text("Format")
                }

                Section {
                    ZStack(alignment: .topLeading) {
                        if entry.backText.isEmpty {
                            Text("Write something on the back...")
                                .foregroundStyle(.secondary)
                                .padding(.top, 8)
                                .padding(.leading, 4)
                                .allowsHitTesting(false)
                        }
                        TextEditor(text: $entry.backText)
                            .frame(minHeight: 90)
                            .scrollContentBackground(.hidden)
                    }
                } header: {
                    Text("Back of the print")
                }

                if entry.coordinate != nil {
                    Section {
                        Toggle("Show map on back", isOn: $entry.showMap)
                    } header: {
                        Text("Map")
                    } footer: {
                        Text("Disable to show your note instead of the map.")
                    }
                }
            }
            .navigationTitle("Edit Print")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .sheet(item: $paywallContext) { context in
            PaywallView(context: context, onClose: { paywallContext = nil })
                .environment(PremiumManager.shared)
        }
    }

    private func swatch(name: String?, color: Color, locked: Bool) -> some View {
        let isSelected = entry.packColorHex == nil && entry.packName == name
        return Button {
            if locked {
                paywallContext = .feature(.frameColors)
            } else {
                entry.packName = name
                entry.packColorHex = nil
            }
        } label: {
            ZStack {
                Circle()
                    .fill(color)
                    .frame(width: 34, height: 34)
                    .overlay(Circle().strokeBorder(.black.opacity(0.12), lineWidth: 1))
                if locked {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                        .shadow(radius: 2)
                }
            }
            .overlay(
                Circle()
                    .strokeBorder(isSelected ? Color.accentColor : .clear, lineWidth: 2)
                    .padding(-4)
            )
        }
        .buttonStyle(.plain)
    }
}

/// The caption, typed on a copy of the print's own strip, with the font, weight and size for this
/// print alone.
private struct CaptionStyleSection: View {
    @Bindable var entry: PolaroidEntry
    let onLocked: () -> Void
    @AppStorage("polaroidFont") private var libraryFontRaw = PolaroidFont.handwriting.rawValue
    @AppStorage("polaroidFontWeight") private var libraryWeightRaw = PolaroidFontWeight.regular.rawValue

    private var isPremium: Bool { PremiumManager.shared.isPremium }
    private var font: PolaroidFont { entry.captionStyle.font ?? PolaroidFont(rawValue: libraryFontRaw) ?? .handwriting }
    private var weight: PolaroidFontWeight {
        entry.captionStyle.weight ?? PolaroidFontWeight(rawValue: libraryWeightRaw) ?? .regular
    }

    private var frameColor: Color {
        if let hex = entry.packColorHex, let color = Color(hex: hex) { return color }
        return polaPackColors.first { $0.name == entry.packName }?.color ?? .white
    }

    private var weightBinding: Binding<PolaroidFontWeight> {
        Binding(get: { weight }, set: { entry.captionStyle.weight = $0 })
    }

    private var scaleBinding: Binding<Double> {
        Binding(get: { entry.captionScale }, set: { entry.captionScale = $0 })
    }

    var body: some View {
        Section {
            TextField("", text: $entry.caption,
                      prompt: Text("Short note...").foregroundStyle(.black.opacity(0.3)))
                .font(font.swiftUIFont(size: 13 * 1.7 * entry.captionScale, weight: weight))
                .foregroundStyle(.black.opacity(0.65))
                .tint(.black)
                .multilineTextAlignment(.center)
                .minimumScaleFactor(entry.captionStyle.minimumScaleFactor)
                .frame(minHeight: 48)
                .accessibilityLabel(Text("Caption"))
                .listRowBackground(frameColor)

            fontRow
            if isPremium {
                Picker("Font Weight", selection: weightBinding) {
                    ForEach(PolaroidFontWeight.allCases, id: \.self) { Text(verbatim: $0.displayName).tag($0) }
                }
                .pickerStyle(.segmented)
                // Handwriting is a single-weight typeface.
                .disabled(font == .handwriting)
                sizeRow
            }
        } header: {
            Text("Caption (front strip)")
        } footer: {
            if entry.captionStyle != CaptionStyle() {
                Button("Use Library Style") {
                    withAnimation(.snappy) { entry.captionStyle = CaptionStyle() }
                }
                .font(.footnote.weight(.semibold))
            } else if isPremium {
                Text("Font and size change this print only.")
            }
        }
    }

    private var fontRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(PolaroidFont.allCases, id: \.self) { option in
                    let isSelected = option == font
                    Button {
                        if isPremium { entry.captionStyle.font = option } else { onLocked() }
                    } label: {
                        VStack(spacing: 3) {
                            ZStack(alignment: .topTrailing) {
                                Text(verbatim: "Aa")
                                    .font(option.swiftUIFont(size: 22, weight: weight))
                                    .frame(width: 64, height: 40)
                                if !isPremium, !isSelected {
                                    Image(systemName: "lock.fill")
                                        .font(.system(size: 9))
                                        .foregroundStyle(.secondary)
                                        .padding(5)
                                }
                            }
                            .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10))
                            .overlay {
                                RoundedRectangle(cornerRadius: 10)
                                    .strokeBorder(isSelected ? Color.accentColor : .clear, lineWidth: 2)
                            }
                            Text(verbatim: option.displayName)
                                .font(.caption2)
                                .foregroundStyle(isSelected ? .primary : .secondary)
                                .lineLimit(1)
                        }
                        .frame(minWidth: 64)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
            .padding(.vertical, 4)
        }
    }

    private var sizeRow: some View {
        Slider(value: scaleBinding, in: Double(CaptionStyle.scaleRange.lowerBound)...Double(CaptionStyle.scaleRange.upperBound),
               step: 0.1) {
            Text("Caption Size")
        } minimumValueLabel: {
            Image(systemName: "textformat.size.smaller")
        } maximumValueLabel: {
            Image(systemName: "textformat.size.larger")
        }
    }
}
