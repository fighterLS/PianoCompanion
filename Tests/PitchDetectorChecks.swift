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

        func sample(at time: Double) -> Double {
            let age = time - start
            guard age >= 0, age < duration else { return 0 }
            let frequency = 440 * pow(2, Double(pitch - 69) / 12)
            let envelope = min(1, age / 0.008, (duration - age) / 0.03) * exp(-2 * age)
            let phase = 2 * Double.pi * frequency * age
            return volume * envelope * (sin(phase) + 0.36 * sin(2 * phase) + 0.16 * sin(3 * phase))
        }
    }

    static func main() {
        for rate in [44_100.0, 48_000.0] {
            let chord = [48, 55, 64, 67].map { Note(pitch: $0, start: 0.1) }
            expect(chord, rate: rate, [48, 55, 64, 67], maximumSpread: 0.35)
            expect([48, 60].map { Note(pitch: $0, start: 0.1) }, rate: rate, [48, 60])
            expect([Note(pitch: 48, start: 0.1)], rate: rate, [48])
            expect([Note(pitch: 60, start: 0.1, duration: 0.7),
                    Note(pitch: 64, start: 0.41)], rate: rate, [60, 64])
            expect([Note(pitch: 60, start: 0.1, duration: 0.2),
                    Note(pitch: 60, start: 0.55)], rate: rate, [60, 60])
            expect([], rate: rate, [])
        }
        print("Pitch detector checks passed")
    }

    private static func expect(_ notes: [Note], rate: Double, _ expected: [Int], maximumSpread: Double? = nil) {
        let detector = PitchDetector(sampleRate: rate)!
        var heard: [Int] = []
        var sampleTime = 0.0
        var emissions: [Double] = []
        detector.onNotes = {
            heard.append(contentsOf: $0)
            emissions.append(sampleTime)
        }
        for start in stride(from: 0, to: Int(rate), by: 1024) {
            let end = min(start + 1024, Int(rate))
            sampleTime = Double(end) / rate
            let buffer = (start..<end).map { frame in
                let time = Double(frame) / rate
                return Float(notes.reduce(0) { $0 + $1.sample(at: time) })
            }
            buffer.withUnsafeBufferPointer(detector.consume)
        }
        precondition(heard.sorted() == expected, "At \(rate) Hz, expected \(expected), got \(heard)")
        if let maximumSpread, let first = emissions.first, let last = emissions.last {
            precondition(last - first <= maximumSpread, "Chord recognition exceeded the matching window")
        }
    }
}
