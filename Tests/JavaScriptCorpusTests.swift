import Foundation
import Testing
@testable import Minifier

/// The minifier over real scripts, checked at token level with its own lexer.
/// This covers what the acorn check (Scripts/js-meaning-check) can't: files
/// acorn doesn't parse, such as JSX, Flow or templates with placeholders, are
/// never compared there.
///
/// Off unless `JS_CORPUS` names one or more folders, separated by `:`.
/// `JS_CORPUS_MAX_FILES=N` keeps an evenly spaced sample of N files:
///
///     JS_CORPUS=~/Developer swift test --filter JavaScriptCorpusTests
///
/// It also prints the cut-off report DESIGN.md J8 promises: how many files
/// stop early, how many bytes their `rest` tokens hold, and which of the six
/// causes stopped them.
struct JavaScriptCorpusTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["JS_CORPUS"] != nil,
                   "set JS_CORPUS to folders of scripts, separated by :"))
    func corpusKeepsTokens() {
        let environment = ProcessInfo.processInfo.environment
        let folders = (environment["JS_CORPUS"] ?? "").split(separator: ":").map(String.init)
        let maxFiles = environment["JS_CORPUS_MAX_FILES"].flatMap { Int($0) }
        let all = javaScriptFiles(in: folders)
        let files = evenlySpaced(all, count: maxFiles)
        var checked = 0
        var notUTF8 = 0
        var bytesIn = 0
        var bytesOut = 0
        var cutOff = CutOffReport()
        for path in files {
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
            bytesIn += input.count
            cutOff.add(input)
            let inputTokens = javaScriptMeaningTokens(text)
            for keep in [false, true] {
                let mode = "keepBangComments \(keep ? "on" : "off")"
                let output = JavaScriptMinifier.minify(text, keepBangComments: keep)
                if !keep {
                    bytesOut += output.utf8.count
                }
                let outputTokens = javaScriptMeaningTokens(output)
                if outputTokens != inputTokens {
                    let first = zip(inputTokens, outputTokens).prefix { $0 == $1 }.count
                    Issue.record("""
                        \(path) (\(mode)): the output's tokens differ from the input's, \
                        from significant token \(first) (input has \(inputTokens.count), \
                        output \(outputTokens.count))
                        """)
                } else if let problem = javaScriptLineBreakProblem(input: text, output: output) {
                    Issue.record("\(path) (\(mode)): \(problem)")
                }
                if let problem = javaScriptCommentProblem(input: text, output: output, keepBangComments: keep) {
                    Issue.record("\(path) (\(mode)): \(problem)")
                }
                if JavaScriptMinifier.minify(output, keepBangComments: keep) != output {
                    Issue.record("\(path) (\(mode)): minifying the output again changes it")
                }
                if output.utf8.count > input.count {
                    Issue.record("\(path) (\(mode)): the output is longer than the input")
                }
            }
        }
        #expect(checked > 0, "no script found under JS_CORPUS")
        print("JavaScriptCorpusTests: \(all.count) files found, \(files.count) sampled, "
              + "\(checked) checked, \(notUTF8) not valid UTF-8, "
              + "\(bytesIn) bytes in, \(bytesOut) out (keepBangComments off)")
        for line in cutOff.lines(filesChecked: checked, bytesIn: bytesIn) {
            print("JavaScriptCorpusTests: \(line)")
        }
    }
}

/// The J8 cut-off report: where and why the lexer stops, over the input files.
private struct CutOffReport {
    /// Files whose tokens end in `rest`, and the bytes copied as written in
    /// them: from the end of the last significant token before the stop (the
    /// start, if there is none) to the end of the file.
    var files = 0
    var restBytes = 0
    /// Stops per J8 cause ("J8.1" to "J8.6", or "unclassified"), and the
    /// bytes copied as written for each.
    var causes: [String: Int] = [:]
    var restBytesByCause: [String: Int] = [:]
    /// J8.1 stops by the token before the uncertain `/`.
    var uncertainSlash: [String: Int] = [:]
    /// Stops by their context: cause, previous significant token, line break,
    /// first bytes of the `rest` token.
    var contexts: [String: Int] = [:]

    mutating func add(_ input: [UInt8]) {
        input.withUnsafeBufferPointer { whole in
            let source = startsWithByteOrderMark(whole) ? UnsafeBufferPointer(rebasing: whole[3...]) : whole
            let tokens = JavaScriptLexer.tokenize(source)
            guard let rest = tokens.last, rest.kind == .rest else { return }
            files += 1
            var previous: JavaScriptToken? = nil
            var lineBreak = false
            for token in tokens.dropLast() {
                if token.isSignificant {
                    previous = token
                    lineBreak = false
                } else if token.hasLineBreak {
                    lineBreak = true
                }
            }
            let copied = source.count - (previous?.end ?? 0)
            restBytes += copied
            let cause = Self.cause(of: rest, in: source)
            causes[cause, default: 0] += 1
            restBytesByCause[cause, default: 0] += copied
            let before = previous.map { Self.describe($0, in: source) } ?? "start"
            if cause == "J8.1" {
                let kind: String
                switch before {
                case "}": kind = "after }"
                case ")" where lineBreak: kind = "after ) and a line break"
                case "++", "--": kind = "after ++ or --"
                default:
                    if lineBreak, let previous, previous.kind == .word {
                        kind = "after a word and a line break"
                    } else {
                        kind = "other"
                    }
                }
                uncertainSlash[kind, default: 0] += 1
            }
            let context = "\(cause): \(before)\(lineBreak ? " ⏎ " : " ")\(Self.firstBytes(of: rest, in: source))"
            contexts[context, default: 0] += 1
        }
    }

    /// Which J8 case stopped the lexer, from the first bytes of the `rest`
    /// token. Two starts are ambiguous by their bytes alone, and are settled by
    /// lexing the input up to the stop again with a probe appended:
    /// - `/`: an uncertain `/` (J8.1) or a regular expression that isn't
    ///   closed (J8.2). With `/ /` appended, the lexer stops at the same place
    ///   only if the `/` is uncertain there.
    /// - `}`: one that matches nothing (J8.5), or one that closes a `${` and
    ///   carries on with template text that isn't closed (J8.2). With ``}` ``
    ///   appended, the lexer stops at the same place only if the `}` matches
    ///   nothing.
    static func cause(of rest: JavaScriptToken, in source: UnsafeBufferPointer<UInt8>) -> String {
        let first = source[rest.start]
        let second: UInt8? = rest.start + 1 < source.count ? source[rest.start + 1] : nil
        func stopsAgain(withProbe probe: String) -> Bool {
            let probed = Array(source[0..<rest.start]) + Array(probe.utf8)
            return probed.withUnsafeBufferPointer { buffer in
                JavaScriptLexer.tokenize(buffer).contains { $0.kind == .rest && $0.start == rest.start }
            }
        }
        switch first {
        case UInt8(ascii: "/"):
            if second == UInt8(ascii: "*") { return "J8.2" }
            return stopsAgain(withProbe: "/ /") ? "J8.1" : "J8.2"
        case UInt8(ascii: "}"):
            return stopsAgain(withProbe: "}`") ? "J8.5" : "J8.2"
        case UInt8(ascii: ")"):
            return "J8.5"
        case UInt8(ascii: "\""), UInt8(ascii: "'"), UInt8(ascii: "`"):
            return "J8.2"
        case UInt8(ascii: "<"), UInt8(ascii: "-"):
            return "J8.3"
        case UInt8(ascii: "#"):
            // A `#` with no name after it (J8.4). When what follows is a
            // non-ASCII byte or a backslash, the name is what stopped the
            // lexer, so it counts as J8.6.
            if let second, second >= 0x80 || second == UInt8(ascii: "\\") { return "J8.6" }
            return "J8.4"
        case UInt8(ascii: "@"), 0x00..<0x20, 0x7F:
            return "J8.4"
        case 0x80..., UInt8(ascii: "\\"):
            return "J8.6"
        default:
            return "unclassified"
        }
    }

    /// The words shown as written in the contexts; any other word is shown as
    /// `name`, so the report doesn't list the corpus's own identifiers.
    static let shownWords: Set<String> = [
        "await", "break", "case", "catch", "class", "const", "continue", "debugger", "default", "delete",
        "do", "else", "enum", "export", "extends", "false", "finally", "for", "function", "if", "import",
        "in", "instanceof", "new", "null", "return", "super", "switch", "this", "throw", "true", "try",
        "typeof", "var", "void", "while", "with", "yield", "of", "let", "static", "async", "get", "set",
    ]

    /// A short, anonymous description of a significant token.
    static func describe(_ token: JavaScriptToken, in source: UnsafeBufferPointer<UInt8>) -> String {
        let text = String(decoding: source[token.start..<token.end], as: UTF8.self)
        switch token.kind {
        case .word:
            return shownWords.contains(text) ? text : "name"
        case .privateName: return "#name"
        case .number: return "number"
        case .string: return "string"
        case .template, .templateTail: return "template"
        case .templateHead, .templateMiddle: return "${"
        case .regularExpression: return "regex"
        case .punctuator: return text
        default: return "\(token.kind)"
        }
    }

    /// The first byte of a `rest` token (up to three after `/` or `-`, four
    /// after `<`, to show `/*`, `-->` and `<!--`), with bytes that aren't
    /// printable ASCII as `\xNN`.
    static func firstBytes(of rest: JavaScriptToken, in source: UnsafeBufferPointer<UInt8>) -> String {
        let first = source[rest.start]
        var count = 1
        if [UInt8(ascii: "/"), UInt8(ascii: "<"), UInt8(ascii: "-")].contains(first) {
            count = min(first == UInt8(ascii: "<") ? 4 : 3, rest.end - rest.start)
        }
        var text = ""
        for byte in source[rest.start..<(rest.start + count)] {
            if byte >= 0x21 && byte < 0x7F {
                text.append(Character(Unicode.Scalar(byte)))
            } else {
                text += "\\x" + String(byte, radix: 16, uppercase: true).leftPadded(to: 2)
            }
        }
        return "⟨\(text)⟩"
    }

    func lines(filesChecked: Int, bytesIn: Int) -> [String] {
        func share(_ part: Int, of whole: Int) -> String {
            whole == 0 ? "0%" : String(format: "%.1f%%", 100 * Double(part) / Double(whole))
        }
        func sorted(_ counts: [String: Int]) -> [(key: String, value: Int)] {
            counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
        }
        var lines = [
            "cut-off: \(files) of \(filesChecked) files stop early (\(share(files, of: filesChecked))); "
                + "\(restBytes) of \(bytesIn) bytes are copied as written (\(share(restBytes, of: bytesIn)))",
            "cut-off by cause: " + ["J8.1", "J8.2", "J8.3", "J8.4", "J8.5", "J8.6", "unclassified"]
                .compactMap { cause in causes[cause].map { "\(cause) \($0)" } }
                .joined(separator: ", "),
            "J8.1 by the token before the /: "
                + sorted(uncertainSlash).map { "\($0.key) \($0.value)" }.joined(separator: ", "),
            "bytes copied as written, by cause: " + ["J8.1", "J8.2", "J8.3", "J8.4", "J8.5", "J8.6", "unclassified"]
                .compactMap { cause in
                    restBytesByCause[cause].map { "\(cause) \($0) (\(share($0, of: bytesIn)))" }
                }
                .joined(separator: ", "),
            "the ten most common stops (cause: previous token, ⏎ for a line break, first bytes of rest):",
        ]
        lines += sorted(contexts).prefix(10).map { "  \($0.value)  \($0.key)" }
        return lines
    }
}

private extension String {
    func leftPadded(to width: Int) -> String {
        count >= width ? self : String(repeating: "0", count: width - count) + self
    }
}

/// An evenly spaced sample of `count` items, in order; all of them if `count`
/// is nil or not smaller. The same sample as `check.mjs --max-files`.
private func evenlySpaced(_ items: [String], count: Int?) -> [String] {
    guard let count, count > 0, count < items.count else { return items }
    return (0..<count).map { items[$0 * items.count / count] }
}

/// Every `.js`, `.mjs` and `.cjs` file under the folders, sorted by their
/// UTF-8 bytes, skipping folders named `.git`, `.build`, `build` and
/// `DerivedData` (as `check.mjs` does, so a sample picks the same files).
/// Symbolic links aren't followed.
private func javaScriptFiles(in folders: [String]) -> [String] {
    let skippedFolders: Set<String> = [".git", ".build", "build", "DerivedData"]
    let extensions: Set<String> = ["js", "mjs", "cjs"]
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
            } else if values?.isRegularFile == true, extensions.contains(url.pathExtension),
                      !url.path.contains(where: { $0 == "\n" || $0 == "\r" }) {
                found.append(url.path)
            }
        }
    }
    return Array(Set(found)).sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
}
