#if canImport(WebKit)
import CoreGraphics
import Foundation
import Testing
import WebKit
#if canImport(UIKit)
import UIKit
private typealias SnapshotFixtureImage = UIImage
#elseif canImport(AppKit)
import AppKit
private typealias SnapshotFixtureImage = NSImage
#endif
@testable import RunoBrowser

/// No view or WebKit process: exercise the document-label boundary with two pages.
@MainActor
@Test(arguments: ["stable", "nextDocument", "originChanged"])
func snapshotLabelsBytesOnlyWhenTheDocumentStaysCurrent(scenario: String) async throws {
    let runner = BrowserSnapshotRunner()
    let changePage = scenario == "nextDocument"
    var page = "A", origin = "https://a.example", events: [String] = []
    let pixels = Data([0x12, 0x34])
    do {
        let captured = try await runner.captureDocumentPNG(generation: runner.generation) {
            events.append("read:" + page)
            return BrowserSnapshotDocument(pageRevision: page, origin: origin)
        } capture: {
            events.append("capture:A")
            if changePage { page = "B" }
            if scenario != "stable" { origin = "https://b.example" }
            return pixels
        } seal: { (data: $0, document: $1) }
        #expect(!changePage)
        #expect(captured.data == pixels && captured.document.pageRevision == "A")
        #expect(captured.document.origin == (scenario == "stable" ? "https://a.example" : nil))
    } catch {
        #expect(changePage)
        #expect((error as? BrowserError) == .stalePage(expected: "A", actual: "B"))
    }
    #expect(events == ["read:A", "capture:A", changePage ? "read:B" : "read:A"])
}

/// The host reports navigation, stop and closing through the same invalidation, even
/// in intervals with no pending WebKit completion. This test does not drive a web view.
@MainActor
@Test(arguments: ["beforeStart", "firstRead", "awayAndBack", "lastRead", "taskCancelAtLastRead"])
func snapshotInvalidationNeverPublishesLateBytes(at point: String) async throws {
    let task = Task { @MainActor in
        let runner = BrowserSnapshotRunner()
        let generation = runner.generation
        var reads = 0, nativeCaptures = 0, publications = 0
        if point == "beforeStart" { runner.cancel() }
        do {
            _ = try await runner.captureDocumentPNG(generation: generation) {
                reads += 1
                if (reads == 1 && point == "firstRead") || (reads == 2 && point == "lastRead") {
                    runner.cancel()
                }
                if reads == 2 && point == "taskCancelAtLastRead" {
                    withUnsafeCurrentTask { $0?.cancel() }
                }
                return .init(pageRevision: "A", origin: "https://a.example")
            } capture: {
                nativeCaptures += 1
                if point == "awayAndBack" { runner.cancel(); runner.cancel() }
                return Data([0x42])
            } seal: { _, _ in publications += 1 }
            Issue.record("Interrupted capture was published")
        } catch {
            #expect(error is CancellationError)
        }
        #expect(publications == 0)
        #expect(nativeCaptures == (["beforeStart", "firstRead"].contains(point) ? 0 : 1))
        #expect(reads == (point == "beforeStart" ? 0 : ["firstRead", "awayAndBack"].contains(point) ? 1 : 2))
    }
    await task.value
}

/// Controlled callback ordering only; real native pixels are checked separately.
@MainActor
private final class DeferredSnapshotWebView: WKWebView {
    private(set) var completions: [@MainActor @Sendable (SnapshotFixtureImage?, (any Error)?) -> Void] = []

    override func takeSnapshot(
        with snapshotConfiguration: WKSnapshotConfiguration?,
        completionHandler: @escaping @MainActor @Sendable (SnapshotFixtureImage?, (any Error)?) -> Void
    ) {
        completions.append(completionHandler)
    }
}

@MainActor
@Test(.timeLimit(.minutes(1)))
func preCancelledSnapshotDoesNotSubmitWork() async throws {
    let view = DeferredSnapshotWebView(frame: .zero)
    let runner = BrowserSnapshotRunner()
    let task = Task { @MainActor in
        withUnsafeCurrentTask { $0?.cancel() }
        return try await runner.capturePNG(in: view, maximumBytes: 4096, timeout: .seconds(10))
    }
    await #expect(throws: CancellationError.self) { try await task.value }
    #expect(view.completions.isEmpty)
}

@MainActor
@Test(.timeLimit(.minutes(1)))
func cancelledSnapshotCallbackCannotCompleteTheNextCapture() async throws {
    let view = DeferredSnapshotWebView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
    let runner = BrowserSnapshotRunner()
    let first = Task { @MainActor in
        try await runner.capturePNG(in: view, maximumBytes: 4096, timeout: .seconds(10))
    }
    while view.completions.isEmpty { await Task.yield() }
    first.cancel()
    await #expect(throws: CancellationError.self) { try await first.value }

    let second = Task { @MainActor in
        try await runner.capturePNG(in: view, maximumBytes: 4096, timeout: .seconds(10))
    }
    while view.completions.count < 2 { await Task.yield() }
    let oldImage = try snapshotFixtureImage(red: 255, green: 0)
    let currentImage = try snapshotFixtureImage(red: 0, green: 255)
    view.completions[0](oldImage, nil)
    view.completions[1](currentImage, nil)
    let data = try await second.value
    #if canImport(UIKit)
    let image = try #require(UIImage(data: data)?.cgImage)
    #elseif canImport(AppKit)
    let image = try #require(NSBitmapImageRep(data: data)?.cgImage)
    #endif
    var pixel = [UInt8](repeating: 0, count: 4)
    try pixel.withUnsafeMutableBytes { buffer in
        let context = try #require(CGContext(
            data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
            bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    }
    #expect(pixel[0] < 12)
    #expect(pixel[1] > 243)
}

@MainActor
private func snapshotFixtureImage(red: UInt8, green: UInt8) throws -> SnapshotFixtureImage {
    var pixel: [UInt8] = [red, green, 0, 255]
    let image = try pixel.withUnsafeMutableBytes { buffer in
        let context = try #require(CGContext(
            data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
            bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        return try #require(context.makeImage())
    }
    #if canImport(UIKit)
    return UIImage(cgImage: image)
    #else
    return NSImage(cgImage: image, size: CGSize(width: 1, height: 1))
    #endif
}
#endif
