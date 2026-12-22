import AppKit
import Darwin
import Foundation
import WebKit

#if RUNO_WEBKIT_SDK_HOST
import RunoBrowser
#endif

private struct StockReceipt: Codable {
    struct Basis: Codable, Equatable {
        let workDirectory: String
        let bootSession: UUID
        let directoryDevice: Int64
        let directoryInode: UInt64
        let user: UInt32
        let operatingSystem: String
        let webKitBuild: String
        let html: String
        let expression: String
        let expected: Int
    }

    static let schemaVersion = 1
    static let fileName = "stock.json"
    static let maximumBytes = 4_096
    static let maximumAge: UInt64 = 15 * 60 * 1_000_000_000
    let version: Int
    let runID: UUID
    let basis: Basis
    let verifiedAtNanoseconds: UInt64
}

@main
@MainActor
final class WebKitQualificationHost: NSObject, NSApplicationDelegate {
    private enum Failure: Error, CustomStringConvertible {
        case privateDirectoryRequired, emptyDirectoryRequired, unknownBootSession, unknownWebKitBuild
        case stockRequired, stockWriteFailed, sdkAlreadyAttempted, sdkSmokeMismatch

        var description: String {
            switch self {
            case .privateDirectoryRequired: "Expected one existing absolute work directory (owned by this user, mode 0700)."
            case .emptyDirectoryRequired: "The stock arm must start in a new empty work directory."
            case .unknownBootSession: "Could not read a valid local boot-session ID. No browser check was started."
            case .unknownWebKitBuild: "Could not identify the installed WebKit build."
            case .stockRequired: "Run Stock first in the same work directory on this host. Its matching receipt is required within 15 minutes."
            case .stockWriteFailed: "Could not exclusively publish the private stock receipt."
            case .sdkAlreadyAttempted: "Could not exclusively create sdk/. Do not reuse an attempted work directory."
            case .sdkSmokeMismatch: "The SDK did not observe the exact local main-frame fixture and 2+2 result."
            }
        }
    }

    #if !RUNO_WEBKIT_SDK_HOST
    private var stock: StockWebKitControl?
    #endif

    static func main() {
        let application = NSApplication.shared
        let host = WebKitQualificationHost()
        application.delegate = host
        write("APPKIT_RUN_START")
        withExtendedLifetime(host) { application.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Self.write("APPKIT_DID_FINISH_LAUNCHING")
        do {
            let (root, directory, basis) = try Self.work()
            #if RUNO_WEBKIT_SDK_HOST
            let receipt = try Self.readStockReceipt(in: directory, matching: basis)
            let output = root.appendingPathComponent("sdk", isDirectory: true)
            guard mkdirat(directory.fileDescriptor, "sdk", mode_t(0o700)) == 0 else {
                throw Failure.sdkAlreadyAttempted
            }
            Self.write("SDK_ADMITTED \(receipt.runID)")
            Task { @MainActor in
                do {
                    try await BrowserInteraction.run(output) { browser in
                        let page = try await browser.loadHTML(WebKitSmokeFixture.html)
                        Self.write("SDK_PROJECTED_TITLE \(WebKitSmokeFixture.projectedTitle(page.title))")
                        let answer = try await browser.evaluateJavaScript("return \(WebKitSmokeFixture.expression);")
                        guard let values = answer.arrayValue, values.count == 5,
                              WebKitSmokeFixture.matches(
                                  mainFrame: values[0].boolValue, url: values[1].stringValue, title: values[2].stringValue,
                                  marker: values[3].stringValue, result: values[4].intValue
                              ) else {
                            throw Failure.sdkSmokeMismatch
                        }
                        Self.write("SDK_SMOKE_PASS \(receipt.runID)")
                    }
                    Self.write("SDK_INTERACTION_PASS \(receipt.runID)")
                    exit(0)
                } catch {
                    Self.fail("SDK_FAILED \(error)")
                }
            }
            #else
            guard try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty else {
                throw Failure.emptyDirectoryRequired
            }
            let probe = StockWebKitControl { result in
                switch result {
                case .success:
                    do {
                        let captured = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)
                        guard captured != 0 else { throw Failure.stockWriteFailed }
                        let receipt = StockReceipt(version: StockReceipt.schemaVersion, runID: UUID(),
                                                   basis: basis, verifiedAtNanoseconds: captured)
                        try Self.publishStockReceipt(receipt, in: directory)
                        Self.write("STOCK_PASS \(receipt.runID)")
                        exit(0)
                    } catch {
                        Self.fail("STOCK_RECEIPT_FAILED \(error)")
                    }
                case let .failure(error):
                    Self.fail("STOCK_FAILED \(error.marker)", code: error.code)
                }
            }
            stock = probe
            Self.write("STOCK_LOAD_START")
            probe.start()
            Task { @MainActor [weak probe] in
                try? await Task.sleep(for: .seconds(12))
                probe?.expire()
            }
            #endif
        } catch {
            Self.fail("PREFLIGHT_FAILED \(error)")
        }
    }

    private nonisolated static func workDirectoryArgument(_ arguments: [String]) -> String? {
        switch arguments.count {
        case 2:
            break
        case 4 where arguments[2] == "-ApplePersistenceIgnoreState" && arguments[3] == "YES":
            // The Xcode Run action appends this pair when state restoration is disabled.
            break
        default:
            return nil
        }
        let path = arguments[1]
        return path.hasPrefix("/") && !path.utf8.contains(0) ? path : nil
    }

    private static func work() throws -> (URL, FileHandle, StockReceipt.Basis) {
        guard let path = workDirectoryArgument(CommandLine.arguments) else {
            throw Failure.privateDirectoryRequired
        }
        let root = URL(fileURLWithPath: path, isDirectory: true).resolvingSymlinksInPath()
        let descriptor = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw Failure.privateDirectoryRequired }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var directory = stat()
        guard fstat(descriptor, &directory) == 0, (directory.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR),
              directory.st_uid == getuid(), (directory.st_mode & mode_t(0o777)) == mode_t(0o700) else {
            throw Failure.privateDirectoryRequired
        }
        guard let webKitBuild = Bundle(for: WKWebView.self)
            .object(forInfoDictionaryKey: "CFBundleVersion") as? String, !webKitBuild.isEmpty else {
            throw Failure.unknownWebKitBuild
        }
        return (root, handle, StockReceipt.Basis(
            workDirectory: root.path, bootSession: try bootSessionID(),
            directoryDevice: Int64(directory.st_dev), directoryInode: UInt64(directory.st_ino),
            user: directory.st_uid, operatingSystem: ProcessInfo.processInfo.operatingSystemVersionString,
            webKitBuild: webKitBuild, html: WebKitSmokeFixture.html,
            expression: WebKitSmokeFixture.expression, expected: WebKitSmokeFixture.expected
        ))
    }

    private static func bootSessionID() throws -> UUID {
        let key = "kern.bootsessionuuid"
        // XNU exposes a 36-character UUID plus NUL through the read-only sysctl.
        var bytes = [UInt8](repeating: 0, count: 37)
        var length = bytes.count
        let status = bytes.withUnsafeMutableBytes {
            sysctlbyname(key, $0.baseAddress, &length, nil, 0)
        }
        guard status == 0, length == bytes.count, bytes.last == 0,
              let id = UUID(uuidString: String(decoding: bytes.dropLast(), as: UTF8.self)),
              id.uuidString != "00000000-0000-0000-0000-000000000000" else {
            throw Failure.unknownBootSession
        }
        return id
    }

    #if RUNO_WEBKIT_SDK_HOST
    private static func readStockReceipt(in directory: FileHandle, matching basis: StockReceipt.Basis) throws -> StockReceipt {
        let descriptor = openat(directory.fileDescriptor, StockReceipt.fileName,
                                O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw Failure.stockRequired }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var file = stat()
        guard fstat(descriptor, &file) == 0,
              (file.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG), file.st_nlink == 1,
              file.st_uid == basis.user, (file.st_mode & mode_t(0o777)) == mode_t(0o600),
              file.st_size > 0, file.st_size <= StockReceipt.maximumBytes,
              let data = try? handle.read(upToCount: StockReceipt.maximumBytes + 1),
              data.count == Int(file.st_size),
              let receipt = try? JSONDecoder().decode(StockReceipt.self, from: data),
              receipt.version == StockReceipt.schemaVersion, receipt.basis == basis else {
            throw Failure.stockRequired
        }
        let now = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)
        guard receipt.verifiedAtNanoseconds > 0, receipt.verifiedAtNanoseconds <= now,
              now - receipt.verifiedAtNanoseconds <= StockReceipt.maximumAge else {
            throw Failure.stockRequired
        }
        return receipt
    }
    #else
    private static func publishStockReceipt(_ receipt: StockReceipt, in directory: FileHandle) throws {
        let data = try JSONEncoder().encode(receipt)
        guard data.count <= StockReceipt.maximumBytes else { throw Failure.stockWriteFailed }
        let stagingName = ".stock-\(receipt.runID.uuidString).tmp"
        let directoryFD = directory.fileDescriptor
        let descriptor = openat(directoryFD, stagingName,
                                O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
        guard descriptor >= 0 else { throw Failure.stockWriteFailed }
        defer { _ = unlinkat(directoryFD, stagingName, 0) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        try handle.write(contentsOf: data)
        try handle.synchronize()
        try handle.close()
        guard renameatx_np(directoryFD, stagingName, directoryFD, StockReceipt.fileName, UInt32(RENAME_EXCL)) == 0 else {
            throw Failure.stockWriteFailed
        }
    }
    #endif

    private static func write(_ line: String) {
        FileHandle.standardOutput.write(Data("\(line)\n".utf8))
    }

    private static func fail(_ line: String, code: Int32 = 1) -> Never {
        FileHandle.standardError.write(Data("\(line)\n".utf8))
        exit(code)
    }
}
