import Testing
@testable import Minifier

// J3 (does a gap keep one space?) and J4 (does a gap keep a line break?).
// Each helper lexes `prefix + a + " " + b`, takes the last two significant
// tokens and asks the function about them.

private func pairResult(
    _ a: String, _ b: String, prefix: String,
    _ ask: (JavaScriptToken, JavaScriptToken, UnsafeBufferPointer<UInt8>) -> Bool
) -> Bool? {
    let bytes = Array((prefix + a + " " + b).utf8)
    return bytes.withUnsafeBufferPointer { buffer in
        let significant = JavaScriptLexer.tokenize(buffer).filter(\.isSignificant)
        guard significant.count >= 2 else { return nil }
        let first = significant[significant.count - 2]
        let second = significant[significant.count - 1]
        func text(_ token: JavaScriptToken) -> String {
            String(decoding: bytes[token.start..<token.end], as: UTF8.self)
        }
        guard first.kind != .rest, second.kind != .rest,
              text(first) == a, text(second) == b else { return nil }
        return ask(first, second, buffer)
    }
}

private func separator(_ a: String, _ b: String, prefix: String = "") -> Bool {
    guard let result = pairResult(a, b, prefix: prefix, { $0.needsSeparator(before: $1, in: $2) }) else {
        Issue.record("could not lex \(prefix + a + " " + b) as \(a), \(b)")
        return false
    }
    return result
}

private func lineBreakKept(_ a: String, _ b: String, prefix: String = "") -> Bool {
    guard let result = pairResult(a, b, prefix: prefix, { $0.keepsLineBreak(before: $1, in: $2) }) else {
        Issue.record("could not lex \(prefix + a + " " + b) as \(a), \(b)")
        return false
    }
    return result
}

/// §12.8 plus `/` and `/=`.
private let punctuators = [
    "{", "(", ")", "[", "]", ".", "...", ";", ",", "<", ">", "<=", ">=", "==", "!=", "===", "!==",
    "+", "-", "*", "%", "**", "++", "--", "<<", ">>", ">>>", "&", "|", "^", "!", "~", "&&", "||",
    "??", "?", "?.", ":", "=", "+=", "-=", "*=", "%=", "**=", "<<=", ">>=", ">>>=", "&=", "|=",
    "^=", "&&=", "||=", "??=", "=>", "/", "/=", "}",
]

// For each A, the bytes B may start with for A B to need a space (J3.6:
// A followed by that byte starts a longer punctuator or `//`, `/*`, `<!--`
// or `-->`). Written out by hand from §12.8; any punctuator not listed has
// none.
private let followers: [String: String] = [
    ".": ".",
    "<": "<=!",
    ">": ">=", ">>": ">=",
    "=": "=>",
    "+": "+=",
    "-": "-=",
    "--": ">",
    "*": "*=",
    "&": "&=",
    "|": "|=",
    "?": "?.",
    "/": "/*=",
    "<<": "=", ">>>": "=", "==": "=", "!": "=", "!=": "=", "**": "=", "%": "=", "^": "=",
    "&&": "=", "||": "=", "??": "=",
]

@Test func punctuatorPairs() {
    var checked = 0
    for a in punctuators {
        for b in punctuators {
            let openB = b == ")" ? "(" : b == "}" ? "{" : ""
            let openA = a == ")" ? "(" : a == "}" ? "{" : ""
            let prefix = openB + openA + "x "
            let input = prefix + a + " " + b
            guard let actual = pairResult(a, b, prefix: prefix, { $0.needsSeparator(before: $1, in: $2) })
            else { continue }
            let expected = (followers[a] ?? "").utf8.contains(b.utf8.first!) || (a == "!" && b == "--")
            #expect(actual == expected, "\(input)")
            checked += 1
        }
    }
    #expect(checked >= 2500, "only \(checked) pairs checked")
}

private let independentSamples = punctuators + [
    "a", "in", "#x", "1", "1.", ".5", "0x1", "1n", "1e", "0x1e", "return", "\"s\"", "`t`", "/r/", "/r/g",
]

/// What stands right before A. The lexer looks more than one byte ahead in
/// a few places (`...`, an exponent's sign and digit, `?.` and a digit,
/// `<!--`), so a token written directly before A can decide whether A and B
/// may touch. A prefix that merges with A is skipped by the test.
private let independentPrefixes = [
    "(({{", "(({{x ", "(({{x=",
    "(({{x.", "(({{x?", "(({{x<", "(({{x<!", "(({{x<!-", "(({{x-", "(({{x+", "(({{x>", "(({{x*", "(({{x!",
    "(({{x&", "(({{x|", "(({{x/", "(({{x=1", "(({{x=1e", "(({{x=1E", "(({{x=1.", "(({{x=0x1e", "(({{x=017",
    "(({{x=/r/", "(({{e", "(({{x=#a", "(({{x=\"s\"", "(({{x=`t`",
]

// `lexSignificant` comes from JavaScriptLexerTests.swift.
@Test func pairsWithoutSeparatorLexTheSame() {
    var compared = 0
    for prefix in independentPrefixes {
        for a in independentSamples {
            for b in independentSamples {
                let apart = lexSignificant(prefix + a + " " + b)
                guard !apart.contains(where: { $0.hasPrefix("rest:") }) else { continue }
                guard apart.count >= 2 else { continue }
                let tail = apart.suffix(2).map { String($0.drop(while: { $0 != ":" }).dropFirst()) }
                guard tail[0] == a, tail[1] == b else { continue }
                if !separator(a, b, prefix: prefix) {
                    compared += 1
                    #expect(lexSignificant(prefix + a + b) == apart, "\(prefix + a + b)")
                }
            }
        }
    }
    print("JavaScriptTokenPairsTests: \(compared) pairs compared without a separator")
    #expect(compared >= 105_000, "only \(compared) pairs compared")
}

private let wordCases: [(a: String, b: String, prefix: String, expected: Bool)] = [
    ("a", "b", "", true), ("a", "1", "", true), ("1", "a", "", true),
    ("#x", "in", "", true), ("a", "$", "", true), ("_", "1", "", true),
    ("1e", "+", "", true), ("1e", "-", "", true), ("0x1e", "-", "", true), ("1", "+", "", false),
    ("in", "#x", "", false),
    ("1", ".", "", true), ("1", ".5", "", true), ("1.", "x", "", true),
    (".", "5", "a", true), ("?.", "5", "a", true),
    // The lexer looks two bytes ahead for `...` and for an exponent, so the
    // token written right before A matters.
    (".", ".5", "a.", true), (".", ".5", "a", true), ("...", ".5", "", false), ("?.", ".5", "a", false),
    ("+", "5", "1e", true), ("-", "5", "1E", true), ("+", "5", "x=1.5e", true), ("+", "5", "e", true),
    ("+", "5", "1", false), ("+", "5", "x", false), ("+", "5", "0x1f", false), ("++", "5", "1e", false),
    ("+", ".5", "1e", false), ("+", "a", "1e", false),
    ("/", "/r/", "a ", true),
    ("a", ".5", "", false), ("?", ".5", "a", false),
    ("/r/", "in", "", true), ("/r/g", "in", "", true), ("/r/", "/", "", true), ("/r/", "*", "", true),
    ("/r/", ".", "", false),
    ("a", "(", "", false), (")", "a", "(", false), ("\"s\"", "a", "", false), ("a", "\"s\"", "", false),
    ("return", "/r/", "", false), ("a", "`t`", "", false),
    ("=", "-", "a", false), ("--", "-", "a", false), ("!==", "-", "a", false), ("&&", "!", "a", false),
]

@Test func wordsNumbersAndRegularExpressions() {
    for c in wordCases {
        #expect(separator(c.a, c.b, prefix: c.prefix) == c.expected, "\(c.prefix + c.a) \(c.b)")
    }
}

@Test func lineBreaks() {
    // A can't end a statement.
    let canEnd: Set<String> = [")", "]", "}", "++", "--"]
    for a in punctuators where !canEnd.contains(a) {
        #expect(!lineBreakKept(a, "a", prefix: "x "), "\(a)")
    }
    #expect(!lineBreakKept("`${", "a"))

    // B can't start a statement.
    let canStart: Set<String> = ["{", "(", "[", "+", "-", "*", "!", "~", "++", "--", "=>"]
    for b in punctuators {
        let prefix = b == ")" ? "(" : b == "}" ? "{" : ""
        #expect(lineBreakKept("a", b, prefix: prefix) == canStart.contains(b), "\(b)")
    }
    #expect(!lineBreakKept("a", "}`", prefix: "`${"))

    let kept: [(String, String, String)] = [
        ("a", "b", ""), ("a", "(", ""), ("a", "[", ""), ("a", "{", ""), ("a", "+", ""), ("a", "-", ""),
        ("a", "*", ""), ("a", "!", ""), ("a", "~", ""), ("a", "++", ""), ("a", "--", ""), ("a", "=>", ""),
        ("a", "\"s\"", ""), ("a", "1", ""), ("a", "#x", ""), ("a", "`t`", ""),
        (")", "a", "("), ("]", "a", ""), ("}", "a", "{"), ("}", "{", "{"), ("++", "a", "x"),
        ("--", "a", "x"), ("1", "a", ""), ("\"s\"", "+", ""), ("`t`", "a", ""), ("/r/", "a", ""),
        ("return", "/r/", ""), ("return", "+", ""),
    ]
    for (a, b, prefix) in kept {
        #expect(lineBreakKept(a, b, prefix: prefix), "\(prefix + a) \(b)")
    }
    let dropped: [(String, String, String)] = [
        ("a", ".", ""), (")", ".", "("), ("}", ")", "({"), ("a", "...", ""), ("/", "x", "a "),
        ("+", "+", "a"), (";", "{", ""),
    ]
    for (a, b, prefix) in dropped {
        #expect(!lineBreakKept(a, b, prefix: prefix), "\(prefix + a) \(b)")
    }

    #expect(!lineBreakKept("{", "a"))
}
