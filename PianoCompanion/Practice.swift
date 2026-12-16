import AVFoundation
import SwiftUI

@MainActor
final class Practice: ObservableObject {
    enum Input: String, CaseIterable {
        case microphone = "麦克风"
        case midi = "MIDI 键盘"
    }

    enum Feedback: Equatable {
        case correct
        case partial(Int, Int)
        case wrong(Int)
    }

    @Published private(set) var mode: HandMode = .both
    @Published var speed = 0.75
    @Published var showFingers = true
    @Published private(set) var input: Input = .microphone
    @Published private(set) var moments: [ScoreMoment] = []
    @Published private(set) var measures: [Int] = []
    @Published private(set) var position = 0
    @Published private(set) var isPlaying = false
    @Published private(set) var isListening = false
    @Published private(set) var startingInput = false
    @Published private(set) var midiSources = 0
    @Published private(set) var finished = false
    @Published private(set) var feedback: Feedback?
    @Published private(set) var microphoneDenied = false
    @Published var error: String?

    private var score: ScoreData?
    private var generation = UUID()
    private var playback: Task<Void, Never>?
    private var matchedPitches = Set<Int>()
    private var chordStart: TimeInterval?
    private var piano: PianoOutput?
    private lazy var microphone = MicrophoneInput()
    private lazy var midi = MIDIInput()

    var current: ScoreMoment? { moments.indices.contains(position) ? moments[position] : nil }
    private var targetPitches: Set<Int> { Set(current?.notes.map(\.pitch) ?? []) }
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
        guard !moments.isEmpty, let score else { return }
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
        let clock = ContinuousClock()
        let started = clock.now
        let origin = moments[position].time
        playback = Task { [weak self] in
            guard let self else { return }
            for index in position..<moments.count {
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
        clearInput()
        let token = UUID()
        generation = token
        if input == .midi {
            isListening = true
            do {
                try midi.start(onPitch: { [weak self] pitch in self?.accept([pitch], token: token) },
                               onSources: { [weak self] count in self?.midiSources = count })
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
                    try microphone.start(expected: targetPitches, onReady: { [weak self] in
                        guard let self, generation == token else { return }
                        startingInput = false
                    }, onNotes: { [weak self] pitches in self?.accept(pitches, token: token) })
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

    private func accept(_ pitches: Set<Int>, token: UUID) {
        guard generation == token, isListening, current != nil else { return }
        let expected = targetPitches
        let now = ProcessInfo.processInfo.systemUptime
        if let chordStart, now - chordStart > 0.35 {
            matchedPitches.removeAll()
            self.chordStart = nil
        }
        let matching = pitches.intersection(expected)
        // A microphone batch can include residual overtones along with real keys.
        if matching.isEmpty || input == .midi && matching != pitches {
            if input == .midi {
                matchedPitches.removeAll()
                chordStart = nil
            }
            if let pitch = pitches.subtracting(expected).min() { feedback = .wrong(pitch) }
            return
        }
        if chordStart == nil { chordStart = now }
        matchedPitches.formUnion(matching)
        guard matchedPitches == expected else {
            feedback = .partial(matchedPitches.count, expected.count)
            return
        }
        matchedPitches.removeAll()
        chordStart = nil
        if position + 1 == moments.count {
            stopListening()
            finished = true
        } else {
            position += 1
            if input == .microphone { microphone.setTarget(targetPitches) }
        }
        feedback = .correct
    }

    private func preparePiano() throws -> PianoOutput {
        let output = piano ?? PianoOutput()
        piano = output
        try output.prepare()
        return output
    }

    private func stopPlayback() {
        playback?.cancel()
        playback = nil
        isPlaying = false
        piano?.stop()
    }

    private func stopListening() {
        generation = UUID()
        if isListening {
            if input == .microphone { microphone.stop() } else { midi.stop() }
        }
        isListening = false
        startingInput = false
        midiSources = 0
        clearInput()
    }

    private func clearInput() {
        matchedPitches.removeAll()
        chordStart = nil
        feedback = nil
        if isListening, input == .microphone { microphone.setTarget(targetPitches, reset: true) }
    }

    private func rebuild(at time: Double?) {
        moments = score?.moments.compactMap { moment in
            let notes = moment.notes.filter { mode.includes($0.hand) }
            return notes.isEmpty ? nil : ScoreMoment(time: moment.time, measure: moment.measure, notes: notes)
        } ?? []
        position = time.flatMap { time in moments.firstIndex(where: { $0.time >= time }) }
            ?? (time == nil ? 0 : max(0, moments.count - 1))
        finished = false
        clearInput()
    }

    private func seek(_ index: Int) {
        guard moments.indices.contains(index) else { return }
        stopPlayback()
        position = index
        finished = false
        clearInput()
    }
}
