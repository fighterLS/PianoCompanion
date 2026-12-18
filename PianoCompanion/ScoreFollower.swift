import Foundation

struct ListeningScore: Equatable {
    private(set) var recognized = 0
    private(set) var skipped = 0
    private(set) var mistakes = 0

    mutating func record(_ feedback: ScoreFollower.Feedback, steps: Int) {
        switch feedback {
        case .correct:
            recognized += max(steps, 1)
        case .recovered:
            let heard = min(2, max(steps - 1, 1))
            recognized += heard
            skipped += max(steps - heard, 0)
        case .wrong:
            mistakes += 1
        case .partial:
            break
        }
    }

    var percent: Int {
        let total = recognized + skipped
        guard total > 0 else { return 100 }
        return min(100, Int((Double(recognized) / Double(total) * 100).rounded()))
    }

    var encouragement: String {
        switch percent {
        case 90...: "太棒了，弹得很稳"
        case 75..<90: "很好，继续保持"
        case 60..<75: "不错，再练就会更顺"
        default: "没关系，再来一次"
        }
    }
}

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
    private var chordTouched: TimeInterval?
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
        // Each new chord tone may arrive within half a second of the previous
        // new one. The whole roll still has to finish inside a second, so a
        // later melody note cannot complete a chord that has already stopped.
        if let start = chordStart, let touched = chordTouched,
           time - start > 1.0 || time - touched > 0.50 {
            matched.removeAll(keepingCapacity: true)
            chordStart = nil
            chordTouched = nil
        }
        let target = expected
        // A low left-hand note is often played, or only heard, an octave higher.
        // Count that as the written key so the score does not wait forever.
        let matching = matchedTargets(pitches, target)
        let unexplained = pitches.filter { anchor(for: $0, in: target) == nil }
        if matching.isEmpty || (mode == .midi && !unexplained.isEmpty) {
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
            guard let wrong = unexplained.min() else { return nil }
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
        if mode == .adaptive, matching != target, let recovered = recover(pitches, at: time) {
            return recovered
        }

        if chordStart == nil {
            chordStart = time
            chordTouched = time
            // A late chord tone used to forget the melody notes already heard
            // after it, so an unfinished chord could not be skipped.
            if let waiting = pending, !waiting.pitches.isDisjoint(with: target) {
                pending = nil
            }
        }
        if !matching.isSubset(of: matched) {
            chordTouched = time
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
    // Two identical attacks can confirm a repeated written note, not a double trigger.
    private mutating func recover(_ pitches: Set<Int>, at time: TimeInterval) -> Update? {
        guard let previous = pending,
              position + 2 < targets.count,
              (0.045...1.20).contains(time - previous.time),
              previous.pitches == targets[position + 1],
              covers(position + 2, pitches) else { return nil }
        if pitches == previous.pitches {
            // A repeated written note can be confirmed by two attacks.
            // A quick double trigger of one key still must not skip.
            let repeated = targets[position + 1] == targets[position + 2]
            guard repeated, time - previous.time >= 0.20 else { return nil }
        }
        // The first confirming note has to be outside this chord. The second
        // may be a pitch the chord also contains, which is how a repeated
        // melody note shows that the chord was left behind.
        guard previous.pitches.isDisjoint(with: expected) else { return nil }
        if matched.isEmpty {
            guard let lastMatch, previous.time - lastMatch >= 0.075 else { return nil }
            return advance(by: 3, at: time, feedback: .recovered)
        }
        guard matched != expected else { return nil }
        if let start = chordStart, previous.time >= start, previous.time - start < 0.05 {
            return nil
        }
        return advance(by: 3, at: time, feedback: .recovered)
    }

    // Exact pitch wins. Otherwise a bass note below E3 can be its higher octave.
    private func anchor(for pitch: Int, in target: Set<Int>) -> Int? {
        if target.contains(pitch) { return pitch }
        guard mode == .adaptive else { return nil }
        return target.first { written in
            written < 52 && pitch - written == 12
        }
    }

    private func matchedTargets(_ pitches: Set<Int>, _ target: Set<Int>) -> Set<Int> {
        var found = Set<Int>()
        for pitch in pitches {
            if let anchor = anchor(for: pitch, in: target) { found.insert(anchor) }
        }
        return found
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
        guard !target.isEmpty, matchedTargets(pitches, target) == target else { return false }
        let partials = [12, 19, 24, 28, 31]
        return pitches.allSatisfy { pitch in
            if anchor(for: pitch, in: target) != nil { return true }
            return target.contains { written in
                let distance = abs(pitch - written)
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
        chordTouched = nil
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
