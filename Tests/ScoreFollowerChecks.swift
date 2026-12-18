import Foundation

// swiftc -O PianoCompanion/{PitchDetector,ScoreFollower}.swift Tests/ScoreFollowerChecks.swift -o /tmp/follow-check
@main
struct ScoreFollowerChecks {
    static func main() {
        let scale: [Set<Int>] = [[60], [62], [64], [65], [67]]
        for mode in [ScoreFollower.Mode.strict, .adaptive, .midi] {
            var follower = ScoreFollower(targets: scale, mode: mode)
            precondition(follower.accept([60], at: 0)?.position == 1)
            precondition(follower.accept([64], at: 0.18)?.position == 1)
            let result = follower.accept([65], at: 0.27)!
            if mode == .adaptive {
                precondition(result.position == 4 && result.feedback == .recovered)
                precondition(follower.accept([67], at: 0.36)?.position == 5)
                precondition(follower.accept([67], at: 0.37) == nil)
            } else {
                precondition(result.position == 1 && result.feedback == .wrong(65))
                precondition(follower.accept([62], at: 0.40)?.position == 2)
            }

            var chord = ScoreFollower(targets: [[48, 64], [67], [69]], mode: mode)
            precondition(chord.accept([64], at: 0)?.feedback == .partial(1, 2))
            precondition(chord.accept([67], at: 0.08)?.position == 0)
            let bass = chord.accept([48], at: 0.12)!
            // MIDI rejects a wrong key, strict keeps the partial, adaptive
            // replays the melody hit already heard while waiting for bass.
            precondition(bass.position == (mode == .midi ? 0 : mode == .strict ? 1 : 2))
        }
        var timeout = ScoreFollower(targets: [[48, 64], [67]], mode: .adaptive)
        precondition(timeout.accept([48], at: 0)?.position == 0)
        precondition(timeout.accept([64], at: 0.56)?.position == 0)
        precondition(timeout.accept([48], at: 0.58)?.position == 1)
        var spread = ScoreFollower(targets: [[47, 55, 65], [62]], mode: .adaptive)
        precondition(spread.accept([65], at: 22.91)?.feedback == .partial(1, 3))
        precondition(spread.accept([55], at: 22.96)?.feedback == .partial(2, 3))
        precondition(spread.accept([47], at: 23.28)?.position == 1)
        var rolled = ScoreFollower(targets: [[47, 55, 62], [67]], mode: .adaptive)
        precondition(rolled.accept([55], at: 21.66)?.feedback == .partial(1, 3))
        precondition(rolled.accept([62], at: 22.11)?.feedback == .partial(2, 3))
        precondition(rolled.accept([59], at: 22.47)?.position == 1)
        var octave = ScoreFollower(targets: [[43], [45], [47, 55, 69], [67], [65]], mode: .adaptive)
        precondition(octave.accept([55], at: 0)?.position == 1)
        precondition(octave.accept([57], at: 0.30)?.position == 2)
        precondition(octave.accept([55], at: 0.60)?.feedback == .partial(1, 3))
        precondition(octave.accept([59], at: 0.70)?.feedback == .partial(2, 3))
        precondition(octave.accept([69], at: 0.80)?.position == 3)
        var strictOctave = ScoreFollower(targets: [[43]], mode: .strict)
        precondition(strictOctave.accept([55], at: 0)?.feedback == .wrong(55))
        var late = ScoreFollower(targets: [[60], [47, 55, 69], [67], [65], [64]], mode: .adaptive)
        precondition(late.accept([60], at: 0)?.position == 1)
        precondition(late.accept([55], at: 0.40)?.feedback == .partial(1, 3))
        precondition(late.accept([67], at: 1.00)?.position == 1)
        precondition(late.accept([69], at: 1.10)?.position == 1)
        precondition(late.accept([65], at: 1.20)?.position == 4)
        var repeatedNext = ScoreFollower(targets: [[60], [47, 55, 65], [62], [62], [64]], mode: .adaptive)
        precondition(repeatedNext.accept([60], at: 0)?.position == 1)
        precondition(repeatedNext.accept([55], at: 0.40)?.feedback == .partial(1, 3))
        precondition(repeatedNext.accept([62], at: 1.00)?.position == 1)
        precondition(repeatedNext.accept([62], at: 1.10)?.position == 1)
        precondition(repeatedNext.accept([62], at: 1.35)?.position == 4)
        precondition(repeatedNext.accept([64], at: 1.60)?.position == 5)
        var sameTone = ScoreFollower(targets: [[60], [47, 55, 65], [62], [65], [64]], mode: .adaptive)
        precondition(sameTone.accept([60], at: 0)?.position == 1)
        precondition(sameTone.accept([55], at: 0.40)?.feedback == .partial(1, 3))
        precondition(sameTone.accept([62], at: 1.00)?.position == 1)
        precondition(sameTone.accept([65], at: 1.25)?.position == 4)
        var echo = ScoreFollower(targets: [[60], [62], [64]], mode: .adaptive)
        precondition(echo.accept([60], at: 0)?.position == 1)
        precondition(echo.accept([72], at: 0.20) == nil)
        precondition(echo.accept([61], at: 0.30) == nil)
        precondition(echo.accept([67], at: 0.40)?.feedback == .wrong(67))
        var crowded = ScoreFollower(targets: scale, mode: .adaptive)
        precondition(crowded.accept([60], at: 0)?.position == 1)
        precondition(crowded.accept([64], at: 0.10)?.position == 1)
        precondition(crowded.accept([65], at: 0.11)?.position == 1)
        for (first, second) in [(0.10, 0.60), (1.0, 1.1)] {
            var follower = ScoreFollower(targets: scale, mode: .adaptive)
            precondition(follower.accept([60], at: 0)?.position == 1)
            precondition(follower.accept([64], at: first)?.position == 1)
            precondition(follower.accept([65], at: second)?.position == 4)
        }
        var passed = ScoreFollower(targets: [[60], [47, 55, 65], [62], [64], [67]], mode: .adaptive)
        precondition(passed.accept([60], at: 0)?.position == 1)
        precondition(passed.accept([55], at: 0.40)?.feedback == .partial(1, 3))
        precondition(passed.accept([62, 74], at: 1.00)?.position == 1)
        precondition(passed.accept([64], at: 1.55)?.position == 4)
        precondition(passed.accept([67], at: 2.05)?.position == 5)
        var reset = ScoreFollower(targets: scale, position: 1, mode: .adaptive)
        precondition(reset.accept([64], at: 0.1)?.position == 1)
        precondition(reset.accept([65], at: 0.2)?.position == 1)
        var repeated = ScoreFollower(targets: [[60], [62], [64], [64]], mode: .adaptive)
        precondition(repeated.accept([60], at: 0)?.position == 1)
        precondition(repeated.accept([64], at: 0.2)?.position == 1)
        precondition(repeated.accept([64], at: 0.3)?.position == 1)

        var steady = ScoreFollower(targets: Array(repeating: [62], count: 5), mode: .adaptive)
        for index in 0..<5 {
            precondition(steady.accept([62], at: Double(index) * 0.09)?.position == index + 1)
        }
        var skipped = ScoreFollower(targets: Array(repeating: [62], count: 6), mode: .adaptive)
        precondition(skipped.accept([62], at: 0)?.position == 1)
        precondition(skipped.accept([62], at: 0.09)?.position == 2)
        precondition(skipped.accept([62], at: 0.18)?.position == 3)
        let samePitch = skipped.accept([62], at: 0.36)!
        precondition(samePitch.position == 5 && samePitch.feedback == .recovered)
        precondition(skipped.accept([62], at: 0.45)?.position == 6)

        let alternating: [Set<Int>] = [[62], [67], [62], [67], [62], [67], [62], [67]]
        var alternated = ScoreFollower(targets: alternating, mode: .adaptive)
        precondition(alternated.accept([62], at: 0)?.position == 1)
        precondition(alternated.accept([67], at: 0.09)?.position == 2)
        precondition(alternated.accept([62], at: 0.18)?.position == 3)
        precondition(alternated.accept([62], at: 0.36)?.feedback == .wrong(62))
        let swapped = alternated.accept([67], at: 0.45)!
        precondition(swapped.position == 6 && swapped.feedback == .recovered)
        precondition(alternated.accept([62], at: 0.54)?.position == 7)
        precondition(alternated.accept([67], at: 0.63)?.position == 8)

        var unfinished = ScoreFollower(targets: [[43, 67], [69], [71], [72]], mode: .adaptive)
        precondition(unfinished.accept([43], at: 0)?.feedback == .partial(1, 2))
        precondition(unfinished.accept([69], at: 0.10)?.feedback == .wrong(69))
        let yielded = unfinished.accept([71], at: 0.19)!
        precondition(yielded.position == 3 && yielded.feedback == .recovered)
        precondition(unfinished.accept([72], at: 0.28)?.position == 4)

        let melody = [60, 62, 64, 65, 67, 69, 71, 72, 74, 72, 71, 69, 67, 65, 64, 62].map { [$0] }
        for rate in [44_100.0, 48_000.0] {
            for bpm in [120, 150, 180] {
                for size in [512, 4_800] {
                    checkAudio(melody, rate: rate, bpm: bpm, bufferSize: size, start: 0, sustain: 1.5)
                }
            }
        }
        // Alternating dynamics and extended tails, including octave chords.
        let runs = [
            Array(repeating: [62], count: 16),
            (0..<16).map { $0.isMultiple(of: 2) ? [62] : [60] },
            (0..<16).map { $0.isMultiple(of: 2) ? [60, 72] : [62, 74] },
            melody,
            [43, 45, 47, 48, 50, 52, 53, 55, 57, 55, 53, 52, 50, 48, 47, 45].map { [$0] }
        ]
        for run in runs {
            for bpm in [120, 150, 180] {
                for multiple in [1.0, 1.5, 2.5] {
                    checkAudio(run, rate: 48_000, bpm: bpm, bufferSize: 512, start: 0.1,
                               sustain: multiple, softVolume: 0.07)
                }
            }
        }
        var tally = ListeningScore()
        tally.record(.correct, steps: 1)
        tally.record(.correct, steps: 2)
        tally.record(.recovered, steps: 3)
        tally.record(.wrong(64), steps: 0)
        tally.record(.partial(1, 2), steps: 0)
        precondition(tally.recognized == 5 && tally.skipped == 1 && tally.mistakes == 1)
        precondition(tally.percent == 83)
        precondition(tally.encouragement == "很好，继续保持")
        print("Score follower checks passed")
    }

    // Simulate a busy UI: no UI callbacks between audio buffers, including
    // buffers longer than one beat subdivision. No recovery allowed here.
    private static func checkAudio(_ run: [[Int]], rate: Double, bpm: Int, bufferSize: Int,
                                   start: Double, sustain: Double, softVolume: Double = 0.09) {
        let step = 15.0 / Double(bpm), duration = sustain * step
        var samples = [Float](repeating: 0, count: Int(rate * (start + Double(run.count) * step + 0.5)))
        for (i, keys) in run.enumerated() {
            let offset = Int((start + Double(i) * step) * rate)
            for pitch in keys {
                let frequency = 440 * pow(2, Double(pitch - 69) / 12)
                for frame in 0..<Int(rate * duration) {
                    let time = Double(frame) / rate
                    let angle = time * 2 * .pi * frequency
                    let envelope = min(1, time / 0.008, (duration - time) / 0.03) * exp(-2 * time)
                    let tone = sin(angle) + 0.36 * sin(2 * angle) + 0.16 * sin(3 * angle)
                    samples[offset + frame] += Float((i.isMultiple(of: 2) ? 0.09 : softVolume) * envelope * tone)
                }
            }
        }
        let detector = PitchDetector(sampleRate: rate)!
        var follower = ScoreFollower(targets: run.map { Set($0) }, mode: .strict)
        var positions: [Int] = []
        var valid = true
        detector.setTarget(follower.expected)
        detector.onNotes = { [weak detector] hit in
            guard let detector, let update = follower.accept(hit, at: detector.audioTime) else { return }
            if case .wrong = update.feedback { valid = false }
            if update.feedback == .correct {
                let latency = detector.audioTime - start - Double(positions.count) * step
                if !(0...0.15).contains(latency) {
                    print("Out-of-time attack \(update.position): \(Int(latency * 1000)) ms")
                    valid = false
                }
                positions.append(update.position)
            }
            detector.setTarget(follower.expected)
        }
        let startTime = ProcessInfo.processInfo.systemUptime
        for i in stride(from: 0, to: samples.count, by: bufferSize) {
            samples[i..<min(i + bufferSize, samples.count)].withUnsafeBufferPointer(detector.consume)
        }
        let elapsed = ProcessInfo.processInfo.systemUptime - startTime
        if start == 0 { print("\(Int(rate)) Hz, \(bpm) BPM, \(bufferSize) frames: \(Int(elapsed * 1000)) ms") }
        if !valid || positions != Array(1...run.count) {
            print("Failed \(run.prefix(2)) \(bpm) BPM, sustain \(sustain), positions \(positions)")
            exit(1)
        }
    }
}
