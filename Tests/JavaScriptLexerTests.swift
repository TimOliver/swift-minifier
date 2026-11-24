import Testing
@testable import Minifier

// Helpers shared by the JavaScript lexer tests. Each token is rendered as a
// tag, `:`, and its text; `tag(_:)` below lists the tags.

private func tag(_ kind: JavaScriptToken.Kind) -> String {
    switch kind {
    case .whitespace: return "ws"
    case .lineComment: return "lc"
    case .blockComment: return "bc"
    case .hashbang: return "hb"
    case .word: return "w"
    case .privateName: return "pn"
    case .number: return "n"
    case .string: return "s"
    case .template: return "t"
    case .templateHead: return "th"
    case .templateMiddle: return "tm"
    case .templateTail: return "tt"
    case .regularExpression: return "re"
    case .punctuator: return "p"
    case .rest: return "rest"
    }
}

private func tokenize(_ bytes: [UInt8]) -> [JavaScriptToken] {
    bytes.withUnsafeBufferPointer { JavaScriptLexer.tokenize($0) }
}

private func tokens(_ source: String) -> [JavaScriptToken] {
    tokenize(Array(source.utf8))
}

private func render(_ source: String, _ list: [JavaScriptToken]) -> [String] {
    let bytes = Array(source.utf8)
    return list.map { "\(tag($0.kind)):" + String(decoding: bytes[$0.start..<$0.end], as: UTF8.self) }
}

/// Every token, rendered as `tag:text`.
func lexAll(_ source: String) -> [String] {
    render(source, tokens(source))
}

/// Only the significant tokens, rendered as `tag:text`.
func lexSignificant(_ source: String) -> [String] {
    render(source, tokens(source).filter(\.isSignificant))
}

private func singleToken(_ source: String) -> JavaScriptToken? {
    let list = tokens(source)
    return list.count == 1 ? list[0] : nil
}

private typealias Case = (input: String, expected: [String])

private let whitespaceAndCommentsCases: [Case] = [
    ("a \t\u{0B}\u{0C} b", ["w:a", "ws: \t\u{0B}\u{0C} ", "w:b"]),
    ("a// c\nb", ["w:a", "lc:// c", "ws:\n", "w:b"]),
    ("//c\rb", ["lc://c", "ws:\r", "w:b"]),
    ("a//c\u{2028}b", ["w:a", "lc://c", "rest:\u{2028}b"]),
    ("a//c\u{2029}", ["w:a", "lc://c", "rest:\u{2029}"]),
    ("a//c", ["w:a", "lc://c"]),
    ("/**/a/* b */", ["bc:/**/", "w:a", "bc:/* b */"]),
    ("a/* b", ["w:a", "rest:/* b"]),
    ("a/*/", ["w:a", "rest:/*/"]),
]

private let hashbangsCases: [Case] = [
    ("#!/usr/bin/env node\nx", ["hb:#!/usr/bin/env node", "ws:\n", "w:x"]),
    ("#!a\u{2028}b", ["hb:#!a", "rest:\u{2028}b"]),
    ("#!", ["hb:#!"]),
    (" #!x", ["ws: ", "rest:#!x"]),
    ("x\n#!y", ["w:x", "ws:\n", "rest:#!y"]),
]

private let wordsCases: [Case] = [
    ("abc $_ a1 _$9", ["w:abc", "w:$_", "w:a1", "w:_$9"]),
    ("#a.#b", ["pn:#a", "p:.", "pn:#b"]),
    ("# a", ["rest:# a"]),
    ("a @b", ["w:a", "rest:@b"]),
    ("a\u{01}b", ["w:a", "rest:\u{01}b"]),
    ("a\u{7F}", ["w:a", "rest:\u{7F}"]),
]

private let singleNumbers = [
    "1", "123", "1_000", "1.5", "1.", ".5", "1e3", "1e+3", "1E-3", "1.5e3", "1.e3",
    "0x1F", "0XFF", "0o17", "0b101", "10n", "0xFFn", "017", "08.5", "1_000n",
    "3in", "1.toString",
]

private let numbersCases: [Case] = [
    ("1..toString", ["n:1.", "p:.", "w:toString"]),
    ("1.5.toFixed", ["n:1.5", "p:.", "w:toFixed"]),
    ("1n.toString", ["n:1n", "p:.", "w:toString"]),
    ("0x1.toString", ["n:0x1", "p:.", "w:toString"]),
    ("0x1e+5", ["n:0x1e", "p:+", "n:5"]),
    ("1e+x", ["n:1e", "p:+", "w:x"]),
    (".5.5", ["n:.5", "n:.5"]),
    ("1e3.5", ["n:1e3", "n:.5"]),
    ("..5", ["p:.", "n:.5"]),
    ("...5", ["p:...", "n:5"]),
    ("a?.5:1", ["w:a", "p:?", "n:.5", "p::", "n:1"]),
    ("a?.b", ["w:a", "p:?.", "w:b"]),
    // "The lexer" (numbers), Annex B.1.1: a legacy octal literal takes no
    // fraction and no exponent, but still takes the word bytes after it.
    ("017.5", ["n:017", "n:.5"]),
    ("017.toString", ["n:017", "p:.", "w:toString"]),
    ("00.x", ["n:00", "p:.", "w:x"]),
    ("017e3", ["n:017e3"]),
    ("017e+3", ["n:017e", "p:+", "n:3"]),
    ("07", ["n:07"]),
    // A digit 8 or 9, or a `_`, makes it decimal, and `0.5` is no octal.
    ("08.5", ["n:08.5"]),
    ("09.5", ["n:09.5"]),
    ("0.5", ["n:0.5"]),
    ("0_7.5", ["n:0_7.5"]),
]

// J8.6, "Working on bytes": a non-ASCII byte or a backslash outside strings,
// templates, regular expressions and comments stops the lexer at that byte.
// A token that ends right before it is still a token.
private let nonASCIIStopCases: [Case] = [
    // A name, or part of one (§12.7).
    ("é", ["rest:é"]),
    ("x = é", ["w:x", "p:=", "rest:é"]),
    ("aé b", ["w:a", "rest:é b"]),
    ("é1", ["rest:é1"]),
    ("#é", ["rest:#é"]),
    ("#aé", ["pn:#a", "rest:é"]),
    ("1é", ["n:1", "rest:é"]),
    ("/a/gé", ["re:/a/g", "rest:é"]),
    ("a.é", ["w:a", "p:.", "rest:é"]),
    ("`${é}`", ["th:`${", "rest:é}`"]),
    // White space and line terminators (§12.2, §12.3).
    ("a\u{A0}b é", ["w:a", "rest:\u{A0}b é"]),
    ("x =\u{A0}1 .toString()", ["w:x", "p:=", "rest:\u{A0}1 .toString()"]),
    ("a\u{A0}1", ["w:a", "rest:\u{A0}1"]),
    ("#x\u{2028}1", ["pn:#x", "rest:\u{2028}1"]),
    ("1\u{A0}2", ["n:1", "rest:\u{A0}2"]),
    ("0x1\u{2028}if", ["n:0x1", "rest:\u{2028}if"]),
    ("a.\u{A0} if(x)/2", ["w:a", "p:.", "rest:\u{A0} if(x)/2"]),
    ("x=1\u{2028}if(y)/a/", ["w:x", "p:=", "n:1", "rest:\u{2028}if(y)/a/"]),
    ("{\n\u{A0}-->\n}", ["p:{", "rest:\u{A0}-->\n}"]),
    ("\u{FEFF}a", ["rest:\u{FEFF}a"]),
    // A backslash: the `\u` escape of a name (§12.7), well formed or not.
    ("\\u0061b", ["rest:\\u0061b"]),
    ("a\\u{62}c d", ["w:a", "rest:\\u{62}c d"]),
    ("#\\u0061", ["rest:#\\u0061"]),
    ("1\\u0061", ["n:1", "rest:\\u0061"]),
    ("a\\u{62", ["w:a", "rest:\\u{62"]),
    ("a\\x", ["w:a", "rest:\\x"]),
    ("x = a\\", ["w:x", "p:=", "w:a", "rest:\\"]),
    // Any byte >= 0x80 stops, valid UTF-8 or not: see `nonASCIIBytesStop`.
]

// Inside strings, templates, regular expressions and comments, non-ASCII
// bytes and backslashes are part of the token and nothing stops.
private let nonASCIIInsideCases: [Case] = [
    ("'é\\u0061' + \"\u{A0}\"", ["s:'é\\u0061'", "p:+", "s:\"\u{A0}\""]),
    ("`é${1}\u{2028}${2}ü`", ["th:`é${", "n:1", "tm:}\u{2028}${", "n:2", "tt:}ü`"]),
    ("/é\\u0061[\u{A0}]/g.x", ["re:/é\\u0061[\u{A0}]/g", "p:.", "w:x"]),
    ("a // é\u{A0}\nb /* é\u{FEFF} */ c", ["w:a", "w:b", "w:c"]),
    ("#!é\na", ["w:a"]),
]

private let singleStrings = [
    "\"a\"", "'a'", "\"a\\\"b\"", "'a\\\nb'", "'a\\\r\nb'", "'a\\\rb'", "\"a\u{2028}b\"", "''",
]

private let stringsCases: [Case] = [
    ("x = \"a\nb\"", ["w:x", "p:=", "rest:\"a\nb\""]),
    ("x = 'a\rb'", ["w:x", "p:=", "rest:'a\rb'"]),
    ("\"a", ["rest:\"a"]),
    ("'a\\", ["rest:'a\\"]),
]

private let singlePunctuators = [
    "{", "(", "[", "]", ".", "...", ";", ",", "<", ">", "<=", ">=", "==", "!=", "===", "!==",
    "+", "-", "*", "%", "**", "++", "--", "<<", ">>", ">>>", "&", "|", "^", "!", "~", "&&",
    "||", "??", "?", "?.", ":", "=", "+=", "-=", "*=", "%=", "**=", "<<=", ">>=", ">>>=",
    "&=", "|=", "^=", "&&=", "||=", "??=", "=>",
]

private let punctuatorsCases: [Case] = [
    ("a+++b", ["w:a", "p:++", "p:+", "w:b"]),
    ("a---b", ["w:a", "p:--", "p:-", "w:b"]),
    ("a>>>=b", ["w:a", "p:>>>=", "w:b"]),
    ("a==>b", ["w:a", "p:==", "p:>", "w:b"]),
    ("a!==b", ["w:a", "p:!==", "w:b"]),
    ("a..b", ["w:a", "p:.", "p:.", "w:b"]),
    ("a??=b", ["w:a", "p:??=", "w:b"]),
    ("a**=b", ["w:a", "p:**=", "w:b"]),
    ("a<!b", ["w:a", "p:<", "p:!", "w:b"]),
    ("a?.(b)", ["w:a", "p:?.", "p:(", "w:b", "p:)"]),
]

// J2: each input lexes with exactly these regular expression tokens, and no `rest`.
private let regularExpressionAfterCases: [(input: String, expressions: [String])] = [
    ("/a/", ["re:/a/"]), ("/a/gimsuyd", ["re:/a/gimsuyd"]), ("x=/a/", ["re:/a/"]),
    ("(/a/)", ["re:/a/"]), ("[/a/]", ["re:/a/"]), ("{/a/}", ["re:/a/"]), ("a,/b/", ["re:/b/"]),
    ("a?/b/:/c/", ["re:/b/", "re:/c/"]), ("!/a/", ["re:/a/"]), ("a&&/b/", ["re:/b/"]),
    ("a=>/b/", ["re:/b/"]), ("a</b/", ["re:/b/"]), ("a*/b/", ["re:/b/"]), (".../a/", ["re:/a/"]),
    (";/a/", ["re:/a/"]), ("return/a/", ["re:/a/"]), ("typeof /a/", ["re:/a/"]),
    ("case /a/:", ["re:/a/"]), ("else /a/", ["re:/a/"]), ("x in /a/", ["re:/a/"]),
    ("x instanceof /a/", ["re:/a/"]), ("new /a/", ["re:/a/"]), ("delete /a/", ["re:/a/"]),
    ("void /a/", ["re:/a/"]), ("throw /a/", ["re:/a/"]), ("extends /a/", ["re:/a/"]),
    ("default /a/", ["re:/a/"]), ("return\n/a/", ["re:/a/"]), ("if(x)/a/", ["re:/a/"]),
    ("if(x)\n/a/", ["re:/a/"]), ("while(x)/a/", ["re:/a/"]), ("for(;;)/a/", ["re:/a/"]),
    ("with(x)/a/", ["re:/a/"]), ("#!x\n/a/", ["re:/a/"]),
    // J2 "any punctuator except": compound assignments share a first byte
    // with `++`, `--` and `?.`, and must not be read as them.
    ("a+=/b/", ["re:/b/"]), ("a-=/b/", ["re:/b/"]), ("a??=/b/", ["re:/b/"]), ("a...b,/c/", ["re:/c/"]),
]

private let regularExpressionCases: [Case] = [
    ("a/ /b/", ["w:a", "p:/", "re:/b/"]),
    ("do /a/.test(x)", ["w:do", "re:/a/", "p:.", "w:test", "p:(", "w:x", "p:)"]),
    ("for await(x of y)/a/", ["w:for", "w:await", "p:(", "w:x", "w:of", "w:y", "p:)", "re:/a/"]),
    ("if((a)/b/c)/d/", ["w:if", "p:(", "p:(", "w:a", "p:)", "p:/", "w:b", "p:/", "w:c", "p:)", "re:/d/"]),
    ("`${/a/}`", ["th:`${", "re:/a/", "tt:}`"]),
]

private let regularExpressionBodyCases: [Case] = [
    ("/[/]/", ["re:/[/]/"]),
    ("/\\//", ["re:/\\//"]),
    ("/[\\]/]/", ["re:/[\\]/]/"]),
    ("/a\\/b/gi", ["re:/a\\/b/gi"]),
    ("/=/", ["re:/=/"]),
    ("/[[a]/]/v", ["re:/[[a]/", "p:]", "p:/", "w:v"]),
    ("/a/é", ["re:/a/", "rest:é"]),
    ("x=/a\nb/", ["w:x", "p:=", "rest:/a\nb/"]),
    ("/a", ["rest:/a"]),
    ("/a\u{2028}/", ["rest:/a\u{2028}/"]),
    ("/[a/\n", ["rest:/[a/\n"]),
    ("/a\\\n/", ["rest:/a\\\n/"]),
]

private let divisionCases: [Case] = [
    ("a / b / c", ["w:a", "p:/", "w:b", "p:/", "w:c"]),
    ("a/=b", ["w:a", "p:/=", "w:b"]),
    ("1/2", ["n:1", "p:/", "n:2"]),
    ("'s'/2", ["s:'s'", "p:/", "n:2"]),
    ("`t`/2", ["t:`t`", "p:/", "n:2"]),
    ("`${a}`/2", ["th:`${", "w:a", "tt:}`", "p:/", "n:2"]),
    ("/r/ /2", ["re:/r/", "p:/", "n:2"]),
    ("a[0]/2", ["w:a", "p:[", "n:0", "p:]", "p:/", "n:2"]),
    ("f(x)/2", ["w:f", "p:(", "w:x", "p:)", "p:/", "n:2"]),
    ("(a)/b/c", ["p:(", "w:a", "p:)", "p:/", "w:b", "p:/", "w:c"]),
    ("a.if(x)/2", ["w:a", "p:.", "w:if", "p:(", "w:x", "p:)", "p:/", "n:2"]),
    ("await(x)/2", ["w:await", "p:(", "w:x", "p:)", "p:/", "n:2"]),
    ("typeof(x)/2", ["w:typeof", "p:(", "w:x", "p:)", "p:/", "n:2"]),
    ("a.return/2", ["w:a", "p:.", "w:return", "p:/", "n:2"]),
    ("a?.in/2", ["w:a", "p:?.", "w:in", "p:/", "n:2"]),
    ("this.#x/2", ["w:this", "p:.", "pn:#x", "p:/", "n:2"]),
    ("a /* c */ / b", ["w:a", "p:/", "w:b"]),
]

private let divisionWords = ["this", "null", "true", "false", "let", "async", "static", "get", "from"]

// J2, J8.1: `rest` starts at the uncertain `/`.
private let uncertainSlashCases: [Case] = [
    ("{}/a/", ["p:{", "p:}", "rest:/a/"]),
    ("a++/b/", ["w:a", "p:++", "rest:/b/"]),
    ("a--/b", ["w:a", "p:--", "rest:/b"]),
    ("a\n/b/", ["w:a", "rest:/b/"]),
    ("f()\n/2", ["w:f", "p:(", "p:)", "rest:/2"]),
    ("a/*\n*//b", ["w:a", "rest:/b"]),
    ("a.b\n/2", ["w:a", "p:.", "w:b", "rest:/2"]),
    ("yield /a/", ["w:yield", "rest:/a/"]),
    ("await/a/", ["w:await", "rest:/a/"]),
    ("x of/a/", ["w:x", "w:of", "rest:/a/"]),
    ("a./b/", ["w:a", "p:.", "rest:/b/"]),
    ("a?./b/", ["w:a", "p:?.", "rest:/b/"]),
]

private let uncertainWords = ["super", "break", "continue", "debugger", "var", "function", "class", "if", "import"]

private let bracketsCases: [Case] = [
    ("(}", ["p:(", "rest:}"]),
    ("{)", ["p:{", "rest:)"]),
    (")", ["rest:)"]),
    ("}", ["rest:}"]),
    ("(]", ["p:(", "p:]"]),
    ("({})", ["p:(", "p:{", "p:}", "p:)"]),
    ("`${(}`", ["th:`${", "p:(", "rest:}`"]),
]

private let templatesCases: [Case] = [
    ("`a`", ["t:`a`"]),
    ("`a${b}c`", ["th:`a${", "w:b", "tt:}c`"]),
    ("`a${b}c${d}e`", ["th:`a${", "w:b", "tm:}c${", "w:d", "tt:}e`"]),
    ("`${`${a}`}`", ["th:`${", "th:`${", "w:a", "tt:}`", "tt:}`"]),
    ("`${{}}`", ["th:`${", "p:{", "p:}", "tt:}`"]),
    ("`${\"}\"}`", ["th:`${", "s:\"}\"", "tt:}`"]),
    ("`\\``", ["t:`\\``"]),
    ("`\\${a}`", ["t:`\\${a}`"]),
    ("`$a$`", ["t:`$a$`"]),
    ("`a\nb`", ["t:`a\nb`"]),
    ("`a", ["rest:`a"]),
    ("`${a", ["th:`${", "w:a"]),
    ("`${a}b", ["th:`${", "w:a", "rest:}b"]),
]

private let htmlLikeCommentsCases: [Case] = [
    ("x-->0", ["w:x", "p:--", "p:>", "n:0"]),
    ("a /* c */ -->b", ["w:a", "p:--", "p:>", "w:b"]),
    ("a\n--b", ["w:a", "p:--", "w:b"]),
    ("-->x", ["rest:-->x"]),
    ("a\n-->b", ["w:a", "rest:-->b"]),
    ("a/*\n*/-->b", ["w:a", "rest:-->b"]),
    ("#!x\n-->y", ["rest:-->y"]),
    ("a<!--b", ["w:a", "rest:<!--b"]),
    ("<!--", ["rest:<!--"]),
    ("a<!-b", ["w:a", "p:<", "p:!", "p:-", "w:b"]),
]

/// Whether the tokens of `bytes` are contiguous from 0 to the end, none is
/// empty, and a `rest` token comes only last.
private func coversTheInput(_ bytes: [UInt8]) -> Bool {
    let list = tokenize(bytes)
    var position = 0
    for (index, token) in list.enumerated() {
        guard token.start == position, token.end > token.start else { return false }
        if token.kind == .rest, index != list.count - 1 { return false }
        position = token.end
    }
    return position == bytes.count
}

private func repeated(_ piece: String, _ count: Int) -> [UInt8] {
    Array(String(repeating: piece, count: count).utf8)
}

struct JavaScriptLexerTests {
    // J2, ECMA-262 §12.2 to §12.4
    @Test func whitespaceAndComments() {
        for (input, expected) in whitespaceAndCommentsCases {
            #expect(lexAll(input) == expected, "input: \(input.debugDescription)")
        }
    }

    // J7/J2 helper: §12.3 line terminators decide hasLineBreak
    @Test func lineBreakFlag() {
        for input in [" \t", "/* a */", "/*é*/", "/*\u{2027}*/", "/*\u{202A}*/"] {
            #expect(singleToken(input)?.hasLineBreak == false, "input: \(input.debugDescription)")
        }
        for input in ["\n", "\r", " \r\n ", "/*\n*/", "/*\r*/", "/*\u{2028}*/", "/*\u{2029}*/"] {
            #expect(singleToken(input)?.hasLineBreak == true, "input: \(input.debugDescription)")
        }
    }

    // ECMA-262 §12.5
    @Test func hashbang() {
        for (input, expected) in hashbangsCases {
            #expect(lexAll(input) == expected, "input: \(input.debugDescription)")
        }
    }

    // ECMA-262 §12.7, J8.4
    @Test func wordsAndPrivateNames() {
        for (input, expected) in wordsCases {
            #expect(lexSignificant(input) == expected, "input: \(input.debugDescription)")
        }
    }

    // ECMA-262 §12.9.3
    @Test func numbers() {
        for input in singleNumbers {
            #expect(lexAll(input) == ["n:" + input], "input: \(input.debugDescription)")
        }
        for (input, expected) in numbersCases {
            #expect(lexSignificant(input) == expected, "input: \(input.debugDescription)")
        }
    }

    // J8.6, ECMA-262 §12.2, §12.3 and §12.7
    @Test func nonASCIIAndBackslashStop() {
        for (input, expected) in nonASCIIStopCases {
            #expect(lexSignificant(input) == expected, "input: \(input.debugDescription)")
        }
        for (input, expected) in nonASCIIInsideCases {
            #expect(lexSignificant(input) == expected, "input: \(input.debugDescription)")
        }
    }

    // J8.6: every byte from 0x80 to 0xFF stops the lexer where it stands,
    // at the start of the input and after a word, a number and a punctuator.
    @Test func nonASCIIBytesStop() {
        for byte in UInt8(0x80)...UInt8(0xFF) {
            for prefix in ["", "a", "a ", "1", "x=", "#a", "/r/g"] {
                let bytes = Array(prefix.utf8) + [byte, UInt8(ascii: "1"), UInt8(ascii: " ")]
                let last = tokenize(bytes).last
                #expect(last?.kind == .rest, "prefix \(prefix.debugDescription), byte \(byte)")
                #expect(last?.start == prefix.utf8.count, "prefix \(prefix.debugDescription), byte \(byte)")
            }
        }
    }

    // ECMA-262 §12.9.4
    @Test func strings() {
        for input in singleStrings {
            #expect(lexAll(input) == ["s:" + input], "input: \(input.debugDescription)")
        }
        for (input, expected) in stringsCases {
            #expect(lexSignificant(input) == expected, "input: \(input.debugDescription)")
        }
    }

    // ECMA-262 §12.8
    @Test func punctuators() {
        for input in singlePunctuators {
            #expect(lexAll(input) == ["p:" + input], "input: \(input.debugDescription)")
        }
        for (input, expected) in punctuatorsCases {
            #expect(lexSignificant(input) == expected, "input: \(input.debugDescription)")
        }
    }

    // J2, ECMA-262 §12.9.5: where a regular expression follows
    @Test func regularExpressionAfter() {
        for (input, expressions) in regularExpressionAfterCases {
            let list = lexSignificant(input)
            #expect(list.filter { $0.hasPrefix("re:") } == expressions, "input: \(input.debugDescription)")
            #expect(!list.contains { $0.hasPrefix("rest:") }, "input: \(input.debugDescription), got \(list)")
        }
        for (input, expected) in regularExpressionCases {
            #expect(lexSignificant(input) == expected, "input: \(input.debugDescription)")
        }
    }

    // ECMA-262 §12.9.5, J8.2
    @Test func regularExpressionBodies() {
        for (input, expected) in regularExpressionBodyCases {
            #expect(lexSignificant(input) == expected, "input: \(input.debugDescription)")
        }
    }

    // J2: division after a token that ends an expression, on the same line
    @Test func division() {
        for (input, expected) in divisionCases {
            #expect(lexSignificant(input) == expected, "input: \(input.debugDescription)")
        }
        for word in divisionWords {
            #expect(lexSignificant(word + "/2") == ["w:" + word, "p:/", "n:2"], "word: \(word)")
        }
    }

    // J2, J8.1: an uncertain `/` stops the lexer
    @Test func uncertainSlash() {
        for (input, expected) in uncertainSlashCases {
            #expect(lexSignificant(input) == expected, "input: \(input.debugDescription)")
        }
        for word in uncertainWords {
            #expect(lexSignificant(word + "/a/") == ["w:" + word, "rest:/a/"], "word: \(word)")
        }
    }

    // J8.5
    @Test func brackets() {
        for (input, expected) in bracketsCases {
            #expect(lexSignificant(input) == expected, "input: \(input.debugDescription)")
        }
    }

    // ECMA-262 §12.9.6, J8.2
    @Test func templates() {
        for (input, expected) in templatesCases {
            #expect(lexSignificant(input) == expected, "input: \(input.debugDescription)")
        }
    }

    // J7, ECMA-262 Annex B.1.1, J8.3
    @Test func htmlLikeComments() {
        for (input, expected) in htmlLikeCommentsCases {
            #expect(lexSignificant(input) == expected, "input: \(input.debugDescription)")
        }
    }

    // Linear time and an explicit stack: deep nesting must not recurse or stall.
    @Test(.timeLimit(.minutes(1))) func hostileInput() {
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
            #expect(coversTheInput(bytes), "\(n) × \(name)")
        }
    }

    @Test func tokensCoverTheInput() {
        var inputs: [String] = []
        let tables: [[Case]] = [
            whitespaceAndCommentsCases, hashbangsCases, wordsCases, numbersCases, stringsCases,
            punctuatorsCases, regularExpressionCases, regularExpressionBodyCases, divisionCases,
            uncertainSlashCases, bracketsCases, templatesCases,
            htmlLikeCommentsCases, nonASCIIStopCases, nonASCIIInsideCases,
        ]
        for table in tables {
            inputs += table.map { $0.input }
        }
        inputs += singleNumbers + singleStrings + singlePunctuators
        inputs += regularExpressionAfterCases.map { $0.input }
        inputs += divisionWords.map { $0 + "/2" } + uncertainWords.map { $0 + "/a/" }
        // The inputs of lineBreakFlag, and a few words.
        inputs += [" \t", "/* a */", "/*é*/", "/*\u{2027}*/", "/*\u{202A}*/"]
        inputs += ["\n", "\r", " \r\n ", "/*\n*/", "/*\r*/", "/*\u{2028}*/", "/*\u{2029}*/"]
        inputs += ["a", "$1", "#a"]
        for input in inputs {
            #expect(coversTheInput(Array(input.utf8)), "input: \(input.debugDescription)")
        }

        // Random bytes, weighted towards the bytes that matter. The first
        // seed and a second one draw from the original single-byte alphabet,
        // unchanged. A third adds U+2028 and U+2029 as whole three-byte
        // entries, so they land inside comments, regular expressions and code.
        let alphabet = Array("\"'`/\\*#!<>-+=.?(){}[]$_ \n\r\tax1e".utf8).map { [$0] }
        let separators: [[UInt8]] = [[0xE2, 0x80, 0xA8], [0xE2, 0x80, 0xA9]]
        let runs: [(seed: UInt64, pieces: [[UInt8]])] = [
            (0x4A53_4C45, alphabet), (0x4A53_5432, alphabet), (0x4A53_4C53, alphabet + separators),
        ]
        for (seed, pieces) in runs {
            var rng = SplitMix64(seed: seed)
            for _ in 0..<5_000 {
                let length = rng.next(below: 65)
                var bytes: [UInt8] = []
                for _ in 0..<length {
                    if rng.next(below: 2) == 0 {
                        bytes += pieces[rng.next(below: pieces.count)]
                    } else {
                        bytes.append(UInt8(rng.next(below: 256)))
                    }
                }
                #expect(coversTheInput(bytes), "bytes: \(bytes)")
            }
        }
    }
}
