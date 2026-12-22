#if os(macOS)
import AppKit
import CoreGraphics
import Foundation
import ImageIO
import RunoBrowser

#if !RUNO_WEBKIT_APP_HOST
@main
#endif
struct BrowserInteraction {
    enum Failure: Error { case missingDirectory, unavailableControl, missingChange, missingPixels }

    #if !RUNO_WEBKIT_APP_HOST
    @MainActor
    static func main() async {
        do {
            guard CommandLine.arguments.count == 2 else { throw Failure.missingDirectory }
            let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
            _ = NSApplication.shared
            try await run(root)
        } catch {
            FileHandle.standardError.write(Data("BrowserInteraction: \(error)\n".utf8))
            exit(1)
        }
    }
    #endif

    @MainActor
    static func run(
        _ root: URL,
        beforeInteraction: (@MainActor (BrowserSession) async throws -> Void)? = nil
    ) async throws {
        let browser = BrowserSession(policy: .localOnly())
        do {
            try await beforeInteraction?(browser)
            try await interact(browser, root)
        } catch {
            do { try browser.close() } catch let cleanup {
                FileHandle.standardError.write(Data("BrowserInteraction cleanup: \(cleanup)\n".utf8))
            }
            throw error
        }
        try browser.close()
    }

    @MainActor
    private static func interact(_ browser: BrowserSession, _ root: URL) async throws {
        let value = "Runo-" + UUID().uuidString
        let page = """
        <!doctype html><meta charset="utf-8"><title>Runo</title>
        <style>body{font:24px system-ui;padding:44px}input,button{font:inherit}</style>
        <body data-saves="0">
        <input aria-label="Note"><button onclick="document.querySelector('p').textContent=document.querySelector('input').value;document.body.dataset.saves=Number(document.body.dataset.saves)+1">Save</button>
        <p>Empty</p>
        """
        try page.write(to: root.appendingPathComponent("input.html"), atomically: true, encoding: .utf8)
        _ = try await browser.loadHTML(page)
        let initial = try await browser.observe()
        guard initial.visibleText.contains("Empty"),
              let input = initial.elements.first(where: { $0.isEditable }) else { throw Failure.unavailableControl }
        let before = try await browser.snapshot()
        try before.data.write(to: root.appendingPathComponent("before.png"))
        let typed = try await browser.type(text: value, into: input.id, expectedPageRevision: initial.pageRevision)
        let typedValue = try await browser.evaluateJavaScript("return document.querySelector('input').value;")
        let priorSaves = try await browser.evaluateJavaScript("return Number(document.body.dataset.saves);")
        guard typedValue == .string(value), priorSaves == .integer(0),
              let button = typed.elements.first(where: { $0.label == "Save" }) else { throw Failure.unavailableControl }
        let saved = try await browser.click(elementID: button.id, expectedPageRevision: typed.pageRevision)
        let saves = try await browser.evaluateJavaScript("return Number(document.body.dataset.saves);")
        let export = try await browser.exportRenderedHTML(expectedPageRevision: saved.pageRevision)
        try export.html.write(to: root.appendingPathComponent("output.html"), atomically: true, encoding: .utf8)
        guard saves == .integer(1), saved.visibleText.contains(value),
              export.html.contains("<p>\(value)</p>") else { throw Failure.missingChange }
        let after = try await browser.snapshot()
        try after.data.write(to: root.appendingPathComponent("after.png"))
        let (changed, total) = try changedPixels(before.data, after.data)
        guard changed > 0 else { throw Failure.missingPixels }
        print("PIXELS_CHANGED \(changed)/\(total)")
        print(value)
    }

    private static func changedPixels(_ before: Data, _ after: Data) throws -> (Int, Int) {
        func image(_ data: Data) throws -> CGImage {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                throw Failure.missingPixels
            }
            return image
        }

        let a = try image(before)
        let b = try image(after)
        let width = a.width
        let height = a.height
        guard (1...4_096).contains(width), (1...4_096).contains(height),
              b.width == width, b.height == height else { throw Failure.missingPixels }

        func decode(_ image: CGImage) throws -> [UInt8] {
            var pixels = [UInt8](repeating: 0, count: width * height * 4)
            let decoded = pixels.withUnsafeMutableBytes { buffer -> Bool in
                guard let context = CGContext(
                    data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                    bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
                ) else { return false }
                context.draw(image, in: CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
                return true
            }
            guard decoded else { throw Failure.missingPixels }
            return pixels
        }

        let beforePixels = try decode(a)
        let afterPixels = try decode(b)
        let changed = stride(from: 0, to: beforePixels.count, by: 4).reduce(into: 0) { count, offset in
            if beforePixels[offset] != afterPixels[offset] || beforePixels[offset + 1] != afterPixels[offset + 1]
                || beforePixels[offset + 2] != afterPixels[offset + 2] || beforePixels[offset + 3] != afterPixels[offset + 3] {
                count += 1
            }
        }
        return (changed, width * height)
    }
}
#else
@main struct BrowserInteraction {
    static func main() { fatalError("BrowserInteraction requires a macOS host.") }
}
#endif
