import CoreGraphics
import Foundation
import ImageIO

enum OfflineScoreRecognizer {
    private static let queue = DispatchQueue(label: "piano.offline-recognition", qos: .userInitiated)

    private static var modelDirectory: URL? {
        guard piano_omr_available() != 0,
              let folder = Bundle.main.resourceURL?.appendingPathComponent("OfflineModels", isDirectory: true),
              ["segnet", "encoder", "decoder"].allSatisfy({
                  FileManager.default.fileExists(atPath: folder.appendingPathComponent("\($0).onnx").path)
              })
        else { return nil }
        return folder
    }

    static var isAvailable: Bool { modelDirectory != nil }

    static func recognize(pages: [Data]) async throws -> ScoreImportDraft {
        guard (1...PhotoScoreRecognizer.maxPages).contains(pages.count) else { throw PhotoScoreError.pages }
        guard let models = modelDirectory else { throw PhotoScoreError.offlineUnavailable }
        let cancellation = CancellationFlag()
        let result: ScoreImportDraft = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async {
                    continuation.resume(with: Result {
                        try read(pages, models: models, cancellation: cancellation)
                    })
                }
            }
        } onCancel: {
            cancellation.cancel()
        }
        try Task.checkCancellation()
        return result
    }

    private static func read(_ pages: [Data], models: URL, cancellation: CancellationFlag) throws -> ScoreImportDraft {
        let images = try pages.map { data in
            try cancellation.check()
            return try Bitmap(data)
        }
        var pointers: [PianoOMRImagePage] = []
        pointers.reserveCapacity(images.count)
        for image in images {
            pointers.append(PianoOMRImagePage(pixels: image.pixels, width: image.width, height: image.height))
        }
        var output: UnsafeMutablePointer<CChar>?
        let status = withExtendedLifetime(images) {
            models.path.withCString { directory in
                pointers.withUnsafeBufferPointer {
                    piano_omr_read(directory, $0.baseAddress, $0.count, cancellation.pointer, &output)
                }
            }
        }
        defer { if let output { piano_omr_string_free(output) } }
        try cancellation.check()
        guard status == 0, let output else {
            #if DEBUG
            if let output { print("Offline score recognition: \(String(cString: output))") }
            #endif
            throw PhotoScoreError.recognition
        }
        let xml = Data(String(cString: output).utf8)
        return try PhotoScoreRecognizer.draft(xml: xml, firstPage: pages[0])
    }

    private final class CancellationFlag: @unchecked Sendable {
        let pointer = piano_omr_cancel_new()!
        private let lock = NSLock()
        private var cancelled = false

        func cancel() {
            lock.withLock { cancelled = true }
            piano_omr_cancel_request(pointer)
        }

        func check() throws {
            if lock.withLock({ cancelled }) { throw CancellationError() }
        }

        deinit { piano_omr_cancel_free(pointer) }
    }

    private final class Bitmap {
        let pixels: UnsafeMutablePointer<UInt8>
        let width: UInt32
        let height: UInt32

        init(_ data: Data) throws {
            let options = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 1500
            ] as CFDictionary
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options)
            else { throw PhotoScoreError.image }

            let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: image.width * image.height * 4)
            let format = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
            guard let context = CGContext(data: buffer, width: image.width, height: image.height,
                                          bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: format)
            else {
                buffer.deallocate()
                throw PhotoScoreError.image
            }
            let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(rect)
            context.draw(image, in: rect)
            pixels = buffer
            width = UInt32(image.width)
            height = UInt32(image.height)
        }

        deinit { pixels.deallocate() }
    }
}
