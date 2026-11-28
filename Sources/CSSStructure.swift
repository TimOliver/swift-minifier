//
//  CSSStructure.swift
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

// MARK: - Bracket partners and the cut-off point (R9)

/// The significant tokens, each bracket's partner, and where the walk must stop.
struct CSSStructure {
    /// Indices into the token array of every significant token (not whitespace,
    /// not a comment), in order. The walk and the context work in positions in
    /// this array.
    let significant: [Int]
    /// For each position in `significant`: its token's kind.
    let kinds: [CSSToken.Kind]
    /// For each position in `significant`: the position of its partner bracket,
    /// or -1 for a token without one (not a bracket, a stray closer, or an
    /// unmatched opener).
    let partner: [Int]
    /// How many significant tokens the walk visits: those before the fault.
    let limit: Int
    /// R9: the byte offset from which the rest of the input is copied as
    /// written, or nil when the input has no fault.
    let copyFrom: Int?

    init(tokens: [CSSToken]) {
        var significant: [Int] = []
        significant.reserveCapacity(tokens.count)
        var kinds: [CSSToken.Kind] = []
        kinds.reserveCapacity(tokens.count)
        var fault: Int? = nil  // token index of the earliest bad token
        for index in tokens.indices {
            switch tokens[index].kind {
            case .whitespace, .comment:
                continue
            case .unclosedComment:
                // §4.3.2: a comment that reaches EOF is a parse error. It is the
                // last token, so nothing significant follows it.
                if fault == nil { fault = index }
                continue
            case .badString, .badURL:
                // §4.3.5, §4.3.6: a bad-string or bad-url token.
                if fault == nil { fault = index }
            default:
                break
            }
            significant.append(index)
            kinds.append(tokens[index].kind)
        }

        // R9 partners, in one pass with a stack ("consume a simple block" and
        // "consume a function": a block or a function ends only at its own
        // mirror closer). A closer pairs only with
        // an opener of its own kind on top of the stack; otherwise it is an
        // ordinary token and pops nothing.
        var partner = [Int](repeating: -1, count: significant.count)
        var stack: [Int] = []
        for p in significant.indices {
            let kind = kinds[p]
            switch kind {
            case .leftParen, .function, .leftSquare, .leftCurly:
                stack.append(p)
            case .rightParen, .rightSquare, .rightCurly:
                guard let top = stack.last else { continue }
                let opener = kinds[top]
                let pairs: Bool
                switch kind {
                case .rightParen: pairs = opener == .leftParen || opener == .function
                case .rightSquare: pairs = opener == .leftSquare
                default: pairs = opener == .leftCurly
                }
                if pairs {
                    stack.removeLast()
                    partner[top] = p
                    partner[p] = top
                }
            default:
                break
            }
        }
        // Openers left on the stack have no partner. The bottom one is the
        // earliest, since the stack holds positions in order.
        if let unmatched = stack.first {
            let index = significant[unmatched]
            if fault == nil || index < fault! { fault = index }
        }

        // The walk visits the significant tokens before the fault.
        var limit = significant.count
        var copyFrom: Int? = nil
        if let fault {
            limit = 0
            while limit < significant.count, significant[limit] < fault { limit += 1 }
            copyFrom = limit > 0 ? tokens[significant[limit - 1]].end : 0
        }

        self.significant = significant
        self.kinds = kinds
        self.partner = partner
        self.limit = limit
        self.copyFrom = copyFrom
    }
}
