import Accelerate
import Foundation

final class PitchDetector {
    private static let window = 6144
    private static let fftSize = 32768
    private static let log2Size: vDSP_Length = 15
    private static let firstPitch = 21
    private static let pitchCount = 88
    private static let harmonicLimits: [Float] = [
        0, 0, 0.75, 0.52, 0.68, 0.62, 0.55, 0.52, 0.50, 0.48, 0.44, 0.42, 0.40, 0.38, 0.36, 0.34, 0.32
    ]

    private struct PitchBin {
        let center: Float
        let bins: ClosedRange<Int>
    }

    private struct NoteState {
        var frames = 0
        var attackAge = 0
        var reported = false
        var peak: Float = 0
        var trough: Float = 0

        mutating func update(_ level: Float, energy: Float, confirmationFrames: Int) -> Bool {
            guard energy >= 4 else {
                self = NoteState()
                return false
            }

            // Measure the attack before harmonic subtraction. A fading note can change
            // the relative strength of its overtones without striking another key.
            // A steady background tone can exhaust the attack window before the
            // player starts. Only rearm on a fresh rise, never on a timer alone.
            if !reported, attackAge >= 9, energy >= peak * 1.5 {
                self = NoteState(peak: energy)
            } else if trough > 0 {
                trough = min(trough, energy)
                if energy >= trough * 2.2, !reported || energy >= peak * 0.36 {
                    self = NoteState(peak: energy)
                }
            } else if energy < peak * 0.55 {
                trough = energy
            } else {
                peak = max(peak, energy)
            }

            attackAge += 1
            guard attackAge <= 9, !reported else { return false }
            frames = level > 0 ? frames + 1 : 0
            reported = frames >= confirmationFrames
            return reported
        }
    }

    private let fft: FFTSetup
    private let stride: Int
    private let hop: Int
    private let pitches: [PitchBin?]
    private let taper: [Float]
    private var samples = [Float](repeating: 0, count: window)
    private var real = [Float](repeating: 0, count: fftSize / 2)
    private var imaginary = [Float](repeating: 0, count: fftSize / 2)
    private var spectrum = [Float](repeating: 0, count: fftSize / 2)
    private var states = [NoteState](repeating: NoteState(), count: pitchCount)
    private var strengths = [Float](repeating: 0, count: pitchCount)
    private var index = 0
    private var advance = 0
    private var sum: Float = 0
    private var batch = 0
    private var power: Float = 0
    private var quiet = 3
    private var expected = Set<Int>()
    private(set) var revision = 0
    private var startupFrames = 0
    var onReady: (() -> Void)?
    var onNotes: ((Set<Int>) -> Void)?

    init?(sampleRate: Double) {
        guard sampleRate.isFinite, sampleRate >= 8_000,
              let fft = vDSP_create_fftsetup(Self.log2Size, FFTRadix(kFFTRadix2)) else { return nil }
        self.fft = fft
        stride = max(1, Int((sampleRate / 24_000).rounded()))
        let rate = sampleRate / Double(stride)
        hop = max(1, Int(rate * 0.032))
        taper = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized,
                            count: Self.window, isHalfWindow: false)
        let tuningTolerance = pow(2.0, 0.38 / 12)
        pitches = (Self.firstPitch..<(Self.firstPitch + Self.pitchCount)).map { pitch in
            let fundamental = 440 * pow(2, Double(pitch - 69) / 12)
            let center = fundamental * Double(Self.fftSize) / rate
            guard center <= Double(Self.fftSize / 2 - 2) else { return nil }
            let low = max(1, Int((center / tuningTolerance).rounded()))
            let high = min(Self.fftSize / 2 - 2, Int((center * tuningTolerance).rounded()))
            return PitchBin(center: Float(center), bins: low...high)
        }
    }

    deinit { vDSP_destroy_fftsetup(fft) }

    // Called on the audio thread. Ordinary score advances must preserve held notes.
    func setTarget(_ pitches: Set<Int>, revision: Int = 0) {
        expected = pitches
        guard revision != self.revision else { return }
        self.revision = revision
        clearHistory()
        index = 0
        advance = 0
        batch = 0
        sum = 0
        power = 0
        quiet = 3
    }

    private func clearHistory() {
        samples.withUnsafeMutableBufferPointer { $0.update(repeating: 0) }
        states.withUnsafeMutableBufferPointer { $0.update(repeating: NoteState()) }
    }

    func consume(_ buffer: UnsafeBufferPointer<Float>) {
        for sample in buffer {
            sum += sample
            batch += 1
            guard batch == stride else { continue }
            let filtered = sum / Float(stride)
            samples[index] = filtered
            power += filtered * filtered
            sum = 0
            batch = 0
            index = (index + 1) % Self.window
            advance += 1
            if advance == hop {
                inspect(level: sqrt(power / Float(hop)))
                power = 0
                advance = 0
            }
        }
    }

    private func inspect(level: Float) {
        // Keep the first samples, even if the player starts during warm-up.
        if startupFrames < 2 {
            startupFrames += 1
            if startupFrames == 2 { onReady?() }
        }
        if level < 0.0035 {
            quiet += 1
            if quiet == 3 { clearHistory() }
            // A short staccato can still be moving into the center of the Hann window.
            if quiet >= 3 { return }
        } else {
            quiet = 0
        }
        for pair in 0..<(Self.window / 2) {
            let offset = pair * 2
            real[pair] = samples[(index + offset) % Self.window] * taper[offset]
            imaginary[pair] = samples[(index + offset + 1) % Self.window] * taper[offset + 1]
        }
        for pair in (Self.window / 2)..<real.count {
            real[pair] = 0
            imaginary[pair] = 0
        }
        real.withUnsafeMutableBufferPointer { real in
            imaginary.withUnsafeMutableBufferPointer { imaginary in
                var split = DSPSplitComplex(realp: real.baseAddress!, imagp: imaginary.baseAddress!)
                vDSP_fft_zrip(fft, &split, 1, Self.log2Size, FFTDirection(FFT_FORWARD))
                imaginary[0] = 0
                real[0] = 0
                vDSP_zvabs(&split, 1, &spectrum, 1, vDSP_Length(spectrum.count))
            }
        }
        let loudest = vDSP.maximum(spectrum)
        var strikes = Set<Int>()
        for note in pitches.indices {
            guard let bin = pitches[note] else { continue }
            let pitch = Self.firstPitch + note
            let target = expected.contains(pitch)
            let second = target && hasPartial(note + 12, loudest: loudest)
            // The third harmonic alone can be a sustained fifth in the other hand.
            // Only a clear octave supports lowering the bass threshold.
            let normalThreshold: Float = pitch >= 82 ? 0.19 : 0.10
            let threshold = max(4, loudest * (second && pitch < 52 ? 0.07 : normalThreshold))
            let strength = estimate(note, threshold: threshold)
            strengths[note] = strength
            let energy = spectrum[Int(bin.center.rounded())]
            let confident = target && strength >= loudest * 0.20 && (second || hasPartial(note + 19, loudest: loudest))
            let frames = confident ? 2 : (pitch < 52 ? 4 : 3)
            let strike = states[note].update(strength, energy: energy, confirmationFrames: frames)
            // Consume the co-attacking octave before the score advances. Preserve
            // independent octave keys in chords and unassisted detection.
            if note >= 12, strength > 0, strengths[note - 12] > 0,
               states[note - 12].attackAge <= 6,
               expected.contains(pitch - 12) != target {
                states[note].reported = true
            } else if strike {
                strikes.insert(pitch)
            }
        }
        if !strikes.isEmpty { onNotes?(strikes) }
    }

    // A partial can support a weak fundamental, but never replace it. The third
    // harmonic lies about two cents above the equal-tempered twelfth.
    private func hasPartial(_ note: Int, loudest: Float) -> Bool {
        guard note < pitches.count, let bin = pitches[note] else { return false }
        return peak(near: bin) >= max(4, loudest * 0.08)
    }

    private func estimate(_ note: Int, threshold: Float) -> Float {
        guard let fundamental = pitches[note] else { return 0 }
        let amplitude = peak(near: fundamental)
        guard amplitude >= threshold else { return 0 }

        // A lower note can explain peaks at its integer multiples. Require additional
        // energy there before calling the louder peak a separate key.
        var overtone: Float = 0
        for lower in 0..<note where strengths[lower] > 0 {
            guard let base = pitches[lower] else { continue }
            let ratio = fundamental.center / base.center
            let harmonic = Int(ratio.rounded())
            guard (2..<Self.harmonicLimits.count).contains(harmonic),
                  abs(ratio / Float(harmonic) - 1) < 0.024 else { continue }
            let pitch = Self.firstPitch + lower
            let limit = harmonic == 2 && pitch <= 38 ? 3.25 : Self.harmonicLimits[harmonic]
            overtone = max(overtone, strengths[lower] * limit)
        }
        let independent = amplitude - overtone
        return independent >= threshold ? independent : 0
    }

    private func peak(near partial: PitchBin) -> Float {
        guard let bin = partial.bins.max(by: { spectrum[$0] < spectrum[$1] }) else { return 0 }
        let center = spectrum[bin]
        let left = spectrum[bin - 1], right = spectrum[bin + 1]
        guard center > 0, center >= left, center >= right else { return 0 }
        let curvature = 2 * center - left - right
        let shift = curvature > 0 ? (right - left) / (2 * curvature) : 0
        guard abs((Float(bin) + shift) / partial.center - 1) <= 0.022 else { return 0 }
        return center
    }
}
