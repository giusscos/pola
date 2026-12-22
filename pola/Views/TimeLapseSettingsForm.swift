import SwiftUI

/// The time lapse options, shown from the camera's time lapse mode and from Settings.
struct TimeLapseSettingsForm: View {
    @AppStorage("timelapseInterval") private var interval: Double = 5
    @AppStorage("timelapseDuration") private var duration: Double = 60
    @AppStorage("timelapseSaveAsVideo") private var saveAsVideo: Bool = false

    private var totalPhotos: Int { max(1, Int(duration / interval)) }

    var body: some View {
        Form {
            Section {
                sliderRow("Take a photo every", value: $interval, in: 1...60, step: 1)
                sliderRow("Stop after", value: $duration, in: 10...3600, step: 10)
            } footer: {
                Text(verbatim: String(format: NSLocalizedString("Total frames: %d", comment: ""), totalPhotos))
            }
            Section("Output") {
                Toggle(isOn: $saveAsVideo) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Save as a video print")
                        Text(verbatim: saveAsVideo
                             ? NSLocalizedString("All frames combined into one video", comment: "")
                             : String(format: NSLocalizedString("%d separate photo prints", comment: ""), totalPhotos))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .navigationTitle("Time Lapse")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func sliderRow(_ title: LocalizedStringKey, value: Binding<Double>,
                           in range: ClosedRange<Double>, step: Double) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                Spacer()
                Text(verbatim: Self.durationText(value.wrappedValue))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .accessibilityHidden(true)
            Slider(value: value, in: range, step: step) { Text(title) }
                .accessibilityValue(Text(verbatim: Self.durationText(value.wrappedValue)))
        }
        .padding(.vertical, 4)
    }

    static func durationText(_ seconds: Double) -> String {
        Duration.seconds(Int(seconds)).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .narrow))
    }
}
