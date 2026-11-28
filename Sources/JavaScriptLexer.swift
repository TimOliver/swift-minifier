//
//  JavaScriptLexer.swift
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

// A JavaScript lexer written from ECMA-262 §12, working on bytes. The tokens
// cover the input exactly. DESIGN.md "JavaScript: how it works" is the spec:
// where it says the lexer stops (J8), the lexer emits a `rest` token that
// runs to the end of the input, and nothing after it is read.
//
// Each token kind has one small function, called from `next()`. Two pieces
// of state make it more than a plain tokenizer: what it remembers of the
// previous significant token (`Previous`, for J2, J7 and statement heads), and
// an explicit stack of the open `(`, `{` and `${` (J8.5, templates). Neither
// is visible in the tokens.
//
// Outside strings, templates, regular expressions and comments the lexer
// reads ASCII only: a byte >= 0x80 or a backslash stops it (J8.6, DESIGN.md
// "Working on bytes").

struct JavaScriptToken: Equatable {
    enum Kind: UInt8 {
        case whitespace, lineComment, blockComment, hashbang
        case word, privateName, number, string
        case template, templateHead, templateMiddle, templateTail
        case regularExpression, punctuator
        case rest
    }
    var kind: Kind
    var start: Int      // byte offsets into the source, end exclusive
    var end: Int
    /// whitespace: holds LF or CR. blockComment: holds LF, CR, U+2028 or U+2029. Otherwise false.
    var hasLineBreak: Bool

    /// Everything except whitespace, lineComment, blockComment and hashbang.
    var isSignificant: Bool {
        switch kind {
        case .whitespace, .lineComment, .blockComment, .hashbang: return false
        default: return true
        }
    }
}

struct JavaScriptLexer {
    /// J2: what a `/` after this token means.
    private enum SlashAfter: UInt8 {
        /// A regular expression follows, whatever the gap holds.
        case regularExpression
        /// The token ends an expression: a division follows when no line
        /// break lies between them, and otherwise the `/` is uncertain.
        case endOfExpression
        /// J8.1: the lexer stops.
        case uncertain
    }

    /// What the lexer remembers of the previous significant token. Whitespace
    /// and comments are looked through; only whether they held a line break
    /// is kept. The hashbang is not significant, so after it there is still
    /// no previous token.
    private struct Previous {
        /// There is a previous significant token.
        var exists = false
        /// A line break (DESIGN.md "Words the rules use") lies between it and
        /// the current position.
        var lineBreakSince = false
        /// J2 for a `/` after it. The start of the input reads a regular
        /// expression.
        var slash = SlashAfter.regularExpression
        /// It's `.` or `?.`, so a word next is a property name.
        var isMemberAccess = false
        /// A `(` next opens a statement head: it's the keyword `if`, `while`,
        /// `for` or `with`, or `await` right after the keyword `for`.
        var opensStatementHead = false
        /// It's the keyword `for` (not a property name).
        var isForKeyword = false
    }

    /// An open bracket on the stack. `[` is not tracked.
    private enum Open: UInt8 {
        /// The `(` of a statement head: a statement follows its `)`.
        case statementHead
        /// Any other `(`: its `)` ends an expression.
        case parenthesis
        case brace
        /// The `${` of a template substitution.
        case substitution
    }

    private let source: UnsafeBufferPointer<UInt8>
    private var position = 0
    private var finished = false
    private var previous = Previous()
    private var stack: [Open] = []

    /// `source` must not start with a byte order mark: the caller strips it.
    init(_ source: UnsafeBufferPointer<UInt8>) {
        self.source = source
    }

    static func tokenize(_ source: UnsafeBufferPointer<UInt8>) -> [JavaScriptToken] {
        var lexer = JavaScriptLexer(source)
        var tokens: [JavaScriptToken] = []
        tokens.reserveCapacity(source.count / 3 + 1)
        while let token = lexer.next() { tokens.append(token) }
        return tokens
    }

    /// The next token, or nil at the end. Tokens are contiguous from 0 to `source.count`.
    mutating func next() -> JavaScriptToken? {
        if finished || position >= source.count { return nil }
        let start = position
        let b = source[start]
        let token: JavaScriptToken
        // Set by scanBracket for a `)`: J2 for a `/` after it, which depends
        // on the kind of `(` it closed.
        var slashAfterParenthesis: SlashAfter? = nil
        switch b {
        case 0x09, 0x0B, 0x0C, 0x20, 0x0A, 0x0D:
            token = scanWhitespace(start)
        case 0x2F:  // `/`
            token = scanSlash(start)
        case 0x28, 0x29, 0x7B, 0x7D:  // ( ) { }
            token = scanBracket(start, slashAfterParenthesis: &slashAfterParenthesis)
        case 0x23:  // `#`
            token = scanHash(start)
        case 0x22, 0x27:
            token = scanString(start, quote: b)
        case 0x30...0x39:
            token = scanNumber(start)
        case 0x2E where byte(start + 1).map { $0.isASCIIDigit } ?? false:
            token = scanNumber(start)
        case 0x60:  // backtick
            token = scanBacktick(start)
        case _ where startsWord(b):
            token = scanWord(start)
        default:
            token = scanPunctuatorOrStop(start)
        }
        position = token.end
        if token.kind == .rest { finished = true } else { remember(token, slashAfterParenthesis: slashAfterParenthesis) }
        return token
    }

    // MARK: The previous significant token

    /// Updates `previous` after `token`; the only place that writes it.
    /// `slashAfterParenthesis` is non-nil exactly when `token` is a `)`, and
    /// gives J2 for a `/` after it (scanBracket knows which `(` it closed).
    private mutating func remember(_ token: JavaScriptToken, slashAfterParenthesis: SlashAfter?) {
        switch token.kind {
        case .whitespace, .blockComment:
            // "Words the rules use": a line break is LF or CR in whitespace,
            // or a `/* */` comment that holds a line terminator (§12.4).
            if token.hasLineBreak { previous.lineBreakSince = true }
            return
        case .lineComment, .hashbang:
            return
        default:
            break
        }
        let before = previous
        var now = Previous()
        now.exists = true
        switch token.kind {
        case .number, .string, .regularExpression, .template, .templateTail, .privateName:
            // "Ends an expression": a number, a string, a regular expression,
            // a template or the last part of one, or a private name.
            now.slash = .endOfExpression
        case .templateHead, .templateMiddle:
            // J2: a regular expression follows the `${` of a substitution.
            now.slash = .regularExpression
        case .word:
            classifyWord(token, after: before, into: &now)
        case .punctuator:
            if let slash = slashAfterParenthesis {
                now.slash = slash
            } else {
                classifyPunctuator(token, into: &now)
            }
        default:
            break
        }
        previous = now
    }

    // J2 and "Words the rules use" (property name, ends an expression,
    // statement head), with §12.7.2 for the reserved words.
    private func classifyWord(_ token: JavaScriptToken, after before: Previous, into now: inout Previous) {
        if before.isMemberAccess {
            // A property name is never a keyword, and ends an expression.
            now.slash = .endOfExpression
            return
        }
        guard let reserved = reservedWord(token.start, token.end) else {
            // A word that isn't reserved ends an expression, except `of`,
            // which is a keyword in some places (J2 "uncertain").
            now.slash = isOf(token) ? .uncertain : .endOfExpression
            return
        }
        switch reserved {
        case .literal:
            now.slash = .endOfExpression  // this null true false
        case .beforeExpression:
            now.slash = .regularExpression  // case default delete do else ...
        case .statementHead:
            now.slash = .uncertain
            now.opensStatementHead = true  // if while with
        case .for:
            now.slash = .uncertain
            now.opensStatementHead = true
            now.isForKeyword = true
        case .await:
            // J2: `await` is uncertain. "Statement head": `for await ( … )`
            // when the `for` is itself a keyword.
            now.slash = .uncertain
            now.opensStatementHead = before.isForKeyword
        case .other:
            now.slash = .uncertain  // yield, and every other reserved word
        }
    }

    private func isOf(_ token: JavaScriptToken) -> Bool {
        token.end - token.start == 2 && source[token.start] == 0x6F && source[token.start + 1] == 0x66
    }

    // J2, over the punctuators of §12.8 (OtherPunctuator, OptionalChaining-
    // Punctuator, RightBracePunctuator): a regular expression follows any
    // punctuator except `)` `]` `}` `++` `--` `.` `?.`. `]` ends an
    // expression; the rest are uncertain. (`)` comes from scanBracket.)
    private func classifyPunctuator(_ token: JavaScriptToken, into now: inout Previous) {
        let first = source[token.start]
        // The second byte, or 0 for a one-byte punctuator.
        let second: UInt8 = token.end - token.start >= 2 ? source[token.start + 1] : 0
        switch (first, second) {
        case (0x5D, 0):  // ]
            now.slash = .endOfExpression
        case (0x7D, 0), (0x2B, 0x2B), (0x2D, 0x2D):  // } ++ --
            now.slash = .uncertain
        case (0x2E, 0), (0x3F, 0x2E):  // . ?.
            now.slash = .uncertain
            now.isMemberAccess = true
        default:
            now.slash = .regularExpression
        }
    }

    // MARK: Reserved words

    private enum ReservedWord: UInt8 {
        /// `this` `null` `true` `false`: they end an expression.
        case literal
        /// J2: a regular expression follows.
        case beforeExpression
        /// `if` `while` `with`: a `(` next opens a statement head.
        case statementHead
        case `for`
        case await
        /// Everything else, `yield` included: a `/` after it is uncertain.
        case other
    }

    // §12.7.2 ReservedWord, compared byte for byte. A word is ASCII word
    // bytes only (a name written with an escape stops the lexer, J8.6).
    private static let reservedWords: [(bytes: [UInt8], kind: ReservedWord)] = {
        let list: [(String, ReservedWord)] = [
            ("this", .literal), ("null", .literal), ("true", .literal), ("false", .literal),
            ("case", .beforeExpression), ("default", .beforeExpression), ("delete", .beforeExpression),
            ("do", .beforeExpression), ("else", .beforeExpression), ("extends", .beforeExpression),
            ("in", .beforeExpression), ("instanceof", .beforeExpression), ("new", .beforeExpression),
            ("return", .beforeExpression), ("throw", .beforeExpression), ("typeof", .beforeExpression),
            ("void", .beforeExpression),
            ("if", .statementHead), ("while", .statementHead), ("with", .statementHead),
            ("for", .for), ("await", .await),
            ("break", .other), ("catch", .other), ("class", .other), ("const", .other),
            ("continue", .other), ("debugger", .other), ("enum", .other), ("export", .other),
            ("finally", .other), ("function", .other), ("import", .other), ("super", .other),
            ("switch", .other), ("try", .other), ("var", .other), ("yield", .other),
        ]
        return list.map { (Array($0.0.utf8), $0.1) }
    }()

    private func reservedWord(_ start: Int, _ end: Int) -> ReservedWord? {
        let length = end - start
        guard length >= 2, length <= 10, source[start] >= 0x61, source[start] <= 0x7A else { return nil }
        candidates: for entry in Self.reservedWords where entry.bytes.count == length && entry.bytes[0] == source[start] {
            for k in 1..<length where entry.bytes[k] != source[start + k] { continue candidates }
            return entry.kind
        }
        return nil
    }

    // MARK: Byte helpers

    @inline(__always)
    private func byte(_ at: Int) -> UInt8? { at < source.count ? source[at] : nil }

    // DESIGN.md "Words the rules use" (word byte), the ASCII part of §12.7
    // IdentifierPart: letters, digits, `_` and `$`.
    @inline(__always)
    private func isWordByte(_ b: UInt8) -> Bool {
        b.isASCIILetter || b.isASCIIDigit || b == 0x5F || b == 0x24
    }

    // A word byte that can begin a word: not a digit (§12.7 IdentifierStart).
    @inline(__always)
    private func startsWord(_ b: UInt8) -> Bool {
        b.isASCIILetter || b == 0x5F || b == 0x24
    }

    // §12.3: a line terminator is LF, CR, or the three bytes of U+2028 / U+2029.
    @inline(__always)
    private func isLineSeparator(at i: Int) -> Bool {
        i + 2 < source.count && source[i] == 0xE2 && source[i + 1] == 0x80
            && (source[i + 2] == 0xA8 || source[i + 2] == 0xA9)
    }

    private func token(_ kind: JavaScriptToken.Kind, _ start: Int, _ end: Int,
                       lineBreak: Bool = false) -> JavaScriptToken {
        JavaScriptToken(kind: kind, start: start, end: end, hasLineBreak: lineBreak)
    }

    // J8: stop. The rest token starts at `start` and runs to the end of the input.
    private func rest(from start: Int) -> JavaScriptToken {
        token(.rest, start, source.count)
    }

    // MARK: Whitespace

    // DESIGN.md "The lexer" (whitespace) and "Words the rules use" (line
    // break): whitespace is tab, VT, FF, space, LF and CR (§12.2, §12.3).
    // One token per run. Other white space (U+00A0, U+FEFF, U+2028 ...) is
    // non-ASCII and stops the lexer (J8.6).
    private func scanWhitespace(_ start: Int) -> JavaScriptToken {
        var i = start
        var lineBreak = false
        while i < source.count {
            let b = source[i]
            if b == 0x0A || b == 0x0D {
                lineBreak = true
            } else if b != 0x09 && b != 0x0B && b != 0x0C && b != 0x20 {
                break
            }
            i += 1
        }
        return token(.whitespace, start, i, lineBreak: lineBreak)
    }

    // MARK: Comments and `/`

    // J2: `//` and `/*` always start comments. Any other `/` is read from the
    // previous significant token: a regular expression, a division (`/` or
    // `/=`, §12.8 DivPunctuator), or uncertain, which stops the lexer (J8.1).
    private func scanSlash(_ start: Int) -> JavaScriptToken {
        switch byte(start + 1) {
        case 0x2F: return scanLineComment(start)
        case 0x2A: return scanBlockComment(start)
        default: break
        }
        switch previous.slash {
        case .regularExpression:
            return scanRegularExpression(start)
        case .endOfExpression where !previous.lineBreakSince:
            return token(.punctuator, start, start + (byte(start + 1) == 0x3D ? 2 : 1))
        case .endOfExpression, .uncertain:
            // J8.1. `.uncertain`: every case J2 lists as uncertain. And after
            // a token that ends an expression with a line break between, `/`
            // may start a new statement in practice or continue the
            // expression (§12.10.3.1): either reading is a guess.
            return rest(from: start)
        }
    }

    // §12.9.5 RegularExpressionLiteral, and DESIGN.md "The lexer": a backslash
    // takes the next byte, a `/` inside `[ … ]` doesn't end the body, and the
    // class ends at the first `]` not taken by a backslash, whatever the
    // flags. A line terminator (LF, CR, U+2028, U+2029) anywhere in the body,
    // even after a backslash, or the end of the input, is J8.2. The flags are
    // the word bytes that follow (IdentifierPartChar, no escapes).
    private func scanRegularExpression(_ start: Int) -> JavaScriptToken {
        var i = start + 1
        var inClass = false
        while i < source.count {
            let b = source[i]
            if b == 0x0A || b == 0x0D || isLineSeparator(at: i) { return rest(from: start) }
            switch b {
            case 0x5C:  // `\`
                guard let next = byte(i + 1), next != 0x0A, next != 0x0D, !isLineSeparator(at: i + 1) else {
                    return rest(from: start)
                }
                i += 2
                continue
            case 0x5B:
                inClass = true
            case 0x5D:
                inClass = false
            case 0x2F where !inClass:
                i += 1
                while i < source.count, isWordByte(source[i]) { i += 1 }
                return token(.regularExpression, start, i)
            default:
                break
            }
            i += 1
        }
        return rest(from: start)
    }

    // §12.4 `//`: to the next LF, CR, U+2028 or U+2029, which is not part of it
    // (DESIGN.md "Working on bytes", "JavaScript comments").
    private func scanLineComment(_ start: Int) -> JavaScriptToken {
        var i = start + 2
        while i < source.count {
            let b = source[i]
            if b == 0x0A || b == 0x0D || isLineSeparator(at: i) { break }
            i += 1
        }
        return token(.lineComment, start, i)
    }

    // §12.4 `/* ... */`: does not nest; a line terminator inside makes it a
    // line break. Unclosed: J8.2. The search for `*/` starts after `/*`, so
    // `/*/` is unclosed.
    private func scanBlockComment(_ start: Int) -> JavaScriptToken {
        var i = start + 2
        var lineBreak = false
        while i < source.count {
            let b = source[i]
            if b == 0x2A, byte(i + 1) == 0x2F {
                return token(.blockComment, start, i + 2, lineBreak: lineBreak)
            }
            if b == 0x0A || b == 0x0D || isLineSeparator(at: i) { lineBreak = true }
            i += 1
        }
        return rest(from: start)
    }

    // MARK: `#`: hashbang and private names

    // §12.5: `#!` only at offset 0, to the end of the line. §12.7
    // PrivateIdentifier: `#` and a word. Any other `#` stops the lexer at the
    // `#`: with no name after it (J8.4), or with a non-ASCII byte or a
    // backslash there (J8.6).
    private func scanHash(_ start: Int) -> JavaScriptToken {
        guard let next = byte(start + 1) else { return rest(from: start) }
        if next == 0x21 {
            if start != 0 { return rest(from: start) }
            var i = 2
            while i < source.count {
                let b = source[i]
                if b == 0x0A || b == 0x0D || isLineSeparator(at: i) { break }
                i += 1
            }
            return token(.hashbang, 0, i)
        }
        guard isWordByte(next) else { return rest(from: start) }
        return token(.privateName, start, wordEnd(from: start + 1))
    }

    // MARK: Words

    // §12.7 IdentifierName, the ASCII part: a run of word bytes. A non-ASCII
    // byte or a backslash right after it is not part of the token: `next()`
    // meets it and stops there (J8.6).
    private func scanWord(_ start: Int) -> JavaScriptToken {
        token(.word, start, wordEnd(from: start))
    }

    /// The end of the run of word bytes from `i`.
    private func wordEnd(from i: Int) -> Int {
        var i = i
        while i < source.count, isWordByte(source[i]) { i += 1 }
        return i
    }

    // MARK: Numbers

    // DESIGN.md "The lexer" (numbers) and J1, from §12.9.3: a number takes
    // every word byte that follows it, so text that isn't a valid number
    // stays in one piece. A legacy octal literal (Annex B.1.1
    // LegacyOctalIntegerLiteral: `0` and then only the digits `0` to `7`, no
    // `_`) takes no fraction and no exponent: `017.toString()` is `017`,
    // `.`, `toString`.
    private func scanNumber(_ start: Int) -> JavaScriptToken {
        var i = start
        let count = source.count

        var prefixed = false
        if source[i] == 0x30, let p = byte(i + 1) {
            switch p {
            case 0x78, 0x58, 0x6F, 0x4F, 0x62, 0x42: prefixed = true  // 0x 0o 0b, either case
            default: break
            }
        }
        if prefixed {
            i += 2
        } else {
            while i < count, isDigitOrSeparator(source[i]) { i += 1 }
            if !isLegacyOctal(start, i) {
                if byte(i) == 0x2E {
                    i += 1
                    while i < count, isDigitOrSeparator(source[i]) { i += 1 }
                }
                if let e = byte(i), e == 0x65 || e == 0x45 {
                    var j = i + 1
                    if let sign = byte(j), sign == 0x2B || sign == 0x2D { j += 1 }
                    if let d = byte(j), d.isASCIIDigit {
                        i = j
                        while i < count, isDigitOrSeparator(source[i]) { i += 1 }
                    }
                }
            }
        }
        return token(.number, start, wordEnd(from: i))
    }

    @inline(__always)
    private func isDigitOrSeparator(_ b: UInt8) -> Bool { b.isASCIIDigit || b == 0x5F }

    /// Annex B.1.1 LegacyOctalIntegerLiteral: the integer part from `start`
    /// to `end` is `0` followed by one or more of the digits `0` to `7`.
    private func isLegacyOctal(_ start: Int, _ end: Int) -> Bool {
        guard end - start >= 2, source[start] == 0x30 else { return false }
        for k in (start + 1)..<end where source[k] < 0x30 || source[k] > 0x37 { return false }
        return true
    }

    // MARK: Strings

    // DESIGN.md "The lexer" (strings) and J1, from §12.9.4: a backslash takes
    // the next byte, and CR LF as a pair. A raw LF or CR, or the end of the
    // input, is J8.2. U+2028 and U+2029 are allowed raw.
    private func scanString(_ start: Int, quote: UInt8) -> JavaScriptToken {
        var i = start + 1
        while i < source.count {
            let b = source[i]
            if b == quote { return token(.string, start, i + 1) }
            if b == 0x0A || b == 0x0D { return rest(from: start) }
            if b == 0x5C {
                guard let next = byte(i + 1) else { return rest(from: start) }
                i += (next == 0x0D && byte(i + 2) == 0x0A) ? 3 : 2
            } else {
                i += 1
            }
        }
        return rest(from: start)
    }

    // MARK: Brackets

    // DESIGN.md "The lexer" (templates) and J8.5: an explicit stack of the
    // open `(`, `{` and `${`. A `)` must find a `(` on top, and a `}` must find
    // a `{` or a `${`; anything else stops the lexer. A `}` that finds a `${`
    // carries on with the template's text (§12.9.6 TemplateMiddle,
    // TemplateTail).
    private mutating func scanBracket(_ start: Int, slashAfterParenthesis: inout SlashAfter?) -> JavaScriptToken {
        switch source[start] {
        case 0x28:  // (
            // "Statement head": the `( … )` after `if`, `while`, `for`, `for
            // await` or `with` as keywords, which a statement follows: §14.6
            // (if), §14.7 (while, do-while, for, for-in/of, for await), §14.11
            // (with). After the `)` of `do … while ( … )` a `;` follows, which
            // §12.10.1 rule 1 inserts when it is missing, so a new statement
            // starts there too.
            stack.append(previous.opensStatementHead ? .statementHead : .parenthesis)
        case 0x29:  // )
            guard let top = stack.last, top != .brace, top != .substitution else { return rest(from: start) }
            stack.removeLast()
            // J2: a regular expression follows the `)` of a statement head,
            // and any other `)` ends an expression.
            slashAfterParenthesis = top == .statementHead ? .regularExpression : .endOfExpression
        case 0x7B:  // {
            stack.append(.brace)
        default:  // }
            guard let top = stack.last, top == .brace || top == .substitution else { return rest(from: start) }
            stack.removeLast()
            if top == .substitution { return scanTemplateText(start) }
        }
        return token(.punctuator, start, start + 1)
    }

    // MARK: Templates

    // §12.9.6 NoSubstitutionTemplate and TemplateHead.
    private mutating func scanBacktick(_ start: Int) -> JavaScriptToken {
        scanTemplateText(start)
    }

    // §12.9.6 template characters, from the `` ` `` or `}` at `start` that
    // begins this piece: a backslash takes the next byte, `${` opens a
    // substitution (pushed on the stack), and a `` ` `` ends the template.
    // Line terminators are allowed raw. The end of the input is J8.2, and
    // the rest token starts at `start`.
    private mutating func scanTemplateText(_ start: Int) -> JavaScriptToken {
        let fromBacktick = source[start] == 0x60
        var i = start + 1
        while i < source.count {
            switch source[i] {
            case 0x60:
                return token(fromBacktick ? .template : .templateTail, start, i + 1)
            case 0x24 where byte(i + 1) == 0x7B:  // ${
                stack.append(.substitution)
                return token(fromBacktick ? .templateHead : .templateMiddle, start, i + 2)
            case 0x5C:
                guard i + 1 < source.count else { return rest(from: start) }
                i += 2
            default:
                i += 1
            }
        }
        return rest(from: start)
    }

    // MARK: Punctuators

    // DESIGN.md "The lexer" (punctuators): §12.8 OtherPunctuator, longest
    // match first. `?.` is not taken when a digit follows
    // (OptionalChainingPunctuator). A byte that starts no token stops the
    // lexer: `@`, a control character, 0x7F (J8.4), and a non-ASCII byte or
    // a backslash (J8.6). J7 (Annex B.1.1): `<!--` stops the lexer, and so
    // does `-->` with no token before it on its line.
    // `( ) { }` go to scanBracket and `/` to scanSlash.
    private func scanPunctuatorOrStop(_ start: Int) -> JavaScriptToken {
        let b = source[start]
        let b1 = byte(start + 1)
        let b2 = byte(start + 2)
        let b3 = byte(start + 3)
        var length = 1
        switch b {
        case 0x5B, 0x5D, 0x3B, 0x2C, 0x7E, 0x3A:
            break  // [ ] ; , ~ :
        case 0x2E:  // . ...
            if b1 == 0x2E && b2 == 0x2E { length = 3 }
        case 0x3C:  // < <= << <<=
            // J7, J8.3: `<!--` starts a comment in a script, anywhere.
            if b1 == 0x21 && b2 == 0x2D && b3 == 0x2D { return rest(from: start) }
            if b1 == 0x3C { length = b2 == 0x3D ? 3 : 2 } else if b1 == 0x3D { length = 2 }
        case 0x3E:  // > >= >> >>= >>> >>>=
            if b1 == 0x3E {
                if b2 == 0x3E { length = b3 == 0x3D ? 4 : 3 } else { length = b2 == 0x3D ? 3 : 2 }
            } else if b1 == 0x3D { length = 2 }
        case 0x3D:  // = == === =>
            if b1 == 0x3D { length = b2 == 0x3D ? 3 : 2 } else if b1 == 0x3E { length = 2 }
        case 0x21:  // ! != !==
            if b1 == 0x3D { length = b2 == 0x3D ? 3 : 2 }
        case 0x2B:  // + ++ +=
            if b1 == 0x2B || b1 == 0x3D { length = 2 }
        case 0x2D:  // - -- -=
            // J7, J8.3: `-->` starts a comment in a script when it starts the
            // input or has no token before it on its line.
            if b1 == 0x2D && b2 == 0x3E && (!previous.exists || previous.lineBreakSince) {
                return rest(from: start)
            }
            if b1 == 0x2D || b1 == 0x3D { length = 2 }
        case 0x2A:  // * ** **= *=
            if b1 == 0x2A { length = b2 == 0x3D ? 3 : 2 } else if b1 == 0x3D { length = 2 }
        case 0x25, 0x5E:  // % %= ^ ^=
            if b1 == 0x3D { length = 2 }
        case 0x26, 0x7C:  // & && &&= &= (and the same for |)
            if b1 == b { length = b2 == 0x3D ? 3 : 2 } else if b1 == 0x3D { length = 2 }
        case 0x3F:  // ? ?? ??= ?.
            if b1 == 0x3F {
                length = b2 == 0x3D ? 3 : 2
            } else if b1 == 0x2E, !(b2.map { $0.isASCIIDigit } ?? false) {
                length = 2
            }
        default:
            // J8.4, J8.6: a byte that can start no token, a byte >= 0x80, or
            // a backslash.
            return rest(from: start)
        }
        return token(.punctuator, start, start + length)
    }
}
