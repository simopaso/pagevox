import AVFoundation

/// One sentence of a reading queue.
struct SpeechItem {
    let text: String
    /// A heading: a short silence goes in front of it, so it lands as a break.
    let pauseBefore: Bool
}

/// Speaks a queue of sentences through the app's own audio engine.
///
/// The voice isn't played by the system (AVSpeechSynthesizer.speak): each sentence
/// is rendered with write() and the samples are scheduled on an AVAudioPlayerNode.
/// That is what keeps reading going with the screen locked and puts the app on the
/// lock screen. It is the iPhone counterpart of the Android app's silent track: as
/// far as iOS is concerned, this is an ordinary audio player, and the engine keeps
/// running between sentences and between chapters. The trial app proved this on
/// the phone; the system-spoken alternative is reported to pause at screen lock.
///
/// Sentences are rendered up to [lookahead] ahead of the one playing and queued
/// back to back, so there is no gap while the next one renders. Speed is a time
/// stretch on the engine, not the voice's own rate: it applies at once, in the
/// middle of a sentence, and the rendered queue stays valid.
@MainActor
final class SpeechPlayer {
    /// The sentence at this index has started playing.
    var onSentenceStart: ((Int) -> Void)?
    /// The last sentence has finished.
    var onQueueEnd: (() -> Void)?
    var onLog: ((String) -> Void)?

    private let synthesizer = AVSpeechSynthesizer()
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let timePitch = AVAudioUnitTimePitch()
    /// Everything is converted to one format, so voices with different sample
    /// rates can follow each other without reconnecting the engine.
    private let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!

    private var items: [SpeechItem] = []
    private var voice: AVSpeechSynthesisVoice?
    // Bumped by every stop: callbacks still on their way from a stopped queue
    // (several per sentence) then do nothing.
    private var generation = 0
    private(set) var playingIndex = 0
    private var firstIndex = 0
    private var renderIndex = 0
    private var rendering = false
    private var pending: [Int: Int] = [:]
    private var rendered: Set<Int> = []
    private var finished: Set<Int> = []
    /// The player holds a queue that resume() can carry on from mid-sentence.
    private(set) var isPrimed = false
    private let lookahead = 2
    private let headingPause = 0.4

    init() {
        engine.attach(player)
        engine.attach(timePitch)
        engine.connect(player, to: timePitch, format: format)
        engine.connect(timePitch, to: engine.mainMixerNode, format: format)
    }

    var rate: Float {
        get { timePitch.rate }
        set { timePitch.rate = min(max(newValue, 0.25), 4) }
    }

    /// Plays [items] from [index], replacing whatever was queued.
    func start(items: [SpeechItem], at index: Int, voice: AVSpeechSynthesisVoice?) {
        halt()
        guard index < items.count else { return }
        self.items = items
        self.voice = voice
        playingIndex = index
        firstIndex = index
        renderIndex = index
        guard startEngine() else { return }
        player.play()
        isPrimed = true
        onSentenceStart?(index)
        renderNext()
    }

    /// Holds the sound where it is; resume() continues mid-sentence.
    func pause() {
        player.pause()
        engine.pause()
    }

    /// Carries on after pause(). False when there is nothing to carry on from,
    /// and the caller should start again at the sentence instead.
    func resume() -> Bool {
        guard isPrimed, startEngine() else { return false }
        player.play()
        return true
    }

    func stop() {
        halt()
        engine.stop()
    }

    /// Forgets the queue without touching the engine, after iOS stopped it under
    /// us (a call, a route change): the next play starts the sentence again.
    func invalidate() {
        halt()
    }

    /// Keeps the engine running with nothing queued, so the app stays a playing
    /// audio app while the next chapter loads with the screen off.
    func idle() {
        halt()
        _ = startEngine()
        player.play()
    }

    private func halt() {
        generation += 1
        synthesizer.stopSpeaking(at: .immediate)
        player.stop()
        pending = [:]
        rendered = []
        finished = []
        rendering = false
        isPrimed = false
    }

    private func startEngine() -> Bool {
        if engine.isRunning { return true }
        do {
            engine.prepare()
            try engine.start()
            return true
        } catch {
            onLog?("Audio engine failed: \(error.localizedDescription)")
            return false
        }
    }

    // MARK: - Rendering

    private func renderNext() {
        guard !rendering, renderIndex < items.count, renderIndex <= playingIndex + lookahead else { return }
        rendering = true
        let idx = renderIndex
        let item = items[idx]
        if item.pauseBefore && idx != firstIndex { scheduleSilence(seconds: headingPause, for: idx) }
        let utterance = AVSpeechUtterance(string: item.text)
        if let voice { utterance.voice = voice }
        synthesizer.write(utterance,
                          toBufferCallback: SpeechPlayer.bufferHandler(self, generation, idx, format))
    }

    private func schedule(_ buffer: AVAudioPCMBuffer, _ gen: Int, _ idx: Int) {
        guard gen == generation else { return }
        pending[idx, default: 0] += 1
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack,
                              completionHandler: SpeechPlayer.playedHandler(self, gen, idx))
    }

    private func scheduleSilence(seconds: Double, for idx: Int) {
        let frames = AVAudioFrameCount(seconds * format.sampleRate)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
              let data = buffer.floatChannelData else { return }
        buffer.frameLength = frames
        data[0].update(repeating: 0, count: Int(frames))
        schedule(buffer, generation, idx)
    }

    private func renderDone(_ gen: Int, _ idx: Int) {
        guard gen == generation else { return }
        rendered.insert(idx)
        rendering = false
        renderIndex = idx + 1
        if pending[idx, default: 0] == 0 { sentenceDone(idx) } else { renderNext() }
    }

    private func bufferPlayed(_ gen: Int, _ idx: Int) {
        guard gen == generation else { return }
        // The engine stopped under us (a call, a route change): it flushes the
        // queue and reports every buffer as done, which is not the reading going
        // on. The owner hears of the stop separately and starts the sentence again.
        guard engine.isRunning else {
            isPrimed = false
            return
        }
        pending[idx, default: 1] -= 1
        if pending[idx, default: 0] <= 0 && rendered.contains(idx) { sentenceDone(idx) }
    }

    /// Sentences end in order even if one renders to nothing while the one before
    /// is still playing.
    private func sentenceDone(_ idx: Int) {
        finished.insert(idx)
        while finished.contains(playingIndex) {
            finished.remove(playingIndex)
            if playingIndex + 1 >= items.count {
                isPrimed = false
                onQueueEnd?()
                return
            }
            playingIndex += 1
            onSentenceStart?(playingIndex)
        }
        renderNext()
    }

    // The closures handed to AVFoundation are made in nonisolated functions so they
    // aren't main-actor closures: they run on AVFoundation's threads, and hop to
    // the main queue before touching any state.

    nonisolated static func onMain(_ work: @escaping @MainActor () -> Void) {
        DispatchQueue.main.async { MainActor.assumeIsolated { work() } }
    }

    private final class ConverterBox {
        var converter: AVAudioConverter?
    }

    nonisolated private static func bufferHandler(
        _ owner: SpeechPlayer, _ gen: Int, _ idx: Int, _ target: AVAudioFormat
    ) -> AVSpeechSynthesizer.BufferCallback {
        let box = ConverterBox()
        return { [weak owner] buffer in
            guard let pcm = buffer as? AVAudioPCMBuffer else { return }
            if pcm.frameLength == 0 {
                // The empty buffer is how write() says the utterance is complete.
                onMain { owner?.renderDone(gen, idx) }
                return
            }
            guard let out = convert(pcm, to: target, box) else { return }
            onMain { owner?.schedule(out, gen, idx) }
        }
    }

    /// The voice's samples (16-bit, often 22 kHz, in a buffer it may reuse) as the
    /// engine's float 48 kHz. Converting is also the copy.
    nonisolated private static func convert(_ pcm: AVAudioPCMBuffer, to target: AVAudioFormat,
                                            _ box: ConverterBox) -> AVAudioPCMBuffer? {
        if box.converter == nil || box.converter?.inputFormat != pcm.format {
            box.converter = AVAudioConverter(from: pcm.format, to: target)
        }
        guard let converter = box.converter else { return nil }
        let ratio = target.sampleRate / pcm.format.sampleRate
        let capacity = AVAudioFrameCount(Double(pcm.frameLength) * ratio) + 1024
        guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return nil }
        var given = false
        var error: NSError?
        // .noDataNow rather than .endOfStream: the converter keeps its resampling
        // state for the next chunk of the same utterance.
        let status = converter.convert(to: out, error: &error) { _, inputStatus in
            if given {
                inputStatus.pointee = .noDataNow
                return nil
            }
            given = true
            inputStatus.pointee = .haveData
            return pcm
        }
        guard status != .error, out.frameLength > 0 else { return nil }
        return out
    }

    nonisolated private static func playedHandler(
        _ owner: SpeechPlayer, _ gen: Int, _ idx: Int
    ) -> AVAudioPlayerNodeCompletionHandler {
        return { @Sendable [weak owner] _ in
            onMain { owner?.bufferPlayed(gen, idx) }
        }
    }
}

/// Which voice reads a page.
enum Voices {
    static var all: [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices().filter { !$0.voiceTraits.contains(.isNoveltyVoice) }
    }

    static func voice(id: String) -> AVSpeechSynthesisVoice? {
        id.isEmpty ? nil : AVSpeechSynthesisVoice(identifier: id)
    }

    /// The voice for a page in [language]: the one chosen in Settings when it
    /// speaks that language (or the page declares none), otherwise the system's
    /// own voice for the language, which is the one picked in iOS Settings →
    /// Accessibility → Spoken Content. A page in Finnish is read by a Finnish
    /// voice whatever the chosen voice is, as on Android.
    static func forPage(language: String?, selected: String) -> AVSpeechSynthesisVoice? {
        let chosen = voice(id: selected)
        guard let lang = language?.replacingOccurrences(of: "_", with: "-").lowercased(), !lang.isEmpty else {
            return chosen
        }
        let base = String(lang.prefix { $0 != "-" })
        if let chosen, chosen.language.lowercased().hasPrefix(base) { return chosen }
        if !lang.contains("-"), let region = Locale.current.region?.identifier,
           let v = AVSpeechSynthesisVoice(language: "\(base)-\(region)") {
            return v
        }
        return AVSpeechSynthesisVoice(language: lang) ?? AVSpeechSynthesisVoice(language: base) ?? chosen
    }
}
