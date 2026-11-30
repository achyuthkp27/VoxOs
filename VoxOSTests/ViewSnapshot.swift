import AppKit
import SwiftUI
import Testing

/// Compares what a view draws with a reference image kept in the repo, so a change that should
/// not alter how anything looks can be checked against how it looked before.
///
/// References live in `Snapshots/macOS<version>` beside this file: each macOS draws text and
/// symbols its own way. Where there is none, the image is recorded and the test fails once, so a
/// new reference is looked at before it is trusted. After an intended change, record again with
/// `make snapshots`.
///
/// References are committed. Draw made-up content only, never the `.shared` notes, shelf, calendar
/// or reminders: those read the user's own, in the test host too.
@MainActor
enum ViewSnapshot {
    private static let scale = 2
    /// Colour values this close are the same: rounding, not a change.
    private static let tolerance = 2

    private static let isRecording = ProcessInfo.processInfo.environment["VOXOS_RECORD_SNAPSHOTS"] == "1"

    private static let references = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent(
            "Snapshots/macOS\(ProcessInfo.processInfo.operatingSystemVersion.majorVersion)", isDirectory: true)

    /// Where a failing comparison leaves what was drawn, and a map of what differs.
    private static let failures = FileManager.default.temporaryDirectory
        .appendingPathComponent("VoxOSSnapshots", isDirectory: true)

    enum Renderer {
        /// In a window that is never shown. Draws everything but Liquid Glass, which the window
        /// server draws: one glass view, even a small one, leaves the whole picture empty.
        case window
        /// SwiftUI's own. Draws glass views' content, but no scroll views, and a plain yellow area
        /// for anything AppKit draws (the open card's drop target, behind the card).
        case swiftUI
    }

    /// `view` must cover its whole frame: anything see-through means it was not really drawn.
    static func check(
        _ view: some View, size: CGSize, named name: String, renderer: Renderer = .window,
        sourceLocation: SourceLocation = #_sourceLocation
    ) throws {
        let drawn = try #require(
            Pixels(drawing: view, size: size, scale: scale, renderer: renderer), "\(name) was not drawn",
            sourceLocation: sourceLocation)
        try #require(drawn.isOpaque, "\(name) was not fully drawn", sourceLocation: sourceLocation)
        try #require(!drawn.isFlat, "\(name) is one flat colour", sourceLocation: sourceLocation)
        let url = references.appendingPathComponent("\(name).png")

        guard !isRecording, let reference = Pixels(contentsOf: url) else {
            try drawn.write(to: url)
            if !isRecording {
                Issue.record(
                    "No reference for \(name) on this macOS. Recorded \(url.path): look at it, then run again.",
                    sourceLocation: sourceLocation)
            }
            return
        }

        guard drawn.width == reference.width, drawn.height == reference.height else {
            let actual = try saveFailure(drawn, "\(name)-actual")
            Issue.record(
                "\(name) is \(drawn.width)×\(drawn.height) px, was \(reference.width)×\(reference.height): \(actual)",
                sourceLocation: sourceLocation)
            return
        }
        let difference = drawn.difference(from: reference, tolerance: tolerance)
        guard difference.count > 0 else { return }
        let actual = try saveFailure(drawn, "\(name)-actual")
        let map = try saveFailure(difference.map, "\(name)-difference")
        Issue.record(
            """
            \(name) changed: \(difference.count) of \(drawn.width * drawn.height) px differ, by up to \
            \(difference.largest). Was \(url.path), now \(actual), differences \(map)
            """, sourceLocation: sourceLocation)
    }

    private static func saveFailure(_ pixels: Pixels, _ name: String) throws -> String {
        let url = failures.appendingPathComponent("\(name).png")
        try pixels.write(to: url)
        return url.path
    }
}

/// An image as 8-bit RGBA rows in sRGB, whatever it came from, so two can be compared.
@MainActor
private struct Pixels {
    let width: Int
    let height: Int
    private var bytes: [UInt8]

    private static let space = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let layout = CGImageAlphaInfo.premultipliedLast.rawValue

    private init(width: Int, height: Int, bytes: [UInt8]) {
        self.width = width
        self.height = height
        self.bytes = bytes
    }

    private init?(_ image: CGImage) {
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard
                let context = CGContext(
                    data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                    bytesPerRow: image.width * 4, space: Self.space, bitmapInfo: Self.layout)
            else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return true
        }
        guard drawn else { return nil }
        self.init(width: image.width, height: image.height, bytes: bytes)
    }

    init?(contentsOf url: URL) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
            let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { return nil }
        self.init(image)
    }

    /// At a fixed scale, whatever the display's. All at once: nothing else on the main actor runs
    /// in between, so no other test can change a setting.
    init?(drawing view: some View, size: CGSize, scale: Int, renderer: ViewSnapshot.Renderer) {
        let view = view.frame(width: size.width, height: size.height).transaction { $0.disablesAnimations = true }
        guard renderer == .window else {
            let renderer = ImageRenderer(content: view)
            renderer.scale = CGFloat(scale)
            guard let image = renderer.cgImage else { return nil }
            self.init(image)
            return
        }
        let host = NSHostingView(rootView: view)
        host.frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.colorSpace = .sRGB
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        guard
            let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(size.width) * scale, pixelsHigh: Int(size.height) * scale,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)?.retagging(with: .sRGB)
        else { return nil }
        rep.size = size
        host.cacheDisplay(in: host.bounds, to: rep)
        window.contentView = nil
        guard let image = rep.cgImage else { return nil }
        self.init(image)
    }

    var isOpaque: Bool { stride(from: 3, to: bytes.count, by: 4).allSatisfy { bytes[$0] == 255 } }

    var isFlat: Bool {
        stride(from: 4, to: bytes.count, by: 4).allSatisfy { bytes[$0..<$0 + 4].elementsEqual(bytes[0..<4]) }
    }

    struct Difference {
        var count = 0
        var largest = 0
        /// White where the two differ, black elsewhere.
        var map: Pixels
    }

    func difference(from other: Pixels, tolerance: Int) -> Difference {
        var result = Difference(map: Pixels(width: width, height: height, bytes: bytes))
        for start in stride(from: 0, to: bytes.count, by: 4) {
            let delta = (start..<start + 4).map { abs(Int(bytes[$0]) - Int(other.bytes[$0])) }.max() ?? 0
            let differs = delta > tolerance
            if differs { result.count += 1 }
            result.largest = max(result.largest, delta)
            for channel in 0..<3 { result.map.bytes[start + channel] = differs ? 255 : 0 }
            result.map.bytes[start + 3] = 255
        }
        return result
    }

    func write(to url: URL) throws {
        var copy = bytes
        let image = copy.withUnsafeMutableBytes { buffer in
            CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: Self.space, bitmapInfo: Self.layout)?.makeImage()
        }
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)
        guard let image, let destination else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
    }
}
