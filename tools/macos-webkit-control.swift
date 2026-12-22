import AppKit
import Foundation

enum WebKitSmokeFixture {
    static let title = "Local"
    static let marker = "runo-webkit-local-fixture"
    static let html = "<!doctype html><title>\(title)</title><main id=\"runo-smoke\">\(marker)</main>"
    static let expression = "[window === window.top, document.URL, document.title, document.getElementById('runo-smoke')?.textContent, 2+2]"
    static let expected = 4

    static func matches(
        mainFrame: Bool?, url: String?, title: String?, marker: String?, result: Int?
    ) -> Bool {
        mainFrame == true && url == "about:blank"
            && title == Self.title && marker == Self.marker && result == expected
    }

    static func projectedTitle(_ value: String?) -> String {
        guard let value, !value.isEmpty else { return "missing" }
        return value == title ? "match" : "different"
    }
}

#if !RUNO_WEBKIT_SDK_HOST
import WebKit

@MainActor
final class StockWebKitControl: NSObject, WKNavigationDelegate {
    enum Failure: Error {
        case contentTerminated
        case navigation(String)
        case script
        case timeout

        var code: Int32 {
            switch self {
            case .contentTerminated: 2
            case .navigation: 3
            case .script: 4
            case .timeout: 5
            }
        }

        var marker: String {
            switch self {
            case .contentTerminated: "WEB_CONTENT_TERMINATED"
            case .navigation(let reason): "NAVIGATION_FAILED \(reason)"
            case .script: "SCRIPT_RESULT_MISMATCH"
            case .timeout: "TIMEOUT"
            }
        }
    }

    private let view: WKWebView
    private var completion: (@MainActor (Result<Void, Failure>) -> Void)?
    private var expectedNavigation: WKNavigation?
    private var scriptStarted = false

    init(completion: @escaping @MainActor (Result<Void, Failure>) -> Void) {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        view = WKWebView(frame: .zero, configuration: config)
        self.completion = completion
        super.init()
        view.navigationDelegate = self
    }

    func start() {
        guard completion != nil, expectedNavigation == nil else { return }
        guard let navigation = view.loadHTMLString(WebKitSmokeFixture.html, baseURL: nil) else {
            finish(.failure(.navigation("not submitted")))
            return
        }
        expectedNavigation = navigation
    }

    func expire() {
        finish(.failure(.timeout))
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        finish(.failure(.contentTerminated))
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        guard let navigation, navigation === expectedNavigation else { return }
        finish(.failure(.navigation(error.localizedDescription)))
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        guard let navigation, navigation === expectedNavigation else { return }
        finish(.failure(.navigation(error.localizedDescription)))
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard completion != nil, !scriptStarted,
              let navigation, navigation === expectedNavigation else { return }
        scriptStarted = true
        print("STOCK_PROJECTED_TITLE \(WebKitSmokeFixture.projectedTitle(webView.title))")
        webView.evaluateJavaScript(WebKitSmokeFixture.expression) { [weak self] result, error in
            guard error == nil, let values = result as? [Any], values.count == 5,
                  WebKitSmokeFixture.matches(
                      mainFrame: values[0] as? Bool, url: values[1] as? String, title: values[2] as? String,
                      marker: values[3] as? String, result: values[4] as? Int
                  ) else {
                self?.finish(.failure(.script))
                return
            }
            self?.finish(.success(()))
        }
    }

    private func finish(_ result: Result<Void, Failure>) {
        guard let callback = completion else { return }
        completion = nil
        expectedNavigation = nil
        view.navigationDelegate = nil
        callback(result)
    }
}
#endif

#if !RUNO_WEBKIT_APP_HOST
@main struct Control {
    @MainActor static func main() {
        _ = NSApplication.shared
        let probe = StockWebKitControl { result in
            switch result {
            case .success:
                print("WEBKIT_OK")
                exit(0)
            case let .failure(error):
                print(error.marker)
                exit(error.code)
            }
        }
        probe.start()
        withExtendedLifetime(probe) { RunLoop.main.run(until: Date().addingTimeInterval(12)) }
        probe.expire()
    }
}
#endif
