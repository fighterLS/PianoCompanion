import Foundation

// Run on macOS:
// swiftc -O PianoCompanion/PitchDetector.swift Tests/PitchDetectorChecks.swift -o /tmp/pitch-check
// /tmp/pitch-check
@main
struct PitchDetectorChecks {
    private struct Note {
        let pitch: Int
        let start: Double
        var duration: Double = 0.36
        var volume: Double = 0.09
        var second: Double = 0.36
        var stretch: Double = 0

        func sample(at time: Double) -> Double {
            let age = time - start
            guard age >= 0, age < duration else { return 0 }
            let frequency = 440 * pow(2, Double(pitch - 69) / 12)
            let envelope = min(1, age / 0.008, (duration - age) / 0.03) * exp(-2 * age)
            if stretch == 0 {
                let phase = 2 * Double.pi * frequency * age
                return volume * envelope * (sin(phase) + second * sin(2 * phase) + 0.16 * sin(3 * phase))
            }
            let weights = [1.0, second, 0.16]
            let wave = weights.enumerated().reduce(0.0) { sum, item in
                let n = Double(item.offset + 1)
                let partial = frequency * n * sqrt(1 + stretch * n * n)
                return sum + item.element * sin(2 * .pi * partial * age)
            }
            return volume * envelope * wave
        }
    }

    static func main() {
        var failures = 0
        for rate in [44_100.0, 48_000.0] {
            let chord = [48, 55, 64, 67].map { Note(pitch: $0, start: 0.1) }
            expect(chord, rate: rate, [48, 55, 64, 67], maximumSpread: 0.35)
            expect([48, 60].map { Note(pitch: $0, start: 0.1) }, rate: rate, [48, 60])
            expect([Note(pitch: 48, start: 0.1)], rate: rate, [48])
            expect([Note(pitch: 60, start: 0.1, duration: 0.7),
                    Note(pitch: 64, start: 0.41)], rate: rate, [60, 64])
            expect([Note(pitch: 60, start: 0.1, duration: 0.2),
                    Note(pitch: 60, start: 0.55)], rate: rate, [60, 60])
            // The fast path must not convert a held key into timed repeats.
            expect([Note(pitch: 62, start: 0, duration: 0.95)], rate: rate, [62],
                   targets: [[62], [62], [62]])
            expect([Note(pitch: 36, start: 0, duration: 0.95, stretch: 0.0004)], rate: rate, [36],
                   targets: [[36], [36], [36]])
            expect([Note(pitch: 60, start: 0, duration: 0.10),
                    Note(pitch: 64, start: 0.52, duration: 0.24)],
                   rate: rate, [60, 64], targets: [[60], [64]], notBefore: [64: 0.52])
            expect([60, 62, 67].map { Note(pitch: $0, start: 0, duration: 0.8) },
                   rate: rate, [60, 62, 67], targets: [[60, 62, 67]], maximumSpread: 0.35)
            expect([], rate: rate, [])

            // Opening of the Gigue: short bass notes with a strong second partial.
            expect([Note(pitch: 43, start: 0, duration: 0.18),
                    Note(pitch: 45, start: 0.24, duration: 0.14, volume: 0.06, second: 1.5),
                    Note(pitch: 47, start: 0.48, duration: 0.10)],
                   rate: rate, [43, 45, 47], targets: [[43], [45], [47]], notBefore: [45: 0.24, 47: 0.48])
            for start in [0.0, 0.10, 0.51] {
                expect([Note(pitch: 45, start: start, duration: 0.10, second: 1.5)],
                       rate: rate, [45], targets: [[45], [57]])
            }
            expect([Note(pitch: 45, start: 0, volume: 0.008, second: 12)],
                   rate: rate, [45], targets: [[45]])
            expect([Note(pitch: 57, start: 0)], rate: rate, [57], targets: [[45]])
            expect([Note(pitch: 45, start: 0, second: 1.5)], rate: rate, [45], targets: [[57]])
            expect([Note(pitch: 46, start: 0)], rate: rate, [46], targets: [[45]])
            expect([Note(pitch: 45, start: 0, duration: 0.8, second: 1.5)],
                   rate: rate, [45], targets: [[45], [57]])
            expect([45, 57].map { Note(pitch: $0, start: 0) },
                   rate: rate, [45, 57], targets: [[45, 57]], maximumSpread: 0.35)
            expect(chord, rate: rate, [48, 55, 64, 67], targets: [[48, 55, 64, 67]], maximumSpread: 0.35)
            expect([], rate: rate, [], targets: [[45]])
            // A faint tone masked by a sustained note must not lock out the real strike.
            expect([Note(pitch: 64, start: 0, duration: 0.9),
                    Note(pitch: 45, start: 0, duration: 0.9, volume: 0.005),
                    Note(pitch: 45, start: 0.5, duration: 0.15)],
                   rate: rate, [45, 64], targets: [[45]], notBefore: [45: 0.5])
            checkSeek(rate: rate)
            failures += checkRuns(rate: rate)
        }
        if failures > 0 { print("Failed \(failures) fast runs"); exit(1) }
        print("Pitch detector checks passed")
    }

    private static func checkRuns(rate: Double) -> Int {
        let runs = [
            Array(repeating: 62, count: 16),
            Array(repeating: 60, count: 16),
            Array(repeating: 67, count: 16),
            Array(repeating: 69, count: 16),
            (0..<16).map { $0.isMultiple(of: 2) ? 62 : 60 },
            (0..<16).map { $0.isMultiple(of: 2) ? 75 : 74 },
            [43, 45, 47, 48, 50, 52, 53, 55, 57, 55, 53, 52, 50, 48, 47, 45],
            [60, 62, 64, 65, 67, 69, 71, 72, 74, 72, 71, 69, 67, 65, 64, 62],
            Array(repeating: 36, count: 8),
            Array(repeating: 38, count: 8),
            Array(repeating: 40, count: 8)
        ]
        var failures = 0
        var delays: [Double] = []
        for bpm in stride(from: 120, through: 180, by: 10) {
            let step = 15 / Double(bpm)
            for run in runs {
                let notes = run.enumerated().map {
                    Note(pitch: $0.element, start: 0.1 + Double($0.offset) * step, duration: 1.5 * step,
                         stretch: $0.element <= 40 ? 0.0004 : 0)
                }
                let detector = PitchDetector(sampleRate: rate)!
                var index = 0
                var events: [String] = []
                var valid = true
                detector.onNotes = { [weak detector] pitches in
                    guard let time = detector?.audioTime else { return }
                    events.append("\(pitches.sorted())@\(Int(time * 1000))")
                    guard index < notes.count, pitches == [notes[index].pitch],
                          time >= notes[index].start, time < notes[index].start + 0.15 else {
                        valid = false
                        return
                    }
                    delays.append(time - notes[index].start)
                    index += 1
                }
                for start in stride(from: 0, to: Int((notes.last!.start + 0.55) * rate), by: 1024) {
                    detector.setTarget([run[min(index, run.count - 1)]])
                    let buffer = (start..<start + 1024).map { frame in
                        Float(notes.reduce(0) { $0 + $1.sample(at: Double(frame) / rate) })
                    }
                    buffer.withUnsafeBufferPointer(detector.consume)
                }
                if !valid || index != run.count {
                    failures += 1
                    print("Failed \(Int(rate)) Hz \(bpm) BPM \(run.prefix(2)): \(events.joined(separator: " "))")
                }
            }
        }
        if failures == 0 {
            delays.sort()
            print("\(Int(rate)) Hz, \(delays.count) attacks, detector delay (ms): median \(Int(delays[delays.count / 2] * 1000)), p95 \(Int(delays[delays.count * 95 / 100] * 1000)), max \(Int(delays.last! * 1000))")
        }
        return failures
    }

    private static func checkSeek(rate: Double) {
        let detector = PitchDetector(sampleRate: rate)!
        var heard: [Int] = []
        detector.onNotes = { heard.append(contentsOf: $0) }
        let note = Note(pitch: 45, start: 0, duration: 0.6)
        let samples = (0..<Int(rate * 0.6)).map { Float(note.sample(at: Double($0) / rate)) }
        let split = Int(rate * 0.24)
        detector.setTarget([45])
        samples[..<split].withUnsafeBufferPointer(detector.consume)
        precondition(heard == [45])
        detector.setTarget([45], revision: 1)
        samples[split...].withUnsafeBufferPointer(detector.consume)
        precondition(heard == [45, 45], "Seeking must clear the previous attack")
    }

    private static func expect(_ notes: [Note], rate: Double, _ expected: [Int],
                               targets: [Set<Int>] = [], notBefore: [Int: Double] = [:], maximumSpread: Double? = nil) {
        let detector = PitchDetector(sampleRate: rate)!
        var heard: [Int] = []
        var sampleTime = 0.0
        var emissions: [Double] = []
        var ready = false
        detector.onReady = {
            precondition(!ready && (0.06...0.09).contains(sampleTime))
            ready = true
        }
        detector.onNotes = {
            precondition(ready)
            for pitch in $0 {
                precondition(sampleTime >= notBefore[pitch, default: 0], "Premature strike: \(pitch) at \(sampleTime)")
            }
            heard.append(contentsOf: $0)
            emissions.append(sampleTime)
        }
        for start in stride(from: 0, to: Int(rate), by: 1024) {
            if !targets.isEmpty { detector.setTarget(targets[min(emissions.count, targets.count - 1)]) }
            let end = min(start + 1024, Int(rate))
            sampleTime = Double(end) / rate
            let buffer = (start..<end).map { frame in
                let time = Double(frame) / rate
                return Float(notes.reduce(0) { $0 + $1.sample(at: time) })
            }
            buffer.withUnsafeBufferPointer(detector.consume)
        }
        precondition(ready)
        if targets.count > 1 { precondition(heard == expected, "Unexpected sequence: \(heard)") }
        precondition(heard.sorted() == expected, "At \(rate) Hz, \(notes): expected \(expected), got \(heard)")
        if let maximumSpread, let first = emissions.first, let last = emissions.last {
            precondition(last - first <= maximumSpread, "Chord recognition exceeded the matching window")
        }
    }
}
