import Foundation

// Run on macOS:
// swiftc -O PianoCompanion/PianoTone.swift Tests/PianoToneChecks.swift -o OfflineRecognition/Build/tone-check
// OfflineRecognition/Build/tone-check
@main
struct PianoToneChecks {
    static func main() {
        let rate = 48_000.0
        for pitch in 21...108 {
            check(pitch: pitch, duration: 0.25, rate: rate)
        }
        for pitch in [21, 43, 60, 84, 108] {
            check(pitch: pitch, duration: 3, rate: rate)
        }
        for pitch in [52, 60, 67] {
            checkAttack(pitch: pitch, rate: rate)
        }
        checkClip(rate: rate)
        print("piano tone ok")
    }

    private static func check(pitch: Int, duration: Double, rate: Double) {
        let count = Int((duration + PianoTone.tail(for: pitch)) * rate)
        let samples = UnsafeMutablePointer<Float>.allocate(capacity: count)
        defer { samples.deallocate() }
        samples.initialize(repeating: .nan, count: count)
        PianoTone.render(pitch: pitch, duration: duration, rate: rate, into: samples, count: count)
        var peak: Float = 0
        for frame in 0..<count {
            let sample = samples[frame]
            precondition(sample.isFinite, "Non-finite sample at pitch \(pitch) frame \(frame)")
            precondition(abs(sample) <= 1.2, "Sample \(sample) out of range at pitch \(pitch)")
            peak = max(peak, abs(sample))
        }
        precondition(peak > 0.05, "Silent tone at pitch \(pitch) duration \(duration)")
        let early = rms(samples, rate: rate, from: 0.03, to: 0.06)
        let released = rms(samples, rate: rate, from: duration + PianoTone.tail(for: pitch) * 0.82, to: duration + PianoTone.tail(for: pitch) * 0.96)
        precondition(released < early * 0.55, "Damper did not quiet pitch \(pitch): early \(early) released \(released)")
    }

    private static func checkClip(rate: Double) {
        let pitch = 60
        let heldSeconds = 0.25 + PianoTone.tail(for: pitch)
        let heldCount = Int(heldSeconds * rate)
        let held = UnsafeMutablePointer<Float>.allocate(capacity: heldCount)
        defer { held.deallocate() }
        PianoTone.render(pitch: pitch, duration: heldSeconds, rate: rate, into: held, count: heldCount)
        let duration = 0.25
        let count = Int((duration + PianoTone.tail(for: pitch)) * rate)
        let clipped = UnsafeMutablePointer<Float>.allocate(capacity: count)
        defer { clipped.deallocate() }
        PianoTone.applyDamper(held: held, heldCount: heldCount, pitch: pitch, duration: duration, rate: rate, into: clipped, count: count)
        let early = rms(clipped, rate: rate, from: 0.04, to: 0.08)
        let released = rms(clipped, rate: rate, from: duration + PianoTone.tail(for: pitch) * 0.82, to: duration + PianoTone.tail(for: pitch) * 0.96)
        precondition(released < early * 0.55, "Clipped damper did not quiet the release: \(early) vs \(released)")
    }

    private static func checkAttack(pitch: Int, rate: Double) {
        let duration = 0.8
        let count = Int((duration + PianoTone.tail(for: pitch)) * rate)
        let samples = UnsafeMutablePointer<Float>.allocate(capacity: count)
        defer { samples.deallocate() }
        PianoTone.render(pitch: pitch, duration: duration, rate: rate, into: samples, count: count)
        let strike = edge(samples, rate: rate, from: 0.004, to: 0.03)
        let later = edge(samples, rate: rate, from: 0.35, to: 0.5)
        precondition(strike > later * 1.35, "Attack is not brighter than the sustain at pitch \(pitch): \(strike) vs \(later)")
    }

    private static func edge(_ samples: UnsafePointer<Float>, rate: Double, from start: Double, to end: Double) -> Float {
        let first = Int(start * rate)
        let last = Int(end * rate)
        var energy: Float = 0
        var count: Float = 0
        var previous = samples[first]
        for frame in (first + 1)..<last {
            let sample = samples[frame]
            let delta = sample - previous
            energy += delta * delta
            count += 1
            previous = sample
        }
        return sqrt(energy / max(count, 1))
    }

    private static func rms(_ samples: UnsafePointer<Float>, rate: Double, from start: Double, to end: Double) -> Float {
        let first = Int(start * rate)
        let last = Int(end * rate)
        var energy: Float = 0
        var count: Float = 0
        for frame in first..<last {
            let sample = samples[frame]
            energy += sample * sample
            count += 1
        }
        return sqrt(energy / max(count, 1))
    }
}
