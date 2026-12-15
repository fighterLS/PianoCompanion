import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

enum PhotoScoreError: LocalizedError {
    case address, image, pages, connection, authorization, busy, recognition, camera

    var errorDescription: String? {
        switch self {
        case .address: "请输入 Mac 的识谱服务地址，例如 http://my-mac.local:8765。"
        case .image: "无法读取选择的照片，请重新选图。"
        case .pages: "每次请选择同一首曲子的 1 到 6 张谱图。"
        case .connection: "无法连接识谱服务。请确认 Mac 上的服务已启动，并检查地址和局域网权限。"
        case .authorization: "连接码不正确，请核对 Mac 终端显示的连接码。"
        case .busy: "Mac 正在处理另一份曲谱，请稍后重试。"
        case .recognition: "未能识别成可练习的钢琴谱，请换用清晰、完整的五线谱照片。"
        case .camera: "无法使用相机，请检查相机权限，或从相册选择曲谱。"
        }
    }
}

struct PhotoScoreRecognizer {
    static let maxPages = 6
    static let defaultFolder = "图片转谱"
    static var defaultAddress: String {
        #if targetEnvironment(simulator)
        "http://localhost:8765"
        #else
        ""
        #endif
    }

    static func endpoint(for address: String) throws -> URL {
        let value = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: value), let host = components.host,
              components.user == nil, components.password == nil, components.query == nil, components.fragment == nil,
              components.path.isEmpty || components.path == "/",
              components.scheme == "https" || components.scheme == "http" && (host == "localhost" || host.hasSuffix(".local"))
        else { throw PhotoScoreError.address }
        guard let url = components.url else { throw PhotoScoreError.address }
        return url.appendingPathComponent("recognize")
    }

    static func recognize(pages: [Data], address: String, code: String) async throws -> ScoreImportDraft {
        guard (1...maxPages).contains(pages.count) else { throw PhotoScoreError.pages }
        let url = try endpoint(for: address)
        let suggestedTitle = title(from: pages[0])
        try Task.checkCancellation()

        var request = URLRequest(url: url, timeoutInterval: 200)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let token = code.trimmingCharacters(in: .whitespacesAndNewlines)
        if !token.isEmpty { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        request.httpBody = try JSONEncoder().encode(Payload(pages: pages))

        let session = URLSession(configuration: .ephemeral, delegate: RejectRedirects(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            try Task.checkCancellation()
            throw PhotoScoreError.connection
        }
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200:
            return try ScoreImportDraft(data: data, suggestedTitle: suggestedTitle ?? defaultTitle, preferSuggestedTitle: suggestedTitle != nil)
        case 401: throw PhotoScoreError.authorization
        case 429: throw PhotoScoreError.busy
        case 422: throw PhotoScoreError.recognition
        default: throw PhotoScoreError.connection
        }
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

    private struct Payload: Encodable {
        let pages: [Data]
    }

    private final class RejectRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}
