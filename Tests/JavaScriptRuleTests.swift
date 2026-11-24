import Testing
@testable import Minifier

/// A meaning token as (kind, bytes): what must survive minification.
struct JavaScriptMeaningToken: Equatable {
    let kind: JavaScriptToken.Kind
    let bytes: [UInt8]
}

/// Significant tokens plus the hashbang, after dropping a leading byte order mark.
///
/// An input that stops (J8) must stop at the same place once minified, with
/// the same bytes from where the copy starts: the end of the last significant
/// token, or the hashbang line and its line break, or the very start. So the
/// `rest` token's bytes here begin there, and hold the gap before the stop.
/// (The lexer's own `rest` token begins later, at the byte that stopped it,
/// which would hide a gap lost between `a` and a non-ASCII byte.)
func javaScriptMeaningTokens(_ source: String) -> [JavaScriptMeaningToken] {
    var source = source
    return source.withUTF8 { whole in
        let buffer = startsWithByteOrderMark(whole) ? UnsafeBufferPointer(rebasing: whole[3...]) : whole
        var tokens: [JavaScriptMeaningToken] = []
        var copyStart = 0
        for token in JavaScriptLexer.tokenize(buffer) {
            guard token.isSignificant || token.kind == .hashbang else { continue }
            if token.kind == .rest {
                tokens.append(JavaScriptMeaningToken(kind: .rest, bytes: Array(buffer[copyStart...])))
                continue
            }
            tokens.append(JavaScriptMeaningToken(kind: token.kind, bytes: Array(buffer[token.start..<token.end])))
            copyStart = token.end
            if token.kind == .hashbang, copyStart < buffer.count {
                // J6: the line break after the hashbang line (LF, CR or CR LF)
                // is written as `\n`, so it isn't part of the copy.
                if buffer[copyStart] == 0x0D {
                    copyStart += 1
                    if copyStart < buffer.count, buffer[copyStart] == 0x0A { copyStart += 1 }
                } else if buffer[copyStart] == 0x0A {
                    copyStart += 1
                }
            }
        }
        return tokens
    }
}

/// The gap before one significant token.
struct JavaScriptGap: Equatable {
    /// A line break lies in the gap: LF or CR in whitespace, or a block
    /// comment that holds a line break.
    let hasLineBreak: Bool
    /// J4 (`keepsLineBreak`) holds for the previous significant token and this
    /// one. False for the first token.
    let keepsLineBreak: Bool
}

/// For each significant token up to, but not including, a `rest` token: the
/// gap before it. A leading byte order mark is dropped first.
func javaScriptGaps(_ source: String) -> [JavaScriptGap] {
    var source = source
    return source.withUTF8 { whole in
        let buffer = startsWithByteOrderMark(whole) ? UnsafeBufferPointer(rebasing: whole[3...]) : whole
        var gaps: [JavaScriptGap] = []
        var previous: JavaScriptToken? = nil
        var lineBreak = false
        for token in JavaScriptLexer.tokenize(buffer) {
            switch token.kind {
            case .rest:
                return gaps
            case .whitespace, .blockComment:
                if token.hasLineBreak { lineBreak = true }
            case .lineComment, .hashbang:
                break
            default:
                let keeps = previous?.keepsLineBreak(before: token, in: buffer) ?? false
                gaps.append(JavaScriptGap(hasLineBreak: lineBreak, keepsLineBreak: keeps))
                previous = token
                lineBreak = false
            }
        }
        return gaps
    }
}

/// J4 seen from the outside, for an input and its output whose meaning tokens
/// are equal: for every token after the first, a line break J4 keeps is still
/// there, and no line break appears where there was none. Nil when it holds.
func javaScriptLineBreakProblem(input: String, output: String) -> String? {
    let before = javaScriptGaps(input)
    let after = javaScriptGaps(output)
    guard before.count == after.count else {
        return "the input has \(before.count) tokens before any stop, the output \(after.count)"
    }
    for index in before.indices.dropFirst() {
        if before[index].hasLineBreak && before[index].keepsLineBreak && !after[index].hasLineBreak {
            return "the line break before token \(index) was dropped"
        }
        if !before[index].hasLineBreak && after[index].hasLineBreak {
            return "a line break appeared before token \(index)"
        }
    }
    return nil
}

/// The block comment tokens of `source` (after a leading byte order mark), in
/// order, and whether its tokens end in `rest`.
func javaScriptComments(_ source: String) -> (comments: [[UInt8]], stops: Bool) {
    var source = source
    return source.withUTF8 { whole in
        let buffer = startsWithByteOrderMark(whole) ? UnsafeBufferPointer(rebasing: whole[3...]) : whole
        var comments: [[UInt8]] = []
        var stops = false
        for token in JavaScriptLexer.tokenize(buffer) {
            if token.kind == .blockComment || token.kind == .lineComment {
                comments.append(Array(buffer[token.start..<token.end]))
            }
            if token.kind == .rest { stops = true }
        }
        return (comments, stops)
    }
}

/// J5 seen from the outside. In keep mode, the `/*!` comments of the input and
/// the output are the same, in order. In drop mode, an input that doesn't stop
/// gives an output with no comments at all. Nil when it holds.
func javaScriptCommentProblem(input: String, output: String, keepBangComments: Bool) -> String? {
    let before = javaScriptComments(input)
    let after = javaScriptComments(output)
    if keepBangComments {
        func bang(_ list: [[UInt8]]) -> [[UInt8]] {
            list.filter { $0.count >= 3 && $0[0] == 0x2F && $0[1] == 0x2A && $0[2] == 0x21 }
        }
        if bang(before.comments) != bang(after.comments) {
            return "the kept comments differ from the input's /*! comments"
        }
    } else if !before.stops && !after.comments.isEmpty {
        return "the output still holds comments"
    }
    return nil
}

/// Output equals `expected`; minifying the output again changes nothing; the output is no longer
/// than the input; and its meaning tokens equal the input's.
func expectJavaScript(_ input: String, _ expected: String, keepBangComments: Bool = false,
                      sourceLocation: SourceLocation = #_sourceLocation) {
    let output = JavaScriptMinifier.minify(input, keepBangComments: keepBangComments)
    #expect(output == expected, "input: \(input.debugDescription)", sourceLocation: sourceLocation)
    #expect(JavaScriptMinifier.minify(output, keepBangComments: keepBangComments) == output,
            "running it twice changed the output", sourceLocation: sourceLocation)
    #expect(output.utf8.count <= input.utf8.count, sourceLocation: sourceLocation)
    let sameTokens = javaScriptMeaningTokens(output) == javaScriptMeaningTokens(input)
    #expect(sameTokens, "the output's tokens differ from the input's", sourceLocation: sourceLocation)
    if sameTokens, let problem = javaScriptLineBreakProblem(input: input, output: output) {
        Issue.record("\(problem); input: \(input.debugDescription)", sourceLocation: sourceLocation)
    }
    if let problem = javaScriptCommentProblem(input: input, output: output,
                                              keepBangComments: keepBangComments) {
        Issue.record("\(problem); input: \(input.debugDescription)", sourceLocation: sourceLocation)
    }
}

struct JavaScriptRuleTests {
    // J1 (tokens copied byte for byte) and J3 (tokens that would merge stay
    // apart), ECMA-262 §12.7 to §12.9.
    @Test func tokensAndSeparators() {
        expectJavaScript("var a = 1 ;", "var a=1;")
        expectJavaScript("function f ( a , b ) { return a + b ; }", "function f(a,b){return a+b;}")
        expectJavaScript("if (a) { b ( ) ; }", "if(a){b();}")
        expectJavaScript("a + +b", "a+ +b")
        expectJavaScript("a - -b", "a- -b")
        expectJavaScript("a + ++b", "a+ ++b")
        expectJavaScript("a++ + b", "a+++b")
        expectJavaScript("a-- - b", "a---b")
        expectJavaScript("x = -1", "x=-1")
        expectJavaScript("a !== -1", "a!==-1")
        expectJavaScript("a && !b", "a&&!b")
        expectJavaScript("a < !b", "a< !b")
        expectJavaScript("a < ! --b", "a< ! --b")
        expectJavaScript("a<! --b", "a<! --b")
        expectJavaScript("a-- > b", "a-- >b")
        expectJavaScript("x --> 0", "x-->0")
        expectJavaScript("a ? .5 : 1", "a?.5:1")
        expectJavaScript("1 .toString()", "1 .toString()")
        expectJavaScript("a / /b/", "a/ /b/")
        expectJavaScript("/a/ / 2", "/a/ /2")
        expectJavaScript("/a/ in x", "/a/ in x")
        expectJavaScript("return /a/", "return/a/")
        expectJavaScript("return \"s\"", "return\"s\"")
        expectJavaScript("typeof x", "typeof x")
        expectJavaScript("x = a ? b : c", "x=a?b:c")
        expectJavaScript("a . b ?. c", "a.b?.c")
        expectJavaScript("`a ${ b + c } d`", "`a ${b+c} d`")
        expectJavaScript("x = \"a  b\" + /a  b/ + `a  b`", "x=\"a  b\"+/a  b/+`a  b`")
        expectJavaScript("x = a /* c */ + b // d", "x=a+b")
        expectJavaScript("a /* c */ b", "a b")
        expectJavaScript("a/**/b", "a b")
        expectJavaScript("1e +5", "1e +5")
        // Three tokens that would read as one or two (J3.2, J3.3).
        expectJavaScript("x = 1e+ 5", "x=1e+ 5")
        expectJavaScript("x = 1e- 5", "x=1e- 5")
        expectJavaScript("x = 1e + 5", "x=1e +5")
        expectJavaScript("x = [.. .5]", "x=[.. .5]")
        expectJavaScript("x = a + 5 - 1", "x=a+5-1")
        expectJavaScript("1 + 5", "1+5")
    }

    // J4: line breaks that may end a statement stay (ECMA-262 §12.10).
    @Test func lineBreaks() {
        expectJavaScript("a\nb", "a\nb")
        expectJavaScript("a\r\nb", "a\nb")
        expectJavaScript("a\n\n\n  b", "a\nb")
        expectJavaScript("a;\nb", "a;b")
        expectJavaScript("a,\nb", "a,b")
        expectJavaScript("{\na\n}", "{a}")
        expectJavaScript("a()\n  .then()", "a().then()")
        expectJavaScript("a\n? b\n: c", "a?b:c")
        expectJavaScript("a\n&& b", "a&&b")
        expectJavaScript("a\n= b", "a=b")
        expectJavaScript("f(\na\n)", "f(a)")
        expectJavaScript("[\n1,\n2\n]", "[1,2]")
        expectJavaScript("a +\nb", "a+b")
        expectJavaScript("a +\n+b", "a+ +b")
        expectJavaScript("x = 1\n.toString()", "x=1 .toString()")
        expectJavaScript("x =>\n  y", "x=>y")
        expectJavaScript("a = {}\n;", "a={};")
        expectJavaScript("`${\na\n}`", "`${a}`")
        expectJavaScript("a\n+b", "a\n+b")
        expectJavaScript("var x\n+1", "var x\n+1")
        expectJavaScript("import \"a\"\n-1", "import\"a\"\n-1")
        expectJavaScript("return\nx", "return\nx")
        expectJavaScript("return\n+x", "return\n+x")
        expectJavaScript("a\n++b", "a\n++b")
        expectJavaScript("a++\nb", "a++\nb")
        expectJavaScript("a\n(b)", "a\n(b)")
        expectJavaScript("a\n[b]", "a\n[b]")
        expectJavaScript("a\n`t`", "a\n`t`")
        expectJavaScript("(a)\n=> b", "(a)\n=>b")
        expectJavaScript("async\nfunction f(){}", "async\nfunction f(){}")
        expectJavaScript("using\nx = y", "using\nx=y")
        expectJavaScript("a\nin b", "a\nin b")
        expectJavaScript("class A{x\n*g(){}}", "class A{x\n*g(){}}")
        expectJavaScript("class A {\n  x\n  [y] = 1\n}", "class A{x\n[y]=1}")
        expectJavaScript("if (a)\n  b()\nelse\n  c()", "if(a)\nb()\nelse\nc()")
        expectJavaScript("if (a) { } else\n{ }", "if(a){}else\n{}")
        expectJavaScript("function f(){}\nf()", "function f(){}\nf()")
        expectJavaScript("a // c\nb", "a\nb")
        expectJavaScript("a // c", "a")
        expectJavaScript("a /* x\n y */ b", "a\nb")
        expectJavaScript("a /*\n*/ + b", "a\n+b")
        expectJavaScript("a\n/* c */\nb", "a\nb")
    }

    // J5: comments are dropped, and `/*! … */` kept on request.
    @Test func bangComments() {
        expectJavaScript("/*! k */ a", "/*! k */a", keepBangComments: true)
        expectJavaScript("/*! k */ a", "a")
        expectJavaScript("a /*! k */ b", "a/*! k */b", keepBangComments: true)
        expectJavaScript("a /* c */ /*! k */ b", "a/*! k */b", keepBangComments: true)
        expectJavaScript("a\n/*! k */\nb", "a/*! k */\nb", keepBangComments: true)
        expectJavaScript("a;\n/*! k */\nb", "a;/*! k */b", keepBangComments: true)
        expectJavaScript("a /*! k\n */ b", "a/*! k\n */b", keepBangComments: true)
        expectJavaScript("a / /*! k */ b", "a/ /*! k */b", keepBangComments: true)
        expectJavaScript("a + /*! k */ +b", "a+/*! k */+b", keepBangComments: true)
        expectJavaScript("/r//*! k */b", "/r//*! k */b", keepBangComments: true)
        expectJavaScript("/r/ /*! k */ b", "/r//*! k */b", keepBangComments: true)
        expectJavaScript("/*! a */ /*! b */ x", "/*! a *//*! b */x", keepBangComments: true)
        expectJavaScript("a\n/*! k */\n", "a/*! k */", keepBangComments: true)
        expectJavaScript("a  /*! k", "a  /*! k", keepBangComments: true)
    }

    // J6: the start and the end of the file (ECMA-262 §12.5 hashbang).
    @Test func startAndEnd() {
        expectJavaScript("", "")
        expectJavaScript(" a ", "a")
        expectJavaScript("\n\n", "")
        expectJavaScript("// c", "")
        expectJavaScript("\u{FEFF} a + b", "\u{FEFF}a+b")
        expectJavaScript("#!/usr/bin/env node\n\nlet a = 1", "#!/usr/bin/env node\nlet a=1")
        expectJavaScript("#!x", "#!x")
        expectJavaScript("#!x\n", "#!x\n")
        expectJavaScript("#!x\r\n\r\na", "#!x\na")
        expectJavaScript("\u{FEFF}#!x\n a", "\u{FEFF}#!x\na")
        expectJavaScript("#!x\n/a/.test(b)", "#!x\n/a/.test(b)")
        expectJavaScript("#!x\n/*! k */\na", "#!x\n/*! k */a", keepBangComments: true)
        // A U+FEFF that isn't the very first thing stops the lexer (J8.6), and
        // what stood before it stays, so it never moves to the start to be
        // read as a byte order mark next time.
        expectJavaScript(" \u{FEFF} a  b", " \u{FEFF} a  b")
        expectJavaScript("/* c */\u{FEFF}a  b", "/* c */\u{FEFF}a  b")
        expectJavaScript("/*! k */\u{FEFF}a  b", "/*! k */\u{FEFF}a  b", keepBangComments: true)
        expectJavaScript("\u{FEFF} \u{FEFF}a  b", "\u{FEFF} \u{FEFF}a  b")
        expectJavaScript("\u{FEFF}\u{FEFF}a  b", "\u{FEFF}\u{FEFF}a  b")
        // After a hashbang line, copying starts after its line break.
        expectJavaScript("#!x\n \u{FEFF}a  b", "#!x\n \u{FEFF}a  b")
        expectJavaScript("#!x\r\n \u{FEFF}a  b", "#!x\n \u{FEFF}a  b")
        expectJavaScript("#!x\u{2028} a  b", "#!x\u{2028} a  b")
        expectJavaScript("#!x\u{2029}", "#!x\u{2029}")
    }

    // J8: from the end of the last significant token before the trouble,
    // everything is copied as written.
    @Test func restIsCopied() {
        expectJavaScript("a = b\n/hi/g.exec(c)", "a=b\n/hi/g.exec(c)")
        expectJavaScript("x = { }  / 2 ;  y  =  1", "x={}  / 2 ;  y  =  1")
        expectJavaScript("a  =  1 ;  i++ / 2 ;  b  =  2", "a=1;i++ / 2 ;  b  =  2")
        expectJavaScript("a = 1 ; s = \"abc\n d = 2", "a=1;s= \"abc\n d = 2")
        expectJavaScript("a  +  b /* c", "a+b /* c")
        expectJavaScript("a  <!-- b  c", "a  <!-- b  c")
        expectJavaScript("a ;\n--> b  c", "a;\n--> b  c")
        expectJavaScript("f ( ) }  a  b", "f() }  a  b")
        expectJavaScript("@dec  class A { }", "@dec  class A { }")
        expectJavaScript("a = 1 ; @dec  class A { }", "a=1; @dec  class A { }")
        expectJavaScript("yield /a/ ;  b  c", "yield /a/ ;  b  c")
        expectJavaScript("/* c */  /a", "/* c */  /a")
    }

    // J8.6, "Working on bytes": a non-ASCII byte or a backslash outside
    // strings, templates, regular expressions and comments stops the lexer,
    // whether it's part of a name (ECMA-262 §12.7) or white space or a line
    // terminator (§12.2, §12.3). Everything from the end of the last
    // significant token before it is copied as written.
    @Test func nonASCIIStops() {
        // A name.
        expectJavaScript("é = 1 ;  ü", "é = 1 ;  ü")
        expectJavaScript("a = 1 ;  é = 2 ;  b  =  3", "a=1;  é = 2 ;  b  =  3")
        expectJavaScript("a  =  bé ;  c  =  1", "a=bé ;  c  =  1")
        expectJavaScript("x . é  =  1", "x. é  =  1")
        expectJavaScript("f ( 1 ,  é ,  2 )", "f(1,  é ,  2 )")
        expectJavaScript("`${ a }${  é  }`", "`${a}${  é  }`")
        expectJavaScript("é / 2 ;  a  b", "é / 2 ;  a  b")
        expectJavaScript("é  return  /a  b/", "é  return  /a  b/")
        // White space and line terminators.
        expectJavaScript("x =\u{A0}1 .toString()", "x=\u{A0}1 .toString()")
        expectJavaScript("x =\u{A0}1.\ny()", "x=\u{A0}1.\ny()")
        expectJavaScript("x =\u{A0}1. in y", "x=\u{A0}1. in y")
        expectJavaScript("x =\u{A0}1e +5", "x=\u{A0}1e +5")
        expectJavaScript("x =\u{A0}1 .5", "x=\u{A0}1 .5")
        expectJavaScript("x =\u{A0}1./*! k */in / a  b /.test(y)", "x=\u{A0}1./*! k */in / a  b /.test(y)",
                         keepBangComments: true)
        expectJavaScript("x = 1\u{2028}if (y)  / a  b /.test(z)", "x=1\u{2028}if (y)  / a  b /.test(z)")
        expectJavaScript("a .\u{A0} if (x)  / 2  //  c", "a.\u{A0} if (x)  / 2  //  c")
        expectJavaScript("a // c\u{2028}b  c", "a // c\u{2028}b  c")
        // A `-->` after hidden white space stays first on its line (J7).
        expectJavaScript("{\n\u{A0}-->\n}", "{\n\u{A0}-->\n}")
        expectJavaScript("{\n\u{A0} -->\n}", "{\n\u{A0} -->\n}")
        expectJavaScript("x = \n\u{E9}", "x= \n\u{E9}")
        expectJavaScript("{\n/* c */\u{A0}-->", "{\n/* c */\u{A0}-->")
        expectJavaScript("{\n/*! k */\u{A0}-->", "{\n/*! k */\u{A0}-->", keepBangComments: true)
        // A backslash: a name written with an escape.
        expectJavaScript("a  \\u0062  c", "a  \\u0062  c")
        expectJavaScript("\\u{61}  b", "\\u{61}  b")
        expectJavaScript("x = a\\u{62}  +  1", "x=a\\u{62}  +  1")
        expectJavaScript("this . #\\u0061  +  1", "this. #\\u0061  +  1")
    }

    // The checks behind `expectJavaScript` and the fuzz test see a gap lost
    // right before a stop. The lexer ends a word at a non-ASCII byte, so by
    // its tokens alone `a  é` and `aé` would look the same.
    @Test func meaningTokensHoldTheGapBeforeAStop() {
        let pairs = [
            ("a  é", "aé"), ("a\né", "aé"), ("return\né", "returné"), ("a\n\u{A0}-->x", "a\u{A0}-->x"),
            ("x = 1\n\u{2028}y", "x=1\u{2028}y"), ("a /* c */ é", "a é"), ("a\n/b/", "a/b/"),
            ("#!x\n  é", "#!x\né"), ("  é", "é"),
        ]
        for (input, wrong) in pairs {
            #expect(javaScriptMeaningTokens(input) != javaScriptMeaningTokens(wrong),
                    "input: \(input.debugDescription)")
        }
        // The line break after a hashbang line isn't part of the copy (J6).
        #expect(javaScriptMeaningTokens("#!x\r\n é") == javaScriptMeaningTokens("#!x\n é"))
    }

    // "Working on bytes": inside strings, templates, regular expressions and
    // comments, non-ASCII bytes and backslashes stop nothing.
    @Test func nonASCIIInsideTokensAndComments() {
        expectJavaScript("x = 'é\\u0061'  +  `ü ${ a } \u{2028}`  +  /é\\u0061[\u{A0}]/g  // é\n;  y  =  1",
                         "x='é\\u0061'+`ü ${a} \u{2028}`+/é\\u0061[\u{A0}]/g;y=1")
        expectJavaScript("a /* é\u{FEFF} */ + b", "a+b")
        expectJavaScript("a /* \u{2028} */ b", "a\nb")
        expectJavaScript("a /*! é */ + b", "a/*! é */+b", keepBangComments: true)
        expectJavaScript("#!é\n a  +  b", "#!é\na+b")
        expectJavaScript("x = \"\u{2028}\"  +  1", "x=\"\u{2028}\"+1")
    }

    // "The lexer" (numbers), J3.2, ECMA-262 Annex B.1.1: a legacy octal
    // literal takes no fraction, so a `.` after it is member access.
    @Test func legacyOctalNumbers() {
        expectJavaScript("x = 017. in / a /1 .x", "x=017.in/a/1 .x")
        expectJavaScript("017 .toString()", "017 .toString()")
        expectJavaScript("017.toString()", "017.toString()")
    }

    // The byte overload without contiguous storage takes the copying path,
    // and gives the same bytes as an array does.
    @Test func nonContiguousBytes() {
        for input in ["a + b", "\u{FEFF}#!x\n a\n/*! k */ ++b", "x = { }  / 2", ""] {
            let bytes = Array(input.utf8)
            let lazy = bytes.lazy.map { $0 }
            #expect(lazy.withContiguousStorageIfAvailable { _ in true } == nil)
            for keep in [false, true] {
                #expect(JavaScriptMinifier.minify(lazy, keepBangComments: keep)
                        == JavaScriptMinifier.minify(bytes, keepBangComments: keep),
                        "input: \(input.debugDescription), keepBangComments \(keep)")
            }
        }
    }
}
