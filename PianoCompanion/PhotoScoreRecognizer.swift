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
        let suggestedTitle = title(from: firstPage)
        return try ScoreImportDraft(data: xml, suggestedTitle: suggestedTitle ?? defaultTitle, preferSuggestedTitle: suggestedTitle != nil)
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

    static func title(from image: Data) -> String? {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        request.regionOfInterest = CGRect(x: 0.12, y: 0.76, width: 0.76, height: 0.24)
        guard (try? VNImageRequestHandler(data: image).perform([request])) != nil else { return nil }
        let lines = (request.results ?? [])
            .filter { abs($0.boundingBox.midX - 0.5) < 0.23 }
            .sorted { $0.boundingBox.midY > $1.boundingBox.midY }
            .compactMap { $0.topCandidates(1).first?.string.trimmingCharacters(in: .whitespacesAndNewlines) }
        return chooseTitle(from: lines)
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
