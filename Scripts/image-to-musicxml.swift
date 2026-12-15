import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

private let usage = """
Usage: swift Scripts/image-to-musicxml.swift [options] IMAGE [IMAGE ...]

Provide the pages of one piano score in reading order. Supports PNG, JPEG,
HEIC and TIFF, including multi-page TIFF. Audiveris must be installed.

  -o, --output PATH          Output .musicxml (required for multiple inputs)
  --audiveris PATH           Audiveris executable (also searches PATH and Applications)
  --expected-measures COUNT  Fail if the recognized measure count differs
  -h, --help                 Show this help
"""

private struct ConversionError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
    init(_ message: String) { self.message = message }
}

private func localURL(_ path: String) -> URL {
    URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL
}

private func audiverisExecutable(_ specified: URL?) throws -> URL {
    let fm = FileManager.default
    if let specified {
        guard fm.isExecutableFile(atPath: specified.path) else {
            throw ConversionError("Audiveris is not executable at \(specified.path).")
        }
        return specified
    }
    let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
    let relativeAppPath = "Applications/Audiveris.app/Contents/MacOS/Audiveris"
    let candidates = path.split(separator: ":").map {
        localURL(String($0)).appendingPathComponent("audiveris")
    } + [
        localURL("/\(relativeAppPath)"),
        fm.homeDirectoryForCurrentUser.appendingPathComponent(relativeAppPath)
    ]
    guard let executable = candidates.first(where: { fm.isExecutableFile(atPath: $0.path) }) else {
        throw ConversionError("Install Audiveris or pass its executable path using --audiveris.")
    }
    return executable
}

private func preparePages(_ inputs: [URL], at output: URL) throws -> Int {
    let sources = try inputs.map { url in
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(source) > 0 else {
            throw ConversionError("Could not read image \(url.path).")
        }
        return (url, source)
    }
    let pageCount = sources.reduce(0) { $0 + CGImageSourceGetCount($1.1) }
    guard let destination = CGImageDestinationCreateWithURL(output as CFURL, UTType.tiff.identifier as CFString, pageCount, nil) else {
        throw ConversionError("Could not create the temporary TIFF.")
    }
    for (url, source) in sources {
        for index in 0..<CGImageSourceGetCount(source) {
            let options = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 4500
            ] as CFDictionary
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, index, options) else {
                throw ConversionError("Could not decode page \(index + 1) of \(url.path).")
            }
            let scale = max(1, 3500.0 / CGFloat(max(image.width, image.height)))
            let width = max(1, Int((CGFloat(image.width) * scale).rounded()))
            let height = max(1, Int((CGFloat(image.height) * scale).rounded()))
            guard let canvas = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else {
                throw ConversionError("Could not prepare page \(index + 1) of \(url.path).")
            }
            let rect = CGRect(x: 0, y: 0, width: width, height: height)
            canvas.setFillColor(gray: 1, alpha: 1)
            canvas.fill(rect)
            canvas.interpolationQuality = .high
            canvas.draw(image, in: rect)
            guard let page = canvas.makeImage() else { throw ConversionError("Could not render \(url.path).") }
            CGImageDestinationAddImage(destination, page, nil)
        }
    }
    guard CGImageDestinationFinalize(destination) else { throw ConversionError("Could not write the temporary TIFF.") }
    return pageCount
}

private func recognize(_ input: URL, using executable: URL) throws -> (data: Data, log: String) {
    let folder = input.deletingLastPathComponent()
    let log = folder.appendingPathComponent("audiveris.log")
    try Data().write(to: log)
    let logHandle = try FileHandle(forWritingTo: log)
    defer { try? logHandle.close() }

    let process = Process()
    process.executableURL = executable
    process.arguments = [
        "-batch", "-transcribe", "-export", "-output", folder.path,
        "-constant", "org.audiveris.omr.sheet.BookManager.useCompression=false", input.path
    ]
    process.standardOutput = logHandle
    process.standardError = logHandle
    try process.run()
    process.waitUntilExit()

    let details = try String(contentsOf: log, encoding: .utf8)
    let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        .filter { ["xml", "musicxml"].contains($0.pathExtension.lowercased()) }
    guard process.terminationStatus == 0, files.count == 1, let file = files.first else {
        let tail = details.split(separator: "\n").suffix(10).joined(separator: "\n")
        throw ConversionError("Audiveris could not export one complete score.\n\(tail)")
    }
    return (try Data(contentsOf: file), details)
}

private func prepareExport(_ data: Data, inputs: [URL], pageCount: Int, expectedMeasures: Int?) throws -> (data: Data, measures: Int) {
    guard data.count <= 5_000_000, String(data: data, encoding: .utf8) != nil else {
        throw ConversionError("琴伴 requires a UTF-8 MusicXML file up to 5 MB.")
    }
    let score = try XMLDocument(data: data, options: [.nodeLoadExternalEntitiesNever, .nodePreserveAll])
    guard score.rootElement()?.name == "score-partwise" else {
        throw ConversionError("琴伴 requires a UTF-8 partwise MusicXML file up to 5 MB.")
    }
    let pages = try score.nodes(forXPath: "/score-partwise/identification/miscellaneous/miscellaneous-field[starts-with(@name,'source-sheet-')]")
    let pageNames = Set(pages.compactMap { ($0 as? XMLElement)?.attribute(forName: "name")?.stringValue })
    let expectedPages = Set((1...pageCount).map { "source-sheet-\($0)" })
    if pageCount > 1, pageNames != expectedPages {
        throw ConversionError("Could not verify that Audiveris included all \(pageCount) input pages in this score.")
    }

    let parts = try score.nodes(forXPath: "/score-partwise/part")
    let measures = try score.nodes(forXPath: "/score-partwise/part/measure").count
    let pitch = try score.nodes(forXPath: "/score-partwise/part/measure/note/pitch").count
    let staves = try score.nodes(forXPath: "/score-partwise/part/measure/attributes/staves")
    if let expectedMeasures, let first = parts.first as? XMLElement {
        let recognized = first.elements(forName: "measure").count
        guard recognized == expectedMeasures else {
            throw ConversionError("Recognized \(recognized) measures, expected \(expectedMeasures). Check the image and correct the score in Audiveris.")
        }
    }
    guard parts.count == 1, measures > 0, pitch > 0, staves.allSatisfy({ (Int($0.stringValue ?? "") ?? 1) <= 2 }) else {
        throw ConversionError("琴伴 requires one piano part with up to two staves and playable notes. Check the recognized parts in Audiveris.")
    }
    let sourceName = inputs.map(\.lastPathComponent).joined(separator: ", ")
    let fields = try score.nodes(forXPath: "/score-partwise/identification/source | /score-partwise/identification/miscellaneous/miscellaneous-field[@name='source-file']")
    for field in fields { field.stringValue = sourceName }
    return (score.xmlData, measures)
}

private func run(_ arguments: [String]) throws {
    if arguments.isEmpty || arguments == ["--help"] || arguments == ["-h"] {
        print(usage)
        return
    }
    var inputs: [URL] = []
    var destination: URL?
    var executable: URL?
    var expectedMeasures: Int?
    var args = arguments.makeIterator()
    while let arg = args.next() {
        switch arg {
        case "-o", "--output", "--audiveris", "--expected-measures":
            guard let value = args.next() else { throw ConversionError("Missing value for \(arg).") }
            if arg == "--audiveris" {
                executable = localURL(value)
            } else if arg == "--expected-measures" {
                guard let count = Int(value), count > 0 else { throw ConversionError("Expected a positive measure count.") }
                expectedMeasures = count
            } else {
                destination = localURL(value)
            }
        case "--":
            while let value = args.next() { inputs.append(localURL(value)) }
        default:
            guard !arg.hasPrefix("-") else { throw ConversionError("Unknown option \(arg).") }
            inputs.append(localURL(arg))
        }
    }
    guard let first = inputs.first else { throw ConversionError("Provide at least one score image.") }
    guard inputs.count == 1 || destination != nil else { throw ConversionError("Pass -o when providing multiple image files.") }
    let output = destination ?? first.deletingPathExtension().appendingPathExtension("musicxml")
    guard output.pathExtension.lowercased() == "musicxml" else { throw ConversionError("Use the .musicxml extension for the output.") }

    let fm = FileManager.default
    guard !fm.fileExists(atPath: output.path) else { throw ConversionError("Output already exists at \(output.path).") }
    let engine = try audiverisExecutable(executable)
    let workingDirectory = fm.temporaryDirectory.appendingPathComponent("piano-omr-\(UUID())", isDirectory: true)
    try fm.createDirectory(at: workingDirectory, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: workingDirectory) }

    let tiff = workingDirectory.appendingPathComponent("score.tiff")
    let pages = try preparePages(inputs, at: tiff)
    let recognized = try recognize(tiff, using: engine)
    let result = try prepareExport(recognized.data, inputs: inputs, pageCount: pages, expectedMeasures: expectedMeasures)
    try result.data.write(to: output, options: .withoutOverwriting)
    print("\(output.path) (\(pages) pages, \(result.measures) measures)")
    if recognized.log.contains("No target duration") {
        fputs("Review the time signature before practicing.\n", stderr)
    }
    fputs("Review the recognized notes, timing and fingerings against the original image.\n", stderr)
}

do {
    try run(Array(CommandLine.arguments.dropFirst()))
} catch {
    fputs("\(error.localizedDescription)\n", stderr)
    exit(1)
}
