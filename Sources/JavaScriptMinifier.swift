//
//  JavaScriptMinifier.swift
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

// The JavaScript minifier. It walks the lexer's tokens once, with no token
// array, copies every significant token byte for byte (J1) and decides, for
// each gap of whitespace and comments between two of them, what to write:
// nothing, one space (J3, `needsSeparator`) or one line break (J4,
// `keepsLineBreak`). Comments are dropped, or kept on request (J5). The start
// and the end of the file follow J6. When the lexer stops (J8), the rest of
// the input is copied as written from the end of the last significant token.
//
// The rule numbers J1 to J8 are defined in DESIGN.md, "JavaScript: how it
// works". The lexical grammar is ECMA-262 §12.

/// Makes JavaScript smaller by removing whitespace and comments. No token is
/// added, removed or changed, semicolons included. The output always means
/// what the input meant: where the minifier can't be certain of the meaning
/// (an uncertain `/`, broken or unusual syntax, or a non-ASCII character
/// outside strings, templates, regular expressions and comments), it copies
/// the rest of the input as written.
public enum JavaScriptMinifier {
    /// Minifies a script or module.
    ///
    /// - Parameter keepBangComments: Keep `/*! ... */` comments, which
    ///   usually hold licence headers.
    public static func minify(_ source: String, keepBangComments: Bool = false) -> String {
        var source = source
        let bytes = source.withUTF8 { minify($0, keepBangComments: keepBangComments) }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// Minifies a script or module given as UTF-8 bytes. Bytes that aren't
    /// valid UTF-8 are handled like any other non-ASCII byte, and never
    /// changed.
    ///
    /// For callers that already hold UTF-8 data.
    public static func minify(_ source: some Collection<UInt8>, keepBangComments: Bool = false) -> [UInt8] {
        if let result = source.withContiguousStorageIfAvailable({
            minify($0, keepBangComments: keepBangComments)
        }) {
            return result
        }
        // No contiguous storage: copy into an array. (An empty array's buffer
        // may have a nil base address; the lexer only indexes within count.)
        let copy = Array(source)
        return copy.withUnsafeBufferPointer { minify($0, keepBangComments: keepBangComments) }
    }

    /// The one implementation.
    static func minify(_ input: UnsafeBufferPointer<UInt8>, keepBangComments: Bool) -> [UInt8] {
        var output: [UInt8] = []
        output.reserveCapacity(input.count)
        // J6 ("Working on bytes"; ECMA-262 §12.2, U+FEFF): a leading byte
        // order mark is copied, and the rest is minified as if it were the
        // whole input: all offsets below are relative to it.
        var source = input
        if startsWithByteOrderMark(input) {
            output.append(contentsOf: byteOrderMark)
            source = UnsafeBufferPointer(rebasing: input[3...])
        }
        if source.count == 0 { return output }

        // The previous significant token, if any. The hashbang is not one.
        var previous: JavaScriptToken? = nil
        // J8 (§12.7 to §12.9): where the output and the source stood at the
        // end of the last significant token (or after the hashbang line and
        // its line break, or at the start). The rest is copied from here.
        var cutLength = output.count
        var cutSource = 0
        // The current gap: whether it holds anything, whether it holds a line
        // break, whether a kept comment was written for it, and whether a kept
        // comment held a line break.
        var gapHasContent = false
        var gapHasLineBreak = false
        var gapWroteComment = false
        var keptCommentHadLineBreak = false

        var lexer = JavaScriptLexer(source)
        while let token = lexer.next() {
            switch token.kind {
            case .whitespace, .lineComment:
                // "Words the rules use" (gap, line break), for J4 (§12.2, §12.3,
                // §12.4): a line break is LF or CR in whitespace; the line end
                // after a `//` comment is whitespace.
                gapHasContent = true
                if token.hasLineBreak { gapHasLineBreak = true }

            case .blockComment:
                // J5: a comment with a line break counts as one for J4 (§12.4).
                gapHasContent = true
                if token.hasLineBreak { gapHasLineBreak = true }
                guard keepBangComments, isBangComment(token, in: source) else { break }
                // J5 (§12.4): if A is the `/` operator, one space goes in front
                // of the first kept comment, or the two would read as `//`. A
                // regular expression's closing `/` can't start a comment
                // (§12.9.5), so it gets none.
                if !gapWroteComment, let a = previous, isDivisionSlash(a, in: source) {
                    output.append(0x20)
                }
                append(token, from: source, to: &output)
                gapWroteComment = true
                if token.hasLineBreak { keptCommentHadLineBreak = true }

            case .hashbang:
                // J6, §12.5: the hashbang line is copied (J1), and the line
                // break after it is written as `\n`. U+2028 and U+2029 stop
                // the lexer (J8.6) and are copied with the rest. CR LF is one
                // break.
                append(token, from: source, to: &output)
                var after = token.end
                if after < source.count, source[after] == 0x0A || source[after] == 0x0D {
                    output.append(0x0A)
                    if source[after] == 0x0D, after + 1 < source.count, source[after + 1] == 0x0A {
                        after += 1
                    }
                    after += 1
                }
                // The whitespace after it is part of the gap before the first
                // token, which writes only kept comments (J6).
                cutLength = output.count
                cutSource = after

            case .rest:
                // J8 (§12.4, §12.7 to §12.9, Annex B.1.1 for the HTML-like
                // comments): everything from the end of the last significant
                // token before the trouble is copied as written, to the end of
                // the input. Kept comments written for this gap are dropped here:
                // they come back with the copy.
                output.removeLast(output.count - cutLength)
                output.append(contentsOf: UnsafeBufferPointer(rebasing: source[cutSource...]))
                return output

            default:
                // A significant token (§12.7 to §12.9). J6: the gap before the
                // first token writes only kept comments.
                if let a = previous {
                    if gapHasLineBreak && !keptCommentHadLineBreak
                        && a.keepsLineBreak(before: token, in: source) {
                        // J4 (§12.10): a line break that may end a statement.
                        output.append(0x0A)
                    } else if gapHasContent && !gapWroteComment
                        && a.needsSeparator(before: token, in: source) {
                        // J3 (§12.7 to §12.9, Annex B.1.1): tokens that would
                        // merge stay apart. A kept comment keeps them apart
                        // already (J5, §12.4).
                        output.append(0x20)
                    }
                }
                // J1 (§12.7 to §12.9): the token byte for byte.
                append(token, from: source, to: &output)
                previous = token
                cutLength = output.count
                cutSource = token.end
                gapHasContent = false
                gapHasLineBreak = false
                gapWroteComment = false
                keptCommentHadLineBreak = false
            }
        }
        // J6 (§12.4): the gap after the last token writes only kept
        // comments, which are already written.
        return output
    }

    private static func append(_ token: JavaScriptToken, from source: UnsafeBufferPointer<UInt8>,
                               to output: inout [UInt8]) {
        output.append(contentsOf: UnsafeBufferPointer(rebasing: source[token.start..<token.end]))
    }

    /// J5 (§12.4): a block comment that starts `/*!`.
    private static func isBangComment(_ token: JavaScriptToken, in source: UnsafeBufferPointer<UInt8>) -> Bool {
        token.end - token.start >= 3 && source[token.start + 2] == 0x21
    }

    /// J5 (§12.8): the one-byte punctuator `/`, the division operator.
    private static func isDivisionSlash(_ token: JavaScriptToken, in source: UnsafeBufferPointer<UInt8>) -> Bool {
        token.kind == .punctuator && token.end - token.start == 1 && source[token.start] == 0x2F
    }
}
