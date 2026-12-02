import SwiftUI

struct PlayerRoute: Identifiable, Hashable {
    let id = UUID()
    let url: URL
    let contentID: String
    let imdbID: String?
    let title: String
    let sourceName: String
    let summary: MetaSummary
    let videoID: String
    let seasonNumber: Int?
    let episodeNumber: Int?
    let episodeTitle: String?
    let availableSources: [PlayerSourceOption]
    /// The unflattened stream sources feeding the parity side panel.
    var streamSources: [StreamSource] = []
    /// Title logo for the loading screen and pause overlay (Android
    /// `uiState.logo`).
    var logo: String? = nil
    let episodes: [PlayerEpisodeOption]
    let onSelectEpisode: (PlayerEpisodeOption) -> Void

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }

    static func == (lhs: PlayerRoute, rhs: PlayerRoute) -> Bool {
        lhs.id == rhs.id
    }

    var initialSource: PlayerSourceOption? {
        availableSources.first { $0.url == url }
    }
}

struct PlayerSourceOption: Identifiable, Hashable {
    let id: UUID
    let url: URL
    let name: String
    let addonName: String
    let displaySummary: String?
    let compatibilityIssue: String?
    let requestHeaders: [String: String]
    let responseHeaders: [String: String]
}

struct PlayerEpisodeOption: Identifiable, Hashable {
    let id: String
    let title: String
    let seasonNumber: Int?
    let episodeNumber: Int?
}

struct MPVPlayerView: UIViewControllerRepresentable {
    let session: MPVPlaybackSession

    func makeUIViewController(context: Context) -> MPVPlayerController {
        MPVPlayerController(session: session)
    }

    func updateUIViewController(_ controller: MPVPlayerController, context: Context) {}
}

struct PlayerView: View {
    let route: PlayerRoute
    /// Next-episode autoplay replaces the presented route in place.
    var onReplaceRoute: ((PlayerRoute) -> Void)?

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var integrations: IntegrationStore
    @EnvironmentObject var addonStore: AddonStore
    @EnvironmentObject private var deepLinkStore: NuvioDeepLinkStore
    @EnvironmentObject private var syncedProgress: WatchProgressStore
    @EnvironmentObject private var watchedItems: WatchedItemsStore
    @EnvironmentObject private var trackers: TrackerStore
    @State private var scrobbler: TrackingScrobbler?
    @Environment(\.scenePhase) private var scenePhase
    @StateObject  var session = MPVPlaybackSession()
    @StateObject  var controls = PlayerControlsVisibility()
    @State private var selectedSourceURL: URL?
    @State private var resumePosition: Double?
    @State private var lastSavedPosition = 0.0
    @State private var lastNowPlayingPosition: Double?
    @State private var lastNowPlayingPaused: Bool?
    @State private var nowPlaying: TVNowPlayingController?
    @State private var skipIntervals: [SkipInterval] = []
    @State private var dismissedSkipIntervalIDs: Set<String> = []
    @State private var isControlPanelPresented = false
    /// Android `showPauseOverlay`, raised 5s after a manual pause.
    @State var showsPauseOverlay = false
    @State private var pauseOverlayTask: Task<Void, Never>?
    @State private var controlsInitialFocus: PlayerControlsOverlay.Control = .playPause
    @FocusState private var surfaceFocused: Bool
    @StateObject var postPlay = PostPlayController(
        fetchRecommendations: { _ in [] },
        autoPlayTrailerEnabled: false,
        prefetchThreshold: PostPlayTiming.userMovieThreshold()
    )
    @State var showsStreamInfo = false
    @State var nextEpisodeAutoplay: NextEpisodeAutoplayState?
    @State var autoplaySearchTask: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let progressStore = PlaybackProgressStore()
    private let skipService = SkipSegmentsService()

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            MPVPlayerView(session: session).ignoresSafeArea()
                .onAppear { session.onControlPress = handleControlPress }
            if showsInputSurface {
                PlayerInputSurface(onPress: handleControlPress)
                    .ignoresSafeArea()
                    .focused($surfaceFocused)
                    .onAppear { surfaceFocused = true }
            }
            if !session.hasStarted, session.errorMessage == nil {
                PlayerLoadingOverlay(
                    backdropURL: route.summary.background ?? route.summary.poster,
                    logoURL: route.logo,
                    title: route.title
                )
                .transition(.opacity)
            }
            playerOverlayLayers
            if chrome.isControlsVisible {
                PlayerControlsOverlay(
                    route: route,
                    session: session,
                    selectedSourceURL: selectedSourceURL ?? route.url,
                    activeSkipInterval: activeSkipInterval,
                    initialFocus: controlsInitialFocus,
                    showsClock: PersistedPlaybackSetting.toggle("playback.osdClock", default: true),
                    onInteraction: { noteInteraction() },
                    onModalPresentationChanged: setControlPanelPresented,
                    onSkip: skip,
                    onSelectSource: switchSource,
                    onSelectEpisode: selectEpisode,
                    onToggleStreamInfo: {
                        showsStreamInfo.toggle()
                        if showsStreamInfo { cancelPauseOverlay() }
                    },
                    onHide: { controls.hide() }
                )
                .transition(.opacity)
            }
            // Android: one skip button, bottom-start (32dp in), lifted above
            // the controls while they are visible and drawn over them.
            SkipIntroButtonView(
                // Android clears the interval behind the loading screen and
                // the pause overlay, so the 10s auto-hide starts on video.
                interval: integrations.settings.skipIntroEnabled && session.hasStarted
                    && !showsPauseOverlay && !isControlPanelPresented ? activeSkipInterval : nil,
                dismissed: false,
                controlsVisible: controls.isVisible,
                onSkip: {
                    if let interval = activeSkipInterval {
                        skip(interval)
                    }
                }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            .padding(.leading, PlayerControlMetrics.horizontalPadding)
            .padding(.bottom, chrome.isControlsVisible ? 196 : 96)
            .onMoveCommand { _ in
                // Skip focused with the chrome hidden: any direction brings
                // the controls up on play/pause (Android skip key handling).
                guard !controls.isVisible else { return }
                controlsInitialFocus = .playPause
                noteInteraction()
            }
            .ignoresSafeArea(.container, edges: .horizontal)
            .animation(.easeInOut(duration: 0.25), value: chrome.isControlsVisible)
            .onChange(of: chrome.isControlsVisible, initial: true) { _, visible in
                session.setSubtitleLift(visible)
            }
            if let error = session.errorMessage {
                PlayerErrorView(message: error) { dismiss() }
            }
            if let autoplay = nextEpisodeAutoplay {
                NextEpisodeCountdownView(
                    state: autoplay,
                    onCancel: { cancelNextEpisodeAutoplay() }
                )
            }
            if postPlay.state.isVisible {
                PostPlayOverlayView(
                    state: postPlay.state,
                    currentTitle: route.episodeTitle ?? route.title,
                    actions: PostPlayOverlayActions(
                        onPlay: { recommendation in
                            playRecommendation(recommendation)
                        },
                        onOpenDetails: { recommendation in
                            if let url = NuvioDeepLink.detailsURL(
                                type: recommendation.contentType,
                                id: recommendation.id
                            ) {
                                saveProgress()
                                session.stop()
                                dismiss()
                                deepLinkStore.receive(url)
                            }
                        },
                        onPlayTrailer: {},
                        onReplay: {
                            postPlay.stop()
                            session.clearEnded()
                            session.seek(to: 0)
                            session.play()
                        },
                        onReturnToPlayer: {
                            postPlay.returnToPlayer()
                            session.clearEnded()
                        },
                        onPreviousRecommendation: { postPlay.showPreviousRecommendation() },
                        onNextRecommendation: { postPlay.showNextRecommendation() }
                    ),
                    trailerPlaybackEnabled: false
                )
                .transition(.opacity)
            }
        }
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            selectedSourceURL = route.url
#if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-audit-stream-info") {
                controls.registerInteraction(keepVisible: true)
                session.mockForAudit()
                showsStreamInfo = true
                return
            }
            if ProcessInfo.processInfo.arguments.contains("-audit-mock-player") {
                controls.registerInteraction(keepVisible: true)
                session.mockForAudit()
                return
            }
#endif
            session.updateActiveSourceName(route.initialSource?.name ?? route.sourceName)
#if DEBUG
            let isAuditRoute = ProcessInfo.processInfo.arguments.contains("-audit-route-player")
#else
            let isAuditRoute = false
#endif
            if !isAuditRoute { scrobbler = TrackingScrobbler(
                store: trackers,
                contentID: route.summary.id,
                contentType: route.summary.type,
                season: route.seasonNumber,
                episode: route.episodeNumber
            ) }
            resumePosition = syncedProgress.resumablePosition(
                videoID: route.videoID,
                contentID: route.summary.id
            ) ?? progressStore.progress(for: route.contentID)?.resumablePosition
#if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-audit-no-resume") { resumePosition = nil }
#endif
            session.load(
                url: route.url,
                startPosition: resumePosition,
                requestHeaders: route.initialSource?.requestHeaders ?? [:],
                responseHeaders: route.initialSource?.responseHeaders ?? [:]
            )
            let controller = TVNowPlayingController(session: session)
            controller.updateMetadata(title: route.title, subtitle: route.sourceName)
            nowPlaying = controller
            session.controllerApplySubtitleStyle(persistedSubtitleStyle)
            loadSkipIntervals()
            // Android starts on the loading screen with the controls hidden.
            controls.hide()
        }
        .onDisappear {
            cancelPauseOverlay()
            cancelNextEpisodeAutoplay()
            UIApplication.shared.isIdleTimerDisabled = false
            session.onControlPress = nil
            controls.cancel()
            saveProgress()
            scrobbler?.finished(position: session.position, duration: session.duration)
            nowPlaying?.invalidate()
            nowPlaying = nil
            session.stop()
        }
        .onChange(of: session.position) { _, position in
            syncNowPlaying(position: position)
            if position > 0, !session.isPaused {
                scrobbler?.playing(position: position, duration: session.duration)
            }
            guard abs(position - lastSavedPosition) >= 10 else { return }
            saveProgress()
            lastSavedPosition = position
        }
        .onChange(of: session.isEnded) { _, ended in
            guard ended else { return }
            saveProgress()
            scrobbler?.finished(position: session.duration, duration: session.duration)
            beginPostPlay()
            beginNextEpisodeAutoplayIfArmed()
        }
        .onChange(of: session.isPaused) { _, paused in
            if paused {
                scrobbler?.paused(position: session.position, duration: session.duration)
            } else if session.position > 0 {
                scrobbler?.playing(position: session.position, duration: session.duration)
            }
            if isControlPanelPresented {
                syncNowPlaying(position: session.position, force: true)
                return
            }
            if paused {
                controls.registerInteraction(keepVisible: true)
                schedulePauseOverlay()
            } else {
                cancelPauseOverlay()
                controls.registerInteraction()
            }
            syncNowPlaying(position: session.position, force: true)
        }
        .onExitCommand {
            if showsPauseOverlay {
                cancelPauseOverlay()
                controls.registerInteraction(keepVisible: true)
            } else if nextEpisodeAutoplay != nil {
                cancelNextEpisodeAutoplay()
            } else if showsStreamInfo {
                showsStreamInfo = false
            } else if controls.isVisible {
                controls.hide()
            } else {
                saveProgress()
                session.stop()
                dismiss()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active, !session.isPaused {
                session.pause()
                saveProgress()
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: controls.isVisible)
    }

    /// The focus owner while nothing else on the player can take focus.
    private var showsInputSurface: Bool {
        !chrome.isControlsVisible && !postPlay.state.isVisible && nextEpisodeAutoplay == nil
            && session.errorMessage == nil
    }

    private var activeSkipInterval: SkipInterval? {
        skipIntervals.first {
            $0.contains(session.position) && !dismissedSkipIntervalIDs.contains($0.id)
        }
    }

    /// The persisted subtitle style applied at playback start.
    private var persistedSubtitleStyle: SubtitleStyleOptions {
        let defaults = UserDefaults.standard
        let values = SubtitleStylePersistenceKey.allCases.reduce(into: [String: Any]()) { dict, key in
            if let value = defaults.object(forKey: key.rawValue) {
                dict[key.rawValue] = value
            }
        }
        return SubtitleStylePersistence.load(from: values)
    }

    private func loadSkipIntervals() {
        guard let imdbID = route.imdbID,
              let season = route.seasonNumber,
              let episode = route.episodeNumber else { return }
        Task {
            skipIntervals = await skipService.intervals(
                imdbID: imdbID,
                season: season,
                episode: episode,
                settings: integrations.settings
            )
        }
    }

    private func skip(_ interval: SkipInterval) {
        dismissedSkipIntervalIDs.insert(interval.id)
        session.seek(to: interval.endTime)
        controls.registerInteraction()
    }

    private func setControlPanelPresented(_ presented: Bool) {
        isControlPanelPresented = presented
        if presented { cancelPauseOverlay() }
        noteInteraction()
    }

    /// Android `scheduleHideControls` + `onUserInteraction`: every key press
    /// or focus move restarts the 3s countdown (held while paused or while a
    /// panel is open) and, while paused, restarts the pause overlay delay.
    private func noteInteraction() {
        controls.registerInteraction(keepVisible: isControlPanelPresented || session.isPaused)
        if session.isPaused, !isControlPanelPresented { schedulePauseOverlay() }
    }

    /// Remote input that reached the video surface (no control focused).
    /// Android with the controls hidden: center toggles playback, left and
    /// right seek, up and down reveal the controls on play/pause.
    private func handleControlPress(_ type: UIPress.PressType?) {
        guard session.errorMessage == nil else { return }
        if showsPauseOverlay {
            cancelPauseOverlay()
            controlsInitialFocus = .playPause
            controls.registerInteraction(keepVisible: true)
            return
        }
        guard !controls.isVisible, session.hasStarted else {
            noteInteraction()
            return
        }
        switch type {
        case .playPause?:
            // The system media command toggles playback; isPaused drives UI.
            return
        case .select?:
            controlsInitialFocus = .playPause
            session.toggle()
            if !session.isPaused { noteInteraction() }
        case .leftArrow?, .rightArrow?:
            controlsInitialFocus = .timeline
            session.seek(by: type == .leftArrow ? -10 : 10)
            noteInteraction()
        default:
            controlsInitialFocus = .playPause
            noteInteraction()
        }
    }

    /// Android `schedulePauseOverlay`: 5s after a pause with no input, the
    /// "You're watching" overlay replaces the controls.
    private func schedulePauseOverlay() {
        pauseOverlayTask?.cancel()
        showsPauseOverlay = false
        guard PersistedPlaybackSetting.toggle("playback.pauseOverlay", default: true),
              session.isPaused, session.hasStarted, !session.isEnded else { return }
        pauseOverlayTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled, session.isPaused, !session.isEnded,
                  !isControlPanelPresented, !showsStreamInfo,
                  session.errorMessage == nil, nextEpisodeAutoplay == nil else { return }
            showsPauseOverlay = true
            controls.hide()
        }
    }

    private func cancelPauseOverlay() {
        pauseOverlayTask?.cancel()
        pauseOverlayTask = nil
        if showsPauseOverlay { showsPauseOverlay = false }
    }

    private func switchSource(_ source: PlayerSourceOption) {
        saveProgress()
        session.clearEnded()
        selectedSourceURL = source.url
        session.updateActiveSourceName(source.name)
        nowPlaying?.updateMetadata(title: route.title, subtitle: source.name)
        session.load(
            url: source.url,
            startPosition: session.position,
            requestHeaders: source.requestHeaders,
            responseHeaders: source.responseHeaders
        )
    }

    private func selectEpisode(_ episode: PlayerEpisodeOption) {
        cancelNextEpisodeAutoplay()
        saveProgress()
        session.stop()
        dismiss()
        route.onSelectEpisode(episode)
    }

    private func syncNowPlaying(position: Double, force: Bool = false) {
        let paused = session.isPaused
        let elapsedDelta = lastNowPlayingPosition.map { abs(position - $0) } ?? .infinity
        let stateChanged = lastNowPlayingPaused != paused
        guard force || elapsedDelta >= 1.0 || stateChanged else { return }
        lastNowPlayingPosition = position
        lastNowPlayingPaused = paused
        nowPlaying?.sync(
            position: position,
            duration: session.duration,
            isPaused: paused,
            speed: session.speed
        )
    }



    private func playRecommendation(_ recommendation: PostPlayRecommendation) {
        postPlay.stop()
        session.clearEnded()
        saveProgress()
        session.stop()
        dismiss()
        // Route through details so the stream pipeline resolves fresh sources.
        if let url = NuvioDeepLink.detailsURL(
            type: recommendation.contentType,
            id: recommendation.id
        ) {
            deepLinkStore.receive(url)
        }
    }

    func saveProgress() {
#if DEBUG
        // The audit route plays test clips labelled as a real title; never
        // write its progress, watched state or scrobbles to the account.
        if ProcessInfo.processInfo.arguments.contains("-audit-route-player") { return }
#endif
        progressStore.save(
            contentID: route.contentID,
            position: session.position,
            duration: session.duration
        )
        syncedProgress.record(
            summary: route.summary,
            videoID: route.videoID,
            season: route.seasonNumber,
            episode: route.episodeNumber,
            episodeTitle: route.episodeTitle,
            episodeThumbnail: nil,
            positionSeconds: session.position,
            durationSeconds: session.duration
        )
        markWatchedIfFinished()
    }

    /// Same 90% rule as `WatchProgressRecord.isCompleted` and Android TV:
    /// finishing a movie or episode writes an explicit watched item so other
    /// devices see it even after progress rows are pruned.
    private func markWatchedIfFinished() {
        guard session.duration > 0, session.position / session.duration >= 0.90 else { return }
        let contentID = route.summary.id
        if let season = route.seasonNumber, let episode = route.episodeNumber {
            guard !watchedItems.isWatched(contentID: contentID, season: season, episode: episode) else { return }
            watchedItems.markWatched(
                contentID: contentID,
                contentType: route.summary.type,
                title: route.summary.name,
                season: season,
                episode: episode
            )
        } else {
            guard !watchedItems.isWatched(contentID: contentID) else { return }
            watchedItems.markWatched(contentID: contentID, contentType: route.summary.type, title: route.summary.name)
        }
    }
}
