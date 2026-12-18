import Foundation

enum PianoTone {
    /// How long the string rings after the written note, once the damper falls.
    static func tail(for pitch: Int) -> Double {
        if pitch < 40 { return 0.62 }
        if pitch < 72 { return 0.38 }
        return 0.18
    }

    static func damperRate(for pitch: Int) -> Double {
        if pitch < 40 { return 5.5 }
        if pitch < 72 { return 9 }
        return 15
    }

    static func render(pitch: Int, duration: Double, rate: Double, into samples: UnsafeMutablePointer<Float>, count: Int) {
        let fundamental = 440 * pow(2, Double(pitch - 69) / 12)
        let maxPartials = pitch < 48 ? 40 : pitch < 60 ? 28 : 16
        let ceiling = min(rate * 0.45, pitch < 60 ? 6_200 : 9_200)
        let stiffness = 0.00013 * exp(pow(Double(pitch - 62), 2) / 1_400)
        let sustain = 0.55 + 2.8 / (1 + exp(Double(pitch - 58) / 9))
        let release = damperRate(for: pitch)
        let drift = Double(pitch % 5) * 0.15 - 0.3
        let offsets: [Double] = pitch < 45 ? [0] : pitch < 64 ? [-2.1 + drift, 1.8 - drift] : [-2.4 + drift, 0.5, 2.2 - drift]
        var partials: [(prompt: Double, after: Double, promptDamp: Double, afterDamp: Double, sinStep: Double, cosStep: Double)] = []
        var promptSum = 0.0
        var afterSum = 0.0
        for index in 0..<maxPartials {
            let harmonic = Double(index + 1)
            let stretched = fundamental * harmonic * sqrt(1 + stiffness * harmonic * harmonic)
            if stretched >= ceiling { break }
            let copies = index < 8 ? offsets.count : 1
            let share = 1 / sqrt(Double(copies))
            let overtone = harmonic - 1
            let promptShape = harmonic * exp(-harmonic / 8.0) * share
            let afterShape = pow(harmonic, -1.4) * share
            let promptDamp = exp(-(7.5 + harmonic * 1.35) / rate)
            let afterDamp = exp(-(overtone * 0.12 + overtone * overtone * 0.014) / rate)
            for copy in 0..<copies {
                let cents = copies == 1 && offsets.count > 1 ? 0 : offsets[copy]
                let frequency = stretched * pow(2, cents / 1_200)
                let angle = 2 * .pi * frequency / rate
                partials.append((promptShape, afterShape, promptDamp, afterDamp, sin(angle), cos(angle)))
                promptSum += promptShape
                afterSum += afterShape
            }
        }
        let promptScale = 0.58 / max(promptSum, 0.001)
        let afterScale = 0.5 / max(afterSum, 0.001)
        let width = 10
        let packed = UnsafeMutablePointer<Double>.allocate(capacity: max(partials.count, 1) * width)
        defer { packed.deallocate() }
        for index in partials.indices {
            let partial = partials[index]
            let phase = openingPhase(pitch: pitch, index: index, copy: 0)
            let slot = packed.advanced(by: index * width)
            slot[0] = sin(phase)
            slot[1] = cos(phase)
            slot[2] = 1
            slot[3] = 1
            slot[4] = partial.prompt * promptScale
            slot[5] = partial.after * afterScale
            slot[6] = partial.promptDamp
            slot[7] = partial.afterDamp
            slot[8] = partial.sinStep
            slot[9] = partial.cosStep
        }
        let bodyStep = exp(-1 / (sustain * rate))
        var body = 1.0
        let boardGain = pitch < 72 ? 1.0 : 0.4
        let boardFrequencies = [118.0, 247.0, 490.0, 860.0]
        let boardGains = [0.09, 0.055, 0.032, 0.018]
        var boardSine = [Double](repeating: 0, count: 4)
        var boardCosine = [Double](repeating: 1, count: 4)
        var boardLevel = [Double](repeating: 1, count: 4)
        var boardSinStep = [Double](repeating: 0, count: 4)
        var boardCosStep = [Double](repeating: 1, count: 4)
        var boardDamp = [Double](repeating: 1, count: 4)
        for index in 0..<4 {
            let angle = 2 * .pi * boardFrequencies[index] / rate
            boardSinStep[index] = sin(angle)
            boardCosStep[index] = cos(angle)
            boardDamp[index] = exp(-(16 + Double(index) * 7) / rate)
        }
        var noiseLow = 0.0
        var noiseState = UInt32(pitch) &* 1_013_904_223 &+ 1_664_525
        let partialCount = partials.count
        for frame in 0..<count {
            let time = Double(frame) / rate
            let attack = min(1, time / 0.0008)
            let damper = time < duration ? 1.0 : exp(-(time - duration) * release)
            var wave = 0.0
            var slot = packed
            for _ in 0..<partialCount {
                let sine = slot[0]
                let cosine = slot[1]
                let nextSine = sine * slot[9] + cosine * slot[8]
                let nextCosine = cosine * slot[9] - sine * slot[8]
                slot[0] = nextSine
                slot[1] = nextCosine
                slot[2] *= slot[6]
                slot[3] *= slot[7]
                wave += nextSine * (slot[4] * slot[2] + slot[5] * slot[3] * body)
                slot = slot.advanced(by: width)
            }
            for index in 0..<4 {
                let sine = boardSine[index]
                let cosine = boardCosine[index]
                let nextSine = sine * boardCosStep[index] + cosine * boardSinStep[index]
                boardCosine[index] = cosine * boardCosStep[index] - sine * boardSinStep[index]
                boardSine[index] = nextSine
                boardLevel[index] *= boardDamp[index]
                wave += nextSine * boardLevel[index] * boardGains[index] * boardGain
            }
            noiseState = noiseState &* 1_664_525 &+ 1_013_904_223
            let noise = Double(Int32(bitPattern: noiseState)) / Double(Int32.max)
            noiseLow += (noise - noiseLow) * 0.16
            let burst = min(1, time / 0.0007) * max(0, 1 - time / 0.014)
            let raw = (wave * damper + (noise - noiseLow) * burst * 0.04) * attack
            samples[frame] = limit(raw)
            body *= bodyStep
        }
    }

    /// Copies a fully held tone and closes the damper at `duration`.
    static func applyDamper(held: UnsafePointer<Float>, heldCount: Int, pitch: Int, duration: Double, rate: Double, into destination: UnsafeMutablePointer<Float>, count: Int) {
        let release = damperRate(for: pitch)
        let limit = min(count, heldCount)
        for frame in 0..<limit {
            let time = Double(frame) / rate
            let damper = time < duration ? 1.0 : exp(-(time - duration) * release)
            destination[frame] = held[frame] * Float(damper)
        }
        if limit < count {
            destination.advanced(by: limit).update(repeating: 0, count: count - limit)
        }
    }

    private static func openingPhase(pitch: Int, index: Int, copy: Int) -> Double {
        var seed = UInt32(pitch) &* 2_246_822_519
        seed = seed &+ UInt32(index) &* 3_266_489_917
        seed = seed &+ UInt32(copy) &* 668_265_263
        seed = (seed ^ (seed >> 16)) &* 0x7feb352d
        return Double(seed % 10_000) / 10_000 * 2 * .pi
    }

    private static func limit(_ raw: Double) -> Float {
        let magnitude = abs(raw)
        if magnitude <= 0.92 { return Float(raw) }
        let shaped = 0.92 + (magnitude - 0.92) / (1 + 2.2 * (magnitude - 0.92))
        return Float(raw < 0 ? -shaped : shaped)
    }
}
