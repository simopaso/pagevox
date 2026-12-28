import AVFoundation

/// One sentence of a reading queue.
struct SpeechItem {
    let text: String
    /// A heading: a short silence goes in front of it, so it lands as a break.
    let pauseBefore: Bool
}

/// Who reads a queue: one of the phone's voices, or a Kokoro voice with the phone's
/// voice behind it for whatever Kokoro can't read (see KokoroVoices).
enum ReadingVoice {
    case system(AVSpeechSynthesisVoice?)
    case kokoro(name: String, fallback: AVSpeechSynthesisVoice?)

    /// The phone's voice in this: the reader itself, or Kokoro's stand-in.
    var system: AVSpeechSynthesisVoice? {
        switch self {
        case .system(let voice): return voice
        case .kokoro(_, let fallback): return fallback
        }
    }
}

/// One sentence being rendered by the voice. Used on the main actor only.
private final class RenderJob {
    let index: Int
    let token: Int
    /// Nil when Kokoro is rendering it: there is one result then, not a stream.
    let utterance: AVSpeechUtterance?
    /// How long Kokoro may take over it before the phone's voice reads it.
    let limit: TimeInterval
    let attempt: Int
    /// Made ahead of the voice at low priority (see renderNeural).
    let economy: Bool
    let started = Date()
    var buffers = 0
    var lastBuffer = Date()
    /// When the empty buffer came, which is how write() says "that was all".
    var endMark: Date?
    /// When the synthesizer's delegate said the utterance was finished.
    var finishedAt: Date?

    init(index: Int, token: Int, utterance: AVSpeechUtterance?, attempt: Int, limit: TimeInterval = 0,
         economy: Bool = false) {
        self.index = index
        self.token = token
        self.utterance = utterance
        self.attempt = attempt
        self.limit = limit
        self.economy = economy
    }
}

/// The synthesizer's delegate, apart from SpeechPlayer because a delegate has to be
/// an NSObject and is called on the synthesizer's own threads.
private final class SynthEvents: NSObject, AVSpeechSynthesizerDelegate {
    var onEnd: ((ObjectIdentifier) -> Void)?

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        report(utterance)
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        report(utterance)
    }

    private func report(_ utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        let onEnd = self.onEnd
        DispatchQueue.main.async { onEnd?(id) }
    }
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
/// back to back, so there is no gap while the next one renders.
///
/// Rendering must not be able to hang the reading. Version 1.0 started the next
/// write() the moment a sentence's empty end buffer arrived, and waited for that
/// buffer for ever; on the phone, reading stopped after a couple of sentences.
/// Now a sentence's rendering is over when the end buffer has come *and* the
/// synthesizer says the utterance is finished, with time limits on both, and on a
/// voice that produces nothing at all (it is replaced by a fresh synthesizer, and
/// by the default voice on the last try). [check] runs on every such event and on a
/// timer, so a missing callback costs a fraction of a second, not the reading.
///
/// A Kokoro voice renders a sentence in one piece (KokoroVoices.synthesize) and is
/// held to the same rule: an error, no result within the sentence's time limit, or
/// three sentences in a row that took longer to make than to say, and the phone's
/// voice reads instead. Sentences are also read by the phone's voice while Kokoro
/// is still loading, so pressing play never waits for it.
@MainActor
final class SpeechPlayer {
    /// The sentence at this index has started playing.
    var onSentenceStart: ((Int) -> Void)?
    /// The last sentence has finished.
    var onQueueEnd: (() -> Void)?
    var onLog: ((String) -> Void)?

    private var synthesizer = AVSpeechSynthesizer()
    private let events = SynthEvents()
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let timePitch = AVAudioUnitTimePitch()
    /// Everything is converted to one format, so voices with different sample
    /// rates can follow each other without reconnecting the engine.
    private let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!

    private var items: [SpeechItem] = []
    private var voice = ReadingVoice.system(nil)
    // Bumped by every stop: callbacks still on their way from a stopped queue
    // (several per sentence) then do nothing.
    private var generation = 0
    private(set) var playingIndex = 0
    private var firstIndex = 0
    private var renderIndex = 0
    private var job: RenderJob?
    private var jobToken = 0
    private var pending: [Int: Int] = [:]
    private var rendered: Set<Int> = []
    private var finished: Set<Int> = []
    /// The player holds a queue that resume() can carry on from mid-sentence.
    private(set) var isPrimed = false
    private var timer: Task<Void, Never>?
    private var oddities = 0
    /// The sentence whose heading pause is queued, so a second try doesn't add one.
    private var pausedFor = -1
    private var neuralTask: Task<Void, Never>?
    private var neuralCount = 0
    private var neuralFailures = 0
    private var neuralSlow = 0
    /// Kokoro's sentences are all made at full speed from now on: making them at
    /// low priority turned out too slow on this phone (see renderNeural). For as
    /// long as the app runs.
    private var eager = false
    /// The low-priority sentence in hand has been hurried along.
    private var rushed = false
    private var economySlow = 0
    private let lookahead = 2
    private let headingPause = 0.4
    /// Kokoro's sentences end where the last sound does; the phone's voices leave
    /// a breath after theirs.
    private let neuralTail = 0.12

    init() {
        engine.attach(player)
        engine.attach(timePitch)
        engine.connect(player, to: timePitch, format: format)
        engine.connect(timePitch, to: engine.mainMixerNode, format: format)
        timePitch.bypass = true
        events.onEnd = { [weak self] id in
            MainActor.assumeIsolated { self?.utteranceEnded(id) }
        }
        synthesizer.delegate = events
    }

    /// Speed is a time stretch on the engine, not the voice's own rate: it applies
    /// at once, in the middle of a sentence, and the rendered queue stays valid. At
    /// normal speed the stretcher is taken out of the path, since it colours the
    /// voice a little even with nothing to do.
    var rate: Float {
        get { timePitch.rate }
        set {
            let r = min(max(newValue, 0.25), 4)
            timePitch.rate = r
            timePitch.bypass = abs(r - 1) < 0.01
        }
    }

    /// How loud the reading is, 0 to 1, beside the phone's own volume: the sleep
    /// timer's fade.
    var volume: Float {
        get { engine.mainMixerNode.outputVolume }
        set { engine.mainMixerNode.outputVolume = min(max(newValue, 0), 1) }
    }

    /// Plays [items] from [index], replacing whatever was queued.
    func start(items: [SpeechItem], at index: Int, voice: ReadingVoice) {
        halt()
        guard index < items.count else { return }
        self.items = items
        self.voice = voice
        playingIndex = index
        firstIndex = index
        renderIndex = index
        oddities = 0
        pausedFor = -1
        neuralCount = 0
        neuralFailures = 0
        neuralSlow = 0
        guard startEngine() else { return }
        player.play()
        isPrimed = true
        onSentenceStart?(index)
        renderNext()
        let gen = generation
        timer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 200_000_000)
                guard let self, self.generation == gen else { return }
                self.check()
            }
        }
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
        // A sentence that was being made at low priority can't be stopped once
        // the model has it, and the next one waits behind it: after a tap or a
        // skip that next one is wanted now, so the old one is hurried out of the way.
        if let job, job.economy, !rushed, let making = neuralTask {
            Task(priority: .userInitiated) { await making.value }
        }
        generation += 1
        timer?.cancel()
        timer = nil
        job = nil
        neuralTask?.cancel()
        neuralTask = nil
        synthesizer.stopSpeaking(at: .immediate)
        player.stop()
        pending = [:]
        rendered = []
        finished = []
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

    /// [neural] false is the phone's voice taking over a sentence from Kokoro.
    private func renderNext(attempt: Int = 0, neural: Bool = true) {
        guard job == nil, isPrimed, renderIndex < items.count, renderIndex <= playingIndex + lookahead else { return }
        let idx = renderIndex
        let item = items[idx]
        if item.pauseBefore && idx != firstIndex && pausedFor != idx {
            pausedFor = idx
            scheduleSilence(seconds: headingPause, for: idx)
        }
        // Asked at every sentence: Kokoro joins in when it has loaded, and drops
        // out while it rests.
        if neural, attempt == 0, case .kokoro(let name, _) = voice, KokoroVoices.shared.isUsable {
            return renderNeural(idx, item.text, name)
        }
        let utterance = AVSpeechUtterance(string: item.text)
        // The last try is with the phone's default voice, in case the chosen one is
        // what fails (a voice that was deleted, or one that can't be rendered).
        if attempt < 2, let chosen = voice.system { utterance.voice = chosen }
        jobToken += 1
        job = RenderJob(index: idx, token: jobToken, utterance: utterance, attempt: attempt)
        synthesizer.write(utterance,
                          toBufferCallback: SpeechPlayer.bufferHandler(self, generation, jobToken, format))
    }

    private func renderNeural(_ idx: Int, _ text: String, _ name: String) {
        jobToken += 1
        let token = jobToken, gen = generation, target = format, tail = neuralTail
        // Kokoro makes speech many times faster than it is spoken. A sentence that
        // isn't there in the time it would take to say twice over isn't coming.
        //
        // That is processor work, and the largest thing the app spends the battery
        // on. In steady reading the sentence being made is two ahead of the one
        // being spoken: there is a whole sentence of time in hand, so it is made
        // at low priority, which iOS runs at a gentler pace for far less energy.
        // A sentence that is needed now (the first of a queue, one the voice has
        // nearly caught up with) is made at full speed. And if the gentle pace
        // turns out to take more than half the time the sentence takes to say,
        // it is given up for good ([eager]): it must never be heard.
        let economy = !eager && idx >= playingIndex + lookahead
        rushed = false
        job = RenderJob(index: idx, token: token, utterance: nil, attempt: 0,
                        limit: min(40, max(12, Double(text.count) * 0.1)), economy: economy)
        neuralTask = Task(priority: economy ? .utility : .userInitiated) { [weak self] in
            let began = Date()
            do {
                let out = try await KokoroVoices.shared.synthesize(text, voice: name)
                let took = Date().timeIntervalSince(began)
                let peak = out.samples.reduce(Float(0)) { max($0, abs($1)) }
                let buffer = SpeechPlayer.buffer(samples: out.samples, rate: out.rate, peak: peak, tail: tail, to: target)
                self?.neuralRendered(gen, token, buffer, took: took,
                                     speech: Double(out.samples.count) / Double(max(out.rate, 1)), peak: peak)
            } catch {
                self?.neuralFailed(gen, token, error.localizedDescription)
            }
        }
    }

    private func neuralRendered(_ gen: Int, _ token: Int, _ buffer: AVAudioPCMBuffer?,
                                took: Double, speech: Double, peak: Float) {
        guard gen == generation, let job, job.token == token else { return }
        guard let buffer else { return neuralFailed(gen, token, "no sound") }
        neuralFailures = 0
        neuralCount += 1
        // The first few, for Settings → Diagnostics: how fast this phone makes them.
        if neuralCount <= 8 {
            onLog?(String(format: "Kokoro %d: %.1f s of speech in %.1f s%@, peak %.2f", job.index + 1, speech, took,
                          job.economy ? " at low priority" : "", peak))
        }
        if job.economy {
            // Twice in a row, so that one short heading (little speech, and a
            // fixed cost to make anything at all) doesn't decide it.
            economySlow = took > speech * 0.5 && took > 1.5 ? economySlow + 1 : 0
            if economySlow >= 2 {
                eager = true
                onLog?(String(format: "Kokoro: low priority is too slow here (%.1f s for %.1f s of speech), full speed from now on",
                              took, speech))
            }
        } else if took > speech && took > 2 {
            neuralSlow += 1
            if neuralSlow >= 3 {
                neuralSlow = 0
                KokoroVoices.shared.rest(600, because: "sentences take longer to make than to say")
            }
        } else {
            neuralSlow = 0
        }
        schedule(buffer, for: job.index)
        complete(job)
    }

    private func neuralFailed(_ gen: Int, _ token: Int, _ why: String) {
        guard gen == generation, let job, job.token == token else { return }
        odd("Kokoro could not read \(job.index + 1): \(why)")
        neuralFailures += 1
        if neuralFailures >= 3 {
            neuralFailures = 0
            KokoroVoices.shared.rest(120, because: "three sentences in a row failed")
        }
        self.job = nil
        renderNext(neural: false)
    }

    private func neuralTimedOut(_ job: RenderJob) {
        neuralTask?.cancel()
        neuralTask = nil
        // Whatever it is stuck on keeps the model busy, so the next sentences would
        // wait behind it: a long rest, not a retry. Unless it was only being made
        // at low priority: then that is what goes, and the rest is a short one.
        if job.economy { eager = true }
        KokoroVoices.shared.rest(job.economy ? 45 : 1800,
                                 because: "sentence \(job.index + 1) took too long" + (job.economy ? " at low priority" : ""))
        self.job = nil
        renderNext(neural: false)
    }

    private func received(_ buffer: AVAudioPCMBuffer, _ gen: Int, _ token: Int) {
        guard gen == generation, let job, job.token == token else { return }
        job.buffers += 1
        job.lastBuffer = Date()
        schedule(buffer, for: job.index)
    }

    private func schedule(_ buffer: AVAudioPCMBuffer, for idx: Int) {
        pending[idx, default: 0] += 1
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack,
                              completionHandler: SpeechPlayer.playedHandler(self, generation, idx))
    }

    private func scheduleSilence(seconds: Double, for idx: Int) {
        let frames = AVAudioFrameCount(seconds * format.sampleRate)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
              let data = buffer.floatChannelData else { return }
        buffer.frameLength = frames
        data[0].update(repeating: 0, count: Int(frames))
        schedule(buffer, for: idx)
    }

    private func endMarked(_ gen: Int, _ token: Int) {
        guard gen == generation, let job, job.token == token else { return }
        job.endMark = Date()
        check()
    }

    private func utteranceEnded(_ id: ObjectIdentifier) {
        guard let job, let utterance = job.utterance, ObjectIdentifier(utterance) == id else { return }
        job.finishedAt = Date()
        check()
    }

    /// Moves rendering on when the sentence in hand is over, by whichever sign of
    /// that arrives, or by none arriving in time.
    private func check() {
        guard isPrimed else { return }
        guard let job else { return renderNext() }
        let now = Date()
        if job.utterance == nil {
            // Kokoro's: it ends in neuralRendered or neuralFailed, or here.
            if now.timeIntervalSince(job.started) > job.limit { neuralTimedOut(job) }
            return
        }
        if let end = job.endMark {
            // The next write() waits for the synthesizer to be finished with this
            // one, but not for long: the sound is all here already.
            if job.finishedAt != nil || now.timeIntervalSince(end) > 0.3 { complete(job) }
        } else if let done = job.finishedAt {
            // Finished without an end buffer. A moment for buffers still on their
            // way from the voice's thread, then on.
            if now.timeIntervalSince(done) > 0.2 {
                odd("No end mark from the voice at \(job.index + 1)")
                complete(job)
            }
        } else if job.buffers > 0 {
            // Voices render many times faster than they speak: seconds without
            // sound mean that no more is coming.
            if now.timeIntervalSince(job.lastBuffer) > 2.5 {
                odd("The voice went quiet in \(job.index + 1)")
                complete(job)
            }
        } else if now.timeIntervalSince(job.started) > 6 {
            self.job = nil
            synthesizer.delegate = nil
            synthesizer.stopSpeaking(at: .immediate)
            synthesizer = AVSpeechSynthesizer()
            synthesizer.delegate = events
            if job.attempt < 2 {
                odd("No sound from the voice at \(job.index + 1), trying again")
                renderNext(attempt: job.attempt + 1)
            } else {
                odd("Skipped \(job.index + 1): the voice gave no sound")
                complete(job)
            }
        }
    }

    private func complete(_ job: RenderJob) {
        self.job = nil
        rendered.insert(job.index)
        renderIndex = job.index + 1
        if pending[job.index, default: 0] <= 0 { sentenceDone(job.index) } else { renderNext() }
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
        hurryIfNeeded()
        renderNext()
    }

    /// The voice is catching up with a Kokoro sentence that is being made at low
    /// priority. With one sentence left in hand, the making is hurried: a task
    /// that a more urgent one waits for is raised to its priority. If the voice
    /// has reached the sentence itself, there was a silence, and low priority has
    /// had its chance.
    private func hurryIfNeeded() {
        guard let job, job.economy else { return }
        if job.index <= playingIndex, !eager {
            eager = true
            onLog?("Kokoro: the voice had to wait for sentence \(job.index + 1), made at low priority; full speed from now on")
        }
        if job.index <= playingIndex + 1, !rushed, let making = neuralTask {
            rushed = true
            Task(priority: .userInitiated) { await making.value }
        }
    }

    /// Something a voice did that it shouldn't have, for Settings → Diagnostics.
    /// The first few only: a voice that does it does it at every sentence.
    private func odd(_ message: String) {
        oddities += 1
        if oddities <= 8 { onLog?(message) }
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
        _ owner: SpeechPlayer, _ gen: Int, _ token: Int, _ target: AVAudioFormat
    ) -> AVSpeechSynthesizer.BufferCallback {
        let box = ConverterBox()
        return { [weak owner] buffer in
            guard let pcm = buffer as? AVAudioPCMBuffer else { return }
            if pcm.frameLength == 0 {
                // The empty buffer is how write() says the utterance is complete.
                onMain { owner?.endMarked(gen, token) }
                return
            }
            guard let out = convert(pcm, to: target, box) else { return }
            onMain { owner?.received(out, gen, token) }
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

    /// Kokoro's samples (24 kHz) as one buffer in the engine's format, with [tail]
    /// seconds of silence after them. The model writes at its own level and now and
    /// then goes past full scale ([peak] over 1), which would clip: such a sentence
    /// is turned down to fit.
    nonisolated private static func buffer(samples: [Float], rate: Int, peak: Float, tail: Double,
                                           to target: AVAudioFormat) -> AVAudioPCMBuffer? {
        guard !samples.isEmpty, rate > 0,
              let source = AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: 1) else { return nil }
        let pad = Int(tail * Double(rate))
        let frames = AVAudioFrameCount(samples.count + pad)
        guard let input = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: frames),
              let data = input.floatChannelData else { return nil }
        input.frameLength = frames
        samples.withUnsafeBufferPointer { from in
            if let base = from.baseAddress { data[0].update(from: base, count: samples.count) }
        }
        (data[0] + samples.count).update(repeating: 0, count: pad)
        if peak > 0.98 {
            let gain = 0.98 / peak
            for i in 0..<samples.count { data[0][i] *= gain }
        }
        guard let converter = AVAudioConverter(from: source, to: target) else { return nil }
        let capacity = AVAudioFrameCount(Double(frames) * target.sampleRate / source.sampleRate) + 1024
        guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return nil }
        var given = false
        var error: NSError?
        // The whole sentence is here, so the converter may finish: nothing follows.
        let status = converter.convert(to: out, error: &error) { _, inputStatus in
            if given {
                inputStatus.pointee = .endOfStream
                return nil
            }
            given = true
            inputStatus.pointee = .haveData
            return input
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
    /// Whether a stored voice setting names a voice this phone has.
    static func isKnown(_ id: String) -> Bool {
        KokoroVoices.name(of: id) != nil || voice(id: id) != nil
    }

    /// The reader for a page. [language] is what the page says it is in and
    /// [detected] what its text looks like, either of which may be missing.
    ///
    /// A Kokoro voice only speaks English, and reads anything else as English
    /// sounds, so it gets a page only when the text itself looks English (or is too
    /// short to tell and the page doesn't say otherwise): plenty of pages in other
    /// languages carry lang="en" from a template. The phone's voices go by what the
    /// page says first, as before.
    static func reading(language: String?, detected: String?, selected: String) -> ReadingVoice {
        let page = language ?? detected
        guard let name = KokoroVoices.name(of: selected) else {
            return .system(forPage(language: page, selected: selected))
        }
        let spoken = (detected ?? language ?? "en").replacingOccurrences(of: "_", with: "-").lowercased()
        guard spoken == "en" || spoken.hasPrefix("en-") else {
            return .system(forPage(language: detected ?? language, selected: ""))
        }
        return .kokoro(name: name, fallback: forPage(language: page ?? "en", selected: ""))
    }

    static var all: [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices().filter { !$0.voiceTraits.contains(.isNoveltyVoice) }
    }

    static func voice(id: String) -> AVSpeechSynthesisVoice? {
        id.isEmpty ? nil : AVSpeechSynthesisVoice(identifier: id)
    }

    /// The 1990s-synthesizer voices (Eddy, Flo, Rocko…). Never picked by the app,
    /// and listed last.
    static func isRobotic(_ v: AVSpeechSynthesisVoice) -> Bool {
        v.identifier.lowercased().contains("eloquence")
    }

    /// Premium 3, enhanced 2, the small voices that come with the phone 1.
    static func rank(_ v: AVSpeechSynthesisVoice) -> Int {
        if isRobotic(v) { return 0 }
        switch v.quality {
        case .premium: return 3
        case .enhanced: return 2
        default: return 1
        }
    }

    /// The best voice installed for [language]. What iOS itself hands out for a
    /// language is the small voice that came with the phone, even when a far
    /// better one has been downloaded in Settings, so quality counts first here;
    /// then the page's own region (en-GB), then the phone's.
    static func best(for language: String) -> AVSpeechSynthesisVoice? {
        let lang = language.replacingOccurrences(of: "_", with: "-").lowercased()
        let base = String(lang.prefix { $0 != "-" })
        guard !base.isEmpty else { return nil }
        let fallback = AVSpeechSynthesisVoice(language: lang) ?? AVSpeechSynthesisVoice(language: base)
        let region = Locale.current.region?.identifier.lowercased() ?? ""
        func score(_ v: AVSpeechSynthesisVoice) -> Int {
            let l = v.language.lowercased()
            var s = rank(v) * 100
            if l == lang { s += 20 } else if l == "\(base)-\(region)" { s += 10 }
            if v.identifier == fallback?.identifier { s += 1 }
            return s
        }
        let candidates = all.filter {
            let l = $0.language.lowercased()
            return l == base || l.hasPrefix(base + "-")
        }
        return candidates.max { score($0) < score($1) } ?? fallback
    }

    /// The voice for a page in [language]: the one chosen in Settings when it
    /// speaks that language, otherwise the best one installed for the language. A
    /// page in Finnish is read by a Finnish voice whatever the chosen voice is, as
    /// on Android.
    static func forPage(language: String?, selected: String) -> AVSpeechSynthesisVoice? {
        let chosen = voice(id: selected)
        guard let lang = language?.replacingOccurrences(of: "_", with: "-").lowercased(), !lang.isEmpty else {
            return chosen ?? best(for: Locale.preferredLanguages.first ?? "en")
        }
        let base = String(lang.prefix { $0 != "-" })
        if let chosen, chosen.language.lowercased().hasPrefix(base) { return chosen }
        return best(for: lang) ?? chosen
    }
}
