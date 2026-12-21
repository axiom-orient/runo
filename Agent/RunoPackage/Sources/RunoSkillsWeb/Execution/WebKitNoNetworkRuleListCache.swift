import Foundation

#if canImport(WebKit)
import WebKit
import RunoWebKitRules

@MainActor
enum WebKitNoNetworkRuleListCache {
    private static var cachedRuleList: WKContentRuleList?

    static func ruleList() async throws -> WKContentRuleList {
        if let cachedRuleList {
            return cachedRuleList
        }
        let ruleList = try await compileRuleList()
        cachedRuleList = ruleList
        return ruleList
    }

    private static func compileRuleList() async throws -> WKContentRuleList {
        try await WebKitRuleCompiler.compile(
            identifier: WebKitSkillScriptContract.noNetworkRuleIdentifier, json: noNetworkRulesJSON
        )
    }

    private static let noNetworkRulesJSON = """
    [
      {
        "trigger": {
          "url-filter": "https?://.*",
          "resource-type": [
            "document", "image", "style-sheet", "script", "font", "raw",
            "svg-document", "media", "popup"
          ]
        },
        "action": { "type": "block" }
      },
      {
        "trigger": {
          "url-filter": "wss?://.*",
          "resource-type": ["raw"]
        },
        "action": { "type": "block" }
      },
      {
        "trigger": {
          "url-filter": "ftp://.*",
          "resource-type": [
            "document", "image", "style-sheet", "script", "font", "raw",
            "svg-document", "media", "popup"
          ]
        },
        "action": { "type": "block" }
      }
    ]
    """
}
#endif
