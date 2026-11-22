import Testing
@testable import Minifier

/// SplitMix64: a tiny, seeded, deterministic generator, so a failure can be
/// reproduced from its seed alone. The system generator is not used.
struct SplitMix64 {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// A number in `0..<bound`. The tiny bias of `%` doesn't matter here.
    mutating func next(below bound: Int) -> Int {
        Int(next() % UInt64(bound))
    }
}

/// Pieces of CSS-shaped text. Each input is a run of them, so that the pairs
/// most likely to merge or change meaning meet often.
private let fragments: [String] = [
    // Names, numbers, strings, urls.
    "a", "b", "-x", "--x", "--", "--f(", "f(", "if(", "style(", "selector(", "url(x)",
    "url( x )", "1", "1.5", "-1", "+1", ".5", "1px", "1%", "1e3", "\"s\"", "'s'", "\"a b\"",
    "#a", "#1", "é", "\u{A0}", "important",
    // Escapes, with and without the whitespace that ends a hex escape.
    "\\31", "\\31 ", "\\2d", "\\2d-", "\\", "\\\n", "\\:",
    // Punctuators and delimiters.
    "(", ")", "[", "]", "{", "}", ":", ";", ",", ".", "<", "!", "-", "+", ">", "~", "*",
    "/", "%", "&", "=", "|", "^", "$", "?", "@", "!important", "\u{FEFF}",
    // `<!--` and `-->`, whole and in pieces.
    "<!--", "-->", "<!", "<!-", "->",
    // At-rules.
    "@media", "@charset", "@x", "@property", "@function",
    // Whitespace of every kind, and comments.
    " ", "  ", "\t", "\n", "\r\n", "\r", "\u{0C}", "/* c */", "/**/", "/*! k */",
]

/// Pieces that make the rest of the input malformed (R9): an unclosed
/// comment, an unclosed string, a bad string and a bad url. Drawn rarely, so
/// most inputs are walked to the end.
private let malformed: [String] = ["/*", "\"s", "'s\n", "url(x y)"]

/// The closer for each fragment that opens a bracket.
private let closers: [String: String] = [
    "(": ")", "[": "]", "{": "}", "--f(": ")", "f(": ")", "if(": ")", "style(": ")",
    "selector(": ")",
]

/// Gaps: what most often sits between two significant tokens.
private let gaps: [String] = [" ", "  ", "\n", "\t", "/* c */", "/**/", "/*! k */", " /*! k */ "]

/// The input numbered `index`, built from its own seed. The brackets its
/// fragments open are tracked, and most inputs close them at the end, so
/// that only about a fifth stop early at a malformed part (R9).
private func randomInput(seed: UInt64) -> String {
    var rng = SplitMix64(seed: seed)
    var input = ""
    var open: [String] = []  // closers still owed, innermost last
    let count = 1 + rng.next(below: 16)
    for _ in 0..<count {
        let fragment: String
        if rng.next(below: 40) == 0 {
            fragment = malformed[rng.next(below: malformed.count)]
        } else {
            fragment = fragments[rng.next(below: fragments.count)]
        }
        input += fragment
        if let closer = closers[fragment] {
            open.append(closer)
        } else if fragment == open.last {
            open.removeLast()
        }
        if rng.next(below: 2) == 0 {
            input += gaps[rng.next(below: gaps.count)]
        }
    }
    if rng.next(below: 8) != 0 {
        for closer in open.reversed() {
            input += closer
            if rng.next(below: 2) == 0 {
                input += gaps[rng.next(below: gaps.count)]
            }
        }
    }
    return input
}

/// Whether the walk over `input` stops at a malformed part before its end.
private func hitsCutOff(_ input: String) -> Bool {
    var input = input
    return input.withUTF8 { whole in
        let buffer = startsWithByteOrderMark(whole) ? UnsafeBufferPointer(rebasing: whole[3...]) : whole
        return CSSStructure(tokens: CSSTokenizer.tokenize(buffer)).copyFrom != nil
    }
}

struct PropertyTests {
    /// For random CSS-shaped inputs, in both `keepBangComments` modes: the
    /// output keeps the input's significant tokens (see `meaningTokens`),
    /// minifying it again changes nothing, and it is never longer than the
    /// input. A failure names the seed, so it can be replayed.
    @Test func randomInputsKeepTheirMeaning() {
        let baseSeed: UInt64 = 0x5EED_C55
        let inputCount = 20_000
        var failures = 0
        var cutOff = 0
        for index in 0..<inputCount {
            let seed = baseSeed &+ UInt64(index)
            let input = randomInput(seed: seed)
            if hitsCutOff(input) { cutOff += 1 }
            let inputTokens = meaningTokens(input)
            for keep in [false, true] {
                let output = CSSMinifier.minify(input, keepBangComments: keep)
                var problems: [String] = []
                if meaningTokens(output) != inputTokens {
                    problems.append("the output's tokens differ from the input's")
                }
                if CSSMinifier.minify(output, keepBangComments: keep) != output {
                    problems.append("minifying the output again changes it")
                }
                if output.utf8.count > input.utf8.count {
                    problems.append("the output is longer than the input")
                }
                if !problems.isEmpty {
                    failures += 1
                    // Only the first few, so one bug doesn't flood the log.
                    if failures <= 5 {
                        Issue.record("""
                            seed \(seed) (index \(index)), keepBangComments \(keep): \
                            \(problems.joined(separator: "; "))
                            input:  \(input.debugDescription)
                            output: \(output.debugDescription)
                            """)
                    }
                }
            }
        }
        #expect(failures == 0, "\(failures) failing cases out of \(2 * inputCount)")
        // The generator stays strong: most inputs are minified to their end,
        // and some still exercise the malformed-input cut-off.
        #expect(cutOff > inputCount / 20 && cutOff < inputCount / 3,
                "\(cutOff) of \(inputCount) inputs stop at a malformed part")
        print("PropertyTests: \(cutOff) of \(inputCount) inputs stop at a malformed part")
    }
}
