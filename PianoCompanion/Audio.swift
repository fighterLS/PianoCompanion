import AVFoundation
import CoreMIDI
import os

@MainActor
final class MicrophoneInput {
    private struct Session {
        var follower: ScoreFollower
        var revision = 0
        var pending: ScoreFollower.Update?
        var ignoreUntil = Date.distantPast
    }

    private let engine = AVAudioEngine()
    private let cheer = AVAudioPlayerNode()
    private var session: OSAllocatedUnfairLock<Session>?

    func start(follower: ScoreFollower, onReady: @escaping () -> Void,
               onUpdate: @escaping (ScoreFollower.Update) -> Void) throws {
        let audio = AVAudioSession.sharedInstance()
        try audio.setCategory(.playAndRecord, mode: .measurement, options: [.defaultToSpeaker])
        try? audio.setPreferredIOBufferDuration(0.008)
        try audio.setActive(true)
        if cheer.engine == nil {
            engine.attach(cheer)
            if let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1) {
                engine.connect(cheer, to: engine.mainMixerNode, format: format)
            }
        }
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
                guard Date() >= state.ignoreUntil, state.revision == revision,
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

    func hush(for seconds: TimeInterval) {
        session?.withLock {
            $0.ignoreUntil = Date().addingTimeInterval(seconds)
            $0.pending = nil
            $0.revision += 1
        }
    }

    func playCheer() {
        guard engine.isRunning, cheer.engine != nil, let buffer = CheerSound.buffer(finale: false) else { return }
        cheer.scheduleBuffer(buffer, at: nil, options: .interrupts)
        cheer.play()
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
    private let players = (0..<24).map { _ in AVAudioPlayerNode() }
    private var nextPlayer = 0
    private var heldCache: [Int: AVAudioPCMBuffer] = [:]
    private var heldSeconds: [Int: Double] = [:]
    private var clipCache: [Int: AVAudioPCMBuffer] = [:]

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

    /// Renders each pitch once, off the main actor, then trims it to the written durations.
    /// Playback only schedules those finished buffers.
    func warmup(_ notes: [(pitch: Int, duration: Double)]) async {
        var neededHeld: [Int: Double] = [:]
        var clips: [(key: Int, pitch: Int, seconds: Double)] = []
        var seen = Set<Int>()
        for note in notes {
            guard (21...108).contains(note.pitch) else { continue }
            let (key, seconds) = Self.quantized(note.pitch, note.duration)
            let held = seconds + PianoTone.tail(for: note.pitch)
            if held > (heldSeconds[note.pitch] ?? 0) {
                neededHeld[note.pitch] = max(neededHeld[note.pitch] ?? 0, held)
            }
            if clipCache[key] == nil, seen.insert(key).inserted {
                clips.append((key, note.pitch, seconds))
            }
        }
        guard !neededHeld.isEmpty || !clips.isEmpty else { return }
        let rate = format.sampleRate
        let existing = heldCache
        let prepared = await Self.prepare(neededHeld, clips: clips, existing: existing, rate: rate)
        guard !Task.isCancelled else { return }
        for item in prepared.held {
            if item.seconds >= (heldSeconds[item.pitch] ?? 0) {
                heldCache[item.pitch] = item.buffer
                heldSeconds[item.pitch] = item.seconds
            }
        }
        for item in prepared.clips {
            clipCache[item.key] = item.buffer
        }
    }

    func play(_ pitch: Int, duration: Double, count: Int = 1) {
        guard engine.isRunning, (21...108).contains(pitch) else { return }
        let (key, _) = Self.quantized(pitch, duration)
        guard let sound = clipCache[key] else { return }
        let player = players[nextPlayer]
        nextPlayer = (nextPlayer + 1) % players.count
        player.stop()
        player.volume = Float(0.85 / sqrt(Double(max(1, count))))
        player.scheduleBuffer(sound)
        player.play()
    }

    private static func quantized(_ pitch: Int, _ duration: Double) -> (key: Int, seconds: Double) {
        let milliseconds = Int((min(3, max(0.10, duration)) * 20).rounded()) * 50
        return (pitch * 10_000 + milliseconds, Double(milliseconds) / 1000)
    }

    private struct HeldTone: @unchecked Sendable {
        let pitch: Int
        let seconds: Double
        let buffer: AVAudioPCMBuffer
    }

    private struct ClipTone: @unchecked Sendable {
        let key: Int
        let buffer: AVAudioPCMBuffer
    }

    private nonisolated static func prepare(
        _ neededHeld: [Int: Double],
        clips: [(key: Int, pitch: Int, seconds: Double)],
        existing: [Int: AVAudioPCMBuffer],
        rate: Double
    ) async -> (held: [HeldTone], clips: [ClipTone]) {
        let held = await withTaskGroup(of: HeldTone?.self) { group in
            for (pitch, seconds) in neededHeld {
                group.addTask {
                    guard !Task.isCancelled else { return nil }
                    let frames = Int(seconds * rate)
                    guard frames > 0,
                          let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
                          let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
                          let samples = buffer.floatChannelData?.pointee else { return nil }
                    buffer.frameLength = AVAudioFrameCount(frames)
                    PianoTone.render(pitch: pitch, duration: seconds, rate: rate, into: samples, count: frames)
                    return HeldTone(pitch: pitch, seconds: seconds, buffer: buffer)
                }
            }
            var result: [HeldTone] = []
            for await item in group {
                if let item { result.append(item) }
            }
            return result
        }
        var sources = existing
        for item in held {
            sources[item.pitch] = item.buffer
        }
        let clipped = await withTaskGroup(of: ClipTone?.self) { group in
            for clip in clips {
                guard let source = sources[clip.pitch], let samples = source.floatChannelData?.pointee else { continue }
                let heldCount = Int(source.frameLength)
                group.addTask {
                    guard !Task.isCancelled else { return nil }
                    let count = Int((clip.seconds + PianoTone.tail(for: clip.pitch)) * rate)
                    guard count > 0,
                          let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
                          let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)),
                          let destination = buffer.floatChannelData?.pointee else { return nil }
                    buffer.frameLength = AVAudioFrameCount(count)
                    PianoTone.applyDamper(held: samples, heldCount: heldCount, pitch: clip.pitch, duration: clip.seconds, rate: rate, into: destination, count: count)
                    return ClipTone(key: clip.key, buffer: buffer)
                }
            }
            var result: [ClipTone] = []
            for await item in group {
                if let item { result.append(item) }
            }
            return result
        }
        return (held, clipped)
    }

    func stop() {
        guard engine.isRunning else { return }
        players.forEach { $0.stop() }
        engine.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

}

@MainActor
enum CheerSound {
    private static var player: AVAudioPlayer?

    static func play(finale: Bool) {
        if finale {
            let session = AVAudioSession.sharedInstance()
            try? session.setCategory(.playback, mode: .default)
            try? session.setActive(true)
        }
        guard let buffer = buffer(finale: finale), let data = wave(buffer),
              let player = try? AVAudioPlayer(data: data) else { return }
        player.volume = finale ? 0.9 : 0.8
        self.player = player
        player.play()
    }

    static func buffer(finale: Bool) -> AVAudioPCMBuffer? {
        let rate = 48_000.0
        let tones: [(Double, Double)] = finale
            ? [(523.25, 0), (659.25, 0.09), (783.99, 0.18), (1046.50, 0.27)]
            : [(1046.50, 0), (1318.51, 0.045), (1567.98, 0.09)]
        let duration = finale ? 0.78 : 0.18
        let count = Int(duration * rate)
        guard count > 0,
              let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)),
              let samples = buffer.floatChannelData?.pointee else { return nil }
        buffer.frameLength = AVAudioFrameCount(count)
        for index in 0..<count { samples[index] = 0 }
        for (frequency, start) in tones {
            let begin = min(count, Int(start * rate))
            for index in begin..<count {
                let time = Double(index - begin) / rate
                let envelope = exp((finale ? -3.4 : -11) * time) * (1 - exp(-48 * time))
                samples[index] += Float(sin(2 * .pi * frequency * time) * envelope * 0.22)
            }
        }
        return buffer
    }

    private static func wave(_ buffer: AVAudioPCMBuffer) -> Data? {
        guard let samples = buffer.floatChannelData?.pointee else { return nil }
        let count = Int(buffer.frameLength)
        let rate = UInt32(buffer.format.sampleRate)
        var data = Data()
        func text(_ value: String) { data.append(contentsOf: value.utf8) }
        func u32(_ value: UInt32) { var little = value.littleEndian; data.append(Data(bytes: &little, count: 4)) }
        func u16(_ value: UInt16) { var little = value.littleEndian; data.append(Data(bytes: &little, count: 2)) }
        text("RIFF")
        u32(36 + UInt32(count * 2))
        text("WAVE")
        text("fmt ")
        u32(16)
        u16(1)
        u16(1)
        u32(rate)
        u32(rate * 2)
        u16(2)
        u16(16)
        text("data")
        u32(UInt32(count * 2))
        for index in 0..<count {
            let clamped = max(-1, min(1, samples[index]))
            var little = Int16(clamped * 32767).littleEndian
            data.append(Data(bytes: &little, count: 2))
        }
        return data
    }
}
