import Foundation
import SwiftUI

public struct AgentUIStrings {
    public let locale: Locale

    public init(locale: Locale = .current) { self.locale = locale }

    public func callAsFunction(_ key: String, _ arguments: any CVarArg...) -> String {
        let language = Bundle.preferredLocalizations(from: Bundle.module.localizations,
            forPreferences: [locale.identifier, "en"]).first ?? "en"
        let bundle = Bundle.module.url(forResource: language, withExtension: "lproj")
            .flatMap(Bundle.init(url:)) ?? Bundle.module
        let format = bundle.localizedString(forKey: key, value: key, table: nil)
        return arguments.isEmpty ? format : String(format: format, locale: locale, arguments: arguments)
    }
}

@propertyWrapper public struct AgentUILocalized: DynamicProperty {
    @Environment(\.locale) private var locale
    public init() { }
    public var wrappedValue: AgentUIStrings { AgentUIStrings(locale: locale) }
}
