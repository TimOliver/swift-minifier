import Testing
@testable import Minifier

// Row and column samples for the §9 Serialization table. A cell is built by
// tokenizing "<row> <column>" and asking about the first and last token.
private let rows = ["a", "@a", "#a", "1px", "#", "-", "1", "@", ".", "+", "/"]
private let rowNames = ["ident", "at-keyword", "hash", "dimension", "delim #", "delim -",
                        "number", "delim @", "delim .", "delim +", "delim /"]
private let columns = ["a", "f(", "url(x)", "url(x y)", "-", "1", "1%", "1px", "-->", "(", "*", "%"]
private let columnNames = ["ident", "function", "url", "bad-url", "delim -", "number",
                           "percentage", "dimension", "CDC", "(", "delim *", "delim %"]

// Expected marks, written out by hand from the §9 table. One row per row sample,
// one column per column sample, in the orders above.
private let T = true
private let F = false
private let expected: [[Bool]] = [
    // ident  func  url   bad   -     num   pct   dim   CDC   (     *     %
    [T,       T,    T,    T,    T,    T,    T,    T,    T,    T,    F,    F],  // ident
    [T,       T,    T,    T,    T,    T,    T,    T,    T,    F,    F,    F],  // at-keyword
    [T,       T,    T,    T,    T,    T,    T,    T,    T,    F,    F,    F],  // hash
    [T,       T,    T,    T,    T,    T,    T,    T,    T,    F,    F,    F],  // dimension
    [T,       T,    T,    T,    T,    T,    T,    T,    T,    F,    F,    F],  // delim #
    [T,       T,    T,    T,    T,    T,    T,    T,    T,    F,    F,    F],  // delim -
    [T,       T,    T,    T,    F,    T,    T,    T,    T,    F,    F,    T],  // number
    [T,       T,    T,    T,    T,    F,    F,    F,    T,    F,    F,    F],  // delim @
    [F,       F,    F,    F,    F,    T,    T,    T,    F,    F,    F,    F],  // delim .
    [F,       F,    F,    F,    F,    T,    T,    T,    F,    F,    F,    F],  // delim +
    [F,       F,    F,    F,    F,    F,    F,    F,    F,    F,    T,    F],  // delim /
]

private let rowKinds: [CSSToken.Kind] = [.ident, .atKeyword, .hash, .dimension, .delim, .delim,
                                         .number, .delim, .delim, .delim, .delim]
private let columnKinds: [CSSToken.Kind] = [.ident, .function, .url, .badURL, .delim, .number,
                                            .percentage, .dimension, .cdc, .leftParen, .delim, .delim]

private struct Cell: CustomTestStringConvertible {
    var name: String                // row and column names, so a failure names its cell
    var source: String
    var firstKind: CSSToken.Kind?   // nil: skip the kind check
    var lastKind: CSSToken.Kind?
    var shouldSeparate: Bool
    var testDescription: String { "\(name) \(source.debugDescription) -> \(shouldSeparate)" }
}

private let cells: [Cell] = {
    var result: [Cell] = []
    for r in rows.indices {
        for c in columns.indices {
            result.append(Cell(name: "\(rowNames[r]) before \(columnNames[c])",
                               source: rows[r] + " " + columns[c],
                               firstKind: rowKinds[r], lastKind: columnKinds[c],
                               shouldSeparate: expected[r][c]))
        }
    }
    // Beyond the table: `<!` and `-->` bytes would join into CDO / CDC when adjacent.
    result.append(Cell(name: "extra", source: "< !", firstKind: .delim, lastKind: .delim,
                       shouldSeparate: true))
    result.append(Cell(name: "extra", source: "-- >", firstKind: .ident, lastKind: .delim,
                       shouldSeparate: true))
    result.append(Cell(name: "extra", source: "a-- >", firstKind: .ident, lastKind: .delim,
                       shouldSeparate: false))
    // Beyond the table: `!` then a token starting `--` would join with a `<`
    // before the `!` into CDO (`<!--`), so `!` keeps them apart whatever precedes it.
    result.append(Cell(name: "extra", source: "! --x", firstKind: .delim, lastKind: .ident,
                       shouldSeparate: true))
    result.append(Cell(name: "extra", source: "! --f(", firstKind: .delim, lastKind: .function,
                       shouldSeparate: true))
    result.append(Cell(name: "extra", source: "! -->", firstKind: .delim, lastKind: .cdc,
                       shouldSeparate: true))
    result.append(Cell(name: "extra", source: "! -x", firstKind: .delim, lastKind: .ident,
                       shouldSeparate: false))
    result.append(Cell(name: "extra", source: "! important", firstKind: .delim, lastKind: .ident,
                       shouldSeparate: false))
    result.append(Cell(name: "extra", source: "\"s\" a", firstKind: .string, lastKind: .ident,
                       shouldSeparate: false))
    return result
}()

struct CSSTokenPairsTests {
    @Test func tableShape() {
        #expect(rows.count == 11 && rowNames.count == 11 && expected.count == 11)
        #expect(columns.count == 12 && columnNames.count == 12)
        #expect(expected.allSatisfy { $0.count == 12 })
        #expect(cells.count == 141)
    }

    @Test(arguments: cells)
    fileprivate func cell(_ cell: Cell) {
        var s = cell.source
        s.withUTF8 { buffer in
            let all = CSSTokenizer.tokenize(buffer)
            guard let first = all.first, let last = all.last, all.count == 3 else {
                Issue.record("expected three tokens for \(cell.source.debugDescription)")
                return
            }
            if let kind = cell.firstKind { #expect(first.kind == kind) }
            if let kind = cell.lastKind { #expect(last.kind == kind) }
            #expect(first.needsSeparator(before: last, in: buffer) == cell.shouldSeparate)
        }
    }
}
