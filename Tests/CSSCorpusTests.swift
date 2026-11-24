import Foundation
import Testing
@testable import Minifier

/// The minifier over real stylesheets, checked at token level. This covers
/// what the browser check (Scripts/css-meaning-check) can't: constructs WebKit
/// doesn't parse, such as `-moz-` and `-ms-` properties and selectors, are
/// dropped on both sides there and never compared.
///
/// Off unless `CSS_CORPUS` names one or more folders, separated by `:`:
///
///     CSS_CORPUS=~/Developer swift test --filter CSSCorpusTests
struct CSSCorpusTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CSS_CORPUS"] != nil,
                   "set CSS_CORPUS to folders of stylesheets, separated by :"))
    func corpusKeepsTokens() {
        let folders = (ProcessInfo.processInfo.environment["CSS_CORPUS"] ?? "")
            .split(separator: ":").map(String.init)
        var checked = 0
        var notUTF8 = 0
        var bytesIn = 0
        var bytesOut = 0
        for path in stylesheets(in: folders) {
            guard let data = FileManager.default.contents(atPath: path) else {
                Issue.record("\(path): unreadable")
                continue
            }
            let input = [UInt8](data)
            let text = String(decoding: input, as: UTF8.self)
            guard Array(text.utf8) == input else {
                notUTF8 += 1
                continue
            }
            checked += 1
            let inputTokens = meaningTokens(text)
            for keep in [false, true] {
                let mode = "keepBangComments \(keep ? "on" : "off")"
                let output = CSSMinifier.minify(text, keepBangComments: keep)
                if !keep {
                    bytesIn += input.count
                    bytesOut += output.utf8.count
                }
                let outputTokens = meaningTokens(output)
                if outputTokens != inputTokens {
                    let first = zip(inputTokens, outputTokens).prefix { $0 == $1 }.count
                    Issue.record("""
                        \(path) (\(mode)): the output's tokens differ from the input's, \
                        from significant token \(first) (input has \(inputTokens.count), \
                        output \(outputTokens.count))
                        """)
                }
                if CSSMinifier.minify(output, keepBangComments: keep) != output {
                    Issue.record("\(path) (\(mode)): minifying the output again changes it")
                }
                if output.utf8.count > input.count {
                    Issue.record("\(path) (\(mode)): the output is longer than the input")
                }
            }
        }
        #expect(checked > 0, "no stylesheet found under CSS_CORPUS")
        print("CSSCorpusTests: \(checked) files checked, \(notUTF8) not valid UTF-8, "
              + "\(bytesIn) bytes in, \(bytesOut) out (keepBangComments off)")
    }
}

/// Every `*.css` file under the folders, sorted, skipping folders named
/// `.build`, `build` and `DerivedData`. Symbolic links aren't followed.
private func stylesheets(in folders: [String]) -> [String] {
    let skippedFolders: Set<String> = [".build", "build", "DerivedData"]
    let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey]
    var found: [String] = []
    for folder in folders {
        let root = URL(fileURLWithPath: (folder as NSString).expandingTildeInPath)
        guard FileManager.default.fileExists(atPath: root.path),
              let walker = FileManager.default.enumerator(
                  at: root, includingPropertiesForKeys: keys, options: [],
                  errorHandler: { url, error in
                      Issue.record("\(url.path): unreadable (\(error.localizedDescription))")
                      return true
                  })
        else {
            Issue.record("\(folder): no such folder")
            continue
        }
        for case let url as URL in walker {
            let values = try? url.resourceValues(forKeys: Set(keys))
            if values?.isDirectory == true {
                if skippedFolders.contains(url.lastPathComponent) {
                    walker.skipDescendants()
                }
            } else if values?.isRegularFile == true, url.pathExtension == "css" {
                found.append(url.path)
            }
        }
    }
    return found.sorted()
}
