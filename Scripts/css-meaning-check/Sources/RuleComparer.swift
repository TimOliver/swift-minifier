import Foundation
import WebKit

/// Where two stylesheets' rule lists first differ.
struct RuleDifference {
    /// The index into the rule lists (`cssRules`).
    let index: Int
    /// The rule at `index` on each side, or nil if that side has no such rule.
    let left: String?
    let right: String?
}

enum WebKitError: Error, CustomStringConvertible {
    case loadTimedOut
    case loadFailed(String)
    case contentProcessTerminated
    case unexpectedResult(String)
    case scriptTimedOut

    var description: String {
        switch self {
        case .scriptTimedOut: "the rules script did not finish within 60 seconds"
        case .loadTimedOut: "the blank page did not finish loading within 30 seconds"
        case .loadFailed(let reason): "the blank page failed to load: \(reason)"
        case .contentProcessTerminated: "the web content process terminated"
        case .unexpectedResult(let result): "the rules script returned \(result)"
        }
    }
}

/// Compares stylesheets by the rules WebKit parses from them. One shared
/// `WKWebView` holds a blank page; each stylesheet goes into a `<style>`
/// element there, its `cssRules` are read as `cssText`, and the element is
/// removed again.
@MainActor
final class RuleComparer: NSObject, WKNavigationDelegate {
    private let webView: WKWebView
    private var loaded: CheckedContinuation<Void, Error>?

    private init(webView: WKWebView) {
        self.webView = webView
    }

    static func make() async throws -> RuleComparer {
        let configuration = WKWebViewConfiguration()
        // Nothing is stored: no cookies, caches or local storage on disk.
        configuration.websiteDataStore = .nonPersistent()
        // No network requests. Stylesheets hold `@import`, `url()` and
        // `@font-face`; every load they could start is blocked.
        configuration.userContentController.add(try await blockEverything())

        let comparer = RuleComparer(webView: WKWebView(frame: .zero, configuration: configuration))
        comparer.webView.navigationDelegate = comparer
        try await comparer.loadBlankPage()
        return comparer
    }

    /// A content rule list that blocks every load. It's compiled into a store
    /// under this package's `.build` folder, so nothing is written elsewhere.
    private static func blockEverything() async throws -> WKContentRuleList {
        let folder = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".build/content-rule-lists", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard let store = WKContentRuleListStore(url: folder) else {
            throw WebKitError.loadFailed("could not open a content rule list store at \(folder.path)")
        }
        let rules = #"[{"trigger": {"url-filter": ".*"}, "action": {"type": "block"}}]"#
        guard let list = try await store.compileContentRuleList(
            forIdentifier: "block-everything", encodedContentRuleList: rules) else {
            throw WebKitError.loadFailed("the content rule list did not compile")
        }
        return list
    }

    private func loadBlankPage() async throws {
        // A doctype, so the page (and its CSS parsing) is in standards mode.
        let html = "<!DOCTYPE html><html><head></head><body></body></html>"
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            loaded = continuation
            webView.loadHTMLString(html, baseURL: nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in
                MainActor.assumeIsolated { self?.finishLoading(.failure(WebKitError.loadTimedOut)) }
            }
        }
    }

    private func finishLoading(_ result: Result<Void, Error>) {
        guard let continuation = loaded else { return }
        loaded = nil
        continuation.resume(with: result)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        finishLoading(.success(()))
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finishLoading(.failure(WebKitError.loadFailed("\(error)")))
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
                 withError error: Error) {
        finishLoading(.failure(WebKitError.loadFailed("\(error)")))
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        finishLoading(.failure(WebKitError.contentProcessTerminated))
        terminated = true
    }

    private var terminated = false

    /// The rules WebKit parses from `css`, each as its `cssText`. The CSS goes
    /// in as an argument, never spliced into the script's text.
    func rules(of css: String) async throws -> [String] {
        if terminated { throw WebKitError.contentProcessTerminated }
        // A browser loading the file drops a leading byte order mark when it
        // decodes it (CSS Syntax 3 §3.2, "decode"), but a <style> element's text
        // keeps it, where it would read as part of the first selector.
        let css = css.hasPrefix("\u{FEFF}") ? String(css.dropFirst()) : css
        let script = """
            const style = document.createElement("style");
            style.textContent = css;
            document.head.appendChild(style);
            try {
                return Array.from(style.sheet.cssRules, rule => rule.cssText);
            } finally {
                style.remove();
            }
            """
        // With a timeout, so a hung content process stops the run (exit 2)
        // instead of hanging it.
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<[String], Error>) in
            var resumed = false
            webView.callAsyncJavaScript(
                script, arguments: ["css": css], in: nil, in: .defaultClient
            ) { result in
                if resumed { return }
                resumed = true
                switch result {
                case .success(let value):
                    if let rules = value as? [String] {
                        continuation.resume(returning: rules)
                    } else {
                        continuation.resume(throwing: WebKitError.unexpectedResult(String(describing: value)))
                    }
                case .failure(let error):
                    continuation.resume(throwing: error)
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 60) {
                MainActor.assumeIsolated {
                    if resumed { return }
                    resumed = true
                    continuation.resume(throwing: WebKitError.scriptTimedOut)
                }
            }
        }
    }

    /// The first index where the two rule lists differ once normalized
    /// (`normalizedRule`), or nil if they match.
    static func firstDifference(_ left: [String], _ right: [String]) -> RuleDifference? {
        for index in 0..<max(left.count, right.count) {
            let l = index < left.count ? left[index] : nil
            let r = index < right.count ? right[index] : nil
            if l.map(normalizedRule) != r.map(normalizedRule) {
                return RuleDifference(index: index, left: l, right: r)
            }
        }
        return nil
    }

    func firstDifference(_ left: String, _ right: String) async throws -> RuleDifference? {
        RuleComparer.firstDifference(try await rules(of: left), try await rules(of: right))
    }
}
