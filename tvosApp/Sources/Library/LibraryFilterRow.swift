import SwiftUI

/// One selectable choice in a filter row (tab, provider, filter, or sort).
struct LibraryFilterChoice: Equatable, Identifiable, Sendable {
    let id: String
    let label: String

    init(id: String, label: String) {
        self.id = id
        self.label = label
    }
}

/// A titled horizontal row of focusable capsule choices: type tabs, the
/// view-mode switcher, provider/watched filters, and the sort row. Native
/// focus only — each choice is a plain `Button` styled with the app's
/// `NuvioFocusButtonStyle`.
struct LibraryFilterRow: View {
    let title: String?
    let choices: [LibraryFilterChoice]
    @Binding var selection: String

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let title {
                Text(title.tvSafe)
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(NuvioDesignTokens.Colors.secondaryText)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 16) {
                    ForEach(choices) { choice in
                        LibraryFilterCapsule(
                            label: choice.label,
                            isSelected: choice.id == selection
                        ) {
                            selection = choice.id
                        }
                    }
                }
                .padding(.vertical, 10)
            }
            .scrollClipDisabled()
            .focusSection()
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title ?? "Filters")
    }
}

/// A single capsule choice: selected state uses the brand fill (Android's
/// `FocusBackground`), otherwise the elevated card fill.
struct LibraryFilterCapsule: View {
    let label: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            NuvioChipLabel(text: label, isSelected: isSelected)
        }
        .buttonStyle(NuvioPlainButtonStyle())
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }
}
