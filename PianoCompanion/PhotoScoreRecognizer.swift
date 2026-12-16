import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

enum PhotoScoreError: LocalizedError {
    case image, pages, recognition, camera, offlineUnavailable

    var errorDescription: String? {
        switch self {
        case .image: "无法读取选择的照片，请重新选图。"
        case .pages: "每次请选择同一首曲子的 1 到 6 张谱图。"
        case .recognition: "未能识别成可练习的钢琴谱，请换用清晰、完整的五线谱照片。"
        case .camera: "无法使用相机，请检查相机权限，或从相册选择曲谱。"
        case .offlineUnavailable: "这个版本缺少离线识谱资源。"
        }
    }
}

struct PhotoScoreRecognizer {
    static let maxPages = 6
    static let defaultFolder = "图片转谱"

    static func draft(xml: Data, firstPage: Data) throws -> ScoreImportDraft {
        let (title, tempo) = header(from: firstPage)
        var data = xml
        if let tempo, var score = String(data: xml, encoding: .utf8),
           !score.contains("<metronome"), !score.contains("tempo="),
           let firstNote = score.range(of: "<note>") {
            // The native reader emits the opening attributes before the first note.
            let direction = """
            <direction placement="above"><direction-type><metronome><beat-unit>quarter</beat-unit>\
            <per-minute>\(tempo)</per-minute></metronome></direction-type><staff>1</staff>\
            <sound tempo="\(tempo)"/></direction>
            """
            score.insert(contentsOf: direction, at: firstNote.lowerBound)
            data = Data(score.utf8)
        }
        return try ScoreImportDraft(data: data, suggestedTitle: title ?? defaultTitle, preferSuggestedTitle: title != nil)
    }

    static func normalizedPage(_ data: Data) throws -> Data {
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 3500
        ] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options)
        else { throw PhotoScoreError.image }
        let bytes = NSMutableData()
        guard let output = CGImageDestinationCreateWithData(bytes, UTType.png.identifier as CFString, 1, nil)
        else { throw PhotoScoreError.image }
        CGImageDestinationAddImage(output, image, nil)
        guard CGImageDestinationFinalize(output) else { throw PhotoScoreError.image }
        return bytes as Data
    }

    private static var defaultTitle: String {
        "曲谱 \(Date.now.formatted(.dateTime.month(.twoDigits).day(.twoDigits).hour().minute()))"
    }

    private static func header(from image: Data) -> (String?, Int?) {
        guard let page = CIImage(data: image) else { return (nil, nil) }
        // Transparent scores need the same white paper for OCR and note recognition.
        let paper = page.composited(over: CIImage(color: .white)).cropped(to: page.extent)
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        request.minimumTextHeight = 0.005
        request.regionOfInterest = CGRect(x: 0, y: 0.75, width: 1, height: 0.25)
        guard (try? VNImageRequestHandler(ciImage: paper).perform([request])) != nil else { return (nil, nil) }
        let observations = request.results ?? []
        let lines = observations
            .filter { abs($0.boundingBox.midX - 0.5) < 0.18 }
            .sorted { $0.boundingBox.midY > $1.boundingBox.midY }
            .compactMap { $0.topCandidates(1).first?.string.trimmingCharacters(in: .whitespacesAndNewlines) }
        let markings = observations.filter { $0.boundingBox.midX < 0.5 }
            .compactMap { $0.topCandidates(1).first?.string }
        return (chooseTitle(from: lines), quarterTempo(in: markings))
    }

    static func quarterTempo(in lines: [String]) -> Int? {
        // Vision often reads the quarter-note head as a bullet. Reject ranges,
        // other beat units, bare numbers (fingerings) and conflicting markings.
        let values = Set(lines.compactMap { line -> Int? in
            let compact = line.filter { !$0.isWhitespace }
            guard compact.range(of: #"^[♩•●][=＝][0-9]{2,3}$"#, options: .regularExpression) != nil,
                  let bpm = Int(compact.dropFirst(2)), (30...240).contains(bpm) else { return nil }
            return bpm
        })
        return values.count == 1 ? values.first : nil
    }

    static func chooseTitle(from lines: [String]) -> String? {
        let numbered = #"^\s*\d+\s*[.．、]\s*"#
        let section = ["钢琴考级", "自选", "规定", "中国音乐学院"]
        let tempos = ["allegro", "andante", "moderato", "adagio", "vivace", "lento", "presto"]
        let candidates = lines.compactMap { line -> (title: String, numbered: Bool)? in
            let title = line.replacingOccurrences(of: numbered, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard (2...64).contains(title.count), title.contains(where: \.isLetter),
                  !section.contains(where: title.contains),
                  !tempos.contains(where: title.lowercased().hasPrefix)
            else { return nil }
            return (title, line.range(of: numbered, options: .regularExpression) != nil)
        }
        return candidates.first(where: \.numbered)?.title ?? candidates.first?.title
    }
}
