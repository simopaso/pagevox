import AVFoundation
import FluidAudio

/// The neural voices: Kokoro-82M, run on the phone by FluidAudio (Core ML).
///
/// The iPhone's own voices are well behind Android's, and these are the ones the
/// user picked from samples. They cost a download of about 150 MB on first use
/// (models, pronunciation dictionary, the three voices), kept in Application
/// Support/Kokoro, and they only speak English: SpeechPlayer hands every other
/// page, and every sentence these can't do, to the phone's own voice.
///
/// Three choices here are deliberate:
///
/// - **CPU only.** From iOS 27 an app may use the Neural Engine in the background
///   only with an entitlement (background-tasks.continued-processing.inference)
///   that a free Apple ID can't sign for, and reading with the screen locked is
///   the whole point. So the models run on the CPU everywhere: the same route in
///   front, locked, and in the simulator the build machine tests on. It is still
///   many times faster than speech.
/// - **The library's older seven-stage runtime**, its default. The newer one keeps
///   two stages on the Neural Engine whatever it is told, and downloads 700 MB.
/// - **Nothing here may stop the reading.** A sentence that fails, takes too long,
///   or comes slower than it is spoken is read by the phone's voice instead, and
///   these voices rest for a while ([rest]). What can't be caught is a crash inside
///   Core ML itself, which the library warns of on iOS 27.0; [reportLastRun] at
///   least says so in Diagnostics the next time.
@MainActor
final class KokoroVoices: ObservableObject {
    static let shared = KokoroVoices()

    struct Voice: Identifiable {
        /// The model's name for it.
        let name: String
        let label: String
        /// What Settings stores: never a system voice's identifier.
        var id: String { KokoroVoices.prefix + name }
    }

    // These four are plain facts about the voices, asked from code that isn't on the
    // main actor (Voices, Store), unlike the loaded model below.
    nonisolated static let prefix = "kokoro:"
    nonisolated static let all = [
        Voice(name: "am_puck", label: "Puck"),
        Voice(name: "am_echo", label: "Echo"),
        Voice(name: "am_fenrir", label: "Fenrir"),
    ]

    /// The model's name for a stored voice setting, if it is one of these.
    nonisolated static func name(of id: String) -> String? {
        guard id.hasPrefix(prefix) else { return nil }
        let name = String(id.dropFirst(prefix.count))
        return all.contains { $0.name == name } ? name : nil
    }

    nonisolated static func label(of id: String) -> String? {
        all.first { $0.id == id }?.label
    }

    enum State: Equatable {
        case notDownloaded
        /// On the phone, not in memory: no Kokoro voice is the chosen one.
        case downloaded
        case downloading(Double)
        case preparing
        case ready
        case failed(String)
    }

    @Published private(set) var state: State = .notDownloaded
    /// What the download takes on the phone, once known.
    @Published private(set) var megabytes = 0
    var onLog: ((String) -> Void)?

    private var manager: KokoroAneManager?
    private var task: Task<Void, Never>?
    /// Bumped by delete(), so a set-up that was under way reports to nobody.
    private var epoch = 0
    private var restUntil = Date.distantPast
    private var failedAt = Date.distantPast
    private var inFlight = 0
    /// The "a sentence is being made" mark is on disk (see synthesize).
    private var marked = false
    /// Reading is going on, as the narrator says. Between two sentences of a
    /// reading the mark stays where it is.
    var reading = false { didSet { settle() } }
    private var preview: AVAudioPlayer?
    private let defaults = UserDefaults.standard
    private static let downloadedKey = "kokoroDownloaded"
    private static let busyKey = "kokoroBusy"

    private var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Kokoro", isDirectory: true)
    }

    private var isDownloaded: Bool {
        defaults.bool(forKey: Self.downloadedKey) && FileManager.default.fileExists(atPath: directory.path)
    }

    private init() {
        if isDownloaded {
            state = .downloaded
            measure()
        }
    }

    /// Loaded, and not resting after a failure.
    var isUsable: Bool { manager != nil && Date() >= restUntil }

    /// Downloads the voices if they aren't on the phone, and loads them. Safe to
    /// call at any time: it does nothing while it is under way or done, and tries
    /// again after a failure, at once when [now] (the voice was just chosen), or
    /// else no more than once a minute (every play asks).
    func prepare(now: Bool = false) {
        guard task == nil, manager == nil else { return }
        guard now || Date().timeIntervalSince(failedAt) > 60 else { return }
        let fresh = !isDownloaded
        state = fresh ? .downloading(0) : .preparing
        note(fresh ? "Kokoro: downloading the voices" : "Kokoro: loading")
        let directory = self.directory
        let epoch = self.epoch
        let began = Date()
        task = Task {
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                if fresh {
                    // The bulk of the download, here for its progress; initialize()
                    // below fetches the rest (dictionary, voices) and finds this.
                    try await KokoroAneResourceDownloader.ensureModels(directory: directory) { progress in
                        let fraction = progress.fractionCompleted
                        Task { @MainActor in KokoroVoices.shared.progressed(fraction, epoch) }
                    }
                    KokoroVoices.shared.progressed(1, epoch)
                }
                let manager = KokoroAneManager(defaultVoice: KokoroVoices.all[0].name, directory: directory,
                                               computeUnits: .cpuOnly)
                try await manager.initialize(preloadVoices: Set(KokoroVoices.all.map(\.name)))
                // The first sentence after loading takes much longer than the rest
                // (in the simulator 14 s against 5), which was a silence where
                // Kokoro took over from the phone's voice. So it is made here, for
                // nobody, before the voices count as ready.
                _ = try? await manager.synthesizeDetailed(text: "The voice is getting ready to read the page.",
                                                          voice: KokoroVoices.all[0].name)
                KokoroVoices.shared.loaded(manager, epoch, seconds: Date().timeIntervalSince(began))
            } catch {
                KokoroVoices.shared.failed(error, epoch)
            }
        }
    }

    private func progressed(_ fraction: Double, _ epoch: Int) {
        guard epoch == self.epoch, task != nil else { return }
        if fraction >= 1 {
            state = .preparing
        } else if case .downloading(let shown) = state, fraction - shown >= 0.01 {
            state = .downloading(fraction)
        }
    }

    private func loaded(_ manager: KokoroAneManager, _ epoch: Int, seconds: Double) {
        guard epoch == self.epoch else { return }
        self.manager = manager
        task = nil
        state = .ready
        defaults.set(true, forKey: Self.downloadedKey)
        // The phone's backup has no use for 150 MB that can be downloaded again.
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var folder = directory
        try? folder.setResourceValues(values)
        note(String(format: "Kokoro: ready after %.1f s", seconds))
        measure()
    }

    private func failed(_ error: Error, _ epoch: Int) {
        guard epoch == self.epoch else { return }
        task = nil
        failedAt = Date()
        state = .failed(error.localizedDescription)
        note("Kokoro: could not be set up: \(error.localizedDescription)")
    }

    /// One sentence as samples. Throws when the voices aren't loaded or the model
    /// can't say it; the caller reads it with the phone's voice then.
    func synthesize(_ text: String, voice: String) async throws -> (samples: [Float], rate: Int) {
        guard let manager else { throw NotLoaded() }
        // On disk while these voices are reading, so that a crash inside the model
        // can be told from a quiet end of the app: see reportLastRun. It used to
        // be set and cleared around every sentence, which was two writes of the
        // app's settings every few seconds for as long as reading went on; now it
        // is set at the first sentence and cleared when reading stops.
        inFlight += 1
        if !marked {
            marked = true
            defaults.set(true, forKey: Self.busyKey)
        }
        defer {
            inFlight -= 1
            settle()
        }
        let result = try await manager.synthesizeDetailed(text: text, voice: voice)
        DebugSound.keep(result.samples, rate: result.sampleRate)
        return (result.samples, result.sampleRate)
    }

    private func settle() {
        guard marked, inFlight == 0, !reading else { return }
        marked = false
        defaults.set(false, forKey: Self.busyKey)
    }

    private struct NotLoaded: LocalizedError {
        var errorDescription: String? { "the voices are not loaded" }
    }

    /// Leaves reading to the phone's voice for a while, after these let it down.
    func rest(_ seconds: TimeInterval, because reason: String) {
        restUntil = Date().addingTimeInterval(seconds)
        note("Kokoro: \(reason); the phone's voice reads for the next "
             + (seconds < 120 ? "\(Int(seconds)) s" : "\(Int(seconds / 60)) min"))
    }

    /// Says so in Diagnostics when the app ended while these voices were reading the
    /// last time: the one sign a crash inside the model leaves behind. Closing the
    /// app from the app switcher in the middle of a reading leaves the same sign.
    func reportLastRun() {
        guard defaults.bool(forKey: Self.busyKey) else { return }
        defaults.set(false, forKey: Self.busyKey)
        note("Kokoro: the app ended while a Kokoro voice was reading, the last time it ran")
    }

    /// A few words in [voice], so choosing is hearing. Nothing while the voices are
    /// still on their way.
    func sample(_ voice: String, text: String = "This is how I read a page.") {
        guard let manager, isUsable else { return }
        Task {
            guard let wav = try? await manager.synthesize(text: text, voice: voice) else { return }
            let session = AVAudioSession.sharedInstance()
            try? session.setCategory(.playback, mode: .spokenAudio, options: [])
            try? session.setActive(true)
            self.preview = try? AVAudioPlayer(data: wav)
            self.preview?.play()
        }
    }

    /// Takes the download off the phone.
    func delete() {
        epoch += 1
        task?.cancel()
        task = nil
        let old = manager
        manager = nil
        preview = nil
        state = .notDownloaded
        megabytes = 0
        defaults.set(false, forKey: Self.downloadedKey)
        let directory = self.directory
        Task.detached {
            await old?.cleanup()
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func measure() {
        let directory = self.directory
        let epoch = self.epoch
        Task.detached {
            var bytes: Int64 = 0
            let files = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.fileSizeKey])
            while let url = files?.nextObject() as? URL {
                bytes += Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
            }
            let megabytes = Int(bytes / 1_000_000)
            await MainActor.run {
                if epoch == KokoroVoices.shared.epoch { KokoroVoices.shared.megabytes = megabytes }
            }
        }
    }

    private func note(_ message: String) {
        if let onLog { onLog(message) } else { DebugLog.write(message) }
    }
}

/// For the reading test on the build machine (ios/tools/pictures.sh): the first
/// Kokoro sentences as sound files in the app's folder, since nobody is there to
/// hear the simulator. Debug builds only.
enum DebugSound {
    #if DEBUG
    nonisolated(unsafe) private static var kept = 0
    #endif

    static func keep(_ samples: [Float], rate: Int) {
        #if DEBUG
        guard kept < 3 else { return }
        kept += 1
        var pcm = Data(capacity: samples.count * 2)
        for sample in samples {
            var value = Int16(max(-1, min(1, sample.isFinite ? sample : 0)) * 32767).littleEndian
            withUnsafeBytes(of: &value) { pcm.append(contentsOf: $0) }
        }
        // A plain 16-bit mono WAV, written by hand: 44 bytes of header.
        var wav = Data()
        func text(_ s: String) { wav.append(Data(s.utf8)) }
        func u32(_ value: Int) {
            var v = UInt32(value).littleEndian
            withUnsafeBytes(of: &v) { wav.append(contentsOf: $0) }
        }
        func u16(_ value: Int) {
            var v = UInt16(value).littleEndian
            withUnsafeBytes(of: &v) { wav.append(contentsOf: $0) }
        }
        text("RIFF"); u32(36 + pcm.count); text("WAVEfmt ")
        u32(16); u16(1); u16(1); u32(rate); u32(rate * 2); u16(2); u16(16)
        text("data"); u32(pcm.count)
        wav.append(pcm)
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("kokoro-\(kept).wav")
        try? wav.write(to: url)
        #endif
    }
}
