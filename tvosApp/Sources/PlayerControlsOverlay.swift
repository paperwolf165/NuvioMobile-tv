import SwiftUI

/// Android `PlayerControlsOverlay` (PlayerScreen.kt): top and bottom scrims,
/// the wall clock with "Ends at" in the top-end corner, and one bottom block
/// holding the title, the progress bar, and a single row of uniform circular
/// controls with the time readout at the end.
struct PlayerControlsOverlay: View {
    enum Control: Hashable {
        case timeline, playPause, next, subtitles, audio, sources, episodes, speed, aspect, info, more
    }

    let route: PlayerRoute
    @ObservedObject var session: MPVPlaybackSession
    let selectedSourceURL: URL
    let activeSkipInterval: SkipInterval?
    var initialFocus: Control = .playPause
    var showsClock = true
    let onInteraction: () -> Void
    let onModalPresentationChanged: (Bool) -> Void
    let onSkip: (SkipInterval) -> Void
    let onSelectSource: (PlayerSourceOption) -> Void
    let onSelectEpisode: (PlayerEpisodeOption) -> Void
    var onToggleStreamInfo: () -> Void = {}
    var onHide: () -> Void = {}

    @State private var scrubPosition = 0.0
    @State private var showsMore = false
    @State private var presentedPanel: PlayerControlStrip.Panel?
    @FocusState private var focus: Control?

    var body: some View {
        ZStack {
            scrims
            if showsClock {
                PlayerClockReadout(position: scrubPosition, duration: session.duration, speed: session.speed)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .padding(.trailing, 56)
                    .padding(.top, 48)
            }
            if session.isLoading {
                ProgressView()
                    .controlSize(.large)
                    .tint(.white)
                    .accessibilityLabel("Buffering")
            }
            if let panel = presentedPanel {
                panelLayer(panel)
            } else {
                bottomBlock
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    .padding(.horizontal, PlayerControlMetrics.horizontalPadding)
                    .padding(.vertical, PlayerControlMetrics.verticalPadding)
                    .transition(.opacity)
            }
        }
        .ignoresSafeArea()
        .defaultFocus($focus, initialFocus)
        .onAppear {
            scrubPosition = session.position
            focus = initialFocus
        }
        .task {
            // Android focuses play/pause once the controls finish fading in.
            try? await Task.sleep(for: .milliseconds(60))
            if focus == nil { focus = initialFocus }
        }
        .onChange(of: session.position) { _, position in
            scrubPosition = position
        }
        .onChange(of: focus) { _, _ in onInteraction() }
        .onChange(of: presentedPanel) { _, panel in
            onModalPresentationChanged(panel != nil)
            onInteraction()
        }
        .onAppear(perform: openAuditPanelIfRequested)
    }

    /// Android `PlayerOverlayScaffold`: a 0.34 black tint over the video,
    /// the track pickers at the bottom start, side panels on the right edge.
    /// The control row is removed while a panel is up so focus stays inside
    /// it; closing returns focus to the button that opened it.
    private func panelLayer(_ panel: PlayerControlStrip.Panel) -> some View {
        let view = PlayerSelectionPanel(
            panel: panel,
            route: route,
            session: session,
            selectedSourceURL: selectedSourceURL,
            onSelectSource: onSelectSource,
            onSelectEpisode: onSelectEpisode,
            onClose: { closePanel(panel) }
        )
        return ZStack {
            Color.black.opacity(0.34)
                .ignoresSafeArea()
                .allowsHitTesting(false)
            if view.isSidePanel {
                view
                    .padding(.vertical, 24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
            } else {
                LinearGradient(colors: [.black.opacity(0.75), .clear], startPoint: .leading, endPoint: .trailing)
                    .frame(width: 1200)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                view
                    .padding(.leading, 88)
                    .padding(.top, 140)
                    .padding(.bottom, 128)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            }
        }
        .transition(.opacity)
    }

    private func closePanel(_ panel: PlayerControlStrip.Panel) {
        withAnimation(.easeOut(duration: 0.2)) { presentedPanel = nil }
        let control: Control
        switch panel {
        case .subtitles: control = .subtitles
        case .audio: control = .audio
        case .sources: control = .sources
        case .episodes: control = .episodes
        case .speed: control = .speed
        }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(50))
            focus = control
        }
    }

    private var scrims: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [.black.opacity(0.7), .clear], startPoint: .top, endPoint: .bottom)
                .frame(height: 300)
            Spacer(minLength: 0)
            LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .top, endPoint: .bottom)
                .frame(height: 520)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    private var bottomBlock: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Android hides the title block while the skip button is up so
            // the button takes its place above the progress bar.
            titleBlock
                .opacity(activeSkipInterval == nil ? 1 : 0)
                .animation(.easeInOut(duration: 0.2), value: activeSkipInterval == nil)
            PlaybackTimelineScrubber(
                position: scrubPosition,
                duration: max(session.duration, 0),
                isFocused: focus == .timeline,
                onSeek: { position in
                    scrubPosition = position
                    session.seek(to: position)
                },
                onInteraction: onInteraction,
                onUp: {
                    // Android: up from the bar hides the controls unless the
                    // skip button is there to take focus.
                    if activeSkipInterval == nil { onHide() }
                },
                onSelect: {
                    session.toggle()
                    onInteraction()
                }
            )
            .focused($focus, equals: .timeline)
            .frame(height: 24)
            .padding(.top, 24)
            HStack(alignment: .center, spacing: PlayerControlMetrics.spacing) {
                buttonRow
                Spacer(minLength: 24)
                Text("\(PlayerTimeFormatter.string(scrubPosition)) / \(PlayerTimeFormatter.string(session.duration))")
                    .font(.system(size: 28, weight: .medium).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.9))
                    .lineLimit(1)
                    .fixedSize()
            }
            .padding(.top, 32)
            .focusSection()
            .onMoveCommand { direction in
                // Android `onDownKey`: down from the row hides the controls.
                if direction == .down { onHide() }
            }
        }
    }

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(route.title.tvSafe)
                .font(.system(size: 52, weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
            if let episode = episodeLabel {
                Text(episode.tvSafe)
                    .font(.system(size: 32, weight: .medium))
                    .foregroundStyle(.white.opacity(0.9))
                    .lineLimit(1)
            }
            Text(sourceLabel.tvSafe)
                .font(.system(size: 24, weight: .regular))
                .foregroundStyle(.white.opacity(0.68))
                .lineLimit(1)
                .padding(.top, 4)
        }
    }

    @ViewBuilder
    private var buttonRow: some View {
        control(.playPause,
                symbol: session.isPaused ? "play.fill" : "pause.fill",
                label: session.isPaused ? "Play" : "Pause") {
            session.toggle()
        }
        if let next = nextEpisode {
            control(.next, symbol: "forward.end.fill", label: "Next Episode") {
                onSelectEpisode(next)
            }
        }
        control(.subtitles, symbol: "captions.bubble.fill", label: "Subtitles") {
            withAnimation(.easeOut(duration: 0.2)) { presentedPanel = .subtitles }
        }
        if !session.audioTracks.isEmpty {
            control(.audio, symbol: "speaker.wave.2.fill", label: "Audio") {
                withAnimation(.easeOut(duration: 0.2)) { presentedPanel = .audio }
            }
        }
        control(.sources, symbol: "arrow.left.arrow.right", label: "Sources") {
            withAnimation(.easeOut(duration: 0.2)) { presentedPanel = .sources }
        }
        if route.seasonNumber != nil, route.episodes.count > 1 {
            control(.episodes, symbol: "list.bullet", label: "Episodes") {
                withAnimation(.easeOut(duration: 0.2)) { presentedPanel = .episodes }
            }
        }
        if showsMore {
            control(.speed, symbol: "gauge.with.dots.needle.67percent",
                    label: "Playback Speed: \(PlayerControlStrip.speedTitle(session.speed))") {
                withAnimation(.easeOut(duration: 0.2)) { presentedPanel = .speed }
            }
            control(.aspect, symbol: "aspectratio.fill", label: "Aspect Ratio: \(session.resizeMode.title)") {
                session.setResizeMode(session.resizeMode.next)
            }
            control(.info, symbol: "info.circle.fill", label: "Stream Info") {
                onToggleStreamInfo()
            }
        }
        control(.more, symbol: showsMore ? "chevron.left" : "chevron.right",
                label: showsMore ? "Fewer Actions" : "More Actions") {
            withAnimation(.easeOut(duration: 0.15)) { showsMore.toggle() }
        }
    }

    private func control(
        _ control: Control,
        symbol: String,
        label: String,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            action()
            onInteraction()
        } label: {
            Image(systemName: symbol)
                .font(.system(size: PlayerControlMetrics.glyph, weight: .semibold))
                .symbolRenderingMode(.monochrome)
        }
        .buttonStyle(PlayerControlButtonStyle())
        .focused($focus, equals: control)
        .accessibilityLabel(label)
    }

    private var nextEpisode: PlayerEpisodeOption? {
        guard let season = route.seasonNumber, let episode = route.episodeNumber else { return nil }
        return route.episodes
            .filter { ($0.seasonNumber ?? 0) > 0 }
            .sorted { (($0.seasonNumber ?? 0), ($0.episodeNumber ?? 0)) < (($1.seasonNumber ?? 0), ($1.episodeNumber ?? 0)) }
            .first { (($0.seasonNumber ?? 0), ($0.episodeNumber ?? 0)) > (season, episode) }
    }

    private var sourceLabel: String {
        let source = session.activeSourceName.isEmpty ? route.sourceName : session.activeSourceName
        guard let option = route.availableSources.first(where: { $0.url == selectedSourceURL }) else {
            return source
        }
        var label = source
        if let summary = option.displaySummary?.trimmedNonEmpty { label += "  ·  \(summary)" }
        label += "  ·  \(option.addonName)"
        return label
    }

    /// Android "S1 E4 • Episode title".
    private var episodeLabel: String? {
        guard let season = route.seasonNumber, let episode = route.episodeNumber else {
            return route.episodeTitle
        }
        let code = "S\(season) E\(episode)"
        guard let title = route.episodeTitle?.trimmedNonEmpty else { return code }
        return "\(code) • \(title)"
    }

    private func openAuditPanelIfRequested() {
#if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if let idx = args.firstIndex(of: "-audit-player-panel"),
           args.indices.contains(idx + 1),
           let panel = PlayerControlStrip.Panel(rawValue: args[idx + 1]) {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(2000))
                presentedPanel = panel
            }
        }
#endif
    }
}

/// Android `PlayerClockOverlay`: the wall clock and, for on-demand content,
/// the local time playback finishes at the current speed.
struct PlayerClockReadout: View {
    let position: Double
    let duration: Double
    let speed: Double

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            VStack(alignment: .trailing, spacing: 2) {
                Text(context.date.formatted(date: .omitted, time: .shortened))
                    .font(.system(size: 30, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.96))
                Text("Ends at \(endsAt(now: context.date))")
                    .font(.system(size: 22, weight: .regular).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.78))
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func endsAt(now: Date) -> String {
        guard duration > 0 else { return "--:--" }
        let remaining = max(0, duration - position) / max(speed, 0.1)
        return now.addingTimeInterval(remaining.rounded(.up)).formatted(date: .omitted, time: .shortened)
    }
}

enum PlayerTimeFormatter {
    static func string(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "00:00" }
        let total = Int(seconds)
        if total >= 3600 {
            return String(format: "%d:%02d:%02d", total / 3600, (total / 60) % 60, total % 60)
        }
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}
