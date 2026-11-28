//
//  ByteClass.swift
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

// Byte classes shared by the CSS and JavaScript minifiers, and the byte order
// mark both copy through. Bytes are never decoded: every byte >= 0x80 is
// non-ASCII. CSS treats one as part of a name; JavaScript stops at one in
// code (DESIGN.md "Working on bytes"). The classes match the definitions in
// CSS Syntax 3 §4.2.

extension UInt8 {
    /// §4.2 digit: 0-9.
    var isASCIIDigit: Bool { self >= 0x30 && self <= 0x39 }

    /// §4.2 hex digit: a digit, A-F or a-f.
    var isASCIIHexDigit: Bool {
        isASCIIDigit || (self >= 0x41 && self <= 0x46) || (self >= 0x61 && self <= 0x66)
    }

    /// §4.2 letter: A-Z or a-z.
    var isASCIILetter: Bool {
        (self >= 0x41 && self <= 0x5A) || (self >= 0x61 && self <= 0x7A)
    }

    /// Any byte >= 0x80 (part of a multi-byte UTF-8 sequence).
    var isNonASCII: Bool { self >= 0x80 }
}

/// The UTF-8 byte order mark, U+FEFF: EF BB BF.
let byteOrderMark: [UInt8] = [0xEF, 0xBB, 0xBF]

/// Whether `source` starts with a byte order mark. A browser drops one when
/// it decodes a stylesheet (CSS Syntax 3 "decode"), and a script loader does
/// the same, so both minifiers copy it through and minify the rest on its own.
func startsWithByteOrderMark(_ source: UnsafeBufferPointer<UInt8>) -> Bool {
    source.count >= 3 && source[0] == 0xEF && source[1] == 0xBB && source[2] == 0xBF
}
