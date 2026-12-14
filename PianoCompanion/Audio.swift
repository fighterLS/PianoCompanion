import Accelerate
import AVFoundation
import CoreMIDI

final class PitchDetector {
    private let window = 4096
    private let hop = 768
    private let stride: Int
    private let rate: Double
    private var samples = [Float](repeating: 0, count: 4096)
    private var difference = [Float](repeating: 0, count: 1025)
    private var index = 0
    private var count = 0
    private var advance = 0
    private var sum: Float = 0
    private var batch = 0
    private var previous: Int?
    private var stable = 0
    private var reported: Int?
    private var quiet = 0
    private var previousLevel: Float = 0
    private var localPower: Float = 0
    var onPitch: ((Int) -> Void)?

    init(sampleRate: Double) {
        stride = max(1, Int((sampleRate / 24_000).rounded()))
        rate = sampleRate / Double(stride)
    }

    func consume(_ buffer: UnsafeBufferPointer<Float>) {
        for sample in buffer {
            sum += sample
            batch += 1
            guard batch == stride else { continue }
            let filtered = sum / Float(stride)
            samples[index] = filtered
            localPower += filtered * filtered
            sum = 0
            batch = 0
            index = (index + 1) % window
            count = min(count + 1, window)
            advance += 1
            if advance == hop {
                let level = sqrt(localPower / Float(hop))
                localPower = 0
                advance = 0
                if count == window { inspect(level: level) }
            }
        }
    }

    private func inspect(level: Float) {
        if level < 0.0035 {
            quiet += 1
            if quiet >= 2 {
                reported = nil
                previous = nil
                stable = 0
            }
            previousLevel = level
            return
        }
        if level > max(previousLevel * 1.9, 0.009), previousLevel > 0 {
            reported = nil
            stable = 0
        }
        quiet = 0
        previousLevel = level
        let ordered = Array(samples[index...] + samples[..<index])
        guard let pitch = estimate(ordered) else { return }
        stable = previous == pitch ? stable + 1 : 1
        previous = pitch
        if stable >= 2, reported != pitch {
            reported = pitch
            onPitch?(pitch)
        }
    }

    private func estimate(_ input: [Float]) -> Int? {
        let minLag = max(2, Int(rate / 4550))
        let maxLag = min(1024, Int(rate / 26))
        guard maxLag > minLag else { return nil }
        let comparison = window - maxLag
        var running: Float = 0
        input.withUnsafeBufferPointer { input in
            let start = input.baseAddress!
            for lag in 1...maxLag {
                var distance: Float = 0
                vDSP_distancesq(start, 1, start + lag, 1, &distance, vDSP_Length(comparison))
                running += distance
                difference[lag] = running > 0 ? distance * Float(lag) / running : 1
            }
        }
        var lag = minLag
        while lag < maxLag - 1, difference[lag] >= 0.16 { lag += 1 }
        guard difference[lag] < 0.16 else { return nil }
        while lag < maxLag - 1, difference[lag + 1] < difference[lag] { lag += 1 }
        let left = difference[lag - 1], center = difference[lag], right = difference[lag + 1]
        let curvature = 2 * (2 * center - left - right)
        let shift = abs(curvature) > 0.00001 ? (right - left) / curvature : 0
        let frequency = rate / (Double(lag) + Double(shift))
        let exactNote = 69 + 12 * log2(frequency / 440)
        let rounded = exactNote.rounded()
        guard abs(rounded - exactNote) < 0.46, (21...108).contains(rounded) else { return nil }
        return Int(rounded)
    }
}

@MainActor
final class MicrophoneInput {
    private let engine = AVAudioEngine()
    private var running = false

    func start(onPitch: @escaping (Int) -> Void) throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .measurement)
        try session.setActive(true)
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw AudioError.noInput }
        let detector = PitchDetector(sampleRate: format.sampleRate)
        detector.onPitch = { pitch in DispatchQueue.main.async { onPitch(pitch) } }
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            guard let channel = buffer.floatChannelData?.pointee else { return }
            detector.consume(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
        }
        running = true
        do {
            try engine.start()
        } catch {
            stop()
            throw error
        }
    }

    func stop() {
        if running {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            engine.reset()
            running = false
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
