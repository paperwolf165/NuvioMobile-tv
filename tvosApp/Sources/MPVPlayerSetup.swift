import Libmpv
import UIKit

/// MPV bootstrap: layer wiring, instance creation, and the option set that
/// pins tvOS platform ownership (system volume, audio session, Vulkan
/// rendering configuration).
extension MPVPlayerController {
    func configureLayer() {
        metalLayer.contentsGravity = .resize
        metalLayer.framebufferOnly = true
        metalLayer.backgroundColor = UIColor.black.cgColor
        view.layer.addSublayer(metalLayer)
    }

    func setupMPV() {
#if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-audit-mock-player") {
            return
        }
#endif
        mpv = mpv_create()
        guard let mpv else {
            Task { @MainActor in session.update(loading: false, error: "Could not initialize the MPV player.") }
            return
        }
#if DEBUG
        mpv_request_log_messages(mpv, ProcessInfo.processInfo.arguments.contains("-audit-mpv-log") ? "v" : "warn")
#else
        mpv_request_log_messages(mpv, "warn")
#endif
        var layerPointer = Int64(Int(bitPattern: Unmanaged.passUnretained(metalLayer).toOpaque()))
        setOption(mpv, "wid", format: MPV_FORMAT_INT64, value: &layerPointer)
        setOption(mpv, "vo", "gpu-next")
        setOption(mpv, "gpu-api", "vulkan")
        setOption(mpv, "gpu-context", "moltenvk")
        setOption(mpv, "hwdec", "videotoolbox")
        // MPV's tvOS AudioUnit backend otherwise adds mixWithOthers when the
        // stream opens. Keep primary movie playback on the system media route.
        setOption(mpv, "audio-exclusive", "yes")
        setOption(mpv, "ao", "audiounit")
        setOption(mpv, "audio-channels", "auto")
        setOption(mpv, "audio-fallback-to-null", "yes")
        // tvOS owns output volume through the Siri Remote, Control Center,
        // HDMI-CEC, or IR. Keep mpv at unity gain and never expose software
        // amplification as a competing volume layer.
        setOption(mpv, "volume", "100")
        setOption(mpv, "volume-max", "100")
        // Buffer configuration from the parity buffer/network settings.
        let buffer = PersistedPlaybackSetting.bufferConfiguration()
        setOption(mpv, "cache", "yes")
        setOption(mpv, "demuxer-readahead-secs", String(buffer.readaheadSeconds))
        setOption(mpv, "demuxer-max-bytes", String(buffer.maxBytes))
        setOption(mpv, "vulkan-swap-mode", "fifo")
        setOption(mpv, "vulkan-queue-count", "1")
        setOption(mpv, "vulkan-async-compute", "no")
        setOption(mpv, "vulkan-async-transfer", "no")
        setOption(mpv, "vulkan-disable-interop", "yes")
        // libass on tvOS: the default "sans-serif" family does not resolve
        // through Core Text, so text subtitles decoded but drew nothing.
        // Point libass at the bundled fonts and name a family it can find.
        if let fontsDir = Self.bundledFontsDirectory {
            setOption(mpv, "sub-fonts-dir", fontsDir)
            setOption(mpv, "osd-fonts-dir", fontsDir)
        }
        setOption(mpv, "sub-font", "Inter")
        setOption(mpv, "osd-font", "Inter")
        setOption(mpv, "sub-font-provider", "auto")
#if DEBUG
        let auditArgs = ProcessInfo.processInfo.arguments
        if let i = auditArgs.firstIndex(of: "-audit-mpv-opt"), auditArgs.indices.contains(i + 1) {
            for pair in auditArgs[i + 1].split(separator: ",") {
                let kv = pair.split(separator: "=", maxSplits: 1).map(String.init)
                if kv.count == 2 { setOption(mpv, kv[0], kv[1]) }
            }
        }
#endif
        // Pick subtitles in the device language and fall back to default-flagged tracks.
        setOption(mpv, "subs-match-os-language", "yes")
        setOption(mpv, "subs-fallback", "yes")
        setOption(mpv, "keep-open", "yes")
        setOption(mpv, "target-colorspace-hint", "yes")
        setOption(mpv, "tone-mapping", "auto")
        setOption(mpv, "hdr-compute-peak", "yes")
        guard mpv_initialize(mpv) >= 0 else {
            Task { @MainActor in session.update(loading: false, error: "MPV initialization failed.") }
            return
        }
        didConfigureAudioSession = true
        audioSession.activate()
        mpv_set_wakeup_callback(mpv, { context in
            guard let context else { return }
            Unmanaged<MPVPlayerController>.fromOpaque(context).takeUnretainedValue().readEvents()
        }, Unmanaged.passUnretained(self).toOpaque())
    }

    private func readEvents() {
        eventQueue.async { [weak self] in
            guard let self, let mpv = self.mpv else { return }
            while true {
                guard let event = mpv_wait_event(mpv, 0), event.pointee.event_id != MPV_EVENT_NONE else { return }
                switch event.pointee.event_id {
                case MPV_EVENT_FILE_LOADED, MPV_EVENT_PLAYBACK_RESTART:
                    self.applyPendingStartPosition()
#if DEBUG
                    if event.pointee.event_id == MPV_EVENT_FILE_LOADED {
                        let args = ProcessInfo.processInfo.arguments
                        if let i = args.firstIndex(of: "-audit-sid"), args.indices.contains(i + 1) {
                            mpv_set_property_string(mpv, "sid", args[i + 1])
                        }
                        if args.contains("-audit-mpv-shot") {
                            let path = NSTemporaryDirectory() + "mpv-sub-shot.png"
                            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                                self.command("screenshot-to-file", path, "subtitles")
                                AppLog.playback.notice("audit mpv shot \(path, privacy: .public)")
                            }
                        }
                        if args.contains("-audit-osd") {
                            self.command("show-text", "OSD TEST Hello", "60000")
                        }
                    }
#endif
                    let parameters = PlayerStreamParameters.read(from: mpv)
                    Task { @MainActor in
                        self.session.update(paused: false, loading: false)
                        self.session.updateStreamParameters(parameters)
                        self.publishPlaybackOptions()
                    }
                case MPV_EVENT_END_FILE:
                    if let data = event.pointee.data {
                        let end = UnsafePointer<mpv_event_end_file>(OpaquePointer(data)).pointee
                        if end.reason == MPV_END_FILE_REASON_ERROR {
                            let text = String(cString: mpv_error_string(end.error))
                            Task { @MainActor in self.session.update(loading: false, error: text) }
                        } else if end.reason == MPV_END_FILE_REASON_EOF {
                            // Natural end: post-play decisions observe this.
                            Task { @MainActor in self.session.markEnded() }
                        }
                    }
#if DEBUG
                case MPV_EVENT_LOG_MESSAGE:
                    if let data = event.pointee.data {
                        let message = UnsafePointer<mpv_event_log_message>(OpaquePointer(data)).pointee
                        let prefix = message.prefix.map { String(cString: $0) } ?? "?"
                        let text = message.text.map { String(cString: $0) } ?? ""
                        AppLog.playback.notice("mpv[\(prefix, privacy: .public)] \(text.trimmingCharacters(in: .whitespacesAndNewlines), privacy: .public)")
                    }
#endif
                default: break
                }
            }
        }
    }

    /// The fonts sit at the bundle root next to the executable, and mpv
    /// reads every file in a fonts dir, so stage just the font files in a
    /// dedicated cache folder once.
    static let bundledFontsDirectory: String? = {
        let fileManager = FileManager.default
        guard let caches = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let directory = caches.appendingPathComponent("mpv-fonts", isDirectory: true)
        try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        for name in ["inter_variable", "dm_sans_variable", "opensans_variable"] {
            guard let source = Bundle.main.url(forResource: name, withExtension: "ttf") else { continue }
            let target = directory.appendingPathComponent("\(name).ttf")
            if !fileManager.fileExists(atPath: target.path) {
                try? fileManager.copyItem(at: source, to: target)
            }
        }
        return directory.path
    }()

    func command(_ values: String...) {
        guard let mpv else { return }
        var cStrings: [UnsafePointer<CChar>?] = values.map { value in
            guard let pointer = strdup(value) else { return nil }
            return UnsafePointer(pointer)
        }
        cStrings.append(nil)
        defer { cStrings.dropLast().forEach { pointer in
            if let pointer { free(UnsafeMutablePointer(mutating: pointer)) }
        } }
        _ = mpv_command(mpv, &cStrings)
    }

    func setOption(_ mpv: OpaquePointer, _ name: String, _ value: String) {
        _ = mpv_set_option_string(mpv, name, value)
    }

    func setOption(_ mpv: OpaquePointer, _ name: String, format: mpv_format, value: inout Int64) {
        _ = mpv_set_option(mpv, name, format, &value)
    }
}
