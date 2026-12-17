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
    private var pending: (time: TimeInterval, pitches: Set<Int>)?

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
        if let start = chordStart, time - start > 0.35 {
            clearChord()
        }
        let target = expected
        let matching = pitches.intersection(target)
        if matching.isEmpty || (mode == .midi && matching != pitches) {
            if mode == .midi { clearChord() }
            if mode == .adaptive, matching.isEmpty {
                // Only skip ONE missed moment, never an opening note or a
                // partially played chord. Two distinct complete hits in order
                // must corroborate the new position during a continuous run.
                if matched.isEmpty, let previous = pending, let lastMatch,
                   position + 2 < targets.count,
                   (0.045...0.22).contains(time - previous.time),
                   (0.075...0.40).contains(previous.time - lastMatch),
                   previous.pitches == targets[position + 1],
                   pitches == targets[position + 2], pitches != previous.pitches {
                    return advance(by: 3, at: time, feedback: .recovered)
                }
                // A short-window melody attack may arrive before the long
                // window has confirmed the bass of the preceding chord.
                if position + 1 < targets.count, pitches == targets[position + 1] {
                    pending = (time, pitches)
                } else {
                    pending = nil
                }
            }
            guard let wrong = pitches.subtracting(target).min() else { return nil }
            return Update(position: position, feedback: .wrong(wrong))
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
        return advance(by: 1, at: time, feedback: .correct)
    }

    private mutating func clearChord() {
        matched.removeAll(keepingCapacity: true)
        chordStart = nil
        pending = nil
    }

    private mutating func advance(by count: Int, at time: TimeInterval, feedback: Feedback) -> Update {
        position += count
        lastMatch = time
        clearChord()
        return Update(position: position, feedback: feedback)
    }
}
