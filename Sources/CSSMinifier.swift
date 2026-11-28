//
//  CSSMinifier.swift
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

// The CSS minifier. It copies every significant token byte for byte (R1) and
// decides, for each gap of whitespace and comments between two significant
// tokens, what to emit (R2, R3). Whether the context keeps a gap's whitespace
// comes from `CSSContext` (statement boundaries, R4 to R7), which also says
// which semicolons the walk holds back (R8). The context runs over the bracket
// partners and cut-off point found by `CSSStructure` (R9).
//
// The rule numbers R1 to R9 are defined in DESIGN.md, "CSS: how it works".

/// Makes CSS smaller by removing whitespace and comments, and the `;` before
/// a `}`. The output always means what the input meant, and an invalid
/// construct is never turned into a valid one.
public enum CSSMinifier {
    /// Minifies a stylesheet.
    ///
    /// - Parameter keepBangComments: Keep `/*! ... */` comments, which
    ///   usually hold licence headers.
    public static func minify(_ source: String, keepBangComments: Bool = false) -> String {
        var source = source
        let bytes = source.withUTF8 { minify($0, keepBangComments: keepBangComments) }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// Minifies a stylesheet given as UTF-8 bytes. Bytes that aren't valid
    /// UTF-8 are copied like any other non-ASCII byte.
    ///
    /// For callers that already hold UTF-8 data.
    public static func minify(_ source: some Collection<UInt8>, keepBangComments: Bool = false) -> [UInt8] {
        if let result = source.withContiguousStorageIfAvailable({
            minify($0, keepBangComments: keepBangComments)
        }) {
            return result
        }
        // No contiguous storage: copy into an array. (An empty array's buffer
        // may have a nil base address; the tokenizer only indexes within count.)
        let copy = Array(source)
        return copy.withUnsafeBufferPointer { minify($0, keepBangComments: keepBangComments) }
    }

    /// The one implementation.
    static func minify(_ input: UnsafeBufferPointer<UInt8>, keepBangComments: Bool) -> [UInt8] {
        var output: [UInt8] = []
        output.reserveCapacity(input.count)
        // A leading byte order mark is copied, and the rest is minified as if
        // it were the whole input: all offsets below are relative to it.
        var source = input
        let hadByteOrderMark = startsWithByteOrderMark(input)
        if hadByteOrderMark {
            output.append(contentsOf: byteOrderMark)
            source = UnsafeBufferPointer(rebasing: input[3...])
        }
        if source.count == 0 { return output }

        let tokens = CSSTokenizer.tokenize(source)
        let structure = CSSStructure(tokens: tokens)
        var context = CSSContext(structure: structure, tokens: tokens, source: source)
        let sig = structure.significant

        // `@charset`: a browser honours it only as the exact bytes
        // `@charset "…";` at the very start of the file (CSS Syntax 3 "determine
        // the fallback encoding"), and never after a byte order mark. When the
        // first statement starts with the at-keyword `@charset` (those bytes
        // exactly), every gap inside it is copied as written, through the gap
        // before its `;` or `{`, so a statement the browser ignores never becomes one
        // it honours.
        var copyingCharsetGaps = !hadByteOrderMark && structure.limit > 0
            && isCharsetKeyword(tokens[sig[0]], in: source)

        // Where the gap before the first significant token began.
        var gapStart = 0
        // R8: statement-level semicolons not yet emitted. Holding them, rather
        // than looking ahead for the `}`, keeps a long run of `;` linear.
        var heldSemicolons = 0
        for p in 0..<structure.limit {
            let index = sig[p]
            if heldSemicolons > 0 && !context.isEmptyStatement(p) {
                // R8 (CSS Syntax 3 "consume a block's contents", "consume a
                // declaration"): before the block's `}` a `;` ends nothing the
                // `}` would not, so the held ones go. Before anything else (but
                // another held `;`) they are emitted, ahead of the gap (a
                // statement boundary, so only kept comments).
                if !context.endsBlock(p) {
                    output.append(contentsOf: repeatElement(0x3B, count: heldSemicolons))
                }
                heldSemicolons = 0
            }
            if p == 0 {
                // The gap at the very start of the input: only kept comments.
                emitGap(after: nil, before: index, gap: 0..<index, keep: false,
                        tokens: tokens, source: source, keepBangComments: keepBangComments,
                        into: &output)
                // A token is never brought to the start of the file when being
                // there changes what it means: a `@charset` statement would be
                // honoured, and a byte order mark (the first bytes of an ident
                // here) would be dropped. If the gap had bytes and none were
                // emitted, one space stays.
                if index > 0 && output.isEmpty
                    && (copyingCharsetGaps || startsWithByteOrderMark(UnsafeBufferPointer(
                        rebasing: source[tokens[index].start..<tokens[index].end]))) {
                    output.append(0x20)
                }
            } else if copyingCharsetGaps {
                // The first `@charset` statement: its gaps are copied as written.
                output.append(contentsOf: UnsafeBufferPointer(
                    rebasing: source[tokens[gapStart].start..<tokens[index].start]))
            } else if gapStart < index {
                let keep = context.keepsWhitespace(before: p)
                emitGap(after: sig[p - 1], before: index, gap: gapStart..<index, keep: keep,
                        tokens: tokens, source: source, keepBangComments: keepBangComments,
                        into: &output)
            }
            gapStart = index + 1
            let held = context.advance(past: p)
            if copyingCharsetGaps && context.isBetweenStatements {
                copyingCharsetGaps = false  // past the `@charset` statement's `;` or `{`
            }
            if held {
                heldSemicolons += 1  // R8: a `;` is one byte, so a count will do.
                continue
            }
            // R1 (CSS Syntax 3 §4, §9): a significant token is copied byte for
            // byte. Its bytes re-tokenize to the same token as long as its
            // neighbours are kept apart as §9 requires (R3).
            output.append(contentsOf: UnsafeBufferPointer(
                rebasing: source[tokens[index].start..<tokens[index].end]))
        }
        // R8 and R9: semicolons still held at the cut-off (or the end) are
        // emitted. The tail is copied from the end of the last significant
        // token, which may be one of them.
        output.append(contentsOf: repeatElement(0x3B, count: heldSemicolons))

        if let copyFrom = structure.copyFrom {
            // R9: from the end of the last significant token before the fault,
            // everything is copied as written.
            output.append(contentsOf: UnsafeBufferPointer(
                rebasing: source[copyFrom..<source.count]))
        } else {
            // The gap at the end of the input: only kept comments.
            emitGap(after: structure.limit > 0 ? sig[structure.limit - 1] : nil, before: nil,
                    gap: gapStart..<tokens.count, keep: false,
                    tokens: tokens, source: source, keepBangComments: keepBangComments,
                    into: &output)
        }
        return output
    }

    /// Whether `token` is the at-keyword `@charset`, exactly those bytes
    /// (lowercase, as the browser's check compares bytes).
    private static func isCharsetKeyword(_ token: CSSToken,
                                         in source: UnsafeBufferPointer<UInt8>) -> Bool {
        guard token.kind == .atKeyword, token.end - token.start == 8 else { return false }
        let charset: StaticString = "@charset"
        return charset.withUTF8Buffer { expected in
            for offset in 0..<8 where source[token.start + offset] != expected[offset] {
                return false
            }
            return true
        }
    }

    /// R2: emit one gap, the whitespace and comment tokens `gap` between the
    /// significant tokens `a` and `b` (either may be missing at the input's ends).
    /// `keep` is the context's answer (R4 to R7, statement boundaries); R3
    /// overrides a false answer.
    private static func emitGap(
        after a: Int?, before b: Int?, gap: Range<Int>, keep: Bool,
        tokens: [CSSToken], source: UnsafeBufferPointer<UInt8>,
        keepBangComments: Bool, into output: inout [UInt8]
    ) {
        if gap.isEmpty { return }

        // R2.1: after the delim `\` (which only exists in front of a newline),
        // copy the whole gap as written. Any change would turn it into an escape:
        // a `\` followed by anything but a newline is a valid escape (CSS Syntax 3
        // §4.3.8), and §9 serializes that delim followed by a newline.
        if let a, tokens[a].kind == .delim, source[tokens[a].start] == 0x5C {
            output.append(contentsOf: UnsafeBufferPointer(
                rebasing: source[tokens[gap.first!].start..<tokens[gap.last!].end]))
            return
        }

        // R2.2: emit each kept comment as written.
        var sawWhitespace = false
        var sawComment = false
        var keptComment = false
        for t in gap {
            let token = tokens[t]
            switch token.kind {
            case .whitespace:
                sawWhitespace = true
            case .comment:
                sawComment = true
                // A kept comment is `/*!` ... `*/` and keepBangComments is on.
                if keepBangComments, source[token.start + 2] == 0x21 {
                    output.append(contentsOf: UnsafeBufferPointer(
                        rebasing: source[token.start..<token.end]))
                    keptComment = true
                }
            default:
                // Not reached: an unclosed comment is a fault (R9), so the walk
                // stops before it. Treated as a comment, never kept.
                sawComment = true
            }
        }

        // At the very start or end of the input, only kept comments are emitted.
        guard let a, let b else { return }

        // R2.3: the space stays if the context keeps it, or if R3 says the pair must
        // be separated (R3 overrides the context). The cheap check comes first.
        if sawWhitespace && (keep
                             || tokens[a].needsSeparator(before: tokens[b], in: source)) {
            // One space. If A ends with an open hex escape and no kept comment
            // sits in between, `/**/` stops the escape from swallowing the space (§9).
            if tokens[a].endsWithOpenEscape && !keptComment {
                output.append(contentsOf: [0x2F, 0x2A, 0x2A, 0x2F])
            }
            output.append(0x20)
        } else if sawComment && !keptComment
                    && tokens[a].needsSeparator(before: tokens[b], in: source) {
            // R2.4 and R3: a comment was the only separator, so `/**/` stays (§9).
            output.append(contentsOf: [0x2F, 0x2A, 0x2A, 0x2F])
        }
    }
}
