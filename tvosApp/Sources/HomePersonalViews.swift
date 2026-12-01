import SwiftUI
import UIKit

struct ProgressRail: View {
    let items: [ContinueWatchingCard]
    var leadingInset: CGFloat = 48
    /// The first Home row takes focus when Home asks for it (Android lands
    /// on the first row; after the profile gateway focus fell to the sidebar).
    var claimsInitialFocus = false
    let onSelect: (ContinueWatchingCard) -> Void
    var onFocus: (ContinueWatchingCard) -> Void = { _ in }

    @FocusState private var focusedID: String?

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 26) {
                ForEach(items) { item in
                    ProgressButton(item: item, focusedID: $focusedID) { onSelect(item) }
                }
            }
            .padding(.leading, leadingInset)
            .padding(.trailing, 48)
            .padding(.vertical, 20)
        }
        .scrollClipDisabled()
        .focusSection()
        .onChange(of: focusedID) { _, id in
            if let id, let item = items.first(where: { $0.id == id }) { onFocus(item) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .nuvioFocusHomeContent)) { _ in
            if claimsInitialFocus { focusedID = items.first?.id }
        }
    }
}

private struct ProgressButton: View {
    let item: ContinueWatchingCard
    var focusedID: FocusState<String?>.Binding
    let action: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button(action: action) {
                ZStack(alignment: .bottomLeading) {
                    RemoteArtwork(
                        urlString: item.episodeThumbnail ?? item.summary.background ?? item.summary.poster,
                        systemPlaceholder: "play.rectangle.fill"
                    )
                    .frame(width: 370, height: 208)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    if !item.isUpcoming {
                        ProgressCardProgressBar(progress: item.progress)
                    }
                }
            }
            .buttonStyle(.card)
            .focused(focusedID, equals: item.id)
            ProgressCardText(item: item)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityHint("Opens details")
    }

    private var accessibilityLabel: String {
        var parts = [item.summary.name]
        if let season = item.season, let episode = item.episode {
            parts.append("Season \(season), episode \(episode)")
        }
        if !item.isUpcoming { parts.append("\(Int(item.progress * 100)) percent watched") }
        return parts.joined(separator: ", ")
    }
}

struct ProgressCardText: View {
    let item: ContinueWatchingCard

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(item.summary.name.tvSafe)
                .nuvioTextStyle(.cardTitle)
                .foregroundStyle(.white)
                .lineLimit(1)
            Text(metadata.tvSafe)
                .nuvioTextStyle(.metadata)
                .foregroundStyle(NuvioDesignTokens.Colors.secondaryText)
                .lineLimit(1)
        }
        .frame(width: 370, alignment: .leading)
    }

    private var metadata: String {
        if let season = item.season, let episode = item.episode {
            let code = "S\(season) E\(episode)"
            return item.episodeTitle.map { "\(code)  \($0)" } ?? code
        }
        return item.isUpcoming ? "Upcoming" : "Continue watching"
    }
}

struct ProgressCardProgressBar: View {
    let progress: Double

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(.black.opacity(0.52))
                Capsule()
                    .fill(Color.white.opacity(0.90))
                    .frame(width: proxy.size.width * progress)
            }
        }
        .frame(height: 7)
        .padding(12)
    }
}

struct FolderButton: View {
    let folder: TVCollectionFolder
    let count: Int?
    let action: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button(action: action) {
                RemoteArtwork(urlString: folder.coverImageUrl, systemPlaceholder: "folder.fill")
                    .frame(width: 250, height: folder.tileShape.lowercased() == "landscape" ? 150 : 250)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .buttonStyle(.card)
            if !folder.hideTitle {
                Text(folder.title.tvSafe)
                    .font(.headline)
                    .lineLimit(1)
                    .frame(width: 250, alignment: .leading)
            }
            if let count {
                Text("\(count) titles").font(.caption).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(folder.title.tvSafe)
        .accessibilityHint("Shows this collection")
    }
}

struct RemoteArtwork: View {
    let urlString: String?
    let systemPlaceholder: String
    @State private var loaded: UIImage?
    @Environment(\.nuvioTheme) private var theme

    var body: some View {
        ZStack {
            if let loaded {
                Image(uiImage: loaded)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    theme.panel
                    Image(systemName: systemPlaceholder)
                        .font(.system(size: 54))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .clipped()
        .accessibilityHidden(true)
        .task(id: urlString) { await loadIfNeeded() }
    }

    @MainActor
    private func loadIfNeeded() async {
        guard loaded == nil,
              let urlString, let url = URL(string: urlString) else { return }
        loaded = await ArtworkLoader.shared.image(for: url)
    }
}

struct ErrorPanel: View {
    let message: String
    let retry: () -> Void
    @FocusState private var retryFocused: Bool

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 54))
                .foregroundStyle(.orange)
            Text(message.tvSafe).font(.title3).multilineTextAlignment(.center)
            Button("Try Again", action: retry)
                .buttonStyle(.borderedProminent)
                .focused($retryFocused)
        }
        .frame(maxWidth: .infinity, minHeight: 320)
        .defaultFocus($retryFocused, true)
    }
}
