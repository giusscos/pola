import SwiftUI

/// The zoom stops with a pill marking the current zoom. The pill slides under the finger while
/// dragging, and follows pinches and taps on its own.
struct ZoomSelectorView: View {
    let options: [ZoomOption]
    let factor: CGFloat
    /// Jumps to a stop.
    let onSelect: (ZoomOption) -> Void
    /// Sets any zoom in between, many times a second.
    let onDrag: (CGFloat) -> Void

    private struct Drag: Equatable {
        let origin: CGFloat
        var position: CGFloat
    }

    /// Where the finger is on the `ZoomScale`; resets itself if the drag is cancelled. The pill is drawn
    /// from this rather than `factor`, which only comes back once the camera has applied it.
    @GestureState private var drag: Drag?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let chipWidth: CGFloat = 46
    private static let chipHeight: CGFloat = 28
    /// How close to a stop, in chips, a drag has to end to settle on it.
    private static let snapDistance: CGFloat = 0.12
    private static let maximumDisplayZoom: CGFloat = 10

    private var scale: ZoomScale { ZoomScale(stops: options.map(\.factor)) }
    private var lastPosition: CGFloat { CGFloat(max(options.count - 1, 0)) }
    private var displayMultiplier: CGFloat { max(options.first?.displayMultiplier ?? 1, 0.01) }

    private var shownFactor: CGFloat {
        guard let drag else { return factor }
        return min(scale.factor(at: drag.position), Self.maximumDisplayZoom / displayMultiplier)
    }

    private var shownPosition: CGFloat { drag?.position ?? scale.position(of: factor) }
    private var pillPosition: CGFloat { min(max(shownPosition, 0), lastPosition) }

    /// The largest stop at or below the current zoom.
    private var selectedOption: ZoomOption? {
        options.last { $0.factor <= shownFactor + 0.01 } ?? options.first
    }

    /// Points the track gives way by when it's dragged past either end.
    private func stretch(past distance: CGFloat) -> CGFloat {
        guard drag != nil, distance > 0, !reduceMotion else { return 0 }
        return 16 * (1 - exp(-distance))
    }

    private var pillAnimation: Animation? {
        if reduceMotion { return nil }
        return drag == nil ? .spring(duration: 0.4, bounce: 0.3) : .interactiveSpring(duration: 0.12)
    }

    var body: some View {
        let leading = stretch(past: -shownPosition)
        let trailing = stretch(past: shownPosition - lastPosition)
        HStack(spacing: 0) {
            ForEach(Array(options.enumerated()), id: \.element.id) { index, option in
                chip(option, distance: abs(pillPosition - CGFloat(index)))
            }
        }
        .background(alignment: .leading) { pill(stretchedBy: leading + trailing).offset(x: -leading) }
        .overlay(alignment: .leading) { pillLabel.offset(x: (trailing - leading) / 2) }
        .padding(2)
        .background {
            Capsule()
                .fill(.black.opacity(0.45))
                .padding(.leading, -leading)
                .padding(.trailing, -trailing)
        }
        .scaleEffect(drag != nil && !reduceMotion ? 1.08 : 1)
        .animation(pillAnimation, value: shownPosition)
        .animation(reduceMotion ? nil : .spring(duration: 0.3, bounce: 0.35), value: drag != nil)
        .contentShape(Rectangle().inset(by: -8))
        .highPriorityGesture(dragGesture)
        .sensoryFeedback(.selection, trigger: selectedOption?.factor)
    }

    private func pill(stretchedBy stretch: CGFloat) -> some View {
        Capsule()
            .fill(Color.yellow)
            .frame(width: Self.chipWidth - 4 + stretch, height: Self.chipHeight)
            .shadow(color: .black.opacity(drag == nil ? 0 : 0.35), radius: 5, y: 2)
            .offset(x: 2 + pillPosition * Self.chipWidth)
    }

    private var pillLabel: some View {
        Text(verbatim: label(for: shownFactor))
            .monospacedDigit()
            .font(.system(size: 12, weight: .bold))
            .foregroundStyle(.black)
            // The number changes many times a second; crossfading would ghost.
            .contentTransition(.identity)
            .fixedSize()
            .frame(width: Self.chipWidth)
            .offset(x: pillPosition * Self.chipWidth)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    /// `distance` is how far the pill is, in chips; the stop's own label makes way as it arrives.
    private func chip(_ option: ZoomOption, distance: CGFloat) -> some View {
        let isSelected = selectedOption == option
        let shownLabel = isSelected ? label(for: shownFactor) : option.name
        return Button {
            onSelect(option)
        } label: {
            Text(verbatim: option.name)
                .monospacedDigit()
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white)
                .opacity(min(max((distance - 0.6) / 0.3, 0), 1))
                .fixedSize()
                // Equal widths, so a drag covers the same distance between any two stops.
                .frame(width: Self.chipWidth, height: Self.chipHeight)
                // 44 pt to tap without changing how the chip looks.
                .padding(.vertical, 8)
                .contentShape(Rectangle())
                .padding(.vertical, -8)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: String(
            format: NSLocalizedString("Zoom %@ times", comment: "Zoom chip, e.g. Zoom 0.5 times"),
            shownLabel.replacingOccurrences(of: "x", with: "")
        )))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityShowsLargeContentViewer { Text(verbatim: shownLabel) }
    }

    private func label(for factor: CGFloat) -> String {
        if let stop = options.first(where: { abs($0.factor - factor) * displayMultiplier < 0.05 }) { return stop.name }
        return String(format: "%.1fx", factor * displayMultiplier)
    }

    /// Slides through every zoom level between the stops, and past the last one up to the camera's limit.
    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 6)
            .updating($drag) { value, drag, _ in
                let travel = value.translation.width / Self.chipWidth
                // Leaves out the distance it took to recognise the drag, so the zoom doesn't jump.
                let origin = drag?.origin ?? scale.position(of: factor) - travel
                drag = Drag(origin: origin, position: origin + travel)
                onDrag(scale.factor(at: origin + travel))
            }
            .onEnded { _ in
                let position = scale.position(of: factor)
                let nearest = Int(position.rounded())
                guard options.indices.contains(nearest), abs(position - CGFloat(nearest)) < Self.snapDistance else { return }
                onSelect(options[nearest])
            }
    }
}

#Preview {
    @Previewable @State var factor: CGFloat = 2
    ZoomSelectorView(options: [ZoomOption(factor: 1, displayMultiplier: 0.5, name: "0.5x"),
                               ZoomOption(factor: 2, displayMultiplier: 0.5, name: "1x"),
                               ZoomOption(factor: 6, displayMultiplier: 0.5, name: "3x")],
                     factor: factor, onSelect: { factor = $0.factor }, onDrag: { factor = min(max($0, 1), 20) })
        .padding(60)
        .background(.gray)
}
