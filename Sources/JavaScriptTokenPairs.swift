//
//  JavaScriptTokenPairs.swift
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

// What a gap between two significant JavaScript tokens must keep: one space
// (J3) or one line break (J4). Both read bytes from the source by offset and
// allocate nothing. They are only meant for significant tokens that are not
// `rest`, but never trap on any token.

extension JavaScriptToken {
    /// J3: whether one space must stay between `self` and `next` when the gap
    /// between them is removed.
    func needsSeparator(before next: JavaScriptToken, in source: UnsafeBufferPointer<UInt8>) -> Bool {
        guard end > start, next.end > next.start else { return false }
        let last = source[end - 1]
        let first = source[next.start]

        // J3.1 (ECMA-262 §12.7): A ends with a word byte and B starts with
        // one.
        if isWordByte(last) && isWordByte(first) { return true }

        // J3.2 (§12.9.3): a number before a word byte or `.`, or ending in
        // `e` or `E` before `+` or `-`, which could read as an exponent.
        if kind == .number {
            if isWordByte(first) || first == 0x2E { return true }
            if (last == 0x65 || last == 0x45) && (first == 0x2B || first == 0x2D) { return true }
        }
        // J3.2, the exponent's other gap (§12.9.3 ExponentPart): a `+` or `-`
        // written directly after an `e` or `E`, before a digit. If a number
        // ends there, the three would read as one (`1e+ 5`). What stands
        // before the sign isn't checked, so `e+ 5` keeps its space too.
        if kind == .punctuator, end - start == 1, last == 0x2B || last == 0x2D, isDigit(first),
           start > 0, source[start - 1] == 0x65 || source[start - 1] == 0x45 {
            return true
        }

        // J3.3 (§12.9.3): `.` or `?.` before a digit would read as a number.
        if kind == .punctuator, isMemberAccessPunctuator(source), isDigit(first) { return true }
        // J3.3 (§12.8): `.` before a number that starts with `.`. With
        // another `.` right before A, the three would read as `...`.
        if kind == .punctuator, end - start == 1, last == 0x2E, next.kind == .number, first == 0x2E {
            return true
        }

        // J3.4 (§12.9.5): a regular expression before a word byte would
        // read as flags.
        if kind == .regularExpression && isWordByte(first) { return true }

        // J3.5 (§12.4): A ends with `/` and B starts with `/` or `*`, which
        // would start a comment.
        if last == 0x2F && (first == 0x2F || first == 0x2A) { return true }

        if kind == .punctuator && next.kind == .punctuator {
            // J3.6 (§12.8, Annex B.1.1): A followed by B's first byte starts
            // a longer punctuator. (`//`, `/*` are J3.5; `<!--` is `<` then
            // `!`, and `-->` is `--` then `>`.)
            if startsLongerPunctuator(source, first) { return true }
            // J3.7 (Annex B.1.1): `!` before `--`, so `<!` can't be completed.
            if end - start == 1, source[start] == 0x21,
               next.end - next.start == 2, first == 0x2D, source[next.start + 1] == 0x2D {
                return true
            }
        }
        return false
    }

    /// J4: whether a line break in the gap between `self` and `next` must stay
    /// (automatic semicolon insertion, ECMA-262 §12.10).
    func keepsLineBreak(before next: JavaScriptToken, in source: UnsafeBufferPointer<UInt8>) -> Bool {
        guard end > start, next.end > next.start else { return false }

        // A can't end a statement: a punctuator other than `)` `]` `}` `++`
        // `--`, or the `${` that ends a template head or middle.
        switch kind {
        case .templateHead, .templateMiddle:
            return false
        case .punctuator:
            let length = end - start
            let a = source[start]
            let isCloser = length == 1 && (a == 0x29 || a == 0x5D || a == 0x7D)
            let isStep = length == 2 && (a == 0x2B || a == 0x2D) && source[start + 1] == a
            if !isCloser && !isStep { return false }
        default:
            break
        }

        // B can't start a statement or class element: a punctuator other
        // than `{` `(` `[` `+` `-` `*` `!` `~` `++` `--` `=>`, or the `}` that
        // closes a template substitution.
        switch next.kind {
        case .templateMiddle, .templateTail:
            return false
        case .punctuator:
            let length = next.end - next.start
            let b = source[next.start]
            switch length {
            case 1:
                switch b {
                case 0x7B, 0x28, 0x5B, 0x2B, 0x2D, 0x2A, 0x21, 0x7E: return true
                default: return false
                }
            case 2:
                if (b == 0x2B || b == 0x2D) && source[next.start + 1] == b { return true }
                return b == 0x3D && source[next.start + 1] == 0x3E  // `=>`
            default:
                return false
            }
        default:
            return true
        }
    }

    // MARK: Helpers

    /// DESIGN.md "Words the rules use": an ASCII letter, a digit, `_` or `$`.
    /// No significant token starts or ends with a non-ASCII byte (J8.6).
    private func isWordByte(_ byte: UInt8) -> Bool {
        switch byte {
        case 0x30...0x39, 0x41...0x5A, 0x61...0x7A, 0x5F, 0x24: return true
        default: return false
        }
    }

    private func isDigit(_ byte: UInt8) -> Bool { byte >= 0x30 && byte <= 0x39 }

    /// `self` is `.` or `?.`.
    private func isMemberAccessPunctuator(_ source: UnsafeBufferPointer<UInt8>) -> Bool {
        switch end - start {
        case 1: return source[start] == 0x2E
        case 2: return source[start] == 0x3F && source[start + 1] == 0x2E
        default: return false
        }
    }

    /// `self` is a punctuator and `self` followed by `byte` is a longer
    /// punctuator, or the start of one (`..` begins `...`, `<!` begins `<!--`).
    private func startsLongerPunctuator(_ source: UnsafeBufferPointer<UInt8>, _ byte: UInt8) -> Bool {
        let equals: UInt8 = 0x3D
        let a = source[start]
        switch end - start {
        case 1:
            switch a {
            case 0x2E: return byte == 0x2E                          // . ..
            case 0x3C: return byte == 0x3C || byte == equals || byte == 0x21  // < <= << <!
            case 0x3E: return byte == 0x3E || byte == equals        // > >= >>
            case 0x3D: return byte == equals || byte == 0x3E        // = == =>
            case 0x2B, 0x2D, 0x2A, 0x26, 0x7C:                      // + - * & |
                return byte == a || byte == equals                  // ++ += -- -= ** *= && &= || |=
            case 0x3F: return byte == 0x3F || byte == 0x2E          // ? ?? ?.
            case 0x2F: return byte == equals || byte == 0x2F || byte == 0x2A  // / /= // /*
            case 0x21, 0x25, 0x5E: return byte == equals            // ! % ^ then =
            default: return false
            }
        case 2:
            let b = source[start + 1]
            if a == b {
                switch a {
                case 0x3C, 0x3D, 0x2A, 0x26, 0x7C, 0x3F: return byte == equals  // << == ** && || ??
                case 0x3E: return byte == 0x3E || byte == equals    // >> then > or =
                case 0x2D: return byte == 0x3E                      // -- then > (`-->`)
                default: return false
                }
            }
            return a == 0x21 && b == equals && byte == equals       // != then =
        case 3:
            return a == 0x3E && source[start + 1] == 0x3E && source[start + 2] == 0x3E && byte == equals  // >>> =
        default:
            return false
        }
    }
}
