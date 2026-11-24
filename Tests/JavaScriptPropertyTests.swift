import Testing
@testable import Minifier

/// Pieces of JavaScript-shaped text. Each input is a run of them, so that the
/// pairs most likely to merge, lose a needed line break or change what a `/`
/// means meet often.
private let fragments: [String] = [
    // Words, keywords that matter to J2 and J4, a private name.
    "a", "b", "in", "of", "if", "return", "yield", "await", "typeof", "this", "let", "#x",
    // Numbers, strings, templates, regular expressions.
    "1", "1.", ".5", "0x1", "1n", "\"s\"", "'s'", "`t`", "`${", "/r/", "/r/g",
    // Punctuators, including the halves of `<!--` and `-->`.
    "/", "/=", "(", ")", "[", "]", "{", "}", ".", "...", "?.", ";", ",", ":", "?", "=", "==",
    "=>", "+", "++", "-", "--", "*", "**", "!", "~", "<", ">", "<=", ">>", "&", "&&", "|",
    "||", "??", "<!", "->",
]

/// Pieces that make the lexer stop (J8): an unclosed comment, string and
/// template, a byte that starts no token, `<!--`, a `-->` first on its line,
/// a `}` that may not match, and a non-ASCII byte or a backslash in code (a
/// name, white space, a line terminator, an escape). Drawn one time in forty;
/// the ordinary fragments bring their own stops (an uncertain `/`, a rare
/// unmatched `)` or `}`).
private let trouble: [String] = [
    "/*", "\"s", "`t", "@", "<!--", "\n-->", "}",
    "é", "\u{A0}", "\u{2028}", "\u{FEFF}", "\\u0061",
]

/// The closer for each fragment that opens a bracket or a substitution.
private let closers: [String: String] = ["(": ")", "{": "}", "[": "]", "`${": "}`"]

/// Gaps: what most often sits between two significant tokens.
private let gaps: [String] = [
    " ", "  ", "\n", "\r\n", "\t", "/* c */", "/*\n*/", "// c\n", "/*! k */", " /*! k */ ",
]

/// The input built from `seed`. The brackets its fragments open are tracked,
/// and most inputs close them at the end, as the CSS generator does. A bare
/// `)` or `}` that matches nothing open would stop the lexer (J8.5), so it is
/// kept only one time in four and redrawn otherwise: that way most of each
/// input is minified, not copied.
private func randomInput(seed: UInt64) -> String {
    var rng = SplitMix64(seed: seed)
    var input = ""
    var open: [String] = []  // closers still owed, innermost last
    let count = 1 + rng.next(below: 16)
    for _ in 0..<count {
        var fragment: String
        if rng.next(below: 40) == 0 {
            fragment = trouble[rng.next(below: trouble.count)]
        } else {
            repeat {
                fragment = fragments[rng.next(below: fragments.count)]
            } while (fragment == ")" || fragment == "}") && fragment != open.last
                && rng.next(below: 4) != 0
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

/// Whether the lexer stops (J8) on `input` (its tokens end in `rest`), and
/// how many of its bytes come before the `rest` token (all of them when it
/// doesn't stop).
private func stopPoint(_ input: String) -> (stops: Bool, bytesBefore: Int) {
    var input = input
    return input.withUTF8 { whole in
        let hasMark = startsWithByteOrderMark(whole)
        let buffer = hasMark ? UnsafeBufferPointer(rebasing: whole[3...]) : whole
        if let last = JavaScriptLexer.tokenize(buffer).last, last.kind == .rest {
            return (true, (hasMark ? 3 : 0) + last.start)
        }
        return (false, whole.count)
    }
}

private func repeated(_ piece: String, _ count: Int) -> [UInt8] {
    Array(String(repeating: piece, count: count).utf8)
}

struct JavaScriptPropertyTests {
    /// For random JavaScript-shaped inputs, in both `keepBangComments` modes:
    /// the output keeps the input's meaning tokens (see
    /// `javaScriptMeaningTokens`), minifying it again changes nothing, and it
    /// is never longer than the input. Where the tokens are the same, the line
    /// breaks J4 keeps are still there and none appears from nowhere; kept
    /// comments survive in order, and dropped ones are gone (see
    /// `javaScriptLineBreakProblem` and `javaScriptCommentProblem`). A failure
    /// names the seed, so it can be replayed.
    @Test func randomInputsKeepTheirMeaning() {
        let baseSeed: UInt64 = 0x5EED_0005
        let inputCount = 20_000
        var failures = 0
        var stopped = 0
        var bytesBeforeStop = 0
        var totalBytes = 0
        for index in 0..<inputCount {
            let seed = baseSeed &+ UInt64(index)
            let input = randomInput(seed: seed)
            let stop = stopPoint(input)
            if stop.stops { stopped += 1 }
            bytesBeforeStop += stop.bytesBefore
            totalBytes += input.utf8.count
            let inputTokens = javaScriptMeaningTokens(input)
            for keep in [false, true] {
                let output = JavaScriptMinifier.minify(input, keepBangComments: keep)
                var problems: [String] = []
                if javaScriptMeaningTokens(output) != inputTokens {
                    problems.append("the output's tokens differ from the input's")
                } else if let problem = javaScriptLineBreakProblem(input: input, output: output) {
                    problems.append(problem)
                }
                if let problem = javaScriptCommentProblem(input: input, output: output,
                                                          keepBangComments: keep) {
                    problems.append(problem)
                }
                if JavaScriptMinifier.minify(output, keepBangComments: keep) != output {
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
        // and some still exercise the copy at J8.
        #expect(stopped > inputCount / 20 && stopped < inputCount / 2,
                "\(stopped) of \(inputCount) inputs stop (J8)")
        print("JavaScriptPropertyTests: \(stopped) of \(inputCount) inputs stop (J8), "
              + "\(bytesBeforeStop) of \(totalBytes) input bytes come before a stop")
        // And most of each input's bytes come before any stop, so J3 to J5
        // see enough of it. (Measured: about 76%.)
        #expect(bytesBeforeStop * 100 > totalBytes * 73,
                "\(bytesBeforeStop) of \(totalBytes) input bytes come before a stop")
    }

    /// Random bytes, weighted towards the bytes that matter, as in the lexer's
    /// coverage test, 0 to 200 draws each (some draws are three bytes): the
    /// minifier returns for each, in both modes, the output is never longer
    /// than the input, and minifying the output again changes nothing.
    @Test func randomBytesNeverTrap() {
        let alphabet = Array("\"'`/\\*#!<>-+=.?(){}[]$_ \n\r\tax1e".utf8).map { [$0] }
        let pieces = alphabet + [[0xE2, 0x80, 0xA8], [0xE2, 0x80, 0xA9], [0xEF, 0xBB, 0xBF]]
        var rng = SplitMix64(seed: 0x4A53_4D49)
        for _ in 0..<20_000 {
            let length = rng.next(below: 201)
            var bytes: [UInt8] = []
            for _ in 0..<length {
                if rng.next(below: 2) == 0 {
                    bytes += pieces[rng.next(below: pieces.count)]
                } else {
                    bytes.append(UInt8(rng.next(below: 256)))
                }
            }
            for keep in [false, true] {
                let output = JavaScriptMinifier.minify(bytes, keepBangComments: keep)
                #expect(output.count <= bytes.count, "bytes: \(bytes), keepBangComments \(keep)")
                #expect(JavaScriptMinifier.minify(output, keepBangComments: keep) == output,
                        "running it twice changed the output; bytes: \(bytes), keepBangComments \(keep)")
            }
        }
    }

    /// Linear time and an explicit stack: deep nesting and long runs must not
    /// recurse or stall.
    @Test(.timeLimit(.minutes(1))) func hostileInputsFinish() {
        let n = 100_000
        let inputs: [(name: String, bytes: [UInt8])] = [
            ("`${", repeated("`${", n)),
            ("(", repeated("(", n)),
            ("{ then }", repeated("{", n) + repeated("}", n)),
            ("`", repeated("`", n)),
            ("/*", repeated("/*", n)),
            ("a/", repeated("a/", n)),
        ]
        for (name, bytes) in inputs {
            for keep in [false, true] {
                let output = JavaScriptMinifier.minify(bytes, keepBangComments: keep)
                #expect(output.count <= bytes.count, "\(n) × \(name), keepBangComments \(keep)")
            }
        }

        // J4: every line break between two words stays, the last one (J6)
        // goes.
        let lines = repeated("a\n", n)
        #expect(JavaScriptMinifier.minify(lines) == Array(lines.dropLast()), "\(n) × \"a\\n\"")

        // J5: kept comments are written in order, with nothing between them.
        let bang = repeated("/*! k */", n)
        #expect(JavaScriptMinifier.minify(bang, keepBangComments: true) == bang, "\(n) × \"/*! k */\"")
    }
}
