import Testing
@testable import Minifier

func expectCSS(_ input: String, _ expected: String, keepBangComments: Bool = false,
               sourceLocation: SourceLocation = #_sourceLocation) {
    let output = CSSMinifier.minify(input, keepBangComments: keepBangComments)
    #expect(output == expected, sourceLocation: sourceLocation)
    #expect(CSSMinifier.minify(output, keepBangComments: keepBangComments) == output,
            "running it twice changed the output", sourceLocation: sourceLocation)
    #expect(output.utf8.count <= input.utf8.count, sourceLocation: sourceLocation)
    // Meaning: the output re-tokenizes to the same significant tokens as the
    // input (none merged, split, lost or invented), apart from the semicolons
    // R8 may drop: those directly before a `}`.
    #expect(meaningTokens(output) == meaningTokens(input),
            "the output's tokens differ from the input's", sourceLocation: sourceLocation)
}

/// A significant token as (kind, bytes).
struct MeaningToken: Equatable {
    let kind: CSSToken.Kind
    let bytes: [UInt8]
}

/// The significant tokens of `css` with the real tokenizer: everything except
/// whitespace and comments (an unclosed comment counts), minus each semicolon
/// whose next significant token is a `}`. A run of semicolons before a `}`
/// goes as a whole: a `;` followed by a dropped `;` is dropped too.
///
/// A leading byte order mark is left out: a browser drops it when it decodes
/// the file, and the minifier copies it and minifies the rest on its own, so
/// `\u{FEFF}  a` (the ident U+FEFF, then `a`) rightly becomes `\u{FEFF}a`.
///
/// Only a whole run of semicolons before a `}` is let go, so this can't see a
/// `;` dropped inside a value that is kept as written (`--x:{a;}`). Tests that
/// pin the exact output cover those.
func meaningTokens(_ css: String) -> [MeaningToken] {
    var css = css
    let all: [MeaningToken] = css.withUTF8 { whole in
        let buffer = startsWithByteOrderMark(whole) ? UnsafeBufferPointer(rebasing: whole[3...]) : whole
        return CSSTokenizer.tokenize(buffer).compactMap { token in
            switch token.kind {
            case .whitespace, .comment:
                return nil
            default:
                return MeaningToken(kind: token.kind,
                                    bytes: Array(buffer[token.start..<token.end]))
            }
        }
    }
    // Backwards, so that the next token kept is known.
    var kept: [MeaningToken] = []
    for token in all.reversed() {
        if token.kind == .semicolon, kept.last?.kind == .rightCurly { continue }
        kept.append(token)
    }
    return kept.reversed()
}

struct CSSRuleTests {
    @Test func emptyInput() {
        expectCSS("", "")
    }

    @Test func inputWithNoSignificantTokens() {
        expectCSS("  \n\t ", "")
        expectCSS("/* c */", "")
    }

    @Test func leadingAndTrailingWhitespaceIsDropped() {
        expectCSS("  a  ", "a")
    }

    @Test func whitespaceRunCollapsesToOneSpace() {
        expectCSS("a  \n\t b", "a b")
        expectCSS("1  %", "1 %")
    }

    @Test func commentsAreDropped() {
        expectCSS("/* c */a", "a")
        expectCSS("a /* c */ b", "a b")
        expectCSS("a/* c */.b", "a.b")
    }

    @Test func commentAsOnlySeparatorBecomesEmptyComment() {
        expectCSS("a/* c */b", "a/**/b")
        expectCSS("a\\31 /* c */b", "a\\31 /**/b")
    }

    @Test func bangCommentsAreKeptOnRequest() {
        expectCSS("/*! k */ a", "/*! k */a", keepBangComments: true)
        expectCSS("a /*! k */ b", "a/*! k */ b", keepBangComments: true)
        expectCSS("a/*! k */b", "a/*! k */b", keepBangComments: true)
        expectCSS("a/*! k */b", "a/**/b")
        expectCSS("/*! k */", "/*! k */", keepBangComments: true)
        expectCSS("a /* c */ b{}", "a b{}", keepBangComments: true)
    }

    @Test func openHexEscapeIsNotGivenASpaceToSwallow() {
        expectCSS("a\\31/* c */ b", "a\\31/**/ b")
    }

    @Test func backslashNewlineIsLeftAlone() {
        expectCSS("a\\\n  b", "a\\\n  b")
        expectCSS("a\\\n", "a\\\n")
    }

    @Test func nonASCIIIsCopiedAndKeepsItsWhitespace() {
        expectCSS("é  ü", "é ü")
        expectCSS("a\u{A0}  b", "a\u{A0} b")
    }

    @Test func byteOverloadMatchesStringOverload() {
        #expect(CSSMinifier.minify(Array("a  b".utf8)) == Array("a b".utf8))
        #expect(CSSMinifier.minify([0xFF, 0x20, 0x20, 0xFE]) == [0xFF, 0x20, 0xFE])   // invalid UTF-8 passes through
        #expect(CSSMinifier.minify([UInt8]()) == [])
        #expect(CSSMinifier.minify(Array("a  b".utf8).lazy.map { $0 }) == Array("a b".utf8))   // no contiguous storage: copied first
    }

    @Test func leadingByteOrderMarkIsCopiedAndSkipped() {
        expectCSS("\u{FEFF}@media a , b { c { d : e } }", "\u{FEFF}@media a,b{c{d:e}}")
        expectCSS("\u{FEFF}  a { }", "\u{FEFF}a{}")
        expectCSS("\u{FEFF}@container style(--x: a , b){a{b:c}}",
                  "\u{FEFF}@container style(--x: a , b){a{b:c}}")
        expectCSS("\u{FEFF}", "\u{FEFF}")
        // Anywhere else, its bytes are ordinary ident bytes.
        expectCSS("a \u{FEFF}{}", "a \u{FEFF}{}")
        // One that is not at the start is never brought there: a browser
        // would drop it. One space is kept in front of it.
        expectCSS("/* c */\u{FEFF}a{}", " \u{FEFF}a{}")
        expectCSS("  \u{FEFF}a{}", " \u{FEFF}a{}")
        expectCSS("/*! k */\u{FEFF}a{}", "/*! k */\u{FEFF}a{}", keepBangComments: true)
        // After a leading one, a second one can't be at the start.
        expectCSS("\u{FEFF} \u{FEFF}a{}", "\u{FEFF}\u{FEFF}a{}")
        // The first two bytes of one are not one.
        #expect(CSSMinifier.minify([0xEF, 0xBB]) == [0xEF, 0xBB])
    }

    @Test func charsetIsNeverMadeLive() {
        expectCSS("@charset \"utf-8\";a { }", "@charset \"utf-8\";a{}")
        expectCSS("/* banner */@charset \"iso-8859-1\";a{}", " @charset \"iso-8859-1\";a{}")
        expectCSS("  @charset \"utf-8\";", " @charset \"utf-8\";")
        expectCSS("@charset  \"utf-8\";", "@charset  \"utf-8\";")
        expectCSS("@charset \"utf-8\" ;a{}", "@charset \"utf-8\" ;a{}")
        expectCSS("/*! k */@charset \"utf-8\";", "/*! k */@charset \"utf-8\";", keepBangComments: true)
        // Not the first statement: an ordinary at-rule (R5).
        expectCSS("a{}@charset  \"x\" ;", "a{}@charset \"x\";")
    }

    @Test func selectorListCommas() {
        expectCSS("a , b{}", "a,b{}")
    }

    @Test func selectorCombinators() {
        expectCSS("a > b + c ~ d{}", "a>b+c~d{}")
    }

    @Test func descendantCombinatorIsKept() {
        expectCSS("a .b{}", "a .b{}")
        expectCSS("a :hover{}", "a :hover{}")
        expectCSS("a  b {}", "a b{}")
    }

    @Test func rulesAreJoined() {
        expectCSS("a {} b {}\n", "a{}b{}")
    }

    @Test func combinatorsInsideParenthesesAreKept() {
        expectCSS(":is(a > b , c){}", ":is(a > b,c){}")
        expectCSS(":nth-child(2n + 1){}", ":nth-child(2n + 1){}")
    }

    @Test func attributeSelectorsAreLeftAlone() {
        expectCSS("[a ~= \"b\" , c]{}", "[a ~= \"b\" , c]{}")
    }

    @Test func combinatorNextToANumberStaysSeparated() {
        expectCSS("a + 1{}", "a+ 1{}")
    }

    @Test func doubleDashBeforeChildCombinatorDoesNotBecomeCDC() {
        expectCSS("-- > a{}", "-- >a{}")
    }

    @Test func hexEscapeSpaceIsPartOfTheName() {
        expectCSS(".a\\31 .b {}", ".a\\31 .b{}")
        expectCSS(".a\\31  .b {}", ".a\\31  .b{}")
    }

    @Test func atRulePrelude() {
        expectCSS("@media screen , print {}", "@media screen,print{}")
        expectCSS("@media (min-width : 1px) and (max-width: 2px) {}",
                  "@media (min-width : 1px) and (max-width: 2px){}")
        expectCSS("@supports selector(a , b) {}", "@supports selector(a , b){}")
        expectCSS("@import \"a.css\" ;", "@import \"a.css\";")
        expectCSS("@font-face {}", "@font-face{}")
        expectCSS("@x , y;", "@x,y;")
    }

    @Test func rulesInsideAtRules() {
        expectCSS("@media x { a > b {} }", "@media x{a>b{}}")
        expectCSS("@keyframes k { from , 50% {} to {} }", "@keyframes k{from,50%{}to{}}")
    }

    @Test func nestedRules() {
        expectCSS("a { b :hover {} }", "a{b :hover{}}")
        expectCSS("a { & > b {} }", "a{&>b{}}")
    }

    @Test func atRuleSemicolonBeforeCloseIsKept() {
        expectCSS("a { @x y ; }", "a{@x y;}")
    }

    @Test func commentMarkersAtTopLevel() {
        expectCSS("<!-- a{} -->", "<!--a{}-->")
        expectCSS("<!-- @media x , y {} -->", "<!--@media x,y{}-->")
        expectCSS("<!-- --> <!-- a , b{}", "<!----><!--a,b{}")
        expectCSS("a{ <!-- b : c --> }", "a{<!-- b:c -->}")
    }

    @Test func strayClosersAreOrdinaryTokens() {
        expectCSS("a ) b{}", "a ) b{}")
        expectCSS("a{} }  b{}", "a{}} b{}")
    }

    @Test func unclosedBlockIsCopiedThrough() {
        expectCSS("a  b { c  d", "a b { c  d")
        expectCSS("a , b( c , d", "a, b( c , d")
        expectCSS("a  b [ c  d", "a b [ c  d")
    }

    @Test func badStringIsCopiedThrough() {
        expectCSS("a  b \"c\n d  e", "a b \"c\n d  e")
    }

    @Test func badURLIsCopiedThrough() {
        expectCSS("a  b url(c d)  e{}", "a b url(c d)  e{}")
    }

    @Test func unclosedCommentIsCopiedThrough() {
        expectCSS("a  b /* c  d", "a b /* c  d")
    }

    @Test func declarationPunctuation() {
        expectCSS("a { color : red ; }", "a{color:red}")
        expectCSS("a{font:12px / 1.5 a , b}", "a{font:12px/1.5 a,b}")
        expectCSS("a{color:red ! important}", "a{color:red!important}")
    }

    @Test func spaceBetweenValuesIsKept() {
        expectCSS("a { margin : 0  auto }", "a{margin:0 auto}")
        expectCSS("a{margin:-1px -2px}", "a{margin:-1px -2px}")
    }

    @Test func mathFunctions() {
        expectCSS("a{width:calc( 1px + 2px )}", "a{width:calc( 1px + 2px )}")
        expectCSS("a{width:calc(1px  -  2px)}", "a{width:calc(1px - 2px)}")
        expectCSS("a{width:calc(2  *  3 / 4)}", "a{width:calc(2 * 3/4)}")
    }

    @Test func parenthesesKeepTheirInnerSpace() {
        expectCSS("a{color:rgb( 0 , 0 , 0 )}", "a{color:rgb( 0,0,0 )}")
        expectCSS("a{b:url( \"x\" )}", "a{b:url( \"x\" )}")
        expectCSS("a{b:url(  x  )}", "a{b:url(  x  )}")
    }

    @Test func stringsAreUntouched() {
        expectCSS("a{content:\"a  b\" ;}", "a{content:\"a  b\"}")
    }

    @Test func tokensThatWouldMergeStaySeparated() {
        expectCSS("a{b:1 .5}", "a{b:1 .5}")
        expectCSS("a{b:1 - 1}", "a{b:1 - 1}")
        expectCSS("a{b:< !--c}", "a{b:< !--c}")
        // `!` before a token starting `--` would form `<!--` with a `<` before it.
        expectCSS("<!/**/--x{color:red}", "<!/**/--x{color:red}")
        expectCSS("a{--x:<!/**/--c}", "a{--x:<!/**/--c}")
        expectCSS("a{b:<! --c}", "a{b:<! --c}")
        expectCSS(#""s"\!<!/*! k */--> a"#, #""s"\!<!/**/--> a"#)
        expectCSS(#""s"\!<!/*! k */--> a"#, #""s"\!<!/*! k */--> a"#, keepBangComments: true)
        expectCSS("@font-face{unicode-range:U+26 , U+4??}", "@font-face{unicode-range:U+26,U+4??}")
    }

    @Test func lastSemicolonIsDropped() {
        expectCSS("a{b:c;}", "a{b:c}")
        expectCSS("a{b:c;;}", "a{b:c}")
        expectCSS("a{;}", "a{}")
        expectCSS("a{b:c; d:e;}", "a{b:c;d:e}")
        expectCSS("a{b:c;/* x */}", "a{b:c}")
    }

    @Test func otherSemicolonsAreKept() {
        expectCSS("a{;;b:c}", "a{;;b:c}")
    }

    @Test func customPropertyValueIsCollapsedNotStripped() {
        expectCSS("a{--x:  a   b  ;}", "a{--x:a b}")
        expectCSS("a{ --x : a }", "a{--x:a}")
        expectCSS("a{--x: a , b / c ! d}", "a{--x:a , b / c ! d}")
        expectCSS("a{--x: { a : b ; } ; c : d}", "a{--x:{ a : b ; };c:d}")
        expectCSS("a{\\2d-x: a , b}", "a{\\2d-x:a , b}")
        expectCSS("a{--x: a/**/b}", "a{--x:a/**/b}")
        expectCSS("a{--x: a /* c */ b}", "a{--x:a b}")
    }

    @Test func emptyCustomPropertyKeepsItsSpace() {
        expectCSS("a{--x: ;}", "a{--x: }")
        expectCSS("a{--x: /* c */ ;}", "a{--x: }")
        expectCSS("a{--x:;}", "a{--x:}")
        expectCSS("a{--x:/* c */;}", "a{--x:}")
    }

    @Test func customPropertyImportantKeepsItsSpace() {
        expectCSS("a{--x: !important}", "a{--x: !important}")
        expectCSS("a{--x:  /**/ ! important ;}", "a{--x: ! important}")
        expectCSS("a{--x:!important}", "a{--x:!important}")
        expectCSS("a{--x: a !important}", "a{--x:a !important}")
    }

    @Test func rawValuedDeclarations() {
        expectCSS("@property --x { syntax : \"*\" ; inherits : false ; initial-value : a , b / c ; }",
                  "@property --x{syntax:\"*\";inherits:false;initial-value:a , b / c}")
        expectCSS("a{INITIAL-VALUE: a , b}", "a{INITIAL-VALUE:a , b}")
        expectCSS("a{c\\6f lor : a , b}", "a{c\\6f lor:a , b}")
        expectCSS("@function --f() { result : a , b / c ; }", "@function --f(){result:a , b / c}")
    }

    @Test func styleQueriesKeepTheirSpace() {
        expectCSS("a{color:if(style(--x : a , b) : red ; else : blue)}",
                  "a{color:if(style(--x : a , b) : red ; else : blue)}")
        expectCSS("a{b:STYLE( c , d ) , e}", "a{b:STYLE( c , d ),e}")
        expectCSS("a{b:f\\6f o( c , d ) , rgb( 0 , 0 , 0 )}", "a{b:f\\6f o( c , d ),rgb( 0,0,0 )}")
    }

    @Test func ifAndSelectorKeepTheirSpace() {
        expectCSS("a{color:if(supports(selector(a : hover)) : red ; else : blue) , b}",
                  "a{color:if(supports(selector(a : hover)) : red ; else : blue),b}")
        expectCSS("a{b:selector( c :hover )}", "a{b:selector( c :hover )}")
    }

    @Test func declarationOrNestedRule() {
        expectCSS("a { b : hover ; c :hover { d : e } }", "a{b:hover;c :hover{d:e}}")
        expectCSS("a { @media x { b : c } d : e }", "a{@media x{b:c}d:e}")
    }

    @Test func valueThatIsOneBlockIsKeptAsWritten() {
        expectCSS("@property --x{syntax:\"*\";inherits:false;initial-value:{ a : b ; }}",
                  "@property --x{syntax:\"*\";inherits:false;initial-value:{ a : b ; }}")
        expectCSS("a{ b : { c : d ; } ; e : f }", "a{b:{ c : d ; };e:f}")
        expectCSS("a{ b : { c : d ; } }", "a{b:{ c : d ; }}")
        // A `!` after the block (as in `!important`) still makes it a value.
        expectCSS("a{b:{ c : d ; } !important}", "a{b:{ c : d ; } !important}")
        expectCSS("@property --x{syntax:\"*\";inherits:false;initial-value:{ a ; }  ! important ;}",
                  "@property --x{syntax:\"*\";inherits:false;initial-value:{ a ; } ! important}")
        expectCSS("a{ b : { c ; } ! d e ; f : g }", "a{b:{ c ; } ! d e;f:g}")
        // Something follows the block, so it is a nested rule whose prelude
        // is `b :` (R4 keeps that space).
        expectCSS("a{ b : { c : d } e { f : g } }", "a{b :{c:d}e{f:g}}")
    }

    @Test func declarationsInsideAtRules() {
        expectCSS("@font-face { font-family : \"x\" ; src : url(a) }", "@font-face{font-family:\"x\";src:url(a)}")
        expectCSS("@page :first { margin : 1in }", "@page :first{margin:1in}")
        expectCSS("@media x { a { b : c } }", "@media x{a{b:c}}")
    }

    @Test func bangCommentInsideABlock() {
        expectCSS("a{/*! k */b:c}", "a{/*! k */b:c}", keepBangComments: true)
    }

    @Test func windowsLineEndings() {
        expectCSS("a {\r\n  b : c ;\r\n}\r\nd{e:\"f\\\r\ng\"}\r\n", "a{b:c}d{e:\"f\\\r\ng\"}")
        expectCSS("a\u{0C}{\rb:c\r}", "a{b:c}")
    }

    @Test func strayCloserInNestedRulePrelude() {
        expectCSS("a{ b ) > c {} }", "a{b )>c{}}")
    }

    @Test func strayCloserAsAStatement() {
        expectCSS("a{ ) ; } ] }", "a{)}] }")
    }

    @Test func emptyStatementsInABlock() {
        expectCSS("a{ ; ; } ; b{}", "a{}; b{}")
    }

    @Test func doubleDashWithoutColonIsNotACustomProperty() {
        expectCSS("a{ -- > b {} }", "a{-- >b{}}")
    }

    @Test func cutOffInsideABlockEmitsHeldSemicolon() {
        expectCSS("a{ b > c ; d \"x\n }", "a{b > c;d \"x\n }")
        expectCSS("a{b:c; \"x\n }", "a{b:c; \"x\n }")
    }

    @Test func heldSemicolonBeforeKeptComment() {
        expectCSS("a{b:c; /*! k */ }", "a{b:c/*! k */}", keepBangComments: true)
        expectCSS("a{b:c; /*! k */ ; d:e}", "a{b:c/*! k */;;d:e}", keepBangComments: true)
    }

    @Test func semicolonInsideBracketsIsNotATerminator() {
        expectCSS("a{b:(c ; d) ; }", "a{b:(c;d)}")
    }

    @Test func atRuleSemicolonInsideABlockIsKept() {
        expectCSS("@media x{@import \"y\" ; }", "@media x{@import \"y\";}")
    }

    @Test(.timeLimit(.minutes(1)))
    func hostileSemicolonsFinish() {
        expectCSS("a{" + String(repeating: ";", count: 200_000) + "}", "a{}")
        let unclosed = "a{" + String(repeating: "b:c;", count: 100_000)
        expectCSS(unclosed, unclosed)
    }

    @Test(.timeLimit(.minutes(1)))
    func hostileNestingFinishes() {
        let open = String(repeating: "(", count: 100_000)
        expectCSS(open, open)
        let tight = String(repeating: "a{", count: 100_000) + String(repeating: "}", count: 100_000)
        expectCSS(tight, tight)
        let loose = String(repeating: "a { ", count: 100_000) + String(repeating: "} ", count: 100_000)
        expectCSS(loose, tight)
        // `/*/*/` is a whole comment (§4.3.2 ends it at the first `*/`), so this
        // is 33,333 comments, each followed by a delim `*`, then an unclosed `/*`.
        let comments = String(repeating: "/*", count: 100_000)
        expectCSS(comments, String(repeating: "*", count: 33_333) + "/*")
    }
}
