import AVFoundation
import SwiftUI

@MainActor
final class Practice: ObservableObject {
    enum Input: String, CaseIterable {
        case microphone = "麦克风"
        case midi = "MIDI 键盘"
    }

    @Published private(set) var mode: HandMode = .both
    @Published var speed = 1.0
    @Published var showFingers = true
    @Published var adaptiveFollowing = true {
        didSet {
            if isListening, oldValue != adaptiveFollowing, input == .microphone { clearInput() }
        }
    }
    @Published private(set) var input: Input = .microphone
    @Published private(set) var moments: [ScoreMoment] = []
    @Published private(set) var measures: [Int] = []
    @Published private(set) var position = 0
    @Published private(set) var isPlaying = false
    @Published private(set) var isListening = false
    @Published private(set) var startingInput = false
    @Published private(set) var midiSources = 0
    @Published private(set) var finished = false
    @Published private(set) var feedback: ScoreFollower.Feedback?
    @Published private(set) var praise: Praise?
    @Published private(set) var microphoneDenied = false
    @Published var error: String?

    private var score: ScoreData?
    private var generation = UUID()
    private var playback: Task<Void, Never>?
    private var preparing: Task<Void, Never>?
    private var targets: [Set<Int>] = []
    private var midiFollower: ScoreFollower?
    private var listeningScore = ListeningScore()
    private var praiseToken = 0
    private var piano: PianoOutput?
    private static let stageTitles = ["很好", "漂亮", "不错", "就是这样", "继续"]
    private lazy var microphone = MicrophoneInput()
    private lazy var midi = MIDIInput()

    var current: ScoreMoment? { moments.indices.contains(position) ? moments[position] : nil }
    private var follower: ScoreFollower {
        ScoreFollower(targets: targets, position: position,
                      mode: input == .midi ? .midi : (adaptiveFollowing ? .adaptive : .strict))
    }
    var measure: Int { current?.measure ?? 1 }
    var progress: Double {
        guard !moments.isEmpty else { return 0 }
        return finished ? 1 : Double(position) / Double(moments.count)
    }
    var highlights: [String] { current?.notes.map(\.id) ?? [] }

    func configure(_ score: ScoreData) {
        self.score = score
        measures = score.measures
        rebuild(at: nil)
    }

    func setMode(_ mode: HandMode) {
        guard self.mode != mode else { return }
        let time = current?.time
        stopPlayback()
        self.mode = mode
        rebuild(at: time)
        if moments.isEmpty { stopListening() }
    }

    func setSpeed(_ value: Double) {
        stopPlayback()
        speed = value
    }

    func seekMeasure(_ number: Int) {
        guard let index = moments.firstIndex(where: { $0.measure == number }) else { return }
        seek(index)
    }

    func seekNote(_ noteID: String) {
        if let index = moments.firstIndex(where: { $0.notes.contains(where: { $0.id == noteID }) }) {
            seek(index)
        } else if let measure = score?.moments.first(where: { $0.notes.contains(where: { $0.id == noteID }) })?.measure {
            seekMeasure(measure)
        }
    }

    func move(_ offset: Int) { seek(position + offset) }
    func reset() { seek(0) }

    func togglePlayback() {
        if isPlaying { stopPlayback(); return }
        guard !moments.isEmpty, score != nil else { return }
        stopListening()
        if finished { reset() }
        let output: PianoOutput
        do { output = try preparePiano() } catch {
            self.error = "无法播放示范，请检查音频输出后再试。"
            piano?.stop()
            return
        }
        isPlaying = true
        let rate = speed
        let start = position
        let notes = playbackNotes(from: start, rate: rate)
        preparing?.cancel()
        preparing = Task { [weak self] in
            await output.warmup(notes)
            guard let self, !Task.isCancelled, isPlaying else { return }
            beginPlayback(output, from: start, rate: rate)
        }
    }

    private func playbackNotes(from index: Int, rate: Double) -> [(pitch: Int, duration: Double)] {
        guard moments.indices.contains(index) else { return [] }
        var notes: [(pitch: Int, duration: Double)] = []
        for moment in moments[index...] {
            for group in Dictionary(grouping: moment.notes, by: \.pitch).values {
                guard let note = group.max(by: { $0.duration < $1.duration }) else { continue }
                notes.append((note.pitch, note.duration / rate))
            }
        }
        return notes
    }

    private func beginPlayback(_ output: PianoOutput, from start: Int, rate: Double) {
        guard let score, moments.indices.contains(start) else { return }
        let clock = ContinuousClock()
        let started = clock.now
        let origin = moments[start].time
        playback = Task { [weak self] in
            guard let self else { return }
            for index in start..<moments.count {
                guard !Task.isCancelled else { return }
                let moment = moments[index]
                try? await clock.sleep(until: started.advanced(by: .seconds(max(0, (moment.time - origin) / rate))))
                guard !Task.isCancelled else { return }
                position = index
                for group in Dictionary(grouping: moment.notes, by: \.pitch).values {
                    guard let note = group.max(by: { $0.duration < $1.duration }) else { continue }
                    output.play(note.pitch, duration: note.duration / rate, count: moment.notes.count)
                }
            }
            try? await clock.sleep(until: started.advanced(by: .seconds(max(0, (score.end - origin) / rate))))
            guard !Task.isCancelled else { return }
            isPlaying = false
            finished = true
            output.stop()
            playback = nil
        }
    }

    func toggleListening() {
        if isListening || startingInput { stopListening(); return }
        startListening()
    }

    func startListening(automatically: Bool = false) {
        guard current != nil, !isListening, !startingInput else { return }
        stopPlayback()
        if finished { reset() }
        listeningScore = ListeningScore()
        praise = nil
        clearInput()
        let token = UUID()
        generation = token
        if input == .midi {
            isListening = true
            midiFollower = follower
            do {
                try midi.start(onPitch: { [weak self] pitch in
                    guard let self, generation == token,
                          let update = midiFollower?.accept([pitch], at: ProcessInfo.processInfo.systemUptime) else { return }
                    apply(update, token: token)
                }, onSources: { [weak self] count in self?.midiSources = count })
            } catch {
                stopListening()
                self.error = "无法启动 MIDI 输入，请重新连接键盘后再试。"
            }
        } else {
            startingInput = true
            Task { [weak self] in
                let granted = await AVAudioApplication.requestRecordPermission()
                guard let self, generation == token else { return }
                microphoneDenied = !granted
                guard granted else {
                    startingInput = false
                    if !automatically { error = "请在系统设置中允许琴伴使用麦克风。" }
                    return
                }
                do {
                    try microphone.start(follower: follower, onReady: { [weak self] in
                        guard let self, generation == token else { return }
                        startingInput = false
                    }, onUpdate: { [weak self] update in self?.apply(update, token: token) })
                    isListening = true
                } catch {
                    startingInput = false
                    microphone.stop()
                    self.error = "无法启动麦克风，请检查输入设备后再试。"
                }
            }
        }
    }

    func setInput(_ input: Input) {
        guard self.input != input else { return }
        let resumeListening = isListening || startingInput
        stopListening()
        self.input = input
        if resumeListening { startListening() }
    }

    func tapKey(_ pitch: Int) {
        guard !isPlaying else { return }
        if isListening || startingInput { return }
        do {
            try preparePiano().play(pitch, duration: 0.32)
        } catch {
            self.error = "无法播放琴键，请检查音频输出后再试。"
        }
    }

    func stop() {
        stopPlayback()
        stopListening()
    }

    func practiceAgain() {
        praise = nil
        reset()
        startListening()
    }

    func dismissPraise(matching token: Int? = nil) {
        if let token, praise?.token != token { return }
        praise = nil
    }

    private func apply(_ update: ScoreFollower.Update, token: UUID) {
        guard generation == token, isListening, current != nil else { return }
        let before = position
        let beforeMeasure = current?.measure
        let steps = min(max(update.position - before, 0), moments.count - before)
        listeningScore.record(update.feedback, steps: steps)
        let next = min(update.position, moments.count - 1)
        if position != next { position = next }
        if update.position >= moments.count {
            let percent = listeningScore.percent
            let line = listeningScore.encouragement
            stopListening(keepPraise: true)
            finished = true
            presentFinale(percent: percent, line: line)
        } else if let beforeMeasure, steps > 0, let landed = moments.indices.contains(next) ? moments[next].measure : nil,
                  landed > beforeMeasure {
            presentStage(completed: beforeMeasure, landed: landed)
        }
        feedback = update.feedback
    }

    private func presentStage(completed: Int, landed: Int) {
        praiseToken += 1
        let title = Self.stageTitles[completed % Self.stageTitles.count]
        let span = landed - completed
        let detail = span <= 1 ? "第 \(completed) 小节完成" : "连过 \(span) 个小节"
        praise = Praise(token: praiseToken, title: title, detail: detail, score: nil)
        if input == .microphone {
            microphone.hush(for: 0.24)
            microphone.playCheer()
        } else {
            CheerSound.play(finale: false)
        }
    }

    private func presentFinale(percent: Int, line: String) {
        praiseToken += 1
        praise = Praise(token: praiseToken, title: "练习完成", detail: line, score: percent)
        CheerSound.play(finale: true)
    }

    private func preparePiano() throws -> PianoOutput {
        let output = piano ?? PianoOutput()
        piano = output
        try output.prepare()
        return output
    }

    private func stopPlayback() {
        preparing?.cancel()
        preparing = nil
        playback?.cancel()
        playback = nil
        isPlaying = false
        piano?.stop()
    }

    private func stopListening(keepPraise: Bool = false) {
        generation = UUID()
        if isListening {
            if input == .microphone { microphone.stop() } else { midi.stop() }
        }
        isListening = false
        startingInput = false
        midiSources = 0
        clearInput()
        if !keepPraise { praise = nil }
    }

    private func clearInput() {
        feedback = nil
        midiFollower = isListening && input == .midi ? follower : nil
        if isListening, input == .microphone { microphone.reset(follower) }
    }

    private func rebuild(at time: Double?) {
        moments = score?.moments.compactMap { moment in
            let notes = moment.notes.filter { mode.includes($0.hand) }
            return notes.isEmpty ? nil : ScoreMoment(time: moment.time, measure: moment.measure, notes: notes)
        } ?? []
        targets = moments.map { Set($0.notes.map(\.pitch)) }
        position = time.flatMap { time in moments.firstIndex(where: { $0.time >= time }) }
            ?? (time == nil ? 0 : max(0, moments.count - 1))
        finished = false
        listeningScore = ListeningScore()
        praise = nil
        clearInput()
    }

    private func seek(_ index: Int) {
        guard moments.indices.contains(index) else { return }
        stopPlayback()
        position = index
        finished = false
        listeningScore = ListeningScore()
        praise = nil
        clearInput()
    }
}

struct Praise: Equatable {
    let token: Int
    let title: String
    let detail: String
    let score: Int?
}
