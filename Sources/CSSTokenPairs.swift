//
//  CSSTokenPairs.swift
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

extension CSSToken {
    /// True when `self` written directly before `next` would re-tokenize
    /// differently (rule R3).
    ///
    /// This is the table in CSS Syntax 3 §9 Serialization: the pairs of adjacent
    /// tokens that must have a comment between them. Three further pairs are
    /// added beyond the table, because their bytes would join into a CDO or CDC
    /// token:
    /// - delim `<` before delim `!` (`<!` begins `<!--`);
    /// - delim `!` before an ident, function or CDC that starts with `--`
    ///   (`!--` ends `<!--` when a `<` comes before the `!`; it is required
    ///   whatever comes before, so the pair can be decided on its own);
    /// - an ident that is exactly `--` before delim `>` (`-->`). An ident such
    ///   as `a--` is not affected: its `--` is part of the name, so it never
    ///   starts a CDC.
    func needsSeparator(before next: CSSToken, in source: UnsafeBufferPointer<UInt8>) -> Bool {
        // The table's single-character columns are delim tokens, `(` is its own token.
        func isDelim(_ token: CSSToken, _ byte: UInt8) -> Bool {
            token.kind == .delim && source[token.start] == byte
        }

        // Columns shared by the ident, at-keyword/hash/dimension/`#`/`-` rows.
        func isNameOrNumberStart(_ token: CSSToken) -> Bool {
            switch token.kind {
            case .ident, .function, .url, .badURL, .number, .percentage, .dimension, .cdc:
                return true
            case .delim:
                return source[token.start] == 0x2D  // `-`
            default:
                return false
            }
        }

        switch kind {
        case .ident:
            if next.kind == .leftParen { return true }
            // Beyond the table: `--` then `>` would read as CDC.
            if end - start == 2, source[start] == 0x2D, source[start + 1] == 0x2D,
               isDelim(next, 0x3E) {
                return true
            }
            return isNameOrNumberStart(next)
        case .atKeyword, .hash, .dimension:
            return isNameOrNumberStart(next)
        case .number:
            switch next.kind {
            case .ident, .function, .url, .badURL, .number, .percentage, .dimension, .cdc:
                return true
            default:
                return isDelim(next, 0x25)  // `%`
            }
        case .delim:
            switch source[start] {
            case 0x23, 0x2D:  // `#`, `-`
                return isNameOrNumberStart(next)
            case 0x40:  // `@`
                switch next.kind {
                case .ident, .function, .url, .badURL, .cdc: return true
                default: return isDelim(next, 0x2D)
                }
            case 0x2E, 0x2B:  // `.`, `+`
                return next.kind == .number || next.kind == .percentage || next.kind == .dimension
            case 0x2F:  // `/`
                return isDelim(next, 0x2A)
            case 0x3C:  // `<`: beyond the table, `<!` begins `<!--`
                return isDelim(next, 0x21)
            case 0x21:  // `!`: beyond the table, `!--` ends `<!--`
                switch next.kind {
                case .ident, .function, .cdc:
                    return next.end - next.start >= 2 && source[next.start] == 0x2D
                        && source[next.start + 1] == 0x2D
                default:
                    return false
                }
            default:
                return false
            }
        default:
            return false
        }
    }
}
