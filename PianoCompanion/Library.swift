import Foundation
import SwiftUI

enum Hand: Int, Decodable, CaseIterable {
    case right = 1
    case left = 2
}

enum HandMode: String, CaseIterable {
    case left = "左手"
    case right = "右手"
    case both = "双手"

    func includes(_ hand: Hand) -> Bool {
        self == .both || self == .left && hand == .left || self == .right && hand == .right
    }
}

struct Piece: Codable, Hashable, Identifiable {
    enum Style: String, Codable {
        case star, joy, scale, bells, imported, exam

        var symbol: String {
            switch self {
            case .star: "sparkle"
            case .joy: "music.note"
            case .scale: "pianokeys"
            case .bells: "bell"
            case .imported, .exam: "music.note.list"
            }
        }
    }

    let id: String
    var title: String
    let credit: String
    let level: String
    let style: Style
    let bpm: Int?
    let measureCount: Int
    var folder: String? = nil

    var isImported: Bool { style == .imported }
    var isExam: Bool { id.hasPrefix("ccm-") }
}

extension Piece {
    static let builtIn: [Piece] = [
        .init(id: "star", title: "小星星", credit: "法国民歌 · 简易编配", level: "入门", style: .star, bpm: 72, measureCount: 12),
        .init(id: "joy", title: "欢乐颂", credit: "贝多芬 · 简易编配", level: "入门", style: .joy, bpm: 80, measureCount: 16),
        .init(id: "scale", title: "C 大调五指练习", credit: "指法练习", level: "入门", style: .scale, bpm: 66, measureCount: 8),
        .init(id: "bells", title: "清晨钟声", credit: "双手协调练习", level: "初级", style: .bells, bpm: 84, measureCount: 8)
    ]

    func musicXML() throws -> String {
        if isImported {
            return try String(decoding: Data(contentsOf: LibraryStore.directory.appendingPathComponent("\(id).musicxml")), as: UTF8.self)
        }
        if style == .exam {
            guard let score = ExamEntry.bundledScore(for: id) else {
                throw ImportError.invalid
            }
            return try String(contentsOf: score.url, encoding: .utf8)
        }
        return BuiltInScores.xml(for: self)
    }
}

struct ScoreNote: Decodable, Hashable {
    let id: String
    let pitch: Int
    let hand: Hand
    let finger: Int?
    let duration: Double
}

struct ScoreMoment: Decodable, Hashable, Identifiable {
    let time: Double
    let measure: Int
    let notes: [ScoreNote]

    var id: Double { time }
}

struct ScoreData: Decodable, Sendable {
    let moments: [ScoreMoment]
    let measures: [Int]
    let end: Double
    let reviewMeasures: [Int]?
}

enum ImportError: LocalizedError {
    case size, format, parts, invalid

    var errorDescription: String? {
        switch self {
        case .size: "请选择小于 5 MB 的乐谱。"
        case .format: "请选择未压缩的 MusicXML 文件（.musicxml 或 .xml）。"
        case .parts: "请选择单一乐器、最多两行谱表的钢琴谱。"
        case .invalid: "这份曲谱无法读取，或没有可练习的音符。"
        }
    }
}

struct ScoreImportDraft: Sendable {
    let data: Data
    let title: String
    let composer: String?
    let bpm: Int?
    let measures: Int

    init(data: Data, suggestedTitle: String, preferSuggestedTitle: Bool = false) throws {
        guard data.count <= 5_000_000 else { throw ImportError.size }
        guard String(data: data, encoding: .utf8) != nil else { throw ImportError.format }
        let reader = ScoreMetadata()
        try reader.read(data)
        self.data = data
        title = preferSuggestedTitle ? suggestedTitle : reader.title ?? suggestedTitle
        composer = reader.composer
        bpm = reader.bpm
        measures = reader.measures
    }
}

@MainActor
final class LibraryStore: ObservableObject {
    @Published private(set) var imported: [Piece] = []
    @Published private(set) var isLoaded = false
    @AppStorage("recentPiece") var recentPiece = ""
    private let index = LibraryStore.directory.appendingPathComponent("library.json")
    private var indexLoad: Task<[Piece], Never>?

    nonisolated static let directory = URL.applicationSupportDirectory.appendingPathComponent("ImportedScores", isDirectory: true)

    func load() async {
        guard !isLoaded else { return }
        let task = indexLoad ?? Task.detached(priority: .userInitiated) { [index] in
            let pieces = (try? JSONDecoder().decode([Piece].self, from: Data(contentsOf: index))) ?? []
            return pieces.filter {
                FileManager.default.fileExists(atPath: Self.directory.appendingPathComponent("\($0.id).musicxml").path)
            }
        }
        indexLoad = task
        let pieces = await task.value
        guard !isLoaded else { return }
        imported = pieces
        isLoaded = true
        indexLoad = nil
    }

    func add(_ url: URL, for entry: ExamEntry? = nil) async throws -> Piece {
        let draft = try await Task.detached(priority: .userInitiated) {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            guard ["musicxml", "xml"].contains(url.pathExtension.lowercased()) else { throw ImportError.format }
            let values = try url.resourceValues(forKeys: [.fileSizeKey])
            guard (values.fileSize ?? 0) <= 5_000_000 else { throw ImportError.size }
            return try ScoreImportDraft(data: Data(contentsOf: url), suggestedTitle: url.deletingPathExtension().lastPathComponent)
        }.value
        return try await save(draft, for: entry)
    }

    func save(_ draft: ScoreImportDraft, title: String? = nil, folder: String? = nil, for entry: ExamEntry? = nil) async throws -> Piece {
        await load()
        let piece = Piece(id: entry?.id ?? UUID().uuidString, title: entry?.title ?? Self.label(title) ?? draft.title,
                          credit: entry?.credit ?? draft.composer ?? "本地曲谱", level: entry.map { "\($0.grade) 级" } ?? "导入",
                          style: .imported, bpm: draft.bpm, measureCount: draft.measures, folder: Self.label(folder))
        let file = Self.directory.appendingPathComponent("\(piece.id).musicxml")
        try FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
        let previous = try? Data(contentsOf: file)
        try draft.data.write(to: file, options: .atomic)
        do {
            try writeIndex([piece] + imported.filter { $0.id != piece.id })
        } catch {
            if let previous { try? previous.write(to: file, options: .atomic) }
            else { try? FileManager.default.removeItem(at: file) }
            throw error
        }
        return piece
    }

    func edit(_ piece: Piece, title: String, folder: String) throws {
        guard let offset = imported.firstIndex(where: { $0.id == piece.id }) else { return }
        var updated = imported
        updated[offset].title = Self.label(title) ?? piece.title
        updated[offset].folder = Self.label(folder)
        try writeIndex(updated)
    }

    func remove(_ piece: Piece) throws {
        try writeIndex(imported.filter { $0.id != piece.id })
        try? FileManager.default.removeItem(at: Self.directory.appendingPathComponent("\(piece.id).musicxml"))
        if recentPiece == piece.id { recentPiece = "" }
    }

    private func writeIndex(_ updated: [Piece]) throws {
        try JSONEncoder().encode(updated).write(to: index, options: .atomic)
        imported = updated
    }

    private static func label(_ value: String?) -> String? {
        guard let text = value?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return String(text.prefix(160))
    }
}

private final class ScoreMetadata: NSObject, XMLParserDelegate {
    var title: String?
    var composer: String?
    var bpm: Int?
    var measures = 0
    private var root: String?
    private var parts = 0
    private var staves = 1
    private var pitches = 0
    private var text = ""
    private var capture: String?
    private var hasWorkTitle = false

    func read(_ data: Data) throws {
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = self
        let valid = parser.parse()
        guard root == "score-partwise" else { throw ImportError.format }
        guard parts == 1, staves <= 2 else { throw ImportError.parts }
        guard valid, measures > 0, pitches > 0 else { throw ImportError.invalid }
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                attributes: [String: String]) {
        if root == nil { root = name }
        switch name {
        case "part": parts += 1
        case "measure": measures += 1
        case "pitch": pitches += 1
        case "sound":
            if bpm == nil, let number = Double(attributes["tempo"] ?? ""), (1...999).contains(number) {
                bpm = Int(number.rounded())
            }
        case "work-title", "movement-title", "staves":
            capture = name
            text = ""
        case "creator" where attributes["type"] == "composer":
            capture = name
            text = ""
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if capture != nil { text += string }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        guard capture == name else { return }
        defer { capture = nil }
        let value = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160))
        guard !value.isEmpty else { return }
        switch name {
        case "work-title":
            title = value
            hasWorkTitle = true
        case "movement-title":
            if !hasWorkTitle { title = value }
        case "creator": composer = value
        case "staves": staves = max(staves, Int(value) ?? 1)
        default: break
        }
    }
}

private enum BuiltInScores {
    struct Bar {
        let right: [Int]
        let left: [Int]
        init(_ right: [Int], _ left: [Int]) {
            self.right = right
            self.left = left
        }
    }

    static func bars(for piece: Piece) -> [Bar] {
        switch piece.style {
        case .star:
            let a = [Bar([60,60,67,67], [48,52]), Bar([69,69,67], [53,48]),
                     Bar([65,65,64,64], [53,48]), Bar([62,62,60], [43,48])]
            let b = [Bar([67,67,65,65], [48,53]), Bar([64,64,62], [48,43])]
            return a + b + b + a
        case .joy:
            let a = [Bar([64,64,65,67], [48,55]), Bar([67,65,64,62], [48,55]),
                     Bar([60,60,62,64], [48,55])]
            return a + [Bar([64,62,62], [48,43])] + a + [Bar([62,60,60], [43,48])] +
                [Bar([62,62,64,60], [43,48]), Bar([62,64,65,64], [43,48]),
                 Bar([60,62,64,65], [48,53]), Bar([64,62,60,62], [48,43])] +
                a + [Bar([62,60,60], [43,48])]
        case .scale:
            return [Bar([60,62,64,65], []), Bar([67,65,64,62], []),
                    Bar([], [48,50,52,53]), Bar([], [55,53,52,50]),
                    Bar([60,62,64,65], [48,50,52,53]), Bar([67,65,64,62], [55,53,52,50]),
                    Bar([60,64,67,64], [48,52,55,52]), Bar([60], [48])]
        case .bells:
            return [Bar([72,67,69,67], [48,55,52,55]), Bar([65,64,62], [53,55,43,55]),
                    Bar([64,67,72,67], [48,55,52,55]), Bar([65,62,60], [53,55,48,55]),
                    Bar([69,72,74,72], [53,57,55,59]), Bar([71,67,65], [55,59,53,57]),
                    Bar([64,67,65,62], [48,55,53,55]), Bar([60], [48])]
        case .imported, .exam:
            return []
        }
    }

    static func xml(for piece: Piece) -> String {
        let bars = bars(for: piece)
        let measures = bars.enumerated().map { index, bar in
            let opening = index == 0 ? """
                <attributes><divisions>1</divisions><key><fifths>0</fifths></key>
                <time><beats>4</beats><beat-type>4</beat-type></time><staves>2</staves>
                <clef number="1"><sign>G</sign><line>2</line></clef>
                <clef number="2"><sign>F</sign><line>4</line></clef></attributes>
                <direction><direction-type><metronome><beat-unit>quarter</beat-unit>
                <per-minute>\(piece.bpm ?? 72)</per-minute></metronome></direction-type><staff>1</staff>
                <sound tempo="\(piece.bpm ?? 72)"/></direction>
                """ : ""
            let closing = index == bars.count - 1 ? """
                <barline location="right"><bar-style>light-heavy</bar-style></barline>
                """ : ""
            return """
                <measure number="\(index + 1)">\(opening)\(voice(bar.right, hand: .right, style: piece.style))
                <backup><duration>4</duration></backup>\(voice(bar.left, hand: .left, style: piece.style))
                \(closing)</measure>
                """
        }.joined()
        return """
            <?xml version="1.0" encoding="UTF-8"?>
            <score-partwise version="4.0"><part-list><score-part id="P1"><part-name>Piano</part-name>
            </score-part></part-list><part id="P1">\(measures)</part></score-partwise>
            """
    }

    private static func voice(_ pitches: [Int], hand: Hand, style: Piece.Style) -> String {
        let durations = [[4], [4], [2,2], [1,1,2], [1,1,1,1]]
        let types = [1: "quarter", 2: "half", 4: "whole"]
        guard !pitches.isEmpty else {
            return "<note><rest measure=\"yes\"/><duration>4</duration><voice>\(hand.rawValue)</voice><type>whole</type><staff>\(hand.rawValue)</staff></note>"
        }
        return zip(pitches, durations[pitches.count]).map { pitch, duration in
            let step = ["C","C","D","D","E","F","F","G","G","A","A","B"][pitch % 12]
            let fingering: [Int: Int]
            if hand == .left {
                fingering = [43: 5, 48: 5, 50: 4, 52: 3, 53: 2, 55: 1, 57: 2, 59: 1]
                if style == .star || style == .joy {
                    let accompaniment = [43: 5, 48: 3, 52: 2, 53: 1, 55: 1]
                    return note(step, pitch, duration, types[duration]!, hand, accompaniment[pitch] ?? 3)
                }
            } else if style == .star {
                fingering = [60: 1, 62: 2, 64: 3, 65: 1, 67: 2, 69: 3]
            } else if style == .bells {
                fingering = [60: 1, 62: 2, 64: 1, 65: 2, 67: 3, 69: 1, 71: 2, 72: 3, 74: 4]
            } else {
                fingering = [60: 1, 62: 2, 64: 3, 65: 4, 67: 5]
            }
            return note(step, pitch, duration, types[duration]!, hand, fingering[pitch] ?? 3)
        }.joined()
    }

    private static func note(_ step: String, _ pitch: Int, _ duration: Int, _ type: String, _ hand: Hand, _ finger: Int) -> String {
        """
        <note><pitch><step>\(step)</step><octave>\(pitch / 12 - 1)</octave></pitch>
        <duration>\(duration)</duration><voice>\(hand.rawValue)</voice><type>\(type)</type><staff>\(hand.rawValue)</staff>
        <notations><technical><fingering>\(finger)</fingering></technical></notations></note>
        """
    }
}

func pitchName(_ pitch: Int) -> String {
    let names = ["C", "C♯", "D", "E♭", "E", "F", "F♯", "G", "A♭", "A", "B♭", "B"]
    return "\(names[pitch % 12])\(pitch / 12 - 1)"
}
