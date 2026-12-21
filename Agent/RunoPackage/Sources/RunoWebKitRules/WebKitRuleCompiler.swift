#if canImport(WebKit)
import Foundation
import WebKit

@MainActor
package enum WebKitRuleCompiler {
    private enum RuleError: Error { case missingRuleList }

    package static func compile(identifier: String, json: String) async throws -> WKContentRuleList {
        // Compile in a private, disposable store. The host's default WebKit
        // data directory may be read-only. Never run without the blocking rule.
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: directory, withIntermediateDirectories: false,
                                  attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: directory) }
        guard let store = WKContentRuleListStore(url: directory),
              let rules = try await store.compileContentRuleList(
                forIdentifier: identifier,
                encodedContentRuleList: json
              ) else {
            throw RuleError.missingRuleList
        }
        return rules
    }
}
#endif
