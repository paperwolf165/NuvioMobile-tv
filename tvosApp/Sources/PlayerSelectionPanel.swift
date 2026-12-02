import SwiftUI

struct PlayerSelectionPanel: View {
    let panel: PlayerControlStrip.Panel
    let route: PlayerRoute
    @ObservedObject var session: MPVPlaybackSession
    let selectedSourceURL: URL
    let onSelectSource: (PlayerSourceOption) -> Void
    let onSelectEpisode: (PlayerEpisodeOption) -> Void
    let onClose: () -> Void

    @Namespace private var panelScope
    @FocusState private var focusedRow: String?
    @State private var didFocusSelection = false
    @EnvironmentObject private var addonStore: AddonStore
    @StateObject private var styleStore = SubtitleStyleSettingsStore()
    @State private var sourceAddonFilter: String?
    @State private var externalSubtitleTracks: [SubtitleExternalTrack] = []
    @State private var isLoadingExternalSubtitles = false
    @State private var sourceSort: StreamSortOption = .original
    @State private var showsSubtitleAppearance = false
    @State private var showsTimingDialog = false
    @State private var timingState = SubtitleTimingDialogState()

    /// Android draws sources and episodes as full-height panels on the right
    /// edge (`StreamSourcesSidePanel`, `EpisodesSidePanel`) and the track
    /// pickers as bottom-start overlays (`AudioSelectionOverlay`,
    /// `SubtitleSelectionOverlay`), not as a centred modal card.
    var isSidePanel: Bool { panel == .sources || panel == .episodes }

    var body: some View {
        Group {
            if panel == .sources && !route.streamSources.isEmpty {
                sourceSidePanel
            } else if isSidePanel {
                VStack(alignment: .leading, spacing: NuvioDesignTokens.Spacing.lg) {
                    panelTitle
                    ScrollView {
                        LazyVStack(spacing: 12) { panelRows }
                            .padding(.vertical, 8)
                            .focusScope(panelScope)
                    }
                    .scrollClipDisabled()
                }
                .padding(NuvioDesignTokens.Components.sidePanelContentPadding)
                .frame(width: NuvioDesignTokens.Sizes.Player.sidePanelWidth)
                .frame(maxHeight: .infinity, alignment: .top)
                .background(
                    NuvioDesignTokens.Colors.elevated,
                    in: UnevenRoundedRectangle(
                        topLeadingRadius: NuvioDesignTokens.Shapes.sidePanelRadius,
                        bottomLeadingRadius: NuvioDesignTokens.Shapes.sidePanelRadius,
                        style: .continuous
                    )
                )
            } else if showsSubtitleAppearance {
                SubtitleStylePanel(
                    style: styleStore.options,
                    onChange: { updated in
                        styleStore.update(to: updated)
                        session.applySubtitleStyle(updated)
                    },
                    onClose: { showsSubtitleAppearance = false }
                )
                .frame(maxHeight: .infinity, alignment: .bottom)
            } else {
                VStack(alignment: .leading, spacing: NuvioDesignTokens.Spacing.md) {
                    Spacer(minLength: 0)
                    panelTitle
                    ViewThatFits(in: .vertical) {
                        overlayRows
                        ScrollView { overlayRows }
                            .scrollClipDisabled()
                    }
                }
                .frame(width: 880, alignment: .leading)
                .frame(maxHeight: .infinity, alignment: .bottom)
            }
        }
        .focusSection()
        .onExitCommand {
            if showsSubtitleAppearance {
                showsSubtitleAppearance = false
            } else {
                onClose()
            }
        }
        .sheet(isPresented: $showsTimingDialog) {
            SubtitleTimingDialog(
                state: timingState,
                onAdjustDelay: { delta in
                    session.setSubtitleDelay(
                        milliseconds: session.subtitleDelayMilliseconds + delta
                    )
                    timingState.adjustDelay(byMilliseconds: delta)
                },
                onResetDelay: {
                    session.setSubtitleDelay(milliseconds: 0)
                    timingState.resetDelay()
                },
                onClose: { showsTimingDialog = false }
            )
            .frame(maxWidth: 620)
            .padding(40)
        }
    }

    private func dismiss() { onClose() }

    private var panelTitle: some View {
        Text(panel.title)
            .font(.system(size: 44, weight: .semibold))
            .foregroundStyle(.white)
            .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder
    private var overlayRows: some View {
        if panel == .subtitles {
            subtitleRows
        } else {
            VStack(spacing: 12) { panelRows }
                .focusScope(panelScope)
        }
    }

    @ViewBuilder
    private var panelRows: some View {
        switch panel {
        case .subtitles:
            EmptyView()
        case .audio:
            ForEach(session.audioTracks) { track in
                row(
                    track.displayName,
                    subtitle: track.language?.uppercased(),
                    symbol: "waveform",
                    selected: track.isSelected
                ) {
                    session.selectAudio(id: track.id)
                    dismiss()
                }
            }
        case .sources:
            ForEach(route.availableSources) { source in
                let title = sourceQualityTitle(source)
                row(
                    title,
                    subtitle: source.name,
                    symbol: source.compatibilityIssue == nil ? "play.rectangle.fill" : "exclamationmark.triangle.fill",
                    selected: source.url == selectedSourceURL,
                    enabled: source.compatibilityIssue == nil
                ) {
                    onSelectSource(source)
                    dismiss()
                }
            }
        case .speed:
            ForEach(PlayerControlStrip.playbackSpeeds, id: \.self) { speed in
                row(
                    PlayerControlStrip.speedTitle(speed),
                    symbol: "gauge.with.dots.needle.67percent",
                    selected: abs(session.speed - speed) < 0.001
                ) {
                    session.setSpeed(speed)
                    dismiss()
                }
            }
        case .episodes:
            // Regular seasons in order, specials (season 0) after them.
            ForEach(route.episodes.sorted { lhs, rhs in
                let l = (lhs.seasonNumber ?? 0) == 0 ? Int.max : (lhs.seasonNumber ?? 0)
                let r = (rhs.seasonNumber ?? 0) == 0 ? Int.max : (rhs.seasonNumber ?? 0)
                return l != r ? l < r : (lhs.episodeNumber ?? 0) < (rhs.episodeNumber ?? 0)
            }) { episode in
                row(
                    episodeTitle(episode),
                    symbol: "rectangle.stack.fill",
                    selected: episode.id == route.videoID
                ) {
                    onSelectEpisode(episode)
                    dismiss()
                }
            }
        }
    }

    /// Android "Show Only Preferred Languages": hide subtitle tracks whose
    /// language is not the preferred or secondary subtitle language.
    /// Untagged tracks stay visible so nothing becomes unreachable.
    /// Android lists the preferred (then secondary) language first.
    static func preferredFirst<T, L>(_ tracks: [T], language: KeyPath<T, L>) -> [T] {
        let order = [MPVPlayerController.storedSetting("playback.preferredSubtitleLanguage") ?? "en",
                     MPVPlayerController.storedSetting("playback.secondarySubtitleLanguage")]
            .compactMap { $0 }.compactMap(MPVPlayerController.resolvedLanguage)
            .map { Set(MPVPlayerController.languageCodes($0)) }
        func rank(_ track: T) -> Int {
            let raw = (track[keyPath: language] as? String) ?? ((track[keyPath: language] as? String?) ?? nil)
            guard let code = raw?.lowercased() else { return order.count }
            return order.firstIndex { $0.contains(code) || $0.contains(String(code.prefix(2))) } ?? order.count
        }
        return tracks.enumerated().sorted { lhs, rhs in
            let l = rank(lhs.element), r = rank(rhs.element)
            return l != r ? l < r : lhs.offset < rhs.offset
        }.map(\.element)
    }

    static func isAllowed(language: String?) -> Bool {
        guard UserDefaults.standard.string(forKey: "nuvio.tv.settings.v2.playback.showOnlyPreferredSubtitleLanguages") == "t:1" else {
            return true
        }
        let preferred = MPVPlayerController.storedSetting("playback.preferredSubtitleLanguage") ?? "en"
        let secondary = MPVPlayerController.storedSetting("playback.secondarySubtitleLanguage")
        let allowed = Set([preferred, secondary].compactMap { $0 }
            .compactMap(MPVPlayerController.resolvedLanguage)
            .flatMap(MPVPlayerController.languageCodes))
        guard !allowed.isEmpty else { return true }
        guard let raw = language?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !raw.isEmpty,
              raw != "und", raw != "unknown" else { return true }
        let codes = Set(MPVPlayerController.languageCodes(raw) + [raw])
        if !codes.isDisjoint(with: allowed) { return true }
        // Names like "English" or "English (SDH)".
        return allowed.contains { code in
            let name = Locale(identifier: "en").localizedString(forLanguageCode: code)?.lowercased() ?? code
            return raw.hasPrefix(name)
        }
    }

    private var subtitleRows: some View {
            VStack(spacing: 12) {
                row(
                    "Off",
                    subtitle: "Disable subtitles",
                    symbol: "captions.bubble",
                    selected: session.subtitleTracks.allSatisfy { !$0.isSelected }
                ) {
                    session.selectSubtitle(id: nil)
                    dismiss()
                }

                if !session.subtitleTracks.isEmpty {
                    sectionHeader("Built-in Tracks")
                    ForEach(Self.preferredFirst(session.subtitleTracks.filter { Self.isAllowed(language: $0.language) || $0.isSelected }, language: \.language)) { track in
                        row(
                            track.displayName,
                            subtitle: track.language?.uppercased(),
                            symbol: "captions.bubble.fill",
                            selected: track.isSelected
                        ) {
                            session.selectSubtitle(id: track.id)
                            dismiss()
                        }
                    }
                }

                if !externalSubtitleTracks.isEmpty {
                    sectionHeader("Addon Subtitles")
                    ForEach(Self.preferredFirst(externalSubtitleTracks.filter { Self.isAllowed(language: $0.language) }, language: \.language)) { track in
                        row(
                            track.language.capitalized,
                            subtitle: track.addonName,
                            symbol: "arrow.down.circle",
                            selected: track.isSelected
                        ) {
                            session.addExternalSubtitle(
                                url: track.url,
                                title: track.externalID,
                                language: track.language
                            )
                            dismiss()
                        }
                    }
                }

                Divider().overlay(Color.white.opacity(0.12)).padding(.vertical, 8)

                HStack(spacing: 16) {
                    Button {
                        showsSubtitleAppearance = true
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "textformat")
                            Text("Appearance")
                        }
                        .font(.headline)
                        .padding(.horizontal, 20)
                        .frame(maxWidth: .infinity, minHeight: 64)
                    }
                    .buttonStyle(PlayerSelectionRowStyle())

                    Button {
                        timingState = SubtitleTimingDialogState(
                            delayMilliseconds: session.subtitleDelayMilliseconds
                        )
                        showsTimingDialog = true
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "timer")
                            Text("Sync / Delay")
                        }
                        .font(.headline)
                        .padding(.horizontal, 20)
                        .frame(maxWidth: .infinity, minHeight: 64)
                    }
                    .buttonStyle(PlayerSelectionRowStyle())
                }
            }
            .focusScope(panelScope)
        .task(id: route.videoID) {
            guard externalSubtitleTracks.isEmpty, !isLoadingExternalSubtitles else { return }
            isLoadingExternalSubtitles = true
            let repository = AddonSubtitleRepository()
            let playingStream = route.streamSources.first {
                $0.stream.url == selectedSourceURL.absoluteString
            }?.stream ?? route.streamSources.first?.stream
            let tracks = await repository.externalTracks(
                type: route.summary.type,
                id: route.summary.id,
                videoID: route.videoID,
                addons: addonStore.enabledAddons,
                filename: playingStream?.filename,
                videoSize: playingStream?.videoSize
            )
            externalSubtitleTracks = tracks
            isLoadingExternalSubtitles = false
        }
    }

    private func sectionHeader(_ title: String) -> some View {
        HStack {
            Text(title)
                .font(.caption.weight(.bold))
                .foregroundStyle(Color.secondary)
                .textCase(.uppercase)
                .tracking(1.5)
            Spacer()
        }
        .padding(.top, 12)
        .padding(.horizontal, 8)
    }

    /// The parity source side panel (Android `StreamSourcesSidePanel.kt`):
    /// addon chips, sorting, quality/size badges, and compatibility dimming,
    /// fed by the unflattened stream sources carried on the route.
    private var sourceSidePanel: some View {
        StreamSidePanelView(
            snapshot: StreamPanelPresentation.snapshot(for: StreamPanelInput(
                sources: route.streamSources,
                selectedAddon: sourceAddonFilter,
                sortOption: sourceSort,
                playing: StreamPlayingReference(
                    url: selectedSourceURL.absoluteString,
                    addonName: nil,
                    streamName: nil
                )
            )),
            contentInfo: route.title,
            onClose: { dismiss() },
            onReload: {},
            onSelectAddon: { sourceAddonFilter = $0 },
            onSelectSort: { sourceSort = $0 },
            onSelectStream: { row in
                guard let option = PlayerSourceOption(row.source) else { return }
                onSelectSource(option)
                dismiss()
            }
        )
    }

    private func row(
        _ title: String,
        subtitle: String? = nil,
        symbol: String,
        selected: Bool,
        enabled: Bool = true,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 18) {
                Image(systemName: symbol)
                    .font(.system(size: 24))
                    .frame(width: 36)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title.tvSafe)
                        .font(.headline.weight(.semibold))
                        .lineLimit(1)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle.tvSafe)
                            .font(.caption)
                            .foregroundStyle(Color.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer()
                if selected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 22))
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: 72, alignment: .leading)
        }
        .buttonStyle(PlayerSelectionRowStyle())
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.55)
        .focused($focusedRow, equals: rowID(title, subtitle))
        // Android focuses the current track / episode when a picker opens.
        // `defaultFocus` is ignored when the panel is inserted while the
        // control row still holds focus, so focus is moved explicitly.
        .onAppear {
            guard selected, !didFocusSelection else { return }
            didFocusSelection = true
            let id = rowID(title, subtitle)
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(80))
                focusedRow = id
            }
        }
    }

    private func rowID(_ title: String, _ subtitle: String?) -> String {
        title + "\u{1F}" + (subtitle ?? "")
    }

    private func sourceQualityTitle(_ source: PlayerSourceOption) -> String {
        var parts: [String] = []
        if let summary = source.displaySummary?.trimmedNonEmpty {
            parts.append(summary)
        }
        parts.append(source.addonName)
        if let issue = source.compatibilityIssue {
            parts.append("(\(issue))")
        }
        return parts.joined(separator: "  ·  ")
    }

    private func sourceTitle(_ source: PlayerSourceOption) -> String {
        sourceQualityTitle(source)
    }

    private func episodeTitle(_ episode: PlayerEpisodeOption) -> String {
        guard let season = episode.seasonNumber, let number = episode.episodeNumber else {
            return episode.title
        }
        return "S\(season) E\(number) · \(episode.title)"
    }
}

private struct PlayerSelectionRowStyle: ButtonStyle {
    @Environment(\.isFocused) private var isFocused

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(isFocused ? Color.black : Color.white)
            .background(
                isFocused ? Color.white : Color.white.opacity(0.08),
                in: RoundedRectangle(cornerRadius: 18, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(isFocused ? Color.clear : Color.white.opacity(0.16), lineWidth: 1)
            }
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

extension PlayerControlStrip.Panel {
    var title: String {
        switch self {
        case .subtitles: return "Subtitles"
        case .audio: return "Audio Track"
        case .sources: return "Sources"
        case .episodes: return "Episodes"
        case .speed: return "Playback Speed"
        }
    }
}
