import AVKit
import SwiftUI
import UniformTypeIdentifiers

private final class MediaTimeObservation {
    let player: AVPlayer
    let token: Any
    init(player: AVPlayer, token: Any) {
        self.player = player
        self.token = token
    }
    deinit { player.removeTimeObserver(token) }
}

/// Hides alternate audio tracks from AVKit, which otherwise adds its own Audio menu to the player.
/// The default track still plays.
private final class SingleAudioTrackAsset: AVURLAsset, @unchecked Sendable {
    override func mediaSelectionGroup(
        forMediaCharacteristic characteristic: AVMediaCharacteristic
    ) -> AVMediaSelectionGroup? {
        characteristic == .audible ? nil : super.mediaSelectionGroup(forMediaCharacteristic: characteristic)
    }
    override func loadMediaSelectionGroup(
        for characteristic: AVMediaCharacteristic,
        completionHandler: @escaping @Sendable (AVMediaSelectionGroup?, Error?) -> Void
    ) {
        if characteristic == .audible {
            completionHandler(nil, nil)
        } else {
            super.loadMediaSelectionGroup(for: characteristic, completionHandler: completionHandler)
        }
    }
}

@MainActor final class ChatMediaPlayer: ObservableObject {
    static let playbackRates: [Float] = [0.5, 0.75, 1, 1.25, 1.5, 1.75, 2]
    static func title(forRate rate: Float, strings: ChatStrings) -> String {
        rate == 1 ? strings("Normal") : "\(rate.formatted())×"
    }

    @Published private(set) var player: AVPlayer?
    @Published private(set) var playing = false
    @Published private(set) var isMuted = false
    /// Chosen speed. Kept across pause, seek and reload so playback always resumes at it.
    @Published private(set) var playbackRate: Float = 1
    @Published private(set) var elapsed: Double = 0
    @Published private(set) var duration: Double = 0
    @Published private(set) var failed = false
    @Published private(set) var videoAspectRatio: CGFloat?
    private var timeObservation: MediaTimeObservation?
    private var statusObserver: NSKeyValueObservation?
    private var playbackObserver: NSKeyValueObservation?
    private var presentationSizeObserver: NSKeyValueObservation?
    private var source: URL?

    static func safeURL(_ value: String) -> URL? {
        guard let url = URL(string: value), url.isHTTP else { return nil }
        return url
    }
    func load(_ value: String, force: Bool = false, isVideo: Bool = false) {
        guard let url = Self.safeURL(value) else {
            dispose()
            failed = true
            return
        }
        if !force, source == url, player != nil { return }
        dispose()
        source = url
        failed = false
        elapsed = 0
        duration = 0
        isMuted = false
        videoAspectRatio = nil
        let item = AVPlayerItem(asset: isVideo ? SingleAudioTrackAsset(url: url) : AVURLAsset(url: url))
        let player = AVPlayer(playerItem: item)
        if #available(iOS 16.0, macOS 13.0, *) { player.defaultRate = playbackRate }
        self.player = player
        statusObserver = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            Task { @MainActor in
                guard let self, self.player?.currentItem === item else { return }
                self.failed = item.status == .failed
                self.updateDuration(item)
            }
        }
        presentationSizeObserver = item.observe(\.presentationSize, options: [.initial, .new]) { [weak self] item, _ in
            let size = item.presentationSize
            let aspectRatio = size.width / size.height
            Task { @MainActor in
                guard let self, self.player?.currentItem === item,
                    size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0,
                    aspectRatio.isFinite, aspectRatio > 0
                else { return }
                self.videoAspectRatio = aspectRatio
            }
        }
        playbackObserver = player.observe(\.timeControlStatus, options: [.initial, .new]) {
            [weak self] observed, _ in
            Task { @MainActor in
                guard let self, self.player === observed else { return }
                self.playing = observed.timeControlStatus != .paused
            }
        }
        let token = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main
        ) {
            [weak self, weak player] time in
            Task { @MainActor in
                guard let self, let player, self.player === player else { return }
                self.elapsed = time.seconds.isFinite ? max(0, time.seconds) : 0
                if let item = player.currentItem { self.updateDuration(item) }
            }
        }
        timeObservation = MediaTimeObservation(player: player, token: token)
    }
    func toggle() {
        guard !failed, let player else { return }
        if playing {
            player.pause()
            playing = false
        } else {
            if duration > 0, elapsed >= duration - 0.1 { player.seek(to: .zero) }
            // A nonzero rate starts playback; `play()` would reset the speed to 1x.
            player.rate = playbackRate
            playing = true
        }
    }
    func seek(_ seconds: Double) {
        guard duration > 0, seconds.isFinite else { return }
        player?.seek(to: CMTime(seconds: min(duration, max(0, seconds)), preferredTimescale: 600))
    }
    func setPlaybackRate(_ rate: Float) {
        guard rate.isFinite, rate > 0 else { return }
        playbackRate = rate
        // AVKit's own play button starts at the default rate.
        if #available(iOS 16.0, macOS 13.0, *) { player?.defaultRate = rate }
        // Setting the rate on a paused player would start it.
        if playing { player?.rate = rate }
    }
    func toggleMuted() {
        guard let player else { return }
        isMuted.toggle()
        player.isMuted = isMuted
    }
    func pause() {
        player?.pause()
        playing = false
    }
    func dispose() {
        player?.pause()
        timeObservation = nil
        statusObserver = nil
        playbackObserver = nil
        presentationSizeObserver = nil
        player?.replaceCurrentItem(with: nil)
        player = nil
        source = nil
        playing = false
        isMuted = false
        videoAspectRatio = nil
        videoAspectRatio = nil
    }
    private func updateDuration(_ item: AVPlayerItem) {
        let value = item.duration.seconds
        duration = value.isFinite ? max(0, value) : 0
    }
}

#if os(iOS)
    private final class VideoMenuButton: UIButton {
        private(set) var isMenuOpen = false

        override func contextMenuInteraction(
            _ interaction: UIContextMenuInteraction, willDisplayMenuFor configuration: UIContextMenuConfiguration,
            animator: UIContextMenuInteractionAnimating?
        ) {
            super.contextMenuInteraction(interaction, willDisplayMenuFor: configuration, animator: animator)
            isMenuOpen = true
        }
        override func contextMenuInteraction(
            _ interaction: UIContextMenuInteraction, willEndFor configuration: UIContextMenuConfiguration,
            animator: UIContextMenuInteractionAnimating?
        ) {
            super.contextMenuInteraction(interaction, willEndFor: configuration, animator: animator)
            isMenuOpen = false
        }
    }

    /// Sits in AVKit's `contentOverlayView` to follow the video between inline and fullscreen, and keeps
    /// the menu button beside the scrubber inline, or just above it in fullscreen where AVKit doesn't let
    /// the scrubber be shortened. The button itself goes above AVKit's dimming layer, so its colors match
    /// the other controls, and it shows and hides with them.
    private final class VideoMenuTracker: UIView {
        /// Room to reserve at the trailing edge of AVKit's inline controls.
        static let inlineTrailingInset: CGFloat = 54

        let button = VideoMenuButton(type: .system)
        weak var playerView: UIView?
        private var isShown = false
        private var timer: Timer?
        private var checksWithoutControls = 0

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            button.alpha = 0
        }
        required init?(coder: NSCoder) { nil }
        deinit { timer?.invalidate() }

        /// iOS has no callback for AVKit's controls appearing or fading, so check while on screen.
        override func didMoveToWindow() {
            super.didMoveToWindow()
            timer?.invalidate()
            timer = nil
            guard window != nil else { return }
            let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.update() }
            }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }
        override func layoutSubviews() {
            super.layoutSubviews()
            placeButton()
        }

        private func update() {
            placeButton()
            guard let host = button.superview else { return }
            var visible = button.isMenuOpen || containsControl(in: host, visibleOnly: true)
            if visible {
                checksWithoutControls = 0
            } else if !containsControl(in: host, visibleOnly: false) {
                // Controls load shortly after the player. If none ever turn up, AVKit has changed how
                // it draws them, so keep the menu reachable.
                checksWithoutControls += 1
                visible = checksWithoutControls > 30
            }
            guard visible != isShown else { return }
            isShown = visible
            UIView.animate(withDuration: 0.2, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                self.button.alpha = visible ? 1 : 0
            }
        }

        private func placeButton() {
            guard window != nil, let playerView else { return }
            let isInline = isDescendant(of: playerView)
            let host = isInline ? playerView : fullscreenView
            if button.superview !== host {
                // Fades back in with the controls once the transition settles.
                button.layer.removeAllAnimations()
                button.alpha = 0
                isShown = false
                host.addSubview(button)
                applyMaterial(isInline: isInline)
            } else if host.subviews.last !== button {
                host.bringSubviewToFront(button)
            }
            let frame: CGRect
            if isInline {
                // Matches the height and bottom margin of the inline scrubber.
                frame = CGRect(x: host.bounds.width - 46, y: host.bounds.height - 43, width: 38, height: 38)
            } else {
                let insets = host.window?.safeAreaInsets ?? .zero
                frame = CGRect(
                    x: host.bounds.width - max(insets.right, 22) - 44,
                    y: host.bounds.height - insets.bottom - 100, width: 44, height: 44)
            }
            if button.frame != frame { button.frame = frame }
        }

        /// SF Symbols has no vertical ellipsis.
        private static let verticalEllipsis: UIImage? = {
            let symbol = UIImage(
                systemName: "ellipsis",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold))
            guard let symbol else { return nil }
            let size = CGSize(width: symbol.size.height, height: symbol.size.width)
            return UIGraphicsImageRenderer(size: size).image { context in
                context.cgContext.translateBy(x: size.width / 2, y: size.height / 2)
                context.cgContext.rotate(by: .pi / 2)
                symbol.draw(at: CGPoint(x: -symbol.size.width / 2, y: -symbol.size.height / 2))
            }.withRenderingMode(.alwaysTemplate)
        }()

        /// Matches AVKit's controls, which are blurred dark gray inline and glass in fullscreen.
        private func applyMaterial(isInline: Bool) {
            var configuration = UIButton.Configuration.plain()
            configuration.background.visualEffect = UIBlurEffect(style: .systemUltraThinMaterialDark)
            #if compiler(>=6.2)
                if #available(iOS 26.0, *), !isInline { configuration = .glass() }
            #endif
            configuration.image = Self.verticalEllipsis
            configuration.baseForegroundColor = .white
            configuration.cornerStyle = .capsule
            configuration.contentInsets = .zero
            configuration.showsActivityIndicator = button.configuration?.showsActivityIndicator ?? false
            button.configuration = configuration
        }

        /// AVKit moves the video into a separate presentation for fullscreen. This is that
        /// presentation's content, one level below the container UIKit adds to the window.
        private var fullscreenView: UIView {
            var view: UIView = self
            while let parent = view.superview, let grandparent = parent.superview, !(grandparent is UIWindow) {
                view = parent
            }
            return view
        }

        private func containsControl(in view: UIView, visibleOnly: Bool) -> Bool {
            if view === button || (visibleOnly && (view.isHidden || view.alpha < 0.01)) { return false }
            if view is UIControl { return true }
            return view.subviews.contains { containsControl(in: $0, visibleOnly: visibleOnly) }
        }
    }

    /// AVKit's player with its own menu entries turned off and ours added.
    private struct NativeVideoControls: UIViewControllerRepresentable {
        let player: AVPlayer
        let url: URL?
        let playbackRate: Float
        let strings: ChatStrings
        let onSelectRate: (Float) -> Void
        let onDownloadFailed: (Bool) -> Void
        let onFullscreenChanged: (Bool) -> Void

        func makeCoordinator() -> Coordinator { Coordinator(self) }

        func makeUIViewController(context: Context) -> AVPlayerViewController {
            let controller = AVPlayerViewController()
            controller.player = player
            controller.showsPlaybackControls = true
            controller.delegate = context.coordinator
            if #available(iOS 16.0, *) {
                controller.speeds = []
                controller.allowsVideoFrameAnalysis = false
            }
            context.coordinator.installButton(in: controller)
            return controller
        }
        func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
            if controller.player !== player { controller.player = player }
            controller.delegate = context.coordinator
            context.coordinator.update(self)
        }
        static func dismantleUIViewController(_ controller: AVPlayerViewController, coordinator: Coordinator) {
            controller.delegate = nil
            coordinator.cancelDownload()
        }

        @MainActor final class Coordinator: NSObject, AVPlayerViewControllerDelegate {
            private struct MenuState: Equatable {
                let playbackRate: Float
                let isDownloading: Bool
                let strings: ChatStrings
            }
            private var parent: NativeVideoControls
            private let tracker = VideoMenuTracker()
            private var button: VideoMenuButton { tracker.button }
            private var menuState: MenuState?
            private var downloadTask: Task<Void, Never>?

            init(_ parent: NativeVideoControls) {
                self.parent = parent
            }

            func update(_ parent: NativeVideoControls) {
                if parent.url != self.parent.url { cancelDownload() }
                self.parent = parent
                refreshMenu()
            }

            func installButton(in controller: AVPlayerViewController) {
                guard let container = controller.contentOverlayView else { return }
                // AVKit's controls are dark whatever the chat's appearance.
                button.overrideUserInterfaceStyle = .dark
                button.showsMenuAsPrimaryAction = true
                if #available(iOS 16.0, *) { button.preferredMenuElementOrder = .fixed }
                tracker.playerView = controller.view
                tracker.frame = container.bounds
                tracker.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                container.addSubview(tracker)
                controller.additionalSafeAreaInsets.right = VideoMenuTracker.inlineTrailingInset
                refreshMenu()
            }

            /// Rebuilds only on a real change: SwiftUI updates twice a second during playback, and
            /// replacing the menu would collapse it while open.
            private func refreshMenu() {
                let strings = parent.strings
                let state = MenuState(
                    playbackRate: parent.playbackRate, isDownloading: downloadTask != nil, strings: strings)
                guard state != menuState else { return }
                menuState = state
                let speeds = ChatMediaPlayer.playbackRates.map { rate in
                    UIAction(
                        title: ChatMediaPlayer.title(forRate: rate, strings: strings),
                        state: rate == state.playbackRate ? .on : .off
                    ) { [weak self] _ in self?.parent.onSelectRate(rate) }
                }
                button.menu = UIMenu(children: [
                    UIAction(
                        title: strings("Download"), image: UIImage(systemName: "arrow.down.to.line"),
                        attributes: state.isDownloading ? .disabled : []
                    ) { [weak self] _ in self?.download() },
                    UIMenu(
                        title: strings("Playback Speed"), image: UIImage(systemName: "speedometer"),
                        options: .singleSelection, children: speeds),
                ])
                button.configuration?.showsActivityIndicator = state.isDownloading
                button.accessibilityLabel = strings(
                    state.isDownloading ? "Downloading video" : "More video options")
            }

            private func download() {
                guard downloadTask == nil, let url = parent.url else { return }
                parent.onDownloadFailed(false)
                downloadTask = Task { [weak self] in
                    do {
                        let file = try await ChatMediaDownload.download(url, kind: .video)
                        guard !Task.isCancelled else { return }
                        await self?.share(file)
                    } catch {
                        guard !Task.isCancelled else { return }
                        self?.parent.onDownloadFailed(true)
                    }
                    guard !Task.isCancelled else { return }
                    self?.downloadTask = nil
                    self?.refreshMenu()
                }
                refreshMenu()
            }

            func cancelDownload() {
                downloadTask?.cancel()
                downloadTask = nil
                refreshMenu()
            }

            /// Presented with UIKit because a SwiftUI sheet can't appear above AVKit's fullscreen player.
            private func share(_ file: URL) async {
                button.contextMenuInteraction?.dismissMenu()
                // A menu or fullscreen transition may still be finishing.
                for _ in 0..<20 {
                    guard !Task.isCancelled else { return }
                    if let presenter = presenter() {
                        let sheet = UIActivityViewController(activityItems: [file], applicationActivities: nil)
                        // Saving to Photos crashes a host app that has no usage description.
                        if Bundle.main.object(forInfoDictionaryKey: "NSPhotoLibraryAddUsageDescription") == nil {
                            sheet.excludedActivityTypes = [.saveToCameraRoll]
                        }
                        sheet.popoverPresentationController?.sourceView = button
                        sheet.popoverPresentationController?.sourceRect = button.bounds
                        presenter.present(sheet, animated: true)
                        return
                    }
                    try? await Task.sleep(nanoseconds: 150_000_000)
                }
            }

            /// The topmost view controller, or nil while a transition is in progress.
            private func presenter() -> UIViewController? {
                guard var top = button.window?.rootViewController else { return nil }
                while let next = top.presentedViewController {
                    if next.isBeingDismissed || next.isBeingPresented { return nil }
                    top = next
                }
                return top
            }

            private func fullscreenChanged(_ isPresented: Bool) {
                parent.onFullscreenChanged(isPresented)
            }

            func playerViewController(
                _ playerViewController: AVPlayerViewController,
                willBeginFullScreenPresentationWithAnimationCoordinator coordinator: UIViewControllerTransitionCoordinator
            ) {
                fullscreenChanged(true)
                coordinator.animate(alongsideTransition: nil) { [weak self] context in
                    if context.isCancelled { self?.fullscreenChanged(false) }
                }
            }

            func playerViewController(
                _ playerViewController: AVPlayerViewController,
                willEndFullScreenPresentationWithAnimationCoordinator coordinator: UIViewControllerTransitionCoordinator
            ) {
                coordinator.animate(alongsideTransition: nil) { [weak self] context in
                    if !context.isCancelled { self?.fullscreenChanged(false) }
                }
            }
        }
    }
#endif

struct InlineVideoPlayer: View {
    let media: MediaContent
    var displayCaption: String? = nil
    var presentation: ChatPresentationState? = nil
    @StateObject private var model = ChatMediaPlayer()
    @State private var downloadFailed = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.chatStrings) private var strings
    @Environment(\.chatTheme) private var chatTheme

    private var assistantSurface: Color {
        Color(hexString: chatTheme?.assistantBubbleColor ?? "#F1F5F9")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if model.failed {
                Text(strings("Unable to play this media.")).font(.caption)
                if ChatMediaPlayer.safeURL(media.url) != nil {
                    Button(strings("Retry")) { model.load(media.url, force: true, isVideo: true) }
                }
            } else if let player = model.player {
                controls(player)
                    .frame(maxWidth: .infinity)
                    .aspectRatio(model.videoAspectRatio ?? (16.0 / 9.0), contentMode: .fit)
                    .cornerRadius(10)
            } else {
                ProgressView()
            }
            if downloadFailed {
                Text(strings("Unable to download this video.")).font(.caption)
            }
            if let caption = displayCaption ?? media.caption ?? media.alt { Text(caption).templateBody() }
        }.templateCard(
            padding: 0,
            backgroundColor: assistantSurface,
            borderColor: assistantSurface,
            cornerRadius: 0
        )
            .task(id: media.url) { model.load(media.url, isVideo: true) }
            .onChange(of: media.url) { _ in downloadFailed = false }
            .onAppear {
                if presentation?.isVideoFullscreenPresented == true {
                    presentation?.setVideoFullscreenPresented(false)
                }
            }
            .onDisappear {
                if presentation?.isVideoFullscreenPresented != true { model.dispose() }
            }
            .onChange(of: scenePhase) { if $0 != .active { model.pause() } }
    }
    @ViewBuilder private func controls(_ player: AVPlayer) -> some View {
        #if os(iOS)
            NativeVideoControls(
                player: player, url: ChatMediaPlayer.safeURL(media.url),
                playbackRate: model.playbackRate, strings: strings,
                onSelectRate: model.setPlaybackRate,
                onDownloadFailed: { downloadFailed = $0 },
                onFullscreenChanged: { presentation?.setVideoFullscreenPresented($0) }
            )
        #else
            VideoPlayer(player: player)
        #endif
    }
}

enum ChatMediaDownload {
    enum Kind {
        case audio, video
        var fallbackName: String { self == .audio ? "audio" : "video" }
        var fallbackExtension: String { self == .audio ? "mp3" : "mp4" }
    }

    /// Downloads into a unique temporary folder, keeping a readable name for the share sheet.
    static func download(_ url: URL, kind: Kind, session: URLSession = .shared) async throws -> URL {
        let (temporary, response) = try await session.download(from: url)
        let files = FileManager.default
        do {
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                throw URLError(.badServerResponse)
            }
            let name = filename(suggested: response.suggestedFilename, mimeType: response.mimeType, kind: kind)
            // An HLS link returns a text playlist, not the media itself.
            guard !["m3u8", "m3u"].contains((name as NSString).pathExtension.lowercased()),
                response.mimeType?.lowercased().contains("mpegurl") != true
            else { throw URLError(.cannotDecodeContentData) }
            let folder = files.temporaryDirectory
                .appendingPathComponent("ArtemisMedia-\(UUID().uuidString)", isDirectory: true)
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            let destination = folder.appendingPathComponent(name)
            try files.moveItem(at: temporary, to: destination)
            return destination
        } catch {
            try? files.removeItem(at: temporary)
            throw error
        }
    }

    static func filename(suggested: String?, mimeType: String?, kind: Kind) -> String {
        // The name is server-controlled, so keep only its last path component.
        var name = ((suggested ?? "") as NSString).lastPathComponent
        if name.isEmpty || name == "/" || name == "." || name == ".." { name = kind.fallbackName }
        if (name as NSString).pathExtension.isEmpty {
            let type = mimeType.flatMap { UTType(mimeType: $0) }
            name += "." + (type?.preferredFilenameExtension ?? kind.fallbackExtension)
        }
        return name
    }
}

#if os(iOS)
    private struct SharedAudioFile: Identifiable {
        let url: URL
        var id: URL { url }
    }

    private struct AudioShareSheet: UIViewControllerRepresentable {
        let url: URL
        let onFinish: () -> Void

        func makeUIViewController(context: Context) -> UIActivityViewController {
            let controller = UIActivityViewController(activityItems: [url], applicationActivities: nil)
            controller.completionWithItemsHandler = { activity, completed, _, _ in
                // Backing out of a single activity returns to the share sheet, so keep it open.
                if completed || activity == nil { onFinish() }
            }
            return controller
        }
        func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
    }

    extension View {
        @ViewBuilder fileprivate func shareSheetDetents() -> some View {
            if #available(iOS 16.0, *) {
                presentationDetents([.medium, .large])
            } else {
                self
            }
        }
    }
#endif

/// Equatable so the player's twice-a-second time updates don't rebuild, and collapse, an open menu.
private struct AudioOptionsMenu: View, Equatable {
    let url: String
    let playbackRate: Float
    let isDownloading: Bool
    let foreground: Color
    let onDownload: () -> Void
    let onSelectRate: (Float) -> Void
    @Environment(\.chatStrings) private var strings

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.url == rhs.url && lhs.playbackRate == rhs.playbackRate
            && lhs.isDownloading == rhs.isDownloading && lhs.foreground == rhs.foreground
    }

    var body: some View {
        Menu {
            #if os(iOS)
                Button(action: onDownload) {
                    Label(strings("Download"), systemImage: "arrow.down.to.line")
                }
                .disabled(isDownloading)
            #endif
            Menu {
                Picker(
                    strings("Playback Speed"), selection: Binding(get: { playbackRate }, set: onSelectRate)
                ) {
                    ForEach(ChatMediaPlayer.playbackRates, id: \.self) { rate in
                        Text(ChatMediaPlayer.title(forRate: rate, strings: strings)).tag(rate)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: {
                Label(strings("Playback Speed"), systemImage: "speedometer")
            }
        } label: {
            Group {
                if isDownloading {
                    ProgressView()
                } else {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(foreground)
                        .rotationEffect(.degrees(90))
                }
            }
            .frame(width: 24, height: 40)
        }
        .accessibilityLabel(strings(isDownloading ? "Downloading audio" : "More audio options"))
    }
}

struct InlineAudioPlayer: View {
    let media: MediaContent
    @StateObject private var model = ChatMediaPlayer()
    @State private var downloadTask: Task<Void, Never>?
    @State private var downloadFailed = false
    #if os(iOS)
        @State private var sharedFile: SharedAudioFile?
    #endif
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.chatStrings) private var strings
    @Environment(\.chatTheme) private var chatTheme

    private var assistantSurface: Color {
        Color(hexString: chatTheme?.assistantBubbleColor ?? "#F1F5F9")
    }
    private var controlForeground: Color {
        Color(hexString: chatTheme?.textColor ?? "#202124")
    }
    private var displayCaption: String? {
        guard let caption = media.caption?.templateTrimmed, !caption.isEmpty else { return nil }
        return caption
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if model.failed {
                Text(strings("Unable to play this media."))
                    .font(.caption)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if ChatMediaPlayer.safeURL(media.url) != nil {
                    Button(strings("Retry")) { model.load(media.url, force: true) }
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                HStack(spacing: 8) {
                    Button(action: model.toggle) {
                        Image(systemName: model.playing ? "pause.fill" : "play.fill")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(controlForeground)
                            .frame(width: 30, height: 40)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(strings(model.playing ? "Pause" : "Play"))

                    Text(time(model.elapsed) + " / " + time(model.duration))
                        .font(chatTheme?.font(size: 14, weight: .medium) ?? .system(size: 14, weight: .medium))
                        .foregroundStyle(controlForeground)
                        .monospacedDigit()
                        .fixedSize()

                    Slider(
                        value: Binding(get: { min(model.elapsed, max(1, model.duration)) }, set: model.seek),
                        in: 0...max(1, model.duration)
                    ).disabled(model.duration <= 0)
                        .tint(Color(hexString: "#606060"))
                        .frame(minWidth: 40)
                        .accessibilityLabel(strings("Playback position"))

                    Button(action: model.toggleMuted) {
                        Image(systemName: model.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                            .font(.system(size: 18, weight: .medium))
                            .foregroundStyle(controlForeground)
                            .frame(width: 28, height: 40)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(strings(model.isMuted ? "Unmute" : "Mute"))

                    AudioOptionsMenu(
                        url: media.url, playbackRate: model.playbackRate,
                        isDownloading: downloadTask != nil, foreground: controlForeground,
                        onDownload: download, onSelectRate: model.setPlaybackRate
                    )
                    .equatable()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity)
                .background(Color(hexString: "#F1F3F4"))
                .clipShape(Capsule())
            }

            if downloadFailed {
                Text(strings("Unable to download this audio."))
                    .font(.caption)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if let displayCaption {
                Text(displayCaption)
                    .templateBody()
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }.templateCard(padding: 0,backgroundColor: assistantSurface, borderColor: assistantSurface, cornerRadius: 0)
            .task(id: media.url) { model.load(media.url) }
            .onChange(of: media.url) { _ in cancelDownload() }
            .onDisappear {
                cancelDownload()
                model.dispose()
            }
            .onChange(of: scenePhase) { if $0 != .active { model.pause() } }
            #if os(iOS)
                .sheet(item: $sharedFile) { file in
                    AudioShareSheet(url: file.url) { sharedFile = nil }
                        .shareSheetDetents()
                        .ignoresSafeArea()
                }
            #endif
    }
    private func download() {
        #if os(iOS)
            guard downloadTask == nil, let url = ChatMediaPlayer.safeURL(media.url) else { return }
            downloadFailed = false
            downloadTask = Task {
                do {
                    let file = try await ChatMediaDownload.download(url, kind: .audio)
                    guard !Task.isCancelled else { return }
                    sharedFile = SharedAudioFile(url: file)
                } catch {
                    guard !Task.isCancelled else { return }
                    downloadFailed = true
                }
                downloadTask = nil
            }
        #endif
    }
    private func cancelDownload() {
        downloadTask?.cancel()
        downloadTask = nil
        downloadFailed = false
    }
    private func time(_ seconds: Double) -> String {
        let value = Int(seconds.isFinite ? min(86_400_000, max(0, seconds)) : 0)
        return String(format: "%d:%02d", value / 60, value % 60)
    }
}
