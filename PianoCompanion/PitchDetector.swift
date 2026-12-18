import Accelerate
import Foundation

final class PitchDetector {
    private static let window = 6144
    private static let fftSize = 32768
    private static let log2Size: vDSP_Length = 15
    private static let shortFFT = 8192
    private static let shortLog2: vDSP_Length = 13
    private static let firstPitch = 21
    private static let pitchCount = 88
    private static let harmonicLimits: [Float] = [
        0, 0, 0.75, 0.52, 0.68, 0.62, 0.55, 0.52, 0.50, 0.48, 0.44, 0.42, 0.40, 0.38, 0.36, 0.34, 0.32
    ]

    private struct PitchBin {
        let center: Float
        let bins: ClosedRange<Int>
    }

    private struct Attack {
        var previous = SIMD3<Float>.zero
        var trough = SIMD3<Float>.zero
        var frames = 0
        var last = -100
        var rise = -100
        var accepted = SIMD3<Float>.zero

        // A re-strike changes the balance of the partials even when the old
        // fundamental hasn't decayed (or cancels the new one in opposite phase).
        mutating func update(_ levels: SIMD3<Float>, valid: Bool, tick: Int, target: Bool,
                              tolerateGap: Bool = false) -> Bool {
            defer { previous = levels }
            if tick - last <= 5 {
                // Keep the dip that begins the next low-note strike. Resetting
                // to the current peak hides a restrike that starts in this window.
                trough = tolerateGap ? pointwiseMin(trough, levels) : levels
                frames = 0
                return false
            }
            trough = pointwiseMin(trough, levels)
            // A nearby new key can modulate the previous key's tail. Require a
            // stronger rise before re-reporting a key the score has left.
            // Low notes also bounce about 50 ms after a strike; demand a
            // clearer rise there than for an ordinary target.
            let riseFactor: Float = tolerateGap ? 1.38 : (target ? 1.25 : 1.5)
            let rising = levels - trough * riseFactor
            let scale = max(1, levels.max() * (target ? 0.032 : 0.06))
            let attack = pointwiseMin(rising, (levels - previous) * 5).max() > scale
            if attack { rise = tick }
            if tolerateGap {
                // Low partials beat against the previous strike and skip hops.
                if valid && tick - rise <= 6 { frames += 1 }
                else if tick - rise > 6 { frames = 0 }
            } else {
                frames = valid && tick - rise <= 5 ? frames + 1 : 0
            }
            guard frames >= (target ? 2 : 3) else { return false }
            // Self-beating within 70 ms only nudges the old peak. A real
            // restrike that soon is at least twice as loud; later ones are not.
            if tolerateGap, accepted.max() > 0, tick - last < 9, levels.max() < accepted.max() * 2 {
                frames = 0
                rise = -100
                return false
            }
            last = tick
            trough = levels
            accepted = levels
            return true
        }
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
    private let shortTaper: [Float]
    private let shortBins: [PitchBin?]
    private var attacks = [Attack](repeating: Attack(), count: pitchCount)
    private var lastTargetAttack = -100
    private var tick = 0
    private var subframe = 0
    private var pending = Set<Int>()
    private(set) var audioTime: TimeInterval = 0
    private let secondsPerHop: TimeInterval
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
        hop = max(1, Int((rate * 0.008).rounded()))
        secondsPerHop = Double(hop) / rate
        taper = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized,
                            count: Self.window, isHalfWindow: false)
        shortTaper = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized,
                                 count: 8 * hop, isHalfWindow: false)
        let tuningTolerance = pow(2.0, 0.38 / 12)
        func bins(_ size: Int) -> [PitchBin?] {
            (Self.firstPitch..<(Self.firstPitch + Self.pitchCount)).map { pitch in
                let fundamental = 440 * pow(2, Double(pitch - 69) / 12)
                let center = fundamental * Double(size) / rate
                guard center <= Double(size / 2 - 2) else { return nil }
                let low = max(1, Int((center / tuningTolerance).rounded()))
                let high = min(size / 2 - 2, Int((center * tuningTolerance).rounded()))
                return PitchBin(center: Float(center), bins: low...high)
            }
        }
        pitches = bins(Self.fftSize)
        shortBins = bins(Self.shortFFT)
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
        subframe = 0
        batch = 0
        sum = 0
        power = 0
        quiet = 3
    }

    private func clearHistory() {
        samples.withUnsafeMutableBufferPointer { $0.update(repeating: 0) }
        states.withUnsafeMutableBufferPointer { $0.update(repeating: NoteState()) }
        attacks.withUnsafeMutableBufferPointer { $0.update(repeating: Attack()) }
        lastTargetAttack = -100
        pending.removeAll(keepingCapacity: true)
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
                tick += 1
                audioTime = Double(tick) * secondsPerHop
                subframe += 1
                if power > Float(hop) * 0.0035 * 0.0035 || quiet < 3 { inspectAttack() }
                if subframe == 4 {
                    inspect(level: sqrt(power / Float(4 * hop)))
                    subframe = 0
                    power = 0
                }
                if startupFrames >= 2, !pending.isEmpty {
                    onNotes?(pending)
                    pending.removeAll(keepingCapacity: true)
                }
                advance = 0
            }
        }
    }

    // Both windows share the sample ring, FFT setup and scratch storage.
    private func transform(_ window: [Float], log2: vDSP_Length) -> Float {
        let count = 1 << (Int(log2) - 1)
        let start = index + Self.window - window.count
        for pair in 0..<(window.count / 2) {
            let offset = 2 * pair
            real[pair] = samples[(start + offset) % Self.window] * window[offset]
            imaginary[pair] = samples[(start + offset + 1) % Self.window] * window[offset + 1]
        }
        real.withUnsafeMutableBufferPointer { real in
            imaginary.withUnsafeMutableBufferPointer { imaginary in
                let used = window.count / 2
                real.baseAddress!.advanced(by: used).update(repeating: 0, count: count - used)
                imaginary.baseAddress!.advanced(by: used).update(repeating: 0, count: count - used)
                var split = DSPSplitComplex(realp: real.baseAddress!, imagp: imaginary.baseAddress!)
                vDSP_fft_zrip(fft, &split, 1, log2, FFTDirection(FFT_FORWARD))
                imaginary[0] = 0
                real[0] = 0
                vDSP_zvabs(&split, 1, &spectrum, 1, vDSP_Length(count))
            }
        }
        return vDSP.maximum(spectrum.prefix(count))
    }

    private func inspectAttack() {
        let loudest = transform(shortTaper, log2: Self.shortLog2)
        guard loudest >= 4 else { return }
        for i in shortBins.indices {
            guard let bin = shortBins[i] else { continue }
            let pitch = i + Self.firstPitch
            let amplitude = peak(near: bin)
            strengths[i] = amplitude
            let target = expected.contains(pitch)
            // Below E2 the short window cannot separate neighbouring
            // fundamentals. Use it only to retrigger the expected key.
            guard pitch >= 36, target || pitch >= 40 else { continue }
            if shadowed(pitch, bins: shortBins) { continue }
            let center = Int(bin.center.rounded())
            let levels = SIMD3(spectrum[center],
                               2 * center < Self.shortFFT / 2 ? spectrum[2 * center] : 0,
                               3 * center < Self.shortFFT / 2 ? spectrum[3 * center] : 0)
            let lower = strengths[i - 12]
            let octave = lower >= max(3, loudest * 0.08) &&
                !(expected.contains(pitch) && expected.contains(pitch - 12))
            let threshold = max(4, loudest * 0.30)
            var valid = false
            let age = tick - attacks[i].last
            let residual = !target && !expected.isEmpty && age <= 36 && attacks[i].trough.x > levels.x * 0.15
            if target && pitch <= 40 {
                // The short window cannot resolve these fundamentals. A moving
                // octave or twelfth is enough evidence of a new strike.
                let second = hasPartial(i + 12, loudest: loudest, bins: shortBins)
                let third = hasPartial(i + 19, loudest: loudest, bins: shortBins)
                valid = second && third
            } else if !octave && levels.x >= threshold && !residual && (target || pitch >= 52) {
                let second = hasPartial(i + 12, loudest: loudest, bins: shortBins)
                let third = hasPartial(i + 19, loudest: loudest, bins: shortBins)
                // When bass peaks overlap, two independently resolved partials
                // can confirm a strong but displaced fundamental.
                valid = (amplitude >= threshold && (second || third)) ||
                    (target && pitch <= 60 && age > 16 && second && third)
                // During a trill, leakage from the other key can raise this
                // fundamental while both upper partials are still fading.
                if target && age <= 32 && lastTargetAttack > attacks[i].last {
                    let floor = attacks[i].trough
                    valid = valid && (levels.y > floor.y * 1.25 + 1 || levels.z > floor.z * 1.25 + 1)
                }
            }
            if !valid && pitch >= 40 && target && !octave && (8...20).contains(age) {
                // Destructive interference can briefly erase a repeated
                // fundamental. Require its rebound AND a growing, tuned octave.
                let trough = attacks[i].trough
                valid = levels.x > max(4, loudest * 0.18, trough.x * 2) &&
                    levels.y > max(loudest * 0.75, trough.y * 1.15) &&
                    hasPartial(i + 12, loudest: loudest, bins: shortBins)
            }
            // A peak without this piano's partial pattern is a harmonic or the room,
            // not another key. The score's own notes stay on the looser path.
            if !target && !soundsLikeReference(pitch, bins: shortBins) { valid = false }
            if attacks[i].update(levels, valid: valid, tick: tick, target: target,
                                  tolerateGap: target && pitch <= 40) {
                if target { lastTargetAttack = tick }
                pending.insert(pitch)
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
        let loudest = transform(taper, log2: Self.log2Size)
        for note in pitches.indices {
            guard let bin = pitches[note] else { continue }
            let pitch = Self.firstPitch + note
            let target = expected.contains(pitch)
            let second = target && hasPartial(note + 12, loudest: loudest, bins: pitches)
            // The third harmonic alone can be a sustained fifth in the other hand.
            // Only a clear octave supports lowering the bass threshold.
            let normalThreshold: Float = pitch >= 82 ? 0.19 : 0.10
            let threshold = max(4, loudest * (second && pitch < 52 ? 0.07 : normalThreshold))
            let strength = estimate(note, threshold: threshold)
            strengths[note] = strength
            let energy = spectrum[Int(bin.center.rounded())]
            let confident = target && strength >= loudest * 0.20 && (second || hasPartial(note + 19, loudest: loudest, bins: pitches))
            let frames = confident ? 2 : (pitch < 52 ? 4 : 3)
            let strike = states[note].update(strength, energy: energy, confirmationFrames: frames)
            // Consume the co-attacking octave before the score advances. Preserve
            // independent octave keys in chords and unassisted detection.
            if note >= 12, strength > 0, strengths[note - 12] > 0,
               states[note - 12].attackAge <= 6,
               expected.contains(pitch - 12) != target {
                states[note].reported = true
            } else if strike {
                // Fast notes leave delayed neighbouring peaks in the long FFT.
                let radius = target || pitch >= 52 ? 2 : 4
                let nearby = max(0, note - radius)...min(note + radius, Self.pitchCount - 1)
                let trailingOctave = !expected.isEmpty && !target && note >= 12 && tick - attacks[note - 12].last < 36
                let duplicate = nearby.contains { other in
                    let chordTone = target && other != note && expected.contains(Self.firstPitch + other)
                    return !chordTone && tick - attacks[other].last < 30
                }
                let weakTail = !target && tick - lastTargetAttack < 30 && strength < loudest * 0.18
                if !trailingOctave && !duplicate && !weakTail && !shadowed(pitch, bins: pitches),
                   target || soundsLikeReference(pitch, bins: pitches) {
                    pending.insert(pitch)
                }
            }
        }
    }

    // Partials measured from the reference grand (C2, C4, C6 attacks).
    // A stray peak that does not carry this shape is not a separate key.
    private func soundsLikeReference(_ pitch: Int, bins: [PitchBin?]) -> Bool {
        let template: [Float]
        if pitch < 52 {
            template = [1, 0.36, 0.15, 0.23, 0.36]
        } else if pitch < 76 {
            template = [1, 0.59, 0.13, 0.38, 0.36]
        } else {
            template = [1, 0.31, 0.15, 0.02, 0.01]
        }
        let intervals = [0, 12, 19, 24, 28]
        var dot: Float = 0
        var observedEnergy: Float = 0
        var templateEnergy: Float = 0
        for (weight, interval) in zip(template, intervals) {
            let index = pitch + interval - Self.firstPitch
            let amplitude: Float
            if bins.indices.contains(index), let bin = bins[index] {
                amplitude = peak(near: bin)
            } else {
                amplitude = 0
            }
            dot += amplitude * weight
            observedEnergy += amplitude * amplitude
            templateEnergy += weight * weight
        }
        let scale = sqrt(observedEnergy * templateEnergy)
        return scale > 0 && dot / scale >= 0.55 && observedEnergy > 0
    }

    // A sounding target explains its own harmonic series. A phone mic often
    // hears those partials louder than the fundamental, and they are not
    // extra keys. Keep a real upper key when the score is asking for it.
    private func shadowed(_ pitch: Int, bins: [PitchBin?]) -> Bool {
        guard !expected.isEmpty, !expected.contains(pitch) else { return false }
        for interval in [12, 19, 24, 28, 31] {
            let index = pitch - interval - Self.firstPitch
            guard (0..<Self.pitchCount).contains(index) else { continue }
            let age = tick - attacks[index].last
            if (0...18).contains(age) { return true }
            guard let lowerBin = bins[index], let upperBin = bins[pitch - Self.firstPitch] else { continue }
            let fundamental = peak(near: lowerBin)
            let harmonic = peak(near: upperBin)
            let floor = expected.contains(pitch - interval) ? max(4, harmonic * 0.08) : max(6, harmonic * 0.5)
            if fundamental >= floor, harmonic >= 4 { return true }
        }
        return false
    }

    // A partial can support a weak fundamental, but never replace it. The third
    // harmonic lies about two cents above the equal-tempered twelfth.
    private func hasPartial(_ note: Int, loudest: Float, bins: [PitchBin?]) -> Bool {
        guard note < bins.count, let bin = bins[note] else { return false }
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
