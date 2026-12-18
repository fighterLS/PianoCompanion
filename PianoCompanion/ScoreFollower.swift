import Foundation

/// One state machine per listening session. Microphone times are measured in
/// samples, not in main-queue callback time. A seek starts a fresh instance.
struct ScoreFollower {
    enum Mode { case adaptive, strict, midi }
    enum Feedback: Equatable {
        case correct
        case partial(Int, Int)
        case wrong(Int)
        case recovered
    }

    struct Update {
        let position: Int
        let feedback: Feedback
    }

    private let targets: [Set<Int>]
    private let mode: Mode
    private var position: Int
    private var matched = Set<Int>()
    private var chordStart: TimeInterval?
    private var lastMatch: TimeInterval?
    private var released = Set<Int>()
    private var pending: (time: TimeInterval, pitches: Set<Int>)?
    private var intervals: [TimeInterval] = []

    init(targets: [Set<Int>], position: Int = 0, mode: Mode) {
        self.targets = targets
        self.position = position
        self.mode = mode
    }

    var expected: Set<Int> {
        targets.indices.contains(position) ? targets[position] : []
    }

    mutating func accept(_ pitches: Set<Int>, at time: TimeInterval) -> Update? {
        guard !pitches.isEmpty, targets.indices.contains(position) else { return nil }
        // One chord's notes can be confirmed a few tenths apart on a real
        // recording. Past that, a later melody note must not finish the chord.
        if let start = chordStart, time - start > 0.50 {
            matched.removeAll(keepingCapacity: true)
            chordStart = nil
        }
        let target = expected
        let matching = pitches.intersection(target)
        if matching.isEmpty || (mode == .midi && matching != pitches) {
            if mode == .midi { clearChord() }
            if mode == .adaptive, matching.isEmpty {
                if let recovered = recover(pitches, at: time) { return recovered }
                // Remember the next score event. A second one can release a
                // partial chord or a single missed note.
                if position + 1 < targets.count, covers(position + 1, pitches) {
                    pending = (time, targets[position + 1])
                } else {
                    pending = nil
                }
            }
            guard let wrong = pitches.subtracting(target).min() else { return nil }
            // A ringing note and its partials are not a missed key. Keep a real
            // wrong note, including the same key played again in place of the next one.
            if mode == .adaptive, ringing(pitches) { return nil }
            return Update(position: position, feedback: .wrong(wrong))
        }

        // Alternating passages play the missed pitch again two steps later.
        // The same pitch would otherwise fill the old slot and lag forever.
        if mode == .adaptive, matched.isEmpty, matching == target,
           let recovered = recoverRepeatedPitch(pitches, at: time) {
            return recovered
        }

        if chordStart == nil {
            chordStart = time
            pending = nil
        }
        matched.formUnion(matching)
        guard matched == target else {
            return Update(position: position, feedback: .partial(matched.count, target.count))
        }
        if mode == .adaptive, let first = chordStart, let next = pending,
           next.time - first >= 0.045, (0...0.12).contains(time - next.time) {
            return advance(by: 2, at: time, feedback: .correct)
        }
        if mode == .adaptive, let recovered = recoverSamePitch(target, at: time) {
            return recovered
        }
        return advance(by: 1, at: time, feedback: .correct)
    }

    // Two later score events, in order, mean the missed note was passed.
    // The gap can be an eighth note, not only a fast ornament. An unfinished
    // chord can yield. A complete miss can too, after a real preceding match,
    // and never from two identical hits.
    private mutating func recover(_ pitches: Set<Int>, at time: TimeInterval) -> Update? {
        guard let previous = pending,
              position + 2 < targets.count,
              (0.045...1.20).contains(time - previous.time),
              previous.pitches == targets[position + 1],
              covers(position + 2, pitches),
              pitches != previous.pitches else { return nil }
        if matched.isEmpty {
            guard let lastMatch, previous.time - lastMatch >= 0.075 else { return nil }
            return advance(by: 3, at: time, feedback: .recovered)
        }
        guard let start = chordStart, previous.time - start >= 0.05,
              previous.pitches.isDisjoint(with: expected),
              pitches.isDisjoint(with: expected) else { return nil }
        return advance(by: 3, at: time, feedback: .recovered)
    }

    private mutating func recoverRepeatedPitch(_ pitches: Set<Int>, at time: TimeInterval) -> Update? {
        guard let previous = pending, let beat = steadyBeat,
              position + 2 < targets.count,
              previous.pitches == targets[position + 1],
              pitches == targets[position + 2], pitches != previous.pitches,
              (0.045...0.22).contains(time - previous.time),
              (beat * 1.65...beat * 2.45).contains(previous.time - (lastMatch ?? time)) else { return nil }
        return advance(by: 3, at: time, feedback: .recovered)
    }

    private mutating func recoverSamePitch(_ target: Set<Int>, at time: TimeInterval) -> Update? {
        // Use the shortest recent gap. Detection delay makes the mean look
        // slower than the notes the player actually repeated.
        guard intervals.count >= 2, let lastMatch,
              position + 1 < targets.count, targets[position + 1] == target else { return nil }
        let low = intervals.min() ?? 0, high = intervals.max() ?? 0
        guard high <= low * 1.45, (0.07...0.16).contains(low),
              (low * 1.5...low * 2.6).contains(time - lastMatch) else { return nil }
        return advance(by: 2, at: time, feedback: .recovered)
    }

    // The heard notes contain one score event. Extra peaks may be its partials.
    private func covers(_ index: Int, _ pitches: Set<Int>) -> Bool {
        guard targets.indices.contains(index) else { return false }
        let target = targets[index]
        guard !target.isEmpty, target.isSubset(of: pitches) else { return false }
        let partials = [12, 19, 24, 28, 31]
        return pitches.subtracting(target).allSatisfy { pitch in
            target.contains { anchor in
                let distance = abs(pitch - anchor)
                return distance == 1 || partials.contains { abs(distance - $0) <= 1 }
            }
        }
    }

    // A neighbour of the note we expect, or a partial of one we already heard,
    // is the same key ringing. An unplayed chord tone does not explain the
    // next melody note just because that note is one of its harmonics.
    private func ringing(_ pitches: Set<Int>) -> Bool {
        let heard = released.union(matched)
        let neighbours = expected.union(heard)
        guard !neighbours.isEmpty else { return false }
        let partials = [12, 19, 24, 28, 31]
        return pitches.allSatisfy { pitch in
            if neighbours.contains(where: { abs(pitch - $0) == 1 }) { return true }
            return heard.contains { anchor in
                let distance = abs(pitch - anchor)
                return partials.contains { abs(distance - $0) <= 1 }
            }
        }
    }

    private var steadyBeat: TimeInterval? {
        guard intervals.count >= 2 else { return nil }
        let mean = intervals.reduce(0, +) / Double(intervals.count)
        guard (0.07...0.16).contains(mean),
              intervals.allSatisfy({ abs($0 - mean) <= 0.03 }) else { return nil }
        return mean
    }

    private mutating func clearChord() {
        matched.removeAll(keepingCapacity: true)
        chordStart = nil
        pending = nil
    }

    private mutating func advance(by count: Int, at time: TimeInterval, feedback: Feedback) -> Update {
        if count == 1, let lastMatch {
            let step = time - lastMatch
            if (0.05...0.20).contains(step) {
                intervals.append(step)
                if intervals.count > 3 { intervals.removeFirst() }
            }
        }
        let end = min(position + count, targets.count)
        released = (position..<end).reduce(into: Set<Int>()) { $0.formUnion(targets[$1]) }
        position += count
        lastMatch = time
        clearChord()
        return Update(position: position, feedback: feedback)
    }
}
