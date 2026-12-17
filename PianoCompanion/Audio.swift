import AVFoundation
import CoreMIDI
import os

@MainActor
final class MicrophoneInput {
    private struct Session {
        var follower: ScoreFollower
        var revision = 0
        var pending: ScoreFollower.Update?
    }

    private let engine = AVAudioEngine()
    private var session: OSAllocatedUnfairLock<Session>?

    func start(follower: ScoreFollower, onReady: @escaping () -> Void,
               onUpdate: @escaping (ScoreFollower.Update) -> Void) throws {
        let audio = AVAudioSession.sharedInstance()
        try audio.setCategory(.record, mode: .measurement)
        try? audio.setPreferredIOBufferDuration(0.008)
        try audio.setActive(true)
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0,
              let detector = PitchDetector(sampleRate: format.sampleRate) else { throw AudioError.noInput }
        let session = OSAllocatedUnfairLock(initialState: Session(follower: follower))
        self.session = session
        detector.onReady = { DispatchQueue.main.async { onReady() } }
        detector.onNotes = { [weak detector] pitches in
            guard let detector else { return }
            // Match every attack in audio order, even within one large tap.
            // Coalesce UI work only; the next target never waits for WebKit.
            let revision = detector.revision
            let schedule = session.withLock { state in
                guard state.revision == revision,
                      let update = state.follower.accept(pitches, at: detector.audioTime) else { return false }
                detector.setTarget(state.follower.expected, revision: revision)
                let schedule = state.pending == nil
                state.pending = update
                return schedule
            }
            guard schedule else { return }
            DispatchQueue.main.async {
                let update = session.withLock { state -> ScoreFollower.Update? in
                    guard state.revision == revision else { return nil }
                    defer { state.pending = nil }
                    return state.pending
                }
                if let update { onUpdate(update) }
            }
        }
        input.installTap(onBus: 0, bufferSize: 512, format: format) { buffer, _ in
            guard let channel = buffer.floatChannelData?.pointee else { return }
            let (pitches, revision) = session.withLock { ($0.follower.expected, $0.revision) }
            detector.setTarget(pitches, revision: revision)
            detector.consume(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
        }
        do {
            try engine.start()
        } catch {
            stop()
            throw error
        }
    }

    func reset(_ follower: ScoreFollower) {
        session?.withLock {
            $0.follower = follower
            $0.pending = nil
            $0.revision += 1
        }
    }

    func stop() {
        if session != nil {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            engine.reset()
            session = nil
        }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

enum AudioError: Error {
    case noInput, noMIDI
}

@MainActor
final class MIDIInput {
    private var client = MIDIClientRef()
    private var port = MIDIPortRef()
    private var sources = Set<MIDIEndpointRef>()
    private var onPitch: ((Int) -> Void)?
    private var onSources: ((Int) -> Void)?

    func start(onPitch: @escaping (Int) -> Void, onSources: @escaping (Int) -> Void) throws {
        self.onPitch = onPitch
        self.onSources = onSources
        guard MIDIClientCreateWithBlock("PianoCompanion" as CFString, &client, { [weak self] _ in
            DispatchQueue.main.async { self?.refresh() }
        }) == noErr else { throw AudioError.noMIDI }
        guard MIDIInputPortCreateWithProtocol(client, "Piano" as CFString, ._1_0, &port, { [weak self] events, _ in
            guard let self else { return }
            MIDIEventListForEachEvent(events, { context, _, event in
                guard event.type == .channelVoice1, event.channelVoice1.status == .noteOn,
                      event.channelVoice1.note.velocity > 0, let context else { return }
                let target = Unmanaged<MIDIInput>.fromOpaque(context).takeUnretainedValue()
                let pitch = Int(event.channelVoice1.note.number)
                DispatchQueue.main.async { target.onPitch?(pitch) }
            }, Unmanaged.passUnretained(self).toOpaque())
        }) == noErr else {
            stop()
            throw AudioError.noMIDI
        }
        refresh()
    }

    private func refresh() {
        guard port != 0 else { return }
        let present = Set((0..<MIDIGetNumberOfSources()).map { MIDIGetSource($0) }.filter { $0 != 0 })
        for source in sources.subtracting(present) {
            MIDIPortDisconnectSource(port, source)
            sources.remove(source)
        }
        for source in present.subtracting(sources) {
            if MIDIPortConnectSource(port, source, nil) == noErr { sources.insert(source) }
        }
        onSources?(sources.count)
    }

    func stop() {
        onPitch = nil
        onSources = nil
        if port != 0 { MIDIPortDispose(port) }
        if client != 0 { MIDIClientDispose(client) }
        port = 0
        client = 0
        sources.removeAll()
    }
}

@MainActor
final class PianoOutput {
    private let engine = AVAudioEngine()
    private let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
    private let players = (0..<16).map { _ in AVAudioPlayerNode() }
    private var nextPlayer = 0
    private var soundCache: [Int: AVAudioPCMBuffer] = [:]

    init() {
        for player in players {
            engine.attach(player)
            engine.connect(player, to: engine.mainMixerNode, format: format)
        }
    }

    func prepare() throws {
        if engine.isRunning { return }
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .default, options: .mixWithOthers)
        try session.setActive(true)
        try engine.start()
    }

    func play(_ pitch: Int, duration: Double, count: Int = 1) {
        guard engine.isRunning, (21...108).contains(pitch) else { return }
        let milliseconds = Int((min(3, max(0.10, duration)) * 20).rounded()) * 50
        let key = pitch * 10_000 + milliseconds
        let sound: AVAudioPCMBuffer
        if let cached = soundCache[key] {
            sound = cached
        } else {
            guard let rendered = makeSound(pitch, duration: Double(milliseconds) / 1000) else { return }
            if soundCache.count >= 40 { soundCache.removeAll(keepingCapacity: true) }
            soundCache[key] = rendered
            sound = rendered
        }
        let player = players[nextPlayer]
        nextPlayer = (nextPlayer + 1) % players.count
        player.stop()
        player.volume = Float(0.85 / sqrt(Double(max(1, count))))
        player.scheduleBuffer(sound)
        player.play()
    }

    func stop() {
        guard engine.isRunning else { return }
        players.forEach { $0.stop() }
        engine.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func makeSound(_ pitch: Int, duration: Double) -> AVAudioPCMBuffer? {
        let rate = format.sampleRate
        let length = AVAudioFrameCount((duration + 0.08) * rate)
        guard let sound = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: length),
              let samples = sound.floatChannelData?.pointee else { return nil }
        sound.frameLength = length
        let fundamental = 440 * pow(2, Double(pitch - 69) / 12)
        // Low notes need more partials to reach the same brightness; high notes roll off sooner.
        let rolloff = pitch < 52 ? 0.74 : pitch < 76 ? 0.55 : 0.7
        let maxPartials = pitch < 48 ? 64 : pitch < 60 ? 40 : 22
        let ceiling = min(rate * 0.45, pitch < 60 ? 6_500 : 10_000)
        var partials: [(weight: Double, damp: Double, sinStep: Double, cosStep: Double)] = []
        for index in 0..<maxPartials {
            let frequency = fundamental * Double(index + 1) * sqrt(1 + 0.00028 * Double(index * index))
            if frequency >= ceiling { break }
            let decay = Double(index) * 1.15 + Double(index * index) * 0.04
            let angle = 2 * .pi * frequency / rate
            partials.append((pow(Double(index + 1), -rolloff), exp(-decay / rate), sin(angle), cos(angle)))
        }
        var oscillators = partials.map { _ in (sine: 0.0, cosine: 1.0, level: 1.0) }
        let bodyStep = exp(-2.1 / rate)
        var body = 1.0
        var noiseLow = 0.0
        var noiseState = UInt32(1_664_525 &+ pitch &* 1_013_904_223)
        for frame in 0..<Int(length) {
            let time = Double(frame) / rate
            let release = max(0, min(1, (duration + 0.08 - time) / 0.12))
            let envelope = min(1, time / 0.0012) * body * release
            var wave = 0.0
            for index in partials.indices {
                let partial = partials[index]
                let sine = oscillators[index].sine
                let cosine = oscillators[index].cosine
                oscillators[index].sine = sine * partial.cosStep + cosine * partial.sinStep
                oscillators[index].cosine = cosine * partial.cosStep - sine * partial.sinStep
                oscillators[index].level *= partial.damp
                wave += partial.weight * oscillators[index].sine * oscillators[index].level
            }
            noiseState = noiseState &* 1_664_525 &+ 1_013_904_223
            let noise = Double(Int32(bitPattern: noiseState)) / Double(Int32.max)
            noiseLow += (noise - noiseLow) * 0.12
            let burst = min(1, time / 0.0008) * max(0, 1 - time / 0.016)
            let raw = wave * envelope * 0.32 + (noise - noiseLow) * burst * 0.08
            samples[frame] = Float(raw / (1 + 0.85 * abs(raw)))
            body *= bodyStep
        }
        return sound
    }
}
