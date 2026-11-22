import Foundation
import Minifier

/// Parses the arguments and runs either the self-test or the check over the
/// given files and folders. Returns the exit status: 0 if everything matched,
/// 1 if anything differed, 2 for a usage error, a missing path, nothing to
/// check, or if WebKit could not start or stopped answering.
@MainActor
func runCommand(_ arguments: [String]) async -> Int32 {
    var selfTest = false
    var paths: [String] = []
    for argument in arguments {
        if argument == "--self-test" {
            selfTest = true
        } else if argument.hasPrefix("-") {
            printError("unknown option \(argument)")
            return 2
        } else {
            paths.append(argument)
        }
    }
    if !selfTest && paths.isEmpty {
        printError("usage: css-meaning-check [--self-test] <file-or-folder>...")
        return 2
    }

    let comparer: RuleComparer
    do {
        comparer = try await RuleComparer.make()
    } catch {
        printError("WebKit could not start: \(error)")
        return 2
    }

    var status: Int32 = 0
    do {
        if selfTest, try await !runSelfTest(comparer) {
            status = 1
        }
        if !paths.isEmpty {
            var checker = Checker(comparer: comparer)
            status = max(status, try await checker.run(paths))
        }
    } catch {
        printError("WebKit failed: \(error)")
        return 2
    }
    return status
}

/// Pushes fixed pairs through the same comparison the check uses. Returns
/// true only if every verdict is right, so the check is known to be able to
/// tell a changed meaning from a changed spelling.
@MainActor
func runSelfTest(_ comparer: RuleComparer) async throws -> Bool {
    let mustDiffer: [(String, String)] = [
        ("a b{color:red}", "ab{color:red}"),
        ("a{margin:0 auto}", "a{margin:0auto}"),
        ("a :hover{color:red}", "a:hover{color:red}"),
        // substitutionValueSpacing leaves custom property values alone.
        ("a{--x:a , b}", "a{--x:a,b}"),
        // An escaped space is not whitespace.
        (#"a{--x: a\  b}"#, #"a{--x: a\ b}"#),
        (#"a{font-family: var(--f), a\ ,b}"#, #"a{font-family: var(--f), a\,b}"#),
        // A hex escape takes one whitespace after it as its own: `.\31  .b`
        // is the class "1", a descendant combinator and the class "b";
        // `.\31 .b` is one compound selector, both classes on one element.
        (#".\31  .b{color:red}"#, #".\31 .b{color:red}"#),
        // `/**/` from WebKit is a separator, not whitespace.
        ("a{--x:a/**/b}", "a{--x:a b}"),
        ("a{--x:a/**/b}", "a{--x:ab}"),
        // Whitespace inside `style()`, `if()` and a function with an escaped
        // name is kept (R6), so it is compared.
        ("a{color: if(style(--x: a , b): var(--y))}", "a{color: if(style(--x: a,b): var(--y))}"),
        ("a{color: if(else: var(--y) , b)}", "a{color: if(else: var(--y),b)}"),
        (#"a{color: var(--y) \31 f(a , b)}"#, #"a{color: var(--y) \31 f(a,b)}"#),
    ]
    let mustMatch: [(String, String)] = [
        ("a { color : red ; }", "a{color:red}"),
        ("a{--x: a   b}", "a{--x:a b}"),
        ("/* c */a{}", "a{}"),
        // substitutionValueSpacing in RuleComparer.swift.
        ("a{margin:min(var(--x), 1px)}", "a{margin:min(var(--x),1px)}"),
        ("a{mask:var(--m) center / contain}", "a{mask:var(--m) center/contain}"),
        // A leading byte order mark is dropped, as a browser loading the file
        // would.
        ("\u{FEFF}a{color:red}", "a{color:red}"),
    ]
    var wrong = 0
    for (expectDifference, pairs) in [(true, mustDiffer), (false, mustMatch)] {
        for (left, right) in pairs {
            let difference = try await comparer.firstDifference(left, right)
            let correct = (difference != nil) == expectDifference
            if !correct { wrong += 1 }
            print("\(correct ? "ok   " : "WRONG") must \(expectDifference ? "differ" : "match "): "
                  + "\(left.debugDescription) / \(right.debugDescription)")
        }
    }
    let total = mustDiffer.count + mustMatch.count
    print("self-test: \(total - wrong) of \(total) verdicts correct")
    return wrong == 0
}

func printError(_ message: String) {
    FileHandle.standardError.write(Data("css-meaning-check: \(message)\n".utf8))
}
