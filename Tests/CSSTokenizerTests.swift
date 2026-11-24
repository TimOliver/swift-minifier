import Testing
@testable import Minifier

private func tokens(_ css: String) -> [CSSToken] {
    var s = css
    return s.withUTF8 { buffer in
        let result = CSSTokenizer.tokenize(buffer)
        // Invariant: the tokens cover the input exactly.
        var position = 0
        for token in result {
            #expect(token.start == position)
            #expect(token.end > token.start)
            position = token.end
        }
        #expect(position == buffer.count)
        return result
    }
}

private func kinds(_ css: String) -> [CSSToken.Kind] {
    tokens(css).map(\.kind)
}

private func pieces(_ css: String) -> [String] {
    let bytes = Array(css.utf8)
    return tokens(css).map { String(decoding: bytes[$0.start..<$0.end], as: UTF8.self) }
}

struct CSSTokenizerTests {
    // §4.3.1 whitespace; §3.3 says CR and FF are newlines
    @Test func whitespaceRunsAreOneToken() {
        #expect(kinds(" \t\n\r\u{0C}") == [.whitespace])
    }

    // §4.3.1 fixed tokens
    @Test func fixedShapeTokens() {
        #expect(kinds("(){}[]:;,") == [.leftParen, .rightParen, .leftCurly, .rightCurly,
                                       .leftSquare, .rightSquare, .colon, .semicolon, .comma])
        #expect(kinds("~>*=|^$!&?") == Array(repeating: .delim, count: 10))
    }

    // §4.3.2 comments
    @Test func comments() {
        #expect(kinds("/* a */") == [.comment])
        #expect(kinds("/**/") == [.comment])
        #expect(kinds("/*/") == [.unclosedComment])
        #expect(kinds("/* a") == [.unclosedComment])
        #expect(kinds("/ *") == [.delim, .whitespace, .delim])
    }

    // §4.3.1 CDO and CDC
    @Test func cdoAndCdc() {
        #expect(kinds("<!--") == [.cdo])
        #expect(kinds("-->") == [.cdc])
        #expect(kinds("<!-") == [.delim, .delim, .delim])
    }

    // §4.3.5 strings
    @Test func strings() {
        #expect(kinds("\"a\"'b'") == [.string, .string])
        #expect(kinds("\"a\\\"b\"") == [.string])        // escaped quote
        #expect(kinds("\"a\\\nb\"") == [.string])        // backslash-newline
        #expect(kinds("\"a\\\r\nb\"") == [.string])      // backslash-CRLF
        #expect(kinds("\"a") == [.string])               // ends at EOF
        #expect(kinds("'a\\") == [.string])              // backslash then EOF
        #expect(pieces("\"a\n\"") == ["\"a", "\n", "\""])
        #expect(kinds("\"a\n\"") == [.badString, .whitespace, .string])
        #expect(kinds("\"a\r\"") == [.badString, .whitespace, .string])
        #expect(kinds("\"a\u{0C}\"") == [.badString, .whitespace, .string])
    }

    // Empty input
    @Test func emptyInput() {
        #expect(kinds("") == [])
    }

    // §4.3.5 + §4.3.7: a hex escape swallows one whitespace, so the newline
    // after it does not end the string
    @Test func hexEscapeInStringSwallowsWhitespace() {
        #expect(kinds("\"\\41 b\"") == [.string])
        #expect(kinds("\"\\41\r\nb\"") == [.string])
    }

    // §4.3.12 ident sequences; §4.2: ident bytes are letters, digits, _ and -,
    // every byte >= 0x80, and NUL (§3.3 turns NUL into U+FFFD, an ident code point)
    @Test func identSequences() {
        #expect(kinds("a -a -- --a _a a1-b") == [.ident, .whitespace, .ident, .whitespace, .ident,
                                                 .whitespace, .ident, .whitespace, .ident, .whitespace, .ident])
        #expect(kinds("é\u{A0}\u{2028}") == [.ident])
        #expect(kinds("a\u{0}b") == [.ident])
        #expect(kinds("-") == [.delim])
    }

    // §4.3.7 escapes
    @Test func escapes() {
        #expect(kinds("a\\31 b") == [.ident])
        #expect(kinds("a\\31  b") == [.ident, .whitespace, .ident])
        #expect(kinds("a\\31\r\nb") == [.ident])
        #expect(kinds("a\\{") == [.ident])
        #expect(kinds("\\1234567") == [.ident])
        #expect(kinds("a\\\nb") == [.ident, .delim, .whitespace, .ident])
        #expect(kinds("\\") == [.delim])
    }

    // endsWithOpenEscape
    @Test func endsWithOpenEscape() {
        func open(_ css: String) -> Bool? {
            let all = tokens(css)
            guard all.count == 1 else { return nil }
            return all[0].endsWithOpenEscape
        }
        #expect(open("a\\31") == true)
        #expect(open("a\\123456") == true)
        #expect(open("a\\31 ") == false)
        #expect(open("a\\zz") == false)
        #expect(open("a\\1234567") == false)
        #expect(open("#\\31") == true)
        #expect(open("1\\31") == true)
        #expect(open("@\\31") == true)
        #expect(open("a\\31g") == false)
        #expect(open("a\\31\r\n") == false)
        #expect(open("-\\31") == true)
    }

    // §4.3.4 ident-like tokens
    @Test func identLike() {
        #expect(kinds("rgb(") == [.function])
        #expect(pieces("url( \"a\")") == ["url(", " ", "\"a\"", ")"])
        #expect(kinds("url(  'a')") == [.function, .whitespace, .string, .rightParen])
    }

    // §4.3.6 and §4.3.15 url tokens
    @Test func urls() {
        #expect(kinds("url(a)") == [.url])
        #expect(kinds("URL( a )") == [.url])
        #expect(kinds("url(a\\)b)") == [.url])
        #expect(kinds("url(a") == [.url])
        #expect(kinds("url(") == [.url])
        #expect(kinds("url(   ") == [.url])
        #expect(kinds("u\\72l(a/**/b)") == [.url])
        #expect(kinds("url(a b)c") == [.badURL, .ident])
        #expect(kinds("url(a\"b)") == [.badURL])
        #expect(kinds("url(a(b)") == [.badURL])
        #expect(kinds("url(a\u{7F})") == [.badURL])
        // Only the unescaped name `url` makes a url token.
        #expect(kinds("urls(") == [.function])
        #expect(kinds("ur(") == [.function])
        #expect(kinds("url\\28") == [.ident])
        #expect(kinds("\\75\\72\\6c(a)") == [.url])
        #expect(kinds("\\55rl(a)") == [.url])
        #expect(pieces("url(a b\\)c) d") == ["url(a b\\)c)", " ", "d"])
    }

    // §4.3.1 hash and at-keyword
    @Test func hashAndAtKeyword() {
        #expect(kinds("#a #1 #- #\\31") == [.hash, .whitespace, .hash, .whitespace, .hash, .whitespace, .hash])
        #expect(kinds("# a") == [.delim, .whitespace, .ident])
        #expect(kinds("@a @-a @--") == [.atKeyword, .whitespace, .atKeyword, .whitespace, .atKeyword])
        #expect(kinds("@1") == [.delim, .number])
    }

    // §4.3.3 and §4.3.13 numbers
    @Test func numbers() {
        for n in ["1", "1.5", ".5", "+1", "-1", "+.5", "1e3", "1e+3", "1E-3"] {
            #expect(kinds(n) == [.number])
        }
        #expect(kinds("1.") == [.number, .delim])
        #expect(kinds("1e") == [.dimension])
        #expect(kinds("1e+") == [.dimension, .delim])
        #expect(kinds("1px 1% 1-a") == [.dimension, .whitespace, .percentage, .whitespace, .dimension])
        #expect(kinds("1 %") == [.number, .whitespace, .delim])
        #expect(kinds("1-2") == [.number, .number])
        #expect(kinds("+") == [.delim])
        #expect(kinds("U+26") == [.ident, .number])
    }
}
