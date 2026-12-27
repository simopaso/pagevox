import AVFoundation
import MediaPlayer
import UIKit

/// The two ways the trial can speak, switchable while it reads, because which of
/// them keeps going with the screen locked is the question the trial is for.
enum SpeechEngine: String, CaseIterable, Identifiable {
    /// AVSpeechSynthesizer.speak: the system plays the voice itself. Simplest, but
    /// developers report it pausing at screen lock and the app not counting as
    /// "now playing" between utterances.
    case direct = "Direct"
    /// AVSpeechSynthesizer.write into the app's own AVAudioEngine. The app is then
    /// an ordinary audio player as far as iOS is concerned, the engine keeps
    /// running between sentences, and the lock screen has something to control:
    /// the iPhone counterpart of the Android app's silent track.
    case rendered = "Rendered"
    var id: String { rawValue }
}

/// The converter for one utterance, owned by its write callback, which runs on the
/// synthesizer's own queue.
private final class RenderState {
    var converter: AVAudioConverter?
}

@MainActor
final class Narrator: NSObject, ObservableObject {
    @Published private(set) var sentences: [String] = []
    @Published private(set) var index = 0
    @Published private(set) var isPlaying = false
    @Published private(set) var log: [String] = []
    @Published var engineMode: SpeechEngine = .rendered {
        didSet {
            guard oldValue != engineMode else { return }
            note("Speech: \(engineMode.rawValue)")
            if isPlaying {
                halt()
                speakCurrent()
            }
        }
    }

    private(set) var pageURL: String?
    private var title = ""
    private var host = ""
    private var language: String?
    // Characters before each sentence, for the lock screen's estimated progress.
    private var charOffsets: [Int] = []
    private var totalChars = 0

    private let synthesizer = AVSpeechSynthesizer()
    private var directUtterance: AVSpeechUtterance?
    // Bumped by every stop, so callbacks still on their way from a stopped
    // utterance (there are several per sentence in rendered mode) do nothing.
    private var generation = 0
    private var pausedByInterruption = false

    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private var playerFormat: AVAudioFormat?
    private var pendingBuffers = 0
    private var buffersThisSentence = 0
    private var renderFinished = false
    private var observers: [NSObjectProtocol] = []

    private static let charsPerSecond = 14.0
    private static let clock: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()
    private static let artwork = makeArtwork()

    override init() {
        super.init()
        synthesizer.delegate = self
        engine.attach(player)
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget(handler: Narrator.command(self, "play") { $0.play() })
        center.pauseCommand.addTarget(handler: Narrator.command(self, "pause") { $0.pause() })
        center.togglePlayPauseCommand.addTarget(handler: Narrator.command(self, "play/pause") {
            $0.isPlaying ? $0.pause() : $0.play()
        })
        center.nextTrackCommand.addTarget(handler: Narrator.command(self, "next") { $0.skip(by: 1) })
        center.previousTrackCommand.addTarget(handler: Narrator.command(self, "previous") { $0.skip(by: -1) })
        observeSystem()
        note("Started")
    }

    // MARK: - Controls

    func load(url: String, title: String, language: String?, sentences: [String]) {
        stop()
        pageURL = url
        self.title = title
        host = URL(string: url)?.host ?? ""
        self.language = language
        self.sentences = sentences
        var offsets: [Int] = []
        var total = 0
        for s in sentences {
            offsets.append(total)
            total += s.count
        }
        charOffsets = offsets
        totalChars = total
        index = 0
        note("Loaded \(sentences.count) sentences, language \(language ?? "not given")")
        updateNowPlaying()
    }

    func play() {
        guard !sentences.isEmpty else { return }
        pausedByInterruption = false
        if index >= sentences.count { index = 0 }
        activateSession()
        isPlaying = true
        speakCurrent()
    }

    func pause() {
        guard isPlaying else { return }
        isPlaying = false
        halt()
        engine.pause()
        note("Paused at \(index + 1) (\(stateName))")
        updateNowPlaying()
    }

    func skip(by delta: Int) {
        guard !sentences.isEmpty else { return }
        index = min(max(index + delta, 0), sentences.count - 1)
        if isPlaying {
            halt()
            speakCurrent()
        } else {
            updateNowPlaying()
        }
    }

    func stop() {
        isPlaying = false
        halt()
    }

    func note(_ message: String) {
        log.append("\(Self.clock.string(from: Date())) \(message)")
        if log.count > 500 { log.removeFirst(log.count - 500) }
    }

    // MARK: - Speaking

    private func activateSession() {
        do {
            let session = AVAudioSession.sharedInstance()
            // .playback with no mixing options is what makes this the "now playing"
            // app; ducking others is reported to stop that.
            try session.setCategory(.playback, mode: .spokenAudio, options: [])
            try session.setActive(true)
        } catch {
            note("Audio session failed: \(error.localizedDescription)")
        }
    }

    /// Stops whatever is speaking without moving the position.
    private func halt() {
        generation += 1
        directUtterance = nil
        synthesizer.stopSpeaking(at: .immediate)
        if playerFormat != nil { player.stop() }
        pendingBuffers = 0
        renderFinished = false
    }

    private func speakCurrent() {
        guard isPlaying, index < sentences.count else { return }
        note("Sentence \(index + 1)/\(sentences.count), \(engineMode.rawValue), \(stateName)")
        updateNowPlaying()
        let utterance = AVSpeechUtterance(string: sentences[index])
        if let language, let voice = AVSpeechSynthesisVoice(language: language) {
            utterance.voice = voice
        }
        switch engineMode {
        case .direct:
            directUtterance = utterance
            synthesizer.speak(utterance)
        case .rendered:
            pendingBuffers = 0
            buffersThisSentence = 0
            renderFinished = false
            synthesizer.write(utterance, toBufferCallback: Narrator.bufferHandler(for: self, generation: generation))
        }
    }

    private func sentenceFinished() {
        guard isPlaying else { return }
        if index + 1 < sentences.count {
            index += 1
            speakCurrent()
        } else {
            note("Finished the page")
            isPlaying = false
            halt()
            engine.pause()
            index = 0
            updateNowPlaying()
        }
    }

    // MARK: - Rendered mode

    private func schedule(_ buffer: AVAudioPCMBuffer, _ gen: Int) {
        guard gen == generation, isPlaying else { return }
        if playerFormat != buffer.format {
            if engine.isRunning { engine.stop() }
            if playerFormat != nil { engine.disconnectNodeOutput(player) }
            engine.connect(player, to: engine.mainMixerNode, format: buffer.format)
            playerFormat = buffer.format
        }
        if !engine.isRunning {
            do {
                engine.prepare()
                try engine.start()
            } catch {
                note("Audio engine failed: \(error.localizedDescription)")
                return
            }
        }
        pendingBuffers += 1
        buffersThisSentence += 1
        player.scheduleBuffer(
            buffer,
            completionCallbackType: .dataPlayedBack,
            completionHandler: Narrator.playedHandler(for: self, generation: gen)
        )
        if !player.isPlaying { player.play() }
    }

    private func bufferPlayed(_ gen: Int) {
        guard gen == generation else { return }
        pendingBuffers -= 1
        if renderFinished && pendingBuffers <= 0 { sentenceFinished() }
    }

    private func renderDone(_ gen: Int) {
        guard gen == generation else { return }
        renderFinished = true
        if buffersThisSentence == 0 { note("The voice rendered nothing for this sentence") }
        if pendingBuffers <= 0 { sentenceFinished() }
    }

    // The closures handed to AVFoundation are made in nonisolated functions so they
    // aren't main-actor closures: they're called on AVFoundation's own threads, and
    // every one of them hops to the main queue before touching any state.

    nonisolated static func onMain(_ work: @escaping @MainActor () -> Void) {
        DispatchQueue.main.async { MainActor.assumeIsolated { work() } }
    }

    nonisolated private static func bufferHandler(
        for narrator: Narrator,
        generation: Int
    ) -> AVSpeechSynthesizer.BufferCallback {
        let state = RenderState()
        return { [weak narrator] buffer in
            guard let pcm = buffer as? AVAudioPCMBuffer else { return }
            if pcm.frameLength == 0 {
                // The empty buffer is how write() says the utterance is complete.
                onMain { narrator?.renderDone(generation) }
                return
            }
            guard let playable = convert(pcm, state) else { return }
            onMain { narrator?.schedule(playable, generation) }
        }
    }

    /// The voice hands over 16-bit samples in a buffer it may reuse; the player
    /// wants float. Converting also makes the copy.
    nonisolated private static func convert(_ pcm: AVAudioPCMBuffer, _ state: RenderState) -> AVAudioPCMBuffer? {
        let source = pcm.format
        guard let target = AVAudioFormat(standardFormatWithSampleRate: source.sampleRate,
                                         channels: source.channelCount) else { return nil }
        if state.converter == nil || state.converter?.inputFormat != source {
            state.converter = AVAudioConverter(from: source, to: target)
        }
        guard let converter = state.converter,
              let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: pcm.frameLength) else { return nil }
        do {
            try converter.convert(to: out, from: pcm)
        } catch {
            return nil
        }
        return out
    }

    nonisolated private static func playedHandler(
        for narrator: Narrator,
        generation: Int
    ) -> AVAudioPlayerNodeCompletionHandler {
        return { @Sendable [weak narrator] _ in
            onMain { narrator?.bufferPlayed(generation) }
        }
    }

    nonisolated private static func command(
        _ narrator: Narrator,
        _ name: String,
        _ action: @escaping @MainActor (Narrator) -> Void
    ) -> (MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus {
        return { [weak narrator] _ in
            onMain {
                guard let narrator else { return }
                narrator.note("Lock screen: \(name)")
                action(narrator)
            }
            return .success
        }
    }

    // MARK: - System events

    private func observeSystem() {
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: AVAudioSession.interruptionNotification,
                                        object: nil, queue: .main) { [weak self] n in
            let raw = n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let type = raw.flatMap(AVAudioSession.InterruptionType.init(rawValue:))
            let options = AVAudioSession.InterruptionOptions(
                rawValue: n.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
            Narrator.onMain { self?.interrupted(type, options) }
        })
        observers.append(nc.addObserver(forName: AVAudioSession.routeChangeNotification,
                                        object: nil, queue: .main) { [weak self] n in
            let raw = n.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            let reason = raw.flatMap(AVAudioSession.RouteChangeReason.init(rawValue:))
            Narrator.onMain { self?.routeChanged(reason) }
        })
        observers.append(nc.addObserver(forName: .AVAudioEngineConfigurationChange,
                                        object: engine, queue: .main) { [weak self] _ in
            Narrator.onMain { self?.engineReconfigured() }
        })
        // Not used for anything but the log: they say when the screen locked and
        // when the app went to the background, next to what speech was doing.
        let events: [(Notification.Name, String)] = [
            (UIApplication.protectedDataWillBecomeUnavailableNotification, "Screen locked"),
            (UIApplication.protectedDataDidBecomeAvailableNotification, "Screen unlocked"),
            (UIApplication.didEnterBackgroundNotification, "App in background"),
            (UIApplication.willEnterForegroundNotification, "App in foreground"),
        ]
        for (name, text) in events {
            observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Narrator.onMain { self?.note(text) }
            })
        }
    }

    private func interrupted(_ type: AVAudioSession.InterruptionType?,
                             _ options: AVAudioSession.InterruptionOptions) {
        switch type {
        case .began?:
            note("Interruption began (\(stateName))")
            if isPlaying {
                pause()
                pausedByInterruption = true
            }
        case .ended?:
            note("Interruption ended" + (options.contains(.shouldResume) ? ", may resume" : ""))
            if pausedByInterruption && options.contains(.shouldResume) { play() }
            pausedByInterruption = false
        default:
            break
        }
    }

    private func routeChanged(_ reason: AVAudioSession.RouteChangeReason?) {
        guard reason == .oldDeviceUnavailable else { return }
        note("Headphones disconnected")
        pause()
    }

    private func engineReconfigured() {
        note("Audio engine reconfigured")
        playerFormat = nil
        if isPlaying && engineMode == .rendered {
            halt()
            speakCurrent()
        }
    }

    // MARK: - Lock screen

    private func updateNowPlaying() {
        let center = MPNowPlayingInfoCenter.default()
        guard !sentences.isEmpty else {
            center.nowPlayingInfo = nil
            return
        }
        let at = charOffsets[min(index, charOffsets.count - 1)]
        let info: [String: Any] = [
            MPMediaItemPropertyTitle: title,
            MPMediaItemPropertyArtist: host,
            MPMediaItemPropertyArtwork: Narrator.artwork,
            MPMediaItemPropertyPlaybackDuration: Double(totalChars) / Self.charsPerSecond,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: Double(at) / Self.charsPerSecond,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
        ]
        center.nowPlayingInfo = info
    }

    /// Artwork the app draws itself: a missing artwork is one reported reason for
    /// the lock-screen player not showing.
    nonisolated private static func makeArtwork() -> MPMediaItemArtwork {
        let size = CGSize(width: 512, height: 512)
        let image = UIGraphicsImageRenderer(size: size).image { ctx in
            UIColor.systemIndigo.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            let config = UIImage.SymbolConfiguration(pointSize: 240, weight: .semibold)
            if let symbol = UIImage(systemName: "text.bubble.fill", withConfiguration: config)?
                .withTintColor(.white, renderingMode: .alwaysOriginal) {
                let s = symbol.size
                symbol.draw(at: CGPoint(x: (size.width - s.width) / 2, y: (size.height - s.height) / 2))
            }
        }
        return MPMediaItemArtwork(boundsSize: size) { _ in image }
    }

    private var stateName: String {
        switch UIApplication.shared.applicationState {
        case .active: return "foreground"
        case .inactive: return "inactive"
        case .background: return "background"
        @unknown default: return "unknown"
        }
    }
}

extension Narrator: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer,
                                       didFinish utterance: AVSpeechUtterance) {
        Narrator.onMain { [weak self] in
            // Only a sentence spoken directly counts here: write() also ends with
            // didFinish, and rendered mode finishes on its last played buffer.
            guard let self, utterance === self.directUtterance else { return }
            self.directUtterance = nil
            self.sentenceFinished()
        }
    }
}
