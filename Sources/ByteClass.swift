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
