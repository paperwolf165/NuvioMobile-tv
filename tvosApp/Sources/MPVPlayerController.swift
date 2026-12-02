import AVFoundation
import Libmpv
import UIKit

final class MPVPlayerController: UIViewController {
    let session: MPVPlaybackSession
    let metalLayer = MPVMetalLayer()
    let eventQueue = DispatchQueue(label: "nuvio.tv.mpv.events", qos: .userInitiated)
    var mpv: OpaquePointer?
    var wakeupBox: Unmanaged<MPVWakeupBox>?
    var baseSubtitlePosition = 100.0
    var subtitlesLifted = false
    var subtitleMarginY: Int64 = 0
    var customizeAss = UserDefaults.standard.string(forKey: "nuvio.tv.settings.v2.playback.subtitleCustomizeAss") == "t:1"
    var subtitleScale = 1.0
    /// The selected subtitle track is ASS/SSA (polled with progress).
    var selectedSubtitleIsAss = false

    /// Android `applyAssSubtitleOverride`: "no" keeps native ASS styling,
    /// "scale" applies a non-default size, "force" restyles (Customize ASS).
    var baseAssOverride: String {
        if customizeAss { return "force" }
        guard selectedSubtitleIsAss else { return "no" }
        return abs(subtitleScale - 1.0) > 0.001 ? "scale" : "no"
    }

    func setSelectedSubtitleIsAss(_ isAss: Bool) {
        guard let mpv, isAss != selectedSubtitleIsAss else { return }
        selectedSubtitleIsAss = isAss
        applySubtitlePlacement(mpv)
    }
    private var progressTimer: Timer?
    private var pendingURL: URL?
    private var pendingStartPosition: Double?
    var didConfigureAudioSession = false
    lazy var audioSession = TVAudioSessionCoordinator(
        isPlaying: { [weak self] in !(self?.session.isPaused ?? true) },
        pause: { [weak self] in self?.setPaused(true) },
        resume: { [weak self] in self?.setPaused(false) }
    )

    init(session: MPVPlaybackSession) {
        self.session = session
        super.init(nibName: nil, bundle: nil)
        session.controller = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var canBecomeFirstResponder: Bool { true }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        configureLayer()
        setupMPV()
        // Android applies the saved subtitle style as the player starts.
        applySubtitleStyle(SubtitleStyleSettingsStore().options)
        setSubtitleLift(session.subtitlesLifted)
        let trackpadWake = UIPanGestureRecognizer(target: self, action: #selector(wakeControlsFromGesture))
        trackpadWake.cancelsTouchesInView = false
        view.addGestureRecognizer(trackpadWake)
        let tapWake = UITapGestureRecognizer(target: self, action: #selector(wakeControlsFromGesture))
        tapWake.cancelsTouchesInView = false
        view.addGestureRecognizer(tapWake)
        progressTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.scheduleProgressPoll()
        }
    }

    @objc private func wakeControlsFromGesture() {
        session.onControlPress?()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let scale = view.window?.screen.nativeScale ?? UIScreen.main.nativeScale
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        metalLayer.frame = view.bounds
        // Without the screen scale mpv placed subtitles at doubled
        // coordinates (bottom-centre text landed off-screen). iOS sets this too.
        metalLayer.contentsScale = scale
        metalLayer.drawableSize = CGSize(width: view.bounds.width * scale, height: view.bounds.height * scale)
        CATransaction.commit()
        if let url = pendingURL, view.window != nil, view.bounds.width > 1 {
            pendingURL = nil
            command("loadfile", url.absoluteString, "replace")
        }
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let wakesControls = presses.contains { press in
            switch press.type {
            case .upArrow, .downArrow, .leftArrow, .rightArrow, .select, .playPause:
                return true
            default:
                return false
            }
        }
        if wakesControls { session.onControlPress?() }
        super.pressesBegan(presses, with: event)
    }

    /// Trackpad touches and swipes on the Siri Remote surface deliver touch
    /// events here before any gesture interpretation: every touch wakes the
    /// controls, matching the system player where any trackpad contact
    /// reveals the chrome.
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        session.onControlPress?()
        super.touchesBegan(touches, with: event)
    }

    func load(
        url: URL,
        startPosition: Double? = nil,
        requestHeaders: [String: String] = [:],
        responseHeaders: [String: String] = [:]
    ) {
        applyRequestHeaders(requestHeaders, responseHeaders: responseHeaders)
        pendingStartPosition = startPosition
        Task { @MainActor in
            session.beginLoading()
        }
        if view.window == nil || view.bounds.width <= 1 {
            pendingURL = url
        } else {
            command("loadfile", url.absoluteString, "replace")
        }
    }

    func setSubtitleDelay(milliseconds: Int) {
        guard let mpv else { return }
        let clamped = min(max(milliseconds, -60_000), 60_000)
        var seconds = Double(clamped) / 1_000
        mpv_set_property(mpv, "sub-delay", MPV_FORMAT_DOUBLE, &seconds)
        Task { @MainActor in session.updateSubtitle(delayMilliseconds: clamped) }
    }
    func applyPendingStartPosition() {
        guard let position = pendingStartPosition, position > 0 else { return }
        pendingStartPosition = nil
        command("seek", String(position), "absolute+exact")
    }

    func togglePlayback() {
        setPaused(!session.isPaused)
    }

    func setPaused(_ paused: Bool) {
        guard let mpv else { return }
        var value: Int32 = paused ? 1 : 0
        mpv_set_property(mpv, "pause", MPV_FORMAT_FLAG, &value)
        Task { @MainActor in session.update(paused: paused) }
    }

    func seek(by seconds: Double) {
        command("seek", String(seconds), "relative+exact")
    }

    func seek(to seconds: Double) {
        command("seek", String(seconds), "absolute+exact")
    }

    func setSpeed(_ speed: Double) {
        guard let mpv else { return }
        var value = speed
        mpv_set_property(mpv, "speed", MPV_FORMAT_DOUBLE, &value)
        publishPlaybackOptions()
    }

    func setResizeMode(_ mode: PlayerResizeMode) {
        guard let mpv else { return }
        switch mode {
        case .fit:
            mpv_set_property_string(mpv, "panscan", "0")
            mpv_set_property_string(mpv, "video-unscaled", "no")
        case .fill:
            mpv_set_property_string(mpv, "panscan", "1")
            mpv_set_property_string(mpv, "video-unscaled", "no")
        case .original:
            mpv_set_property_string(mpv, "panscan", "0")
            mpv_set_property_string(mpv, "video-unscaled", "downscale-big")
        }
        publishPlaybackOptions(resizeMode: mode)
    }

    func selectAudio(id: Int64) {
        guard let mpv else { return }
        var value = id
        mpv_set_property(mpv, "aid", MPV_FORMAT_INT64, &value)
        Task { @MainActor in session.updateTrackSelection(audioID: id) }
    }

    func selectSubtitle(id: Int64?) {
        guard let mpv else { return }
        if var value = id {
            mpv_set_property(mpv, "sid", MPV_FORMAT_INT64, &value)
        } else {
            mpv_set_property_string(mpv, "sid", "no")
        }
        Task { @MainActor in
            session.updateTrackSelection(subtitleID: id, subtitlesOff: id == nil)
        }
    }

    func addExternalSubtitle(url: String, title: String, language: String) {
        // Subtitle URLs come from add-ons. Only hand mpv network URLs so an
        // add-on cannot point it at file://, edl://, lavf:// or other local
        // and meta protocols.
        guard let scheme = URL(string: url)?.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            AppLog.playback.warning("Rejected external subtitle with unsupported scheme")
            return
        }
        command("sub-add", url, "cached", title, language)
        guard let mpv else { return }
        setOption(mpv, "sub-visibility", "yes")
    }

    func setSubtitleFontSize(_ size: Int) {
        guard let mpv else { return }
        let clamped = min(max(size, 24), 96)
        var value = Double(clamped)
        mpv_set_property(mpv, "sub-font-size", MPV_FORMAT_DOUBLE, &value)
        Task { @MainActor in session.updateSubtitle(fontSize: clamped) }
    }

    /// ARGB packed color -> MPV "#AARRGGBB" string.
    private static func mpvColor(_ argb: UInt32) -> String {
        String(format: "#%08X", argb)
    }

    /// Android `NuvioMpvSurfaceView.applySubtitleStyle`: scale, geometry,
    /// border style, colors, and the SDH filter, property for property.
    /// Android keeps subtitles above the player controls while they show.
    /// The control strip and seek bar take the bottom ~24% of the screen.
    static let liftedSubtitlePosition = 74.0

    func setSubtitleLift(_ lifted: Bool) {
        guard let mpv, lifted != subtitlesLifted else { return }
        subtitlesLifted = lifted
        applySubtitlePlacement(mpv)
    }

    /// libass ignores sub-pos for native ASS tracks when the override is
    /// "no", so ASS (anime) subtitles stayed under the controls (Android has
    /// the same gap). While lifted, "yes" moves them up and keeps the file's
    /// own fonts and colors; "scale" and "force" already honor sub-pos, and
    /// switching away from "scale" would drop the size and make lines jump.
    private func applySubtitlePlacement(_ mpv: OpaquePointer) {
        let override = subtitlesLifted && baseAssOverride == "no" ? "yes" : baseAssOverride
        mpv_set_property_string(mpv, "sub-ass-override", override)
        var position = baseAssOverride == "scale" && !subtitlesLifted ? 100.0 : baseSubtitlePosition
        if subtitlesLifted { position = min(position, Self.liftedSubtitlePosition) }
        mpv_set_property(mpv, "sub-pos", MPV_FORMAT_DOUBLE, &position)
        var marginY: Int64 = baseAssOverride == "scale" ? 0 : subtitleMarginY
        mpv_set_property(mpv, "sub-margin-y", MPV_FORMAT_INT64, &marginY)
    }

    func applySubtitleStyle(_ style: SubtitleStyleOptions) {
        guard let mpv else { return }
#if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-audit-no-substyle") { return }
#endif
        var scale = min(max(Double(style.sizePercent) / 100.0, 0.5), 3.0)
        let offsetRange = SubtitleStyleOptions.verticalOffsetRange
        let clampedOffset = min(
            max(style.verticalOffset, offsetRange.lowerBound),
            offsetRange.upperBound
        )
        let normalized = Double(clampedOffset - offsetRange.lowerBound)
            / Double(offsetRange.upperBound - offsetRange.lowerBound)
        // MPV_SUB_POS_AT_BOTTOM 103.4 .. MPV_SUB_POS_AT_TOP 72.4.
        let subPos = 103.4 - normalized * (103.4 - 72.4)
        // MPV_SUB_MARGIN_Y_MIN 0 .. MAX 60.
        let subMarginY = Int64(normalized * 60)
        let outlineSize: Double = style.outlineEnabled
            ? Double(min(max(style.outlineWidth, 1), 6))
            : 0
        let backgroundAlpha = Int((style.backgroundColorARGB >> 24) & 0xFF)
        let borderStyle = backgroundAlpha > 0 ? "background-box" : "outline-and-shadow"
        // In background-box mode sub-shadow-offset is the box padding.
        var shadowOffset: Double = backgroundAlpha > 0 ? 5.0 : 0.0

        mpv_set_property(mpv, "sub-scale", MPV_FORMAT_DOUBLE, &scale)
        customizeAss = UserDefaults.standard.string(forKey: "nuvio.tv.settings.v2.playback.subtitleCustomizeAss") == "t:1"
        subtitleScale = scale
        baseSubtitlePosition = subPos
        subtitleMarginY = subMarginY
        applySubtitlePlacement(mpv)
        mpv_set_property(mpv, "sub-shadow-offset", MPV_FORMAT_DOUBLE, &shadowOffset)
        mpv_set_property_string(mpv, "sub-bold", style.bold ? "yes" : "no")
        mpv_set_property_string(mpv, "sub-outline-size", String(Int(outlineSize)))
        mpv_set_property_string(mpv, "sub-border-style", borderStyle)
        mpv_set_property_string(mpv, "sub-color", Self.mpvColor(style.textColorARGB))
        mpv_set_property_string(mpv, "sub-back-color", Self.mpvColor(style.backgroundColorARGB))
        mpv_set_property_string(mpv, "sub-outline-color", Self.mpvColor(style.outlineColorARGB))
        mpv_set_property_string(mpv, "sub-filter-sdh", style.stripSdh ? "yes" : "no")
        mpv_set_property_string(mpv, "sub-filter-sdh-harder", style.stripSdh ? "yes" : "no")
    }

    func stop() {
        progressTimer?.invalidate()
        progressTimer = nil
        command("stop")
        if didConfigureAudioSession { audioSession.stop() }
    }

    deinit {
        progressTimer?.invalidate()
        if let mpv {
            // Stop callbacks before teardown, then destroy (joins mpv's threads).
            mpv_set_wakeup_callback(mpv, nil, nil)
            mpv_terminate_destroy(mpv)
        }
        wakeupBox?.release()
    }
}
