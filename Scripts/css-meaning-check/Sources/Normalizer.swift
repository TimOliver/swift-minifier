// The normalizer the comparison runs over each rule's `cssText` before
// comparing (RuleComparer.firstDifference). Every rule here makes two texts
// equal only where they mean the same; each says why.
//
// None of it touches quoted strings, escapes or comments, which are copied as
// written:
// - Whitespace inside a string is content.
// - An escape is part of a token: `a\  b` is the ident "a " then whitespace
//   then `b`, and `a\ b` is the one ident "a b". A hex escape takes one
//   whitespace byte after its digits as its own (`\31 b`).
// - WebKit never reports a source comment outside a string (probed with
//   comments in custom property values, in values holding `var()`, inside
//   `@container style()`, in `initial-value`, in an `@media` prelude and
//   inside a string). It drops them, and writes `/**/` itself only between
//   two tokens that would otherwise run together (`--x: a/**/b`). That `/**/`
//   is a separator, so `a/**/b`, `a b` and `ab` all stay different.

/// A rule's text, normalized for comparison: `collapsedSpacing`, then
/// `substitutionValueSpacing`.
func normalizedRule(_ text: String) -> String {
    let bytes = substitutionValueSpacing(collapsedSpacing(Array(text.utf8)))
    return String(decoding: bytes, as: UTF8.self)
}

/// Each run of whitespace becomes one space.
///
/// This is for the values WebKit reports as written: custom property values,
/// which rule R7 collapses on purpose (`--x: a   b` and `--x:a b` come back as
/// `--x: a   b` and `--x: a b`, and mean the same, since a run of whitespace
/// is one whitespace token), and the values `substitutionValueSpacing` deals
/// with. Everywhere else WebKit serializes from the parsed rule, so both sides
/// already agree on spacing.
private func collapsedSpacing(_ bytes: [UInt8]) -> [UInt8] {
    var output: [UInt8] = []
    output.reserveCapacity(bytes.count)
    var i = 0
    var pendingSpace = false
    while i < bytes.count {
        if isWhitespace(bytes[i]) {
            pendingSpace = true
            i += 1
            continue
        }
        if pendingSpace {
            output.append(0x20)
            pendingSpace = false
        }
        let end = opaqueEnd(bytes, at: i) ?? i + 1
        output.append(contentsOf: bytes[i..<end])
        i = end
    }
    if pendingSpace { output.append(0x20) }
    return output
}

/// In an ordinary declaration whose value holds `var()`, `env()` or `attr()`,
/// the space next to a `,` or a `/` is removed.
///
/// WebKit can't parse such a value until the function is substituted, so it
/// reports it as written: `min(var(--a), 1px)` and `min(var(--a),1px)` come
/// back as two different texts. They mean the same. Substitution works on
/// tokens, and the result is then parsed by the property's own grammar, where
/// whitespace next to `,` and `/` carries no meaning (rule R6 removes it in
/// any declaration, and in a value WebKit parses up front it serializes both
/// forms identically).
///
/// It runs over the declarations of style rules only. Custom properties,
/// `initial-value` and `result` keep their values as written (R7), so a space
/// next to a `,` there is compared. So is every space inside `if()`,
/// `style()`, `selector()` and a function whose name holds a backslash, which
/// R6 keeps (see `removingSpaceNextToCommaOrSlash`).
private func substitutionValueSpacing(_ t: [UInt8]) -> [UInt8] {
    var output: [UInt8] = []
    output.reserveCapacity(t.count)
    var i = 0
    while i < t.count {
        // A statement starts here: at the start, or after a `{`, `;` or `}`.
        while i < t.count, t[i] == 0x20 {
            output.append(0x20)
            i += 1
        }
        if i == t.count { break }
        let raw = hasPrefix(t, at: i, "--") || hasPrefix(t, at: i, "initial-value:")
            || hasPrefix(t, at: i, "result:")
        // Find the end: the first `;`, `{` or `}` outside strings, escapes,
        // comments and brackets. A raw value can hold `{}` blocks, so they
        // count as brackets there.
        var depth = 0
        var end = i
        scan: while end < t.count {
            if let skip = opaqueEnd(t, at: end) {
                end = skip
                continue
            }
            switch t[end] {
            case 0x28, 0x5B:
                depth += 1
            case 0x29, 0x5D:
                depth = max(0, depth - 1)
            case 0x7B:
                if depth == 0 && !raw { break scan }
                if raw { depth += 1 }
            case 0x7D:
                if depth == 0 { break scan }
                if raw { depth = max(0, depth - 1) }
            case 0x3B:
                if depth == 0 { break scan }
            default:
                break
            }
            end += 1
        }
        let statement = Array(t[i..<end])
        let isDeclaration = end == t.count || t[end] != 0x7B
        if isDeclaration && !raw && t[i] != 0x40 /* @ */ && containsSubstitution(statement) {
            output.append(contentsOf: removingSpaceNextToCommaOrSlash(statement))
        } else {
            output.append(contentsOf: statement)
        }
        if end < t.count { output.append(t[end]) }
        i = end + 1
    }
    return output
}

/// Whether the text holds a function token `var(`, `env(` or `attr(` (ASCII
/// case-insensitive): outside strings and comments, and not the end of a
/// longer name such as `xvar(`.
private func containsSubstitution(_ bytes: [UInt8]) -> Bool {
    let names = ["var(", "env(", "attr("].map { Array($0.utf8) }
    var i = 0
    var afterName = false
    while i < bytes.count {
        if let end = opaqueEnd(bytes, at: i) {
            // An escape continues a name; a string or comment ends it.
            afterName = bytes[i] == 0x5C
            i = end
            continue
        }
        if !afterName {
            for name in names where i + name.count <= bytes.count {
                if zip(bytes[i..<i + name.count], name).allSatisfy({ asciiLower($0) == $1 }) {
                    return true
                }
            }
        }
        afterName = isNameByte(bytes[i])
        i += 1
    }
    return false
}

/// The statement with the spaces next to a `,` or `/` delim removed, except
/// inside the parentheses of `if()`, `style()` or `selector()` (ASCII
/// case-insensitive) or of a function whose name holds a backslash. R6 keeps
/// whitespace there: `if()` and `style()` compare a custom property's raw
/// value, `selector()` holds a selector, and an escaped name might spell
/// anything. (WebKit writes a name like `\73tyle` back as `style`, so the
/// name test sees it.)
private func removingSpaceNextToCommaOrSlash(_ bytes: [UInt8]) -> [UInt8] {
    var output: [UInt8] = []
    // One entry per open `(`: whether whitespace is kept inside it.
    var keeps: [Bool] = []
    // The name directly before the current position, if any.
    var nameStart: Int? = nil
    var nameHasBackslash = false
    // Whether the last thing copied was a `,` or `/` delim.
    var afterDelim = false
    var i = 0
    while i < bytes.count {
        let byte = bytes[i]
        if let end = opaqueEnd(bytes, at: i) {
            if byte == 0x5C {
                if nameStart == nil { nameStart = i; nameHasBackslash = false }
                nameHasBackslash = true
            } else {
                nameStart = nil
            }
            output.append(contentsOf: bytes[i..<end])
            afterDelim = false
            i = end
            continue
        }
        if byte == 0x20 {
            let next = i + 1 < bytes.count ? bytes[i + 1] : 0
            let nextIsDelim = next == 0x2C
                || (next == 0x2F && !(i + 2 < bytes.count && bytes[i + 2] == 0x2A))
            if !(keeps.last ?? false) && (afterDelim || nextIsDelim) {
                i += 1
                continue
            }
        }
        if byte == 0x28 {
            var keep = keeps.last ?? false
            if let start = nameStart {
                let name = bytes[start..<i].map(asciiLower)
                keep = keep || nameHasBackslash || name == Array("if".utf8)
                    || name == Array("style".utf8) || name == Array("selector".utf8)
            }
            keeps.append(keep)
        } else if byte == 0x29 {
            _ = keeps.popLast()
        }
        if isNameByte(byte) {
            if nameStart == nil { nameStart = i; nameHasBackslash = false }
        } else {
            nameStart = nil
        }
        afterDelim = byte == 0x2C || byte == 0x2F
        output.append(byte)
        i += 1
    }
    return output
}

/// If a string, an escape or a comment starts at `i`, the index just past it.
private func opaqueEnd(_ bytes: [UInt8], at i: Int) -> Int? {
    switch bytes[i] {
    case 0x22, 0x27:
        // A quoted string, to its closing quote or the end. A backslash
        // escapes the byte after it.
        var j = i + 1
        while j < bytes.count, bytes[j] != bytes[i] {
            j += bytes[j] == 0x5C ? 2 : 1
        }
        return min(j + 1, bytes.count)
    case 0x5C:
        // An escape (CSS Syntax 3 §4.3.7): up to six hex digits and one
        // whitespace after them, or any one other code point (its first byte;
        // the rest are never special).
        var j = i + 1
        guard j < bytes.count else { return j }
        if isHexDigit(bytes[j]) {
            while j < bytes.count, j < i + 7, isHexDigit(bytes[j]) { j += 1 }
            if j < bytes.count, isWhitespace(bytes[j]) {
                j += (bytes[j] == 0x0D && j + 1 < bytes.count && bytes[j + 1] == 0x0A) ? 2 : 1
            }
            return j
        }
        return j + 1
    case 0x2F where i + 1 < bytes.count && bytes[i + 1] == 0x2A:
        // A comment, to its `*/` or the end.
        var j = i + 2
        while j + 1 < bytes.count, !(bytes[j] == 0x2A && bytes[j + 1] == 0x2F) { j += 1 }
        return min(j + 2, bytes.count)
    default:
        return nil
    }
}

private func isWhitespace(_ b: UInt8) -> Bool {
    b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D || b == 0x0C
}

private func isHexDigit(_ b: UInt8) -> Bool {
    (b >= 0x30 && b <= 0x39) || (b >= 0x41 && b <= 0x46) || (b >= 0x61 && b <= 0x66)
}

/// A byte that can be part of a name (CSS Syntax 3 §4.2, ident code point).
private func isNameByte(_ b: UInt8) -> Bool {
    (b >= 0x30 && b <= 0x39) || (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A)
        || b == 0x2D || b == 0x5F || b >= 0x80
}

private func asciiLower(_ b: UInt8) -> UInt8 {
    b >= 0x41 && b <= 0x5A ? b + 0x20 : b
}

private func hasPrefix(_ bytes: [UInt8], at index: Int, _ prefix: String) -> Bool {
    let p = Array(prefix.utf8)
    return index + p.count <= bytes.count && Array(bytes[index..<index + p.count]) == p
}
