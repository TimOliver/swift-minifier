import Foundation
import Minifier

/// The check over real stylesheets. For each file, and for `keepBangComments`
/// off and on, it checks that the rules match, that minifying the output
/// again changes nothing, and that the output isn't longer than the input.
@MainActor
struct Checker {
    let comparer: RuleComparer

    private var checked = 0
    private var differing = 0
    private var skipped = 0
    /// Rules compared (the input's top-level rules, once for each mode whose
    /// output was compared: a second mode with the same output isn't), and
    /// the checked files in which WebKit found no rules at all.
    private var rulesCompared = 0
    private var filesWithoutRules = 0
    /// Bytes in and out with `keepBangComments` off, over the checked files.
    private var bytesIn = 0
    private var bytesOut = 0
    /// Time spent in the first minify call of each file and mode, and the
    /// bytes those calls read.
    private var minifyTime = Duration.zero
    private var minifyBytes = 0

    init(comparer: RuleComparer) {
        self.comparer = comparer
    }

    /// Returns the exit status: 0 if every file matched, 1 if any differed,
    /// 2 if a named path doesn't exist or no file was checked at all (a typo
    /// must not pass as "0 differences").
    mutating func run(_ paths: [String]) async throws -> Int32 {
        let selection = stylesheets(in: paths)
        for path in selection.skipped {
            print("SKIP \(path)")
            skipped += 1
        }
        for path in selection.files {
            try await check(path)
        }
        let seconds = Double(minifyTime.components.seconds)
            + Double(minifyTime.components.attoseconds) / 1e18
        let saved = bytesIn == 0 ? 0 : 100 * Double(bytesIn - bytesOut) / Double(bytesIn)
        let throughput = seconds == 0 ? 0 : Double(minifyBytes) / 1_000_000 / seconds
        print("""
            files: \(checked) checked, \(skipped) skipped
            differences: \(differing) file\(differing == 1 ? "" : "s")
            rules compared: \(rulesCompared) (\(filesWithoutRules) checked files had none)
            bytes: \(bytesIn) in, \(bytesOut) out (keepBangComments off), \
            \(String(format: "%.1f", saved))% saved
            throughput: \(String(format: "%.1f", throughput)) MB/s \
            (\(minifyBytes) bytes minified in \(String(format: "%.3f", seconds)) s)
            note: constructs WebKit does not parse (such as -moz- and -ms- properties \
            and selectors) are dropped on both sides and are not compared
            """)
        if !selection.missing.isEmpty {
            for path in selection.missing { printError("no such file or folder: \(path)") }
            return 2
        }
        if checked == 0 {
            printError("no stylesheet was checked")
            return 2
        }
        return differing == 0 ? 0 : 1
    }

    private mutating func check(_ path: String) async throws {
        guard let data = FileManager.default.contents(atPath: path) else {
            print("SKIP \(path): unreadable")
            skipped += 1
            return
        }
        let input = [UInt8](data)
        // Only valid UTF-8 can go into a <style> element unchanged: the bytes
        // must survive decoding.
        let inputText = String(decoding: input, as: UTF8.self)
        guard Array(inputText.utf8) == input else {
            print("SKIP \(path): not valid UTF-8")
            skipped += 1
            return
        }

        var problems: [String] = []
        let inputRules = try await comparer.rules(of: inputText)
        if inputRules.isEmpty { filesWithoutRules += 1 }
        var previousOutput: [UInt8]? = nil
        // Problems are recorded without the mode, which is added when they are
        // listed, so sharing them between modes never rewrites rule text.
        var previousProblems: [String] = []
        for keep in [false, true] {
            let mode = "keepBangComments \(keep ? "on" : "off")"
            let start = ContinuousClock.now
            let output = CSSMinifier.minify(input, keepBangComments: keep)
            minifyTime += ContinuousClock.now - start
            minifyBytes += input.count
            if !keep {
                bytesIn += input.count
                bytesOut += output.count
            }
            // Without kept comments in the file both modes give the same output,
            // so the second one needs no second look.
            if output == previousOutput {
                problems += previousProblems.map { "\(mode): \($0)" }
                continue
            }
            var found: [String] = []
            if CSSMinifier.minify(output, keepBangComments: keep) != output {
                found.append("minifying the output again changes it")
            }
            if output.count > input.count {
                found.append("output is longer than the input "
                             + "(\(output.count) > \(input.count) bytes)")
            }
            let outputText = String(decoding: output, as: UTF8.self)
            if Array(outputText.utf8) != output {
                found.append("output is not valid UTF-8")
            } else {
                rulesCompared += inputRules.count
                if let difference = RuleComparer.firstDifference(
                    inputRules, try await comparer.rules(of: outputText)) {
                    found.append("rule \(difference.index) differs\n"
                                 + "    input:  \(excerpt(difference.left, against: difference.right))\n"
                                 + "    output: \(excerpt(difference.right, against: difference.left))")
                }
            }
            problems += found.map { "\(mode): \($0)" }
            previousOutput = output
            previousProblems = found
        }

        checked += 1
        if problems.isEmpty {
            print("OK   \(path)")
        } else {
            differing += 1
            print("DIFF \(path)")
            for problem in problems { print("  " + problem) }
        }
    }
}

/// A rule's text for a DIFF line. Long rules (an `@media` block holds all of
/// its rules) are cut to a window around the first character that differs.
private func excerpt(_ text: String?, against other: String?) -> String {
    guard let text else { return "(no rule)" }
    let characters = Array(text)
    let window = 160
    if characters.count <= 2 * window { return text }
    let otherCharacters = Array(other ?? "")
    var first = 0
    while first < characters.count, first < otherCharacters.count,
          characters[first] == otherCharacters[first] {
        first += 1
    }
    let lower = max(0, first - window)
    let upper = min(characters.count, first + window)
    return (lower > 0 ? "…" : "") + String(characters[lower..<upper])
        + (upper < characters.count ? "…" : "")
        + " [\(characters.count) characters, first difference at \(first)]"
}

/// The files named, and every `*.css` file under the folders named, sorted.
/// Folders named `.build`, `build` and `DerivedData` are skipped. `skipped`
/// lists what the walk could not look at (unreadable folders, and `*.css`
/// symbolic links, which are not followed), each with the reason; `missing`
/// the paths named that don't exist.
private func stylesheets(in paths: [String])
    -> (files: [String], skipped: [String], missing: [String]) {
    let skippedFolders: Set<String> = [".build", "build", "DerivedData"]
    var found: Set<String> = []
    var skipped: [String] = []
    var missing: [String] = []
    let manager = FileManager.default
    for path in paths {
        var isFolder: ObjCBool = false
        guard manager.fileExists(atPath: path, isDirectory: &isFolder) else {
            missing.append(path)
            continue
        }
        if !isFolder.boolValue {
            found.insert(path)
            continue
        }
        let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]
        var unreadable: [String] = []
        guard let walker = manager.enumerator(
            at: URL(fileURLWithPath: path), includingPropertiesForKeys: keys, options: [],
            errorHandler: { url, error in
                unreadable.append("\(url.path): unreadable folder (\(error.localizedDescription))")
                return true
            }
        ) else {
            skipped.append("\(path): unreadable folder")
            continue
        }
        for case let url as URL in walker {
            let values = try? url.resourceValues(forKeys: Set(keys))
            if values?.isSymbolicLink == true {
                if url.pathExtension == "css" {
                    skipped.append("\(url.path): symbolic link, not followed")
                }
            } else if values?.isDirectory == true {
                if skippedFolders.contains(url.lastPathComponent) {
                    walker.skipDescendants()
                }
            } else if values?.isRegularFile == true, url.pathExtension == "css" {
                found.insert(url.path)
            }
        }
        skipped += unreadable
    }
    return (found.sorted(), skipped.sorted(), missing)
}
