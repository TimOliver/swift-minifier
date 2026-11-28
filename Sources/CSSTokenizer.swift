//
//  CSSTokenizer.swift
//
//  Copyright 2026 Timothy Oliver. All rights reserved.
//
//  Permission is hereby granted, free of charge, to any person obtaining a copy
//  of this software and associated documentation files (the "Software"), to
//  deal in the Software without restriction, including without limitation the
//  rights to use, copy, modify, merge, publish, distribute, sublicense, and/or
//  sell copies of the Software, and to permit persons to whom the Software is
//  furnished to do so, subject to the following conditions:
//
//  The above copyright notice and this permission notice shall be included in
//  all copies or substantial portions of the Software.
//
//  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS
//  OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
//  FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
//  AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY,
//  WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR
//  IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.

// A CSS tokenizer written from CSS Syntax Level 3 §4.3, working on bytes.
// Differences from the spec: comments are emitted as tokens, and there is no
// EOF token. The tokens always cover the input exactly.

struct CSSToken: Equatable {
    enum Kind: UInt8 {
        case ident, function, atKeyword, hash, string, badString, url, badURL,
             delim, number, percentage, dimension, whitespace, cdo, cdc,
             colon, semicolon, comma, leftSquare, rightSquare, leftParen,
             rightParen, leftCurly, rightCurly, comment, unclosedComment
    }
    var kind: Kind
    var start: Int                  // byte offset of the first byte
    var end: Int                    // one past the last byte
    var endsWithOpenEscape: Bool    // last piece is a hex escape with no whitespace after it (§4.3.7 lets one whitespace follow it); matters when serializing, §9
}

enum CSSTokenizer {
    // §4.2 whitespace: tab, LF, FF, CR, space (§3.3 makes CR and FF newlines).
    @inline(__always)
    private static func isWhitespace(_ b: UInt8) -> Bool {
        b == 0x20 || b == 0x0A || b == 0x09 || b == 0x0D || b == 0x0C
    }

    // §3.3 newline: LF, CR, FF.
    @inline(__always)
    private static func isNewline(_ b: UInt8) -> Bool {
        b == 0x0A || b == 0x0D || b == 0x0C
    }

    /// CSS Syntax 3 §4.3.1 Consume a token, repeated until the input ends.
    static func tokenize(_ source: UnsafeBufferPointer<UInt8>) -> [CSSToken] {
        var tokens: [CSSToken] = []
        tokens.reserveCapacity(source.count / 3 + 1)
        let count = source.count
        var i = 0

        @inline(__always)
        func byte(_ at: Int) -> UInt8? { at < count ? source[at] : nil }

        while i < count {
            let start = i
            let b = source[i]
            var kind: CSSToken.Kind
            var openEscape = false

            switch b {
            case 0x20, 0x0A, 0x09, 0x0D, 0x0C:
                // §4.3.1 whitespace: consume all contiguous whitespace.
                i += 1
                while i < count, isWhitespace(source[i]) { i += 1 }
                kind = .whitespace
            case 0x2F where byte(i + 1) == 0x2A:
                // §4.3.2 Consume comments: through the first `*/`, or to EOF.
                i += 2
                var closed = false
                while i < count {
                    if source[i] == 0x2A, byte(i + 1) == 0x2F {
                        i += 2
                        closed = true
                        break
                    }
                    i += 1
                }
                kind = closed ? .comment : .unclosedComment
            case 0x22, 0x27:
                // §4.3.1 quote: consume a string token.
                kind = consumeString(source, &i, quote: b)
            case 0x23:
                // §4.3.1 `#`: an ident code point or a valid escape next makes a hash.
                if let next = byte(i + 1), isIdentByte(next) || isValidEscape(source, i + 1) {
                    i += 1
                    openEscape = consumeName(source, &i).openEscape
                    kind = .hash
                } else {
                    i += 1
                    kind = .delim
                }
            case 0x28, 0x29, 0x5B, 0x5D, 0x7B, 0x7D, 0x2C, 0x3A, 0x3B:
                // §4.3.1 `(` `)` `[` `]` `{` `}` `,` `:` `;`: each its own token.
                i += 1
                switch b {
                case 0x28: kind = .leftParen
                case 0x29: kind = .rightParen
                case 0x5B: kind = .leftSquare
                case 0x5D: kind = .rightSquare
                case 0x7B: kind = .leftCurly
                case 0x7D: kind = .rightCurly
                case 0x2C: kind = .comma
                case 0x3A: kind = .colon
                default: kind = .semicolon
                }
            case 0x2B, 0x2E:
                // §4.3.1 `+` and `.`: a number if the input starts with one.
                if wouldStartNumber(source, i) {
                    (kind, openEscape) = consumeNumeric(source, &i)
                } else {
                    i += 1
                    kind = .delim
                }
            case 0x2D:
                // §4.3.1 `-`, in order: a number; `-` followed by `->` (i.e. `-->`)
                // is CDC; an ident sequence; otherwise a delim.
                if wouldStartNumber(source, i) {
                    (kind, openEscape) = consumeNumeric(source, &i)
                } else if byte(i + 1) == 0x2D, byte(i + 2) == 0x3E {
                    i += 3
                    kind = .cdc
                } else if wouldStartIdentSequence(source, i) {
                    (kind, openEscape) = consumeIdentLike(source, &i)
                } else {
                    i += 1
                    kind = .delim
                }
            case 0x3C:
                // §4.3.1 `<`: followed by `!--` is a CDO token.
                if byte(i + 1) == 0x21, byte(i + 2) == 0x2D, byte(i + 3) == 0x2D {
                    i += 4
                    kind = .cdo
                } else {
                    i += 1
                    kind = .delim
                }
            case 0x40:
                // §4.3.1 `@`: if an ident sequence would start next, an at-keyword.
                if wouldStartIdentSequence(source, i + 1) {
                    i += 1
                    openEscape = consumeName(source, &i).openEscape
                    kind = .atKeyword
                } else {
                    i += 1
                    kind = .delim
                }
            case 0x5C:
                // §4.3.1 `\`: a valid escape starts an ident-like token; else a delim.
                if isValidEscape(source, i) {
                    (kind, openEscape) = consumeIdentLike(source, &i)
                } else {
                    i += 1
                    kind = .delim
                }
            case 0x30...0x39:
                // §4.3.1 digit: consume a numeric token.
                (kind, openEscape) = consumeNumeric(source, &i)
            default:
                if isIdentStart(b) {
                    // §4.3.1 ident-start code point: consume an ident-like token.
                    (kind, openEscape) = consumeIdentLike(source, &i)
                } else {
                    // §4.3.1 anything else: a delim of one byte.
                    i += 1
                    kind = .delim
                }
            }

            tokens.append(CSSToken(kind: kind, start: start, end: i, endsWithOpenEscape: openEscape))
        }
        return tokens
    }

    // §4.2 ident-start code point: a letter, `_`, a non-ASCII byte, or NUL
    // (§3.3 turns NUL into U+FFFD, which is an ident-start code point).
    @inline(__always)
    private static func isIdentStart(_ b: UInt8) -> Bool {
        b.isASCIILetter || b == 0x5F || b.isNonASCII || b == 0x00
    }

    // §4.2 ident code point: an ident-start code point, a digit, or `-`.
    @inline(__always)
    private static func isIdentByte(_ b: UInt8) -> Bool {
        isIdentStart(b) || b.isASCIIDigit || b == 0x2D
    }

    /// §4.3.8 Check if two code points are a valid escape, starting at `at`.
    /// `\` followed by EOF is not valid.
    private static func isValidEscape(_ source: UnsafeBufferPointer<UInt8>, _ at: Int) -> Bool {
        guard at + 1 < source.count, source[at] == 0x5C else { return false }
        return !isNewline(source[at + 1])
    }

    /// §4.3.9 Check if three code points would start an ident sequence.
    private static func wouldStartIdentSequence(
        _ source: UnsafeBufferPointer<UInt8>, _ at: Int
    ) -> Bool {
        guard at < source.count else { return false }
        let first = source[at]
        if first == 0x2D {
            guard at + 1 < source.count else { return false }
            let second = source[at + 1]
            return isIdentStart(second) || second == 0x2D || isValidEscape(source, at + 1)
        }
        if isIdentStart(first) { return true }
        if first == 0x5C { return isValidEscape(source, at) }
        return false
    }

    /// §4.3.10 Check if three code points would start a number.
    private static func wouldStartNumber(_ source: UnsafeBufferPointer<UInt8>, _ at: Int) -> Bool {
        let count = source.count
        guard at < count else { return false }
        let first = source[at]
        if first == 0x2B || first == 0x2D {
            guard at + 1 < count else { return false }
            if source[at + 1].isASCIIDigit { return true }
            return source[at + 1] == 0x2E && at + 2 < count && source[at + 2].isASCIIDigit
        }
        if first == 0x2E { return at + 1 < count && source[at + 1].isASCIIDigit }
        return first.isASCIIDigit
    }

    /// §4.3.13 Consume a number. `i` is at the start of a number.
    private static func consumeNumber(_ source: UnsafeBufferPointer<UInt8>, _ i: inout Int) {
        let count = source.count
        if i < count, source[i] == 0x2B || source[i] == 0x2D { i += 1 }
        while i < count, source[i].isASCIIDigit { i += 1 }
        if i + 1 < count, source[i] == 0x2E, source[i + 1].isASCIIDigit {
            i += 2
            while i < count, source[i].isASCIIDigit { i += 1 }
        }
        if i < count, source[i] == 0x65 || source[i] == 0x45 {
            var j = i + 1
            if j < count, source[j] == 0x2B || source[j] == 0x2D { j += 1 }
            if j < count, source[j].isASCIIDigit {
                while j < count, source[j].isASCIIDigit { j += 1 }
                i = j
            }
        }
    }

    /// §4.3.3 Consume a numeric token. `i` is at the start of a number.
    private static func consumeNumeric(
        _ source: UnsafeBufferPointer<UInt8>, _ i: inout Int
    ) -> (CSSToken.Kind, openEscape: Bool) {
        consumeNumber(source, &i)
        if wouldStartIdentSequence(source, i) {
            let name = consumeName(source, &i)
            return (.dimension, name.openEscape)
        }
        if i < source.count, source[i] == 0x25 {
            i += 1
            return (.percentage, false)
        }
        return (.number, false)
    }

    /// §4.3.12 Consume an ident sequence. `i` is at its first byte. Tracks, while
    /// consuming, whether the unescaped name equals `url` (ASCII case-insensitive)
    /// and whether the last piece was a hex escape with no whitespace after it.
    private static func consumeName(
        _ source: UnsafeBufferPointer<UInt8>, _ i: inout Int
    ) -> (isURL: Bool, openEscape: Bool) {
        let count = source.count
        var matched = 0  // code points of "url" matched so far; -1 once it cannot match
        var openEscape = false

        @inline(__always)
        func advance(_ codePoint: UInt32) {
            guard matched >= 0 else { return }
            let expected: UInt32
            switch matched {
            case 0: expected = 0x75
            case 1: expected = 0x72
            case 2: expected = 0x6C
            default: matched = -1; return
            }
            if codePoint == expected || codePoint == expected - 0x20 { matched += 1 } else { matched = -1 }
        }

        while i < count {
            let b = source[i]
            if isIdentByte(b) {
                advance(UInt32(b))
                openEscape = false
                i += 1
            } else if isValidEscape(source, i) {
                i += 1
                let escape = consumeEscapedCodePoint(source, &i)
                advance(escape.value)
                openEscape = escape.open
            } else {
                break
            }
        }
        return (matched == 3, openEscape)
    }

    /// §4.3.4 Consume an ident-like token. `i` is at the start of an ident sequence.
    private static func consumeIdentLike(
        _ source: UnsafeBufferPointer<UInt8>, _ i: inout Int
    ) -> (CSSToken.Kind, openEscape: Bool) {
        let count = source.count
        let name = consumeName(source, &i)
        guard i < count, source[i] == 0x28 else { return (.ident, name.openEscape) }
        i += 1
        if name.isURL {
            // A quote, or whitespace and then a quote, makes `url(` a function token
            // that ends at the `(`; the whitespace stays its own token.
            var j = i
            while j < count, isWhitespace(source[j]) { j += 1 }
            if j < count, source[j] == 0x22 || source[j] == 0x27 { return (.function, false) }
            i = j  // continue past the whitespace the lookahead already scanned
            return (consumeURL(source, &i), false)
        }
        return (.function, false)
    }

    /// §4.3.6 Consume a url token. `i` is just past `url(` and any whitespace after it.
    private static func consumeURL(
        _ source: UnsafeBufferPointer<UInt8>, _ i: inout Int
    ) -> CSSToken.Kind {
        let count = source.count
        while i < count {
            let b = source[i]
            switch b {
            case 0x29:
                i += 1
                return .url
            case 0x20, 0x0A, 0x09, 0x0D, 0x0C:
                while i < count, isWhitespace(source[i]) { i += 1 }
                if i >= count { return .url }
                if source[i] == 0x29 {
                    i += 1
                    return .url
                }
                consumeBadURLRemnants(source, &i)
                return .badURL
            case 0x22, 0x27, 0x28, 0x01...0x08, 0x0B, 0x0E...0x1F, 0x7F:
                // Quote, `(` or a non-printable code point: parse error.
                consumeBadURLRemnants(source, &i)
                return .badURL
            case 0x5C:
                if isValidEscape(source, i) {
                    i += 1
                    consumeEscapedCodePoint(source, &i)
                } else {
                    consumeBadURLRemnants(source, &i)
                    return .badURL
                }
            default:
                i += 1
            }
        }
        return .url  // EOF: parse error, url token
    }

    /// §4.3.15 Consume the remnants of a bad url.
    private static func consumeBadURLRemnants(
        _ source: UnsafeBufferPointer<UInt8>, _ i: inout Int
    ) {
        let count = source.count
        while i < count {
            if source[i] == 0x29 {
                i += 1
                return
            }
            if isValidEscape(source, i) {
                i += 1
                consumeEscapedCodePoint(source, &i)
            } else {
                i += 1
            }
        }
    }

    /// CSS Syntax 3 §4.3.5 Consume a string token. `i` is at the opening quote.
    private static func consumeString(
        _ source: UnsafeBufferPointer<UInt8>, _ i: inout Int, quote: UInt8
    ) -> CSSToken.Kind {
        let count = source.count
        i += 1
        while i < count {
            let b = source[i]
            if b == quote {
                i += 1
                return .string
            }
            if isNewline(b) {
                // Parse error: the newline is not consumed; bad string.
                return .badString
            }
            if b == 0x5C {
                i += 1
                guard i < count else { return .string }  // backslash then EOF
                if isNewline(source[i]) {
                    // Line continuation: backslash and one newline (CRLF is one).
                    if source[i] == 0x0D, i + 1 < count, source[i + 1] == 0x0A { i += 1 }
                    i += 1
                } else {
                    consumeEscapedCodePoint(source, &i)
                }
                continue
            }
            i += 1
        }
        return .string  // EOF: parse error, string with what was read
    }

    /// CSS Syntax 3 §4.3.7 Consume an escaped code point. `i` is just past the
    /// backslash. Callers have checked for a valid escape, so it is not at EOF;
    /// the body still guards against EOF and consumes nothing then. Returns the code point value (only
    /// meaningful for ASCII; a non-hex escape yields its one byte) and whether it
    /// is a hex escape with no whitespace after it.
    @discardableResult
    private static func consumeEscapedCodePoint(
        _ source: UnsafeBufferPointer<UInt8>, _ i: inout Int
    ) -> (value: UInt32, open: Bool) {
        let count = source.count
        guard i < count else { return (0, false) }
        guard source[i].isASCIIHexDigit else {
            let value = UInt32(source[i])
            i += 1
            return (value, false)
        }
        var value: UInt32 = 0
        var digits = 0
        while i < count, digits < 6, source[i].isASCIIHexDigit {
            let d = source[i]
            let v = d.isASCIIDigit ? d - 0x30 : (d | 0x20) - 0x61 + 10
            value = value * 16 + UInt32(v)
            i += 1
            digits += 1
        }
        // One whitespace after a hex escape is part of it (CRLF counts as one).
        if i < count, isWhitespace(source[i]) {
            if source[i] == 0x0D, i + 1 < count, source[i + 1] == 0x0A { i += 1 }
            i += 1
            return (value, false)
        }
        return (value, true)
    }
}
