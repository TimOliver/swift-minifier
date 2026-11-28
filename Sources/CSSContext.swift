//
//  CSSContext.swift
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

// MARK: - Statements and their contexts

/// What kind of statement the walk is in.
enum CSSStatement {
    /// Between statements: the next significant token starts one, or is the
    /// `}` that closes the block.
    case none
    /// A qualified rule's prelude, up to its `{` (R4).
    case qualifiedRule
    /// An at-rule's prelude, up to its `;` or `{`, or the enclosing block's `}` (R5).
    case atRule
    /// A declaration whose name is not custom, up to its `;` or the block's `}` (R6).
    case declaration
    /// A declaration whose value is kept as written (R7): a custom property
    /// (its name starts with `--` once unescaped), a declaration named
    /// `initial-value` or `result` or with a backslash in its name, or one
    /// whose value is one `{}` block, alone or followed by a `!`.
    case customProperty
}

/// The walk's context: the statement it is in, the bracket depth inside that
/// statement, and how many `{}` blocks are open.
///
/// The walk visits the significant tokens before the cut-off in order, and for
/// each position `p` calls, in this order: `isEmptyStatement(p)` and
/// `endsBlock(p)` (R8), then `keepsWhitespace(before: p)` for the gap before
/// it, then `advance(past: p)`. The questions read the state after `p - 1`;
/// only `advance` changes it.
///
/// It relies on three things:
/// - Every opener before the cut-off has a partner (R9 cuts off at the first
///   that doesn't), so a lookahead from inside a block always stops at that
///   block's `}`.
/// - Depth counts only matched brackets: a stray closer is an ordinary token.
/// - A block always ends the statement that opened it, so nested blocks need
///   no saved state beyond their count: after a block's `}` the walk is
///   between statements again.
struct CSSContext {
    private let structure: CSSStructure
    private let tokens: [CSSToken]
    private let source: UnsafeBufferPointer<UInt8>

    /// The statement the last significant token belongs to.
    private var statement: CSSStatement = .none
    /// Open `{}` blocks around the current statement; 0 is the top level.
    private var blockDepth = 0
    /// Brackets open inside the current statement: `(`, function, `[`, and a
    /// `{` that does not end a prelude.
    private var depth = 0
    /// How many of those are `[`.
    private var squareDepth = 0

    /// R7: which part of a custom property the last significant token was in.
    private enum CustomPart {
        /// Its name (R6 applies, up to and including the gap before the colon).
        case name
        /// Its colon: no value token has been seen yet.
        case colon
        /// Its value.
        case value
    }
    private var customPart = CustomPart.name

    /// R6: in an ordinary declaration, the position of the `)` that closes the
    /// outermost raw function (`if(`, `style(`, `selector(`, or one with an
    /// escaped name) the walk is inside, or -1. Gaps up to and including the
    /// one before it keep their whitespace.
    private var rawUntil = -1

    init(structure: CSSStructure, tokens: [CSSToken], source: UnsafeBufferPointer<UInt8>) {
        self.structure = structure
        self.tokens = tokens
        self.source = source
    }

    private func kind(_ p: Int) -> CSSToken.Kind { structure.kinds[p] }

    /// Whether the walk is between statements: the last token ended one, or
    /// none has started.
    var isBetweenStatements: Bool { statement == .none }

    /// A delim `>`, `+` or `~`: a selector combinator (Selectors 4 "Combinators").
    private func isCombinator(_ p: Int) -> Bool {
        let token = tokens[structure.significant[p]]
        guard token.kind == .delim else { return false }
        let b = source[token.start]
        return b == 0x3E || b == 0x2B || b == 0x7E
    }

    /// Whether the token at `p` is the delim `byte`.
    private func isDelim(_ p: Int, _ byte: UInt8) -> Bool {
        kind(p) == .delim && source[tokens[structure.significant[p]].start] == byte
    }

    /// The `}` that closes the block around the current statement.
    private func closesBlock(_ p: Int) -> Bool {
        kind(p) == .rightCurly && structure.partner[p] >= 0 && depth == 0 && blockDepth > 0
    }

    /// R8: whether `p` is the `}` that closes the current block, arriving
    /// between statements. Held semicolons before it are dropped.
    func endsBlock(_ p: Int) -> Bool {
        statement == .none && closesBlock(p)
    }

    /// R8: whether `p` is a `;` standing alone as an empty statement in a `{}`
    /// block. `advance(past:)` will hold it, so held semicolons before it stay held.
    func isEmptyStatement(_ p: Int) -> Bool {
        statement == .none && blockDepth > 0 && kind(p) == .semicolon
    }

    /// R6: a token next to which a declaration's whitespace goes: `,` `:` `;`
    /// `{` `}`, delim `/`, delim `!`. None of these is part of a longer token
    /// with its neighbours (§9), and in a declaration's value ("consume a
    /// declaration") the whitespace next to them carries no meaning.
    private func isDeclarationPunctuation(_ p: Int) -> Bool {
        switch kind(p) {
        case .comma, .colon, .semicolon, .leftCurly, .rightCurly:
            return true
        case .delim:
            return isDelim(p, 0x2F) || isDelim(p, 0x21)
        default:
            return false
        }
    }

    /// R6 for the gap between `a` and `p`: kept unless either is punctuation.
    private func declarationKeeps(_ a: Int, _ p: Int) -> Bool {
        !(isDeclarationPunctuation(a) || isDeclarationPunctuation(p))
    }

    /// Whether the token at `p` has a backslash anywhere in its bytes.
    private func hasBackslash(_ p: Int) -> Bool {
        let token = tokens[structure.significant[p]]
        var i = token.start
        while i < token.end {
            if source[i] == 0x5C { return true }
            i += 1
        }
        return false
    }

    /// Whether the token at `p`, less its last `trim` bytes, equals `name`
    /// (lowercase ASCII), ignoring ASCII case. Compares raw bytes.
    private func hasName(_ p: Int, _ name: StaticString, trim: Int = 0) -> Bool {
        let token = tokens[structure.significant[p]]
        guard token.end - token.start - trim == name.utf8CodeUnitCount else { return false }
        return name.withUTF8Buffer { expected in
            for (offset, e) in expected.enumerated() {
                var b = source[token.start + offset]
                if b >= 0x41 && b <= 0x5A { b |= 0x20 }
                if b != e { return false }
            }
            return true
        }
    }

    /// R6: a raw function, inside whose parentheses every gap keeps its
    /// whitespace. Its name is `if`, `style` or `selector` (ASCII
    /// case-insensitive), or contains a backslash (an escaped name, not
    /// decoded, which might spell any of them). `if()` and `style()` compare a
    /// custom property's value as written, and `selector()` holds a selector,
    /// where whitespace is a combinator.
    private func isRawFunction(_ p: Int) -> Bool {
        kind(p) == .function
            && (hasName(p, "if", trim: 1) || hasName(p, "style", trim: 1)
                || hasName(p, "selector", trim: 1) || hasBackslash(p))
    }

    /// Whether the context keeps the whitespace in the gap before position `p`
    /// (the gap after `p - 1`). The state is that after `p - 1`.
    func keepsWhitespace(before p: Int) -> Bool {
        let a = p - 1
        // Statement boundaries: before a statement's first token, and before the
        // `}` that closes a block, only kept comments are emitted ("consume a
        // stylesheet's contents" and "consume a block's contents" discard
        // whitespace between statements). A custom property's value is the
        // exception (R7, below).
        if statement == .none { return false }
        if closesBlock(p) && statement != .customProperty { return false }

        switch statement {
        case .qualifiedRule:
            // R4 (Selectors 4 "Combinators"; CSS Syntax 3 "consume a qualified
            // rule"): whitespace in a selector is the descendant combinator, except:
            // - before the rule's `{`;
            if kind(p) == .leftCurly && depth == 0 { return false }
            // - next to a `,`, unless inside `[…]` (an attribute selector's value);
            if (kind(a) == .comma || kind(p) == .comma) && squareDepth == 0 { return false }
            // - next to the combinators `>`, `+`, `~`, at depth 0 only.
            if depth == 0 && (isCombinator(a) || isCombinator(p)) {
                return false
            }
            return true
        case .atRule:
            // R5 (CSS Syntax 3 "consume an at-rule"): an at-rule's prelude keeps its whitespace,
            // except before the terminating `{` or `;`, and next to a `,` at depth 0.
            if depth == 0 && (kind(p) == .leftCurly || kind(p) == .semicolon) { return false }
            // The comma rule wins over the space after the at-keyword: `@x , y;` gives `@x,y;`.
            if depth == 0 && (kind(a) == .comma || kind(p) == .comma) { return false }
            return true
        case .declaration:
            // R6: inside a raw function (`if(…)`, `style(…)`, `selector(…)`, or
            // one with an escaped name), every gap keeps its whitespace. "If in
            // doubt, keep the whitespace."
            if p <= rawUntil { return true }
            // R6 (CSS Syntax 3 "consume a declaration"): in a declaration, at any depth, whitespace
            // is kept except next to `,` `:` `;` `{` `}`, delim `/`, delim `!`.
            return declarationKeeps(a, p)
        case .customProperty:
            // R7 (CSS Syntax 3 "consume a declaration", CSS Variables 1): a custom property's
            // value is kept as written, so its whitespace stays as one space,
            // except right after the colon and right before the terminator (the
            // first depth-0 `;` or the block's `}`).
            let isTerminator = closesBlock(p) || (depth == 0 && kind(p) == .semicolon)
            switch customPart {
            case .name:
                // The name is R6's: the gap before the colon goes.
                return declarationKeeps(a, p)
            case .colon:
                // An empty value that has whitespace keeps one space: it is
                // observable, and valid where an empty one may not be.
                // So does a value that is only `!important`
                // (B is a delim `!`): its declared value is that whitespace.
                return isTerminator || isDelim(p, 0x21)
            case .value:
                return !isTerminator
            }
        case .none:
            return false
        }
    }

    /// Moves the context past the significant token at position `p`.
    /// Returns true when `p` is a `;` that the walk holds back (R8): one that
    /// ends a declaration or a custom property in a `{}` block, or stands
    /// alone there as an empty statement. An at-rule's `;`, a `;` at the top
    /// level and a `;` inside brackets are never held.
    mutating func advance(past p: Int) -> Bool {
        if statement == .none {
            if closesBlock(p) {
                blockDepth -= 1
                return false
            }
            // "Consume a stylesheet's contents": at the top level, a CDO or CDC
            // token is discarded: it is a
            // statement of its own, so the gaps on both sides are boundaries.
            // Later in a prelude, or inside a block, it is an ordinary token.
            if blockDepth == 0 && (kind(p) == .cdo || kind(p) == .cdc) { return false }
            statement = classify(p)
            depth = 0
            squareDepth = 0
            customPart = .name
            rawUntil = -1
        }

        let k = kind(p)
        if closesBlock(p) {
            // The enclosing block's `}` ends an unterminated declaration or a
            // nested at-rule ("consume an at-rule" and "consume a declaration",
            // nested, leave it to the block).
            blockDepth -= 1
            statement = .none
            return false
        }
        switch statement {
        case .qualifiedRule, .atRule:
            // "Consume an at-rule", "consume a qualified rule": a prelude ends at
            // its `{` at depth 0, which opens the block whose contents are
            // statements again ("consume a block's contents").
            if k == .leftCurly && depth == 0 {
                blockDepth += 1
                statement = .none
                return false
            }
            // "Consume an at-rule": an at-rule without a block ends at its `;`, which R8
            // never holds.
            if statement == .atRule && k == .semicolon && depth == 0 {
                statement = .none
                return false
            }
        case .declaration, .customProperty:
            // "Consume a declaration": it ends at its `;`. R8 holds it: before
            // the block's `}` it is redundant ("consume a block's contents" ends
            // the declaration there too).
            // Declarations only exist inside a block. An empty statement is
            // classified as a declaration that ends at once, so its `;` is held too.
            if k == .semicolon && depth == 0 {
                statement = .none
                return true
            }
            // R6: entering the outermost raw function.
            if statement == .declaration, p > rawUntil, isRawFunction(p),
               structure.partner[p] > p {
                rawUntil = structure.partner[p]
            }
            // R7: past the colon, every token is part of the value.
            if statement == .customProperty {
                if customPart == .name {
                    if k == .colon { customPart = .colon }
                } else {
                    customPart = .value
                }
            }
        case .none:
            break
        }
        trackDepth(p)
        return false
    }

    /// Counts brackets inside the current statement. Stray closers (no partner)
    /// are ordinary tokens and never take the depth below 0.
    private mutating func trackDepth(_ p: Int) {
        guard structure.partner[p] >= 0 else { return }
        switch kind(p) {
        case .leftParen, .function, .leftCurly:
            depth += 1
        case .leftSquare:
            depth += 1
            squareDepth += 1
        case .rightParen, .rightCurly:
            if depth > 0 { depth -= 1 }
        case .rightSquare:
            if depth > 0 { depth -= 1 }
            if squareDepth > 0 { squareDepth -= 1 }
        default:
            break
        }
    }

    /// Classifying statements. `p` is the statement's first token.
    private func classify(_ p: Int) -> CSSStatement {
        // "Consume a stylesheet's contents", "consume a block's contents": an
        // at-keyword starts an at-rule.
        if kind(p) == .atKeyword { return .atRule }
        // At the top level, anything else starts a qualified rule.
        if blockDepth == 0 { return .qualifiedRule }
        // "Consume a declaration", and the note in "consume a qualified rule": a
        // custom name followed by a colon is a declaration, even if a `{` comes
        // before any `;`.
        if isCustomName(p), p + 1 < structure.significant.count, kind(p + 1) == .colon {
            return .customProperty
        }
        let partner = structure.partner
        // "Consume a declaration": `name : {…}` followed by the statement's end
        // (a `;`, or the block's `}`) is a declaration whose value is exactly
        // one `{}` block. Such a value is read back as written, so it is kept
        // as written, like a custom property's (R7), up to its terminator. The
        // spec removes a trailing `!important` before it looks at the value,
        // so a delim `!` after the block counts too. That is a little wider
        // than `!important` exactly, which is safe: a value kept as written
        // only keeps more whitespace. One look at the token after the block's
        // partner decides it. If anything else follows the block, the
        // statement is a nested rule, as below.
        if kind(p) == .ident, p + 2 < partner.count, kind(p + 1) == .colon,
           kind(p + 2) == .leftCurly, partner[p + 2] > p + 2 {
            let after = partner[p + 2] + 1
            if after < partner.count,
               kind(after) == .semicolon || isDelim(after, 0x21)
                || (kind(after) == .rightCurly && partner[after] >= 0) {
                return .customProperty
            }
        }
        // "Consume a block's contents": otherwise look ahead to the first
        // depth-0 `;`, `{` or the block's `}`, jumping over nested brackets by
        // their partners. Only the statement's own depth-0 tokens are visited,
        // so this stays linear. It runs over all significant tokens, not just
        // those before the cut-off: that is what the spec's parser sees.
        var q = p
        while q < partner.count {
            switch kind(q) {
            case .leftCurly:
                return .qualifiedRule
            case .semicolon:
                return isRawValuedName(p) ? .customProperty : .declaration
            case .rightCurly where partner[q] >= 0:
                // the block's `}`: nested ones are jumped over
                return isRawValuedName(p) ? .customProperty : .declaration
            case .leftParen, .function, .leftSquare:
                if partner[q] > q {
                    q = partner[q] + 1
                    continue
                }
            default:
                break
            }
            q += 1
        }
        // Not reached before the cut-off: the enclosing block's `}` exists. A
        // selector is the cautious choice.
        return .qualifiedRule
    }

    /// R7: a declaration whose name is `initial-value` (the `@property`
    /// descriptor, CSS Properties and Values API 1) or `result` (the
    /// `@function` descriptor, CSS Functions and Mixins 1), ASCII
    /// case-insensitive on the raw bytes, or whose name has a backslash in it
    /// (escaped, not decoded), followed by a colon. Its value is kept as
    /// written, like a custom property's: both are read back as written, and
    /// "if in doubt, keep the whitespace". Only asked once the lookahead has
    /// said "declaration".
    private func isRawValuedName(_ p: Int) -> Bool {
        guard kind(p) == .ident, p + 1 < structure.significant.count,
              kind(p + 1) == .colon else { return false }
        return hasName(p, "initial-value") || hasName(p, "result") || hasBackslash(p)
    }

    /// R7: an ident whose unescaped value starts with `--` (§4.3.12 "consume
    /// an ident sequence" and §4.3.7: `\2d-x` counts). Decodes at most the
    /// first two code points.
    private func isCustomName(_ p: Int) -> Bool {
        let token = tokens[structure.significant[p]]
        guard token.kind == .ident else { return false }
        var i = token.start
        for _ in 0..<2 {
            guard i < token.end else { return false }
            var value = UInt32(source[i])
            if source[i] == 0x5C, i + 1 < token.end {
                // §4.3.7 Consume an escaped code point.
                i += 1
                if source[i].isASCIIHexDigit {
                    value = 0
                    var digits = 0
                    while i < token.end, digits < 6, source[i].isASCIIHexDigit {
                        let d = source[i]
                        value = value &* 16 &+ UInt32(d.isASCIIDigit ? d - 0x30 : (d | 0x20) - 0x61 + 10)
                        i += 1
                        digits += 1
                    }
                    // One whitespace after a hex escape belongs to it; CRLF counts as one.
                    if i < token.end, source[i] == 0x0D, i + 1 < token.end, source[i + 1] == 0x0A {
                        i += 2
                    } else if i < token.end, source[i] == 0x20 || source[i] == 0x09
                                || source[i] == 0x0A || source[i] == 0x0C || source[i] == 0x0D {
                        i += 1
                    }
                } else {
                    value = UInt32(source[i])
                    i += 1
                }
            } else {
                i += 1
            }
            if value != 0x2D { return false }
        }
        return true
    }
}
