import AVFoundation
import Combine
import NaturalLanguage
import Speech
import Translation

enum Lang: String, CaseIterable, Identifiable {
    case ja, ko, es, fr, en
    var id: String { rawValue }
    var name: String { ["ja": "Japanese", "es": "Spanish", "fr": "French", "en": "English", "ko": "Korean"][rawValue]! }
    var locale: Locale { Locale(identifier: ["ja": "ja_JP", "es": "es_ES", "fr": "fr_FR", "en": "en_US", "ko": "ko_KR"][rawValue]!) }
    /// One Japanese or Korean character carries about as much speech as two letters.
    var weight: Double { self == .ja || self == .ko ? 2.2 : 1 }
}

/// What one language's recogniser has produced lately. Auto mode compares these.
struct Ear {
    var block = "", from = 0.0, to = 0.0
    var tail = ""                              // the end of the block before this one
    var amounts: [(at: Double, letters: Double)] = []
    var counted = 0

    mutating func take(_ text: String, _ from: Double, _ to: Double, final: Bool, lang: Lang, clock: Double) {
        let n = letters(text)
        if n > counted { amounts.append((clock, Double(n - counted) * lang.weight)); counted = n }
        amounts.removeAll { $0.at < clock - 10 }
        (block, self.from, self.to) = (text, from, to)
        if final { tail = String(text.suffix(80)); block = ""; counted = 0 }
    }
    /// Speech written in the last 5 seconds. A short window notices a change of language quickly.
    func recent(_ clock: Double) -> Double { amounts.reduce(0) { $0 + ($1.at >= clock - 5 ? $1.letters : 0) } }

    /// How much the recent text really reads like its own language, 0 to 1. The Spanish model writes English as English.
    func fits(_ lang: Lang, _ clock: Double) -> Double {
        let r = NLLanguageRecognizer()
        r.languageConstraints = [.japanese, .korean, .spanish, .french, .english]
        let length = max(20, Int(recent(clock) / lang.weight * 1.25))   // letters, with room for spaces
        r.processString(String((tail + " " + block).suffix(length)))
        return r.languageHypotheses(withMaximum: 5)[NLLanguage(rawValue: lang.rawValue)] ?? 0
    }
}

/// A finished sentence, kept for the transcript.
struct Said: Identifiable {
    let id: Int
    let start: Double, end: Double
    let lang: Lang
    let original: String, english: String
}

/// One sentence on screen. `start` and `end` are seconds of sound since listening began.
struct Row: Identifiable, Equatable {
    let id: Int
    let lang: Lang
    var start: Double
    var end: Double
    var original: String
    var english = ""
    var done = false          // the speaker finished this sentence
    var translated = false    // the finished sentence has its final English, which never changes again
    var settled = false       // no new words for a moment, or it ends in . ? !
    var tried = ""            // the newest text already sent to the translator
    var key: String { original + (settled ? "|settled" : "") }
    var changedAt = Date.distantPast
}

/// Cuts text into sentences at . ? ! and drops pieces without letters.
func sentences(_ text: String) -> [String] {
    var out = [""]
    let marks: Set<Character> = [".", "?", "!", "。", "？", "！", "…"]
    for c in text {
        if let last = out.last?.last, marks.contains(last), !marks.contains(c) { out.append("") }
        out[out.count - 1].append(c)
    }
    return out.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { $0.contains(where: \.isLetter) }
}

func letters(_ t: String) -> Int { t.reduce(0) { $0 + ($1.isLetter || $1.isNumber ? 1 : 0) } }

/// Removes the first `n` letters. Punctuation is not counted, because the recogniser moves it around.
func dropLetters(_ n: Int, _ text: String) -> String {
    var left = n
    var i = text.startIndex
    while left > 0, i < text.endIndex { if text[i].isLetter || text[i].isNumber { left -= 1 }; i = text.index(after: i) }
    return String(text[i...])
}

/// Decides what to show for an unfinished sentence. Words are only added. If the new
/// translation disagrees with what is on screen, the screen waits, for up to 2.5 seconds.
func grow(_ shown: String, _ new: String, since: Date, settled: Bool) -> String {
    if settled { return new.isEmpty ? shown : new }
    let words = new.split(separator: " ").dropLast()   // the newest word is the one most likely to change
    guard words.count >= 2 else { return shown }
    let candidate = words.joined(separator: " ").trimmingCharacters(in: .init(charactersIn: ".,;:"))
    func key(_ t: String) -> [String] {
        t.lowercased().split(separator: " ").map { $0.trimmingCharacters(in: .punctuationCharacters) }
    }
    let a = key(shown), b = key(candidate)
    if shown.isEmpty || (b.count > a.count && Array(b.prefix(a.count)) == a) { return candidate }
    if b.count >= a.count, Date().timeIntervalSince(since) > 2.5 { return candidate }
    return shown
}

/// Changes the audio format to the one the recogniser needs, and measures loudness.
final class Feeder {
    private let target: AVAudioFormat
    private let out: AsyncStream<AnalyzerInput>.Continuation
    private var converter: AVAudioConverter?
    private let lock = NSLock()
    private var heard = false
    private var fed = 0.0
    private var loud: Float = 0

    init(target: AVAudioFormat, out: AsyncStream<AnalyzerInput>.Continuation) { self.target = target; self.out = out }

    var heardAnything: Bool { lock.withLock { heard } }
    /// Loudness now, 0 to 1, for the sound meter.
    var level: Double { lock.withLock { Double(min(1, max(0, (20 * log10f(max(loud, 0.00001)) + 60) / 45))) } }
    /// Seconds of sound received so far.
    var clock: Double { lock.withLock { fed } }

    func feed(_ b: AVAudioPCMBuffer) {
        if let p = b.floatChannelData?[0] {
            let peak = (0..<Int(b.frameLength)).reduce(Float(0)) { max($0, abs(p[$1])) }
            lock.withLock { loud = max(peak, loud * 0.85); if peak > 0.0001 { heard = true } }
        }
        lock.withLock { fed += Double(b.frameLength) / b.format.sampleRate }
        if converter?.inputFormat != b.format { converter = AVAudioConverter(from: b.format, to: target) }
        guard let converter else { return }
        let frames = AVAudioFrameCount(Double(b.frameLength) * target.sampleRate / b.format.sampleRate) + 64
        guard let o = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: frames) else { return }
        var used = false
        converter.convert(to: o, error: nil) { _, status in
            if used { status.pointee = .noDataNow; return nil }
            used = true; status.pointee = .haveData; return b
        }
        if o.frameLength > 0 { out.yield(AnalyzerInput(buffer: o)) }
    }
}

@MainActor
final class Engine: ObservableObject {
    @Published private(set) var rows: [Row] = []
    @Published private(set) var status: String?
    @Published private(set) var running = false
    /// The language the user picked. Nil means Auto.
    @Published var choice: Lang? {
        didSet {
            if audioFile == nil { UserDefaults.standard.set(choice?.rawValue ?? "auto", forKey: "choice") }
            if choice != oldValue { current = choice; if running { start() } }
        }
    }
    /// The language being spoken now. Nil while Auto is still deciding.
    @Published private(set) var current: Lang?
    @Published var history: [Said] = []
    /// Languages whose translation pack is not on this Mac.
    @Published private(set) var missing: Set<Lang> = []
    /// The language being spoken, when it cannot be translated yet.
    var needs: Lang? { running ? current.flatMap { missing.contains($0) ? $0 : nil } : nil }

    /// For tests: SOTTO_PRETEND_MISSING=ja,es
    private static let pretend = Set((ProcessInfo.processInfo.environment["SOTTO_PRETEND_MISSING"] ?? "").split(separator: ",").map(String.init))

    /// For tests: SOTTO_PACKS_ONLY=1 acts like a Mac without the shared translation model.
    private static let packsOnly = ProcessInfo.processInfo.environment["SOTTO_PACKS_ONLY"] != nil

    /// Some Macs have one shared, better translation model. Others need a small pack for each language. Nil means neither is here.
    static func strategy(_ l: Lang) async -> TranslationSession.Strategy? {
        if pretend.contains(l.rawValue) { return nil }
        for s in packsOnly ? [TranslationSession.Strategy.lowLatency] : [.highFidelity, .lowLatency] {
            if await LanguageAvailability(preferredStrategy: s).status(from: .init(identifier: l.rawValue), to: .init(identifier: "en")) == .installed { return s }
        }
        return nil
    }

    static func canTranslate(_ l: Lang) async -> Bool {
        if l == .en { return true }
        return await strategy(l) != nil
    }

    func checkPacks() async {
        var gone: Set<Lang> = []
        for l in Lang.allCases where !(await Self.canTranslate(l)) { gone.insert(l) }
        if gone != missing { missing = gone }
    }

    var audioFile: URL?                       // test mode: read a file and not the speakers
    var onRow: ((Row, String, Double) -> Void)?   // test mode: row, the text it replaced, sound clock
    var onSwitch: ((Lang, Double) -> Void)?   // test mode: Auto chose a language
    var onBlock: ((String, Double, Double, Bool) -> Void)?   // test mode: raw speech recognition
    private(set) var feeder: Feeder?

    private var run = 0                       // goes up on each start or stop; old work checks it and quits
    private var tap: AudioTap?
    private var analyzer: SpeechAnalyzer?
    private var input: AsyncStream<AnalyzerInput>.Continuation?
    private var tasks: [Task<Void, Never>] = []

    private var nextID = 0
    private var locked = 0                    // letters of the current speech block already shown as finished
    private var previous: [String] = []       // the sentences in the last update
    private var wake: AsyncStream<Void>.Continuation?
    private var lastText = Date()
    private var settle: Task<Void, Never>?

    private var ears: [Lang: Ear] = [:]
    private var rival: (lang: Lang, since: Double)?
    private var offset = 0.0                  // sound time of earlier runs, so transcript times keep rising

    init() {
        choice = Lang(rawValue: UserDefaults.standard.string(forKey: "choice") ?? "auto")
        current = choice
    }

    func start() {
        stop()
        running = true
        let me = run
        status = "Starting…"
        tasks.append(Task {
            do { try await self.begin(me) }
            catch { if me == self.run { self.fail(error) } }
        })
    }

    func stop() {
        run += 1
        running = false
        offset += feeder?.clock ?? 0
        ears = [:]; rival = nil
        tap?.stop(); tap = nil
        input?.finish(); input = nil
        wake?.finish(); wake = nil
        tasks.forEach { $0.cancel() }; tasks = []
        settle?.cancel()
        if let a = analyzer { Task { await a.cancelAndFinishNow() } }
        analyzer = nil; feeder = nil
        rows = []; locked = 0; previous = []
        status = "Paused"
    }

    private func fail(_ error: Error) { stop(); status = error.localizedDescription }

    private func begin(_ me: Int) async throws {
        let english = Locale.Language(identifier: "en")
        // Listen for every language, also one that cannot be translated yet, so Sotto can say what is missing.
        let langs = choice.map { [$0] } ?? Lang.allCases
        await checkPacks()
        guard me == run else { return }
        let transcribers = langs.map { ($0, SpeechTranscriber(locale: $0.locale, transcriptionOptions: [],
                                                              reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])) }
        let modules = transcribers.map(\.1)
        if let request = try await AssetInventory.assetInstallationRequest(supporting: modules) {
            guard me == run else { return }
            let watch = Task {
                while !Task.isCancelled {
                    if me == self.run { self.status = "Downloading speech pack (first time only)… \(Int(request.progress.fractionCompleted * 100))%" }
                    try? await Task.sleep(for: .milliseconds(400))
                }
            }
            defer { watch.cancel() }
            try await request.downloadAndInstall()
        }
        var sessions: [Lang: TranslationSession] = [:]
        for l in langs where l != .en {
            guard let best = await Self.strategy(l) else { continue }
            sessions[l] = TranslationSession(installedSource: .init(identifier: l.rawValue), target: english, preferredStrategy: best)
        }
        guard me == run else { return }

        let analyzer = SpeechAnalyzer(modules: modules)
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: modules) else {
            throw TapError(step: "speech format", code: -1)
        }
        try await analyzer.prepareToAnalyze(in: format)
        guard me == run else { return }

        let (stream, cont) = AsyncStream<AnalyzerInput>.makeStream()
        let feeder = Feeder(target: format, out: cont)
        self.analyzer = analyzer; self.input = cont; self.feeder = feeder
        let (bell, ring) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        wake = ring
        try await analyzer.start(inputSequence: stream)
        guard me == run else { return }

        for (lang, transcriber) in transcribers {
            tasks.append(Task {
                do {
                    for try await r in transcriber.results {
                        guard me == self.run else { return }
                        self.result(lang, String(r.text.characters), r.range.start.seconds, r.range.end.seconds, r.isFinal)
                    }
                } catch { if me == self.run, !(error is CancellationError) { self.recover(me) } }
            })
        }
        tasks.append(Task { await self.translateLoop(bell, sessions, me) })
        tasks.append(Task { await self.watch(feeder, me) })

        if let audioFile { try play(audioFile, into: feeder, me) }
        else {
            let tap = AudioTap()
            try tap.start { feeder.feed($0) }
            self.tap = tap
        }
        lastText = Date()
        status = listening
    }

    private var listening: String {
        if let l = needs {
            return "\(choice == nil ? "This sounds like \(l.name). " : "")Sotto needs a free Apple download to translate \(l.name). Open Settings, click Translation Languages, then download \(l.name)."
        }
        return choice.map { "Listening for \($0.name)" } ?? "Listening"
    }

    private func result(_ lang: Lang, _ text: String, _ from: Double, _ to: Double, _ final: Bool) {
        let clock = feeder?.clock ?? to
        ears[lang, default: Ear()].take(text, from, to, final: final, lang: lang, clock: clock)
        if current == lang, !missing.contains(lang) { heard(text, from: from, to: to, final: final) }
        if choice == nil { decide(clock) }
    }

    /// Auto mode: the spoken language is the one whose recogniser writes the most text that reads like that language.
    private func decide(_ clock: Double) {
        let most = ears.values.map { $0.recent(clock) }.max() ?? 0
        guard most >= 12 else { return }
        let scores = ears.map { (lang: $0.key, score: $0.value.fits($0.key, clock) * $0.value.recent(clock) / most) }.sorted { $0.score > $1.score }
        guard let best = scores.first, best.score > 0.55, best.lang != current else { rival = nil; return }
        let second = scores.dropFirst().first?.score ?? 0
        guard best.score > second * 1.3 else { rival = nil; return }
        // The same language must win for about a second. One foreign word or a bad first guess is not enough.
        if rival?.lang != best.lang { rival = (best.lang, clock); return }
        guard clock - rival!.since > 0.9 else { return }
        rival = nil
        current = best.lang
        onSwitch?(best.lang, clock)
        rows.removeAll { !$0.done }
        previous = []
        if missing.contains(best.lang) { rows = []; status = listening; return }
        guard let ear = ears[best.lang], !ear.block.isEmpty else { locked = 0; return }
        // Skip what this recogniser wrote while another language was being spoken.
        let old = letters(ear.block) - Int(ear.recent(clock) / best.lang.weight)
        locked = 0
        for t in sentences(ear.block) where locked + letters(t) / 2 < old { locked += letters(t) }
        heard(ear.block, from: ear.from, to: ear.to, final: false)
    }

    /// The recogniser stopped by itself. Wait a moment, then start it again.
    private func recover(_ me: Int) {
        status = "Speech engine stopped. Restarting…"
        tasks.append(Task {
            try? await Task.sleep(for: .seconds(1))
            if me == self.run { self.start() }
        })
    }

    /// Each update repeats the whole unfinished block of speech, so skip what is already finished.
    private func heard(_ block: String, from: Double, to: Double, final: Bool) {
        let fresh = sentences(dropLetters(locked, block))
        onBlock?(block, from, to, final)
        if !fresh.isEmpty { lastText = Date() }
        var open = rows.filter { !$0.done }
        rows.removeAll { !$0.done }
        let lang = current ?? .en
        let total = Double(max(1, letters(block)))
        var at = Double(locked), finishing = true
        for (i, text) in fresh.enumerated() {
            // Keep the row, and the words already on screen, when a sentence is only revised.
            var row = open.isEmpty ? Row(id: nextID, lang: lang, start: 0, end: 0, original: text) : open.removeFirst()
            if row.id == nextID { nextID += 1 }
            if row.original != text { row.settled = false }
            row.original = text
            if let c = text.last, ".?!。？！".contains(c) { row.settled = true }
            if lang == .en { row.settled = true }   // nothing to translate, so nothing to wait for
            row.start = from + (to - from) * at / total
            at += Double(letters(text))
            row.end = from + (to - from) * min(1, at / total)
            // Finished: another sentence has begun and this one did not change since the last update.
            finishing = finishing && (final || (i < fresh.count - 1 && previous.contains(text)))
            if finishing { row.done = true; locked += letters(text) }
            rows.append(row)
        }
        previous = fresh
        if final { locked = 0; previous = [] }
        if rows.count > 8 { rows.removeFirst(rows.count - 8) }
        wake?.yield()
        // When the speaker pauses, show the whole line and do not wait for the recogniser to be certain.
        settle?.cancel()
        settle = Task {
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled, let i = self.rows.indices.last, !self.rows[i].done, !self.rows[i].settled else { return }
            self.rows[i].settled = true
            self.wake?.yield()
        }
    }

    /// Finished sentences come first, in order. After that only the sentence being spoken matters.
    private func translateLoop(_ bell: AsyncStream<Void>, _ sessions: [Lang: TranslationSession], _ me: Int) async {
        for await _ in bell {
            while me == run {
                guard let job = rows.first(where: { $0.done && !$0.translated })
                    ?? rows.last(where: { !$0.done && $0.tried != $0.key && ($0.settled || $0.original.count >= 4) }) else { break }
                if let i = rows.firstIndex(where: { $0.id == job.id }) {
                    // Already translated in full: keep it exactly as it is on screen.
                    if job.done, job.tried == job.original + "|settled", !job.english.isEmpty { rows[i].translated = true; keep(rows[i]); continue }
                    rows[i].tried = job.key
                }
                let english = job.lang == .en ? job.original : (try? await sessions[job.lang]?.translate(job.original))?.targetText ?? ""
                guard me == run else { return }
                guard let i = rows.firstIndex(where: { $0.id == job.id }) else { continue }
                let before = rows[i].english
                if job.done {
                    rows[i].translated = true
                    if !english.isEmpty { rows[i].english = english }
                    keep(rows[i])
                } else if !rows[i].done {
                    rows[i].english = grow(before, english, since: rows[i].changedAt, settled: job.settled)
                }
                if rows[i].english != before {
                    rows[i].changedAt = Date()
                    status = nil
                    onRow?(rows[i], before, feeder?.clock ?? 0)
                }
            }
        }
    }

    private func keep(_ r: Row) {
        guard !r.english.isEmpty else { return }
        history.append(Said(id: r.id, start: offset + r.start, end: offset + max(r.end, r.start + 1), lang: r.lang, original: r.original, english: r.english))
    }

    private func watch(_ feeder: Feeder, _ me: Int) async {
        while me == run, !Task.isCancelled {
            try? await Task.sleep(for: .seconds(1))
            guard me == run else { return }
            if let l = needs {   // carry on without a click once the download is there
                if await Self.canTranslate(l) { if me == run { start() }; return }
                if status != listening { status = listening }
                continue
            }
            if Date().timeIntervalSince(lastText) > 7 { rows.removeAll { $0.done } }
            guard rows.isEmpty, audioFile == nil else { continue }
            // A paused video also counts as playing, so warn only if no sound has ever arrived.
            if !feeder.heardAnything, feeder.clock > 6, AudioTap.somethingIsPlaying() {
                status = "Sound is playing but none reaches me. Allow Sotto in System Settings > Privacy & Security > Screen & System Audio Recording. If it is allowed, this app or site blocks it."
            } else {
                status = listening
            }
        }
    }

    private func play(_ url: URL, into feeder: Feeder, _ me: Int) throws {
        let file = try AVAudioFile(forReading: url)
        tasks.append(Task.detached {
            let begin = Date(); var sent = 0.0
            let format = file.processingFormat
            while !Task.isCancelled {
                guard let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4800) else { return }
                if file.framePosition < file.length { try? file.read(into: b, frameCount: 4800) }
                else {
                    b.frameLength = 4800
                    for c in 0..<Int(format.channelCount) { b.floatChannelData![c].update(repeating: 0, count: 4800) }
                }
                feeder.feed(b)
                sent += Double(b.frameLength) / format.sampleRate
                try? await Task.sleep(for: .seconds(max(0, sent - Date().timeIntervalSince(begin))))
            }
        })
    }
}
