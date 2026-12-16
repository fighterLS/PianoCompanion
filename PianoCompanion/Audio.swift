import AVFoundation
import CoreMIDI
import os

@MainActor
final class MicrophoneInput {
    private struct Target {
        var pitches: Set<Int>
        var revision = 0
    }

    private let engine = AVAudioEngine()
    private var target: OSAllocatedUnfairLock<Target>?

    func start(expected: Set<Int>, onReady: @escaping () -> Void, onNotes: @escaping (Set<Int>) -> Void) throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .measurement)
        try session.setActive(true)
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0,
              let detector = PitchDetector(sampleRate: format.sampleRate) else { throw AudioError.noInput }
        // Snapshot the score once per buffer; FFT and history stay on the tap thread.
        let target = OSAllocatedUnfairLock(initialState: Target(pitches: expected))
        self.target = target
        detector.onReady = { DispatchQueue.main.async { onReady() } }
        detector.onNotes = { [weak detector] pitches in
            let revision = detector?.revision
            DispatchQueue.main.async {
                guard target.withLock({ $0.revision }) == revision else { return }
                onNotes(pitches)
            }
        }
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            guard let channel = buffer.floatChannelData?.pointee else { return }
            let snapshot = target.withLock { $0 }
            detector.setTarget(snapshot.pitches, revision: snapshot.revision)
            detector.consume(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
        }
        do {
            try engine.start()
        } catch {
            stop()
            throw error
        }
    }

    func setTarget(_ pitches: Set<Int>, reset: Bool = false) {
        target?.withLock {
            $0.pitches = pitches
            if reset { $0.revision += 1 }
        }
    }

    func stop() {
        if target != nil {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            engine.reset()
            target = nil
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
    private let format = AVAudioFormat(standardFormatWithSampleRate: 22_050, channels: 1)!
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
        let partials: [(weight: Double, angle: Double)] = [1.0, 0.37, 0.17, 0.08, 0.03].enumerated().compactMap { i, weight in
            let frequency = fundamental * Double(i + 1) * sqrt(1 + 0.00025 * Double(i * i))
            return frequency < rate / 2 ? (weight, 2 * .pi * frequency / rate) : nil
        }
        for frame in 0..<Int(length) {
            let time = Double(frame) / rate
            let release = max(0, min(1, (duration + 0.08 - time) / 0.12))
            let envelope = min(1, time / 0.004) * exp(-2.1 * time) * release
            var wave = 0.0
            for (index, partial) in partials.enumerated() {
                wave += partial.weight * sin(partial.angle * Double(frame)) * exp(-Double(index) * time * 2.8)
            }
            samples[frame] = Float(wave * envelope * 0.30)
        }
        return sound
    }
}
