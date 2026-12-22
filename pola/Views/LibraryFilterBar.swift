import SwiftUI

/// One choice in the library's filter row.
struct LibraryFilterChip: Identifiable, Equatable {
    let id: String
    let title: String
    var icon: String? = nil
    /// The film's own color, so stocks can be told apart at a glance.
    var dot: Color? = nil
    let isOn: Bool
}

/// The row of filters under the library's search bar.
struct LibraryFilterBar: View {
    let chips: [LibraryFilterChip]
    let onTap: (String) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(chips) { chip in
                    Button { onTap(chip.id) } label: { label(for: chip) }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(chip.isOn ? .isSelected : [])
                }
            }
            .padding(.horizontal, 12)
            .animation(.snappy(duration: 0.2), value: chips)
        }
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        // Scroll views draw into the safe area, where a folded iPhone Duo keeps its clock and buttons.
        .mask(Rectangle())
        .sensoryFeedback(.selection, trigger: chips.filter(\.isOn).map(\.id))
    }

    private func label(for chip: LibraryFilterChip) -> some View {
        HStack(spacing: 6) {
            if let icon = chip.icon {
                Image(systemName: icon)
                    .font(.caption.weight(.semibold))
            }
            if let dot = chip.dot {
                Circle()
                    .fill(dot)
                    .frame(width: 8, height: 8)
            }
            Text(verbatim: chip.title)
                .font(.subheadline.weight(.medium))
                .lineLimit(1)
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 7)
        .foregroundStyle(chip.isOn ? Color(.systemBackground) : Color(.label))
        .background(chip.isOn ? Color(.label) : Color(.secondarySystemFill), in: Capsule())
        // The capsule is shorter than a comfortable touch target.
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }
}
