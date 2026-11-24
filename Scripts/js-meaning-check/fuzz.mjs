// The inputs for `check.mjs --fuzz` (DESIGN.md, "Testing", item 3): made-up
// JavaScript with ASCII and non-ASCII white space between its tokens. Real
// files hold little unusual code, and the Swift fuzz test judges the output
// with the minifier's own lexer, so it can't see what that lexer misreads;
// these inputs go through acorn instead.
//
// The minifier stops at the first non-ASCII byte or backslash in code (J8.6),
// so three inputs in four are ASCII only and are minified to their end. The
// fourth may hold non-ASCII white space, non-ASCII names and escapes.
//
// Two generators, used in turn:
//
// - `tokenSoup`: random token sequences from `fragments`, some inside a
//   wrapper that makes them more likely to parse. Most don't parse, which is
//   fine: an input acorn rejects is still checked, because its output must
//   not parse either.
// - `respacedSnippet`: one of `snippets`, which all parse, split into tokens
//   by acorn (its `onToken` option, documented in acorn's README) and joined
//   again with random gaps.
//
// Everything is drawn from one seeded generator, so a seed gives the same
// inputs every time.

import * as acorn from "acorn";

/// xorshift32: small, fast and deterministic. Not for anything but this.
export function makeRandom(seed) {
    let state = (seed >>> 0) || 0x9E3779B9;
    const next = () => {
        state ^= state << 13;
        state >>>= 0;
        state ^= state >>> 17;
        state ^= state << 5;
        state >>>= 0;
        return state / 4294967296;
    };
    const below = (n) => Math.floor(next() * n);
    const pick = (list) => list[below(list.length)];
    return { next, below, pick };
}

// ECMA-262 §12.2 White Space and §12.3 Line Terminators beyond ASCII: no-break
// space, the byte order mark, the line and paragraph separators, and an
// ideographic space (a Zs character).
const nonASCIISpace = [" ", "﻿", " ", " ", "　"];

/// ASCII gaps that hold something: white space and comments (with and
/// without a line break, and a /*! comment).
const asciiGaps = [
    " ", "  ", "\t", "\n", "\r\n", "/* c */", "/*\n*/", "// c\n", "/*! k */", "  /* c */", " // c\n", "/* c */ /* d */",
];

/// Gaps with non-ASCII white space, alone and mixed with ASCII.
const nonASCIIGaps = [
    ...nonASCIISpace,
    ...nonASCIISpace.flatMap((s) => [` ${s}`, `${s} `, `\n${s}`, `${s}\n`, `\t${s} `]),
    // Comments that end at, or hold, a line or paragraph separator.
    "// c ", " // c  ", "/* c  */", "/* */ ", "/*! k  */",
    "  /* c */", " // c\n",
    "  ", "　﻿",
];

/// A gap: nothing one time in `emptyOneIn` (never, for 0), otherwise an ASCII
/// gap, or a non-ASCII one one time in `nonASCIIOneIn` (never, for 0).
function gap(random, emptyOneIn, nonASCIIOneIn) {
    if (emptyOneIn > 0 && random.below(emptyOneIn) === 0) return "";
    if (nonASCIIOneIn > 0 && random.below(nonASCIIOneIn) === 0) return random.pick(nonASCIIGaps);
    return random.pick(asciiGaps);
}

/// Fragments for the token soup.
const fragments = [
    // Names, and keywords that matter to J2 and J4.
    "a", "b", "x", "y", "e", "_", "$",
    "return", "if", "for", "while", "do", "else", "in", "of", "typeof", "yield", "await",
    "async", "let", "static", "get", "set", "new", "delete", "void", "this", "var", "const",
    "function", "class", "extends", "case", "default", "throw", "instanceof", "null", "true",
    "import", "export", "from", "super", "break", "continue", "with", "switch", "try", "catch",
    // Numbers in every form, legacy octal and the decimals that look like it.
    "1", "1.", ".5", "1.5", "1e3", "1e+3", "1E-3", "1e", "0x1F", "0b1", "0o7", "1n", "1_0", "017", "08", "0",
    "00", "0.5", "017.5", "09.5",
    // Two tokens written together, where a third could join them (J3.2,
    // J3.3): a number that ends in `e` and a sign, two dots, a legacy octal
    // literal and a dot.
    "1e+", "1e-", "1.5E+", "..", "017.", "07.",
    // Strings, templates with and without substitutions, regular expressions.
    "'s'", '"d"', "'\\''", "`t`", "``", "`a${", "}b`", "}c${", "`${x}`",
    "/r/", "/r/g", "/[/]/", "/\\//i", "/=/",
    // Every punctuator (§12.8), and the halves of `<!--` and `-->`.
    "{", "}", "(", ")", "[", "]", ".", "...", ";", ",", "<", ">", "<=", ">=", "==", "!=", "===",
    "!==", "+", "-", "*", "%", "**", "++", "--", "<<", ">>", ">>>", "&", "|", "^", "!", "~", "&&",
    "||", "??", "?", "?.", ":", "=", "+=", "-=", "*=", "%=", "**=", "<<=", ">>=", ">>>=", "&=",
    "|=", "^=", "&&=", "||=", "??=", "=>", "/", "/=", "<!", "->", "<!-",
    // `-->` first on its line, and not (J7).
    "\n-->", "-->", "\n--",
    // A private name.
    "#x",
];

/// Fragments that stop the minifier (J8.6): non-ASCII names, a name after a
/// non-ASCII one, escapes. Only in inputs that may hold non-ASCII.
const stopFragments = ["é", "aé", "é1", "\\u0061", "a\\u{62}", "#é", "#\\u0061"];

/// Text around a token soup, so that more of it parses.
const wrappers = [
    ["", ""], ["", ""], ["", ""], ["x = ", ""], ["x = ", ""], ["f(", ")"], ["x = [", "]"],
    ["function f(){", "}"], ["async function* g(){", "}"], ["class A {", "}"],
    ["class A extends B { m(){", "} }"], ["x = {", "}"], ["for (", ") ;"], ["x = `${", "}`"],
    ["if (a) ", ""], ["l: for(;;) {", "}"], ["switch (a) {", "}"], ["do ", " while (a)"],
    ["#!h\n", ""], ["a\n", ""], ["", "\nb"],
];

/// A random token sequence of 1 to 8 fragments, with random gaps (nothing
/// included) between them and around them. With `nonASCIIOneIn` above 0, one
/// fragment in twelve is one of `stopFragments`.
export function tokenSoup(random, nonASCIIOneIn = 0) {
    const [before, after] = random.pick(wrappers);
    let text = before;
    const count = 1 + random.below(8);
    for (let k = 0; k < count; k++) {
        const stop = nonASCIIOneIn > 0 && random.below(12) === 0;
        text += gap(random, 3, nonASCIIOneIn) + random.pick(stop ? stopFragments : fragments);
    }
    return text + gap(random, 3, nonASCIIOneIn) + after;
}

/// Short programs that all parse, as a script or as a module.
export const snippets = [
    "var a = 1, b = a / 2 / c, d = /re/g.test(a) ? b++ : --c;",
    "let x = 1; const y = x + 1; x++; --y",
    "function f(a, b = 1, ...c) { if (a) return /x/.exec(b) / 2; else return\n+c }",
    "if (a) b(); else if (c) d(); else { e() } if (f) /g/.test(h)",
    "if (a) for (;;) while (b) with (c) /re/.test(d)",
    "for (var i = 0, n = a.length; i < n; i++) /re/.test(a[i]) && b(i)",
    "for (const k in o) if (k in p) continue; else break",
    "for (const [k, v] of Object.entries(o)) { t += `${k}=${v / 2}&` }",
    "do x = x / 2; while (x > 1) /a/.test(x) || y()",
    "while (i--) if (a[i] / 2 > 1) break",
    "l: for (;;) { switch (a) { case /x/.test(b): continue l; case 1: default: break l } }",
    "label: { break label } ; ; if (a) ; else ;",
    "try { throw new Error(`a${b}c`) } catch (e) { } finally { a = typeof b === 'x' ? void 0 : delete c.d }",
    "switch (a) { case 1: b\ncase 2: c\nbreak\ndefault: d }",
    "class A extends B { static #p = 1; #q; x = 1; ['y'] = 2; static z; *g() { yield* this.g() } static { A.#p++ } }",
    "class A { get in() { return 1 } set in(v) {} static get return() {} get if() {} static async *for() {} 'str'() {} 1() {} }",
    "class A { x\ny\nstatic\nz\n*g() { }\n[k]\n= 1\n#p\nget\nw() { } }",
    "class A { static async m() {} async\n n() {} accessor = 1; get = 2; static = 3; #x() { return #x in this } }",
    "x = { a, b: 1, 'c': 2, 3: 4, [d]: 5, get e() { return 1 }, set e(v) { }, f() { }, async g() { }, *h() { }, ...j }",
    "x = { if: 1, in: 2, return: 3, get: 4, async: 5, static: 6, new: 7, get typeof() { return 1 } }",
    "a = b => c => ({ d: b / c }); e = async (f) => await f / 2; g = async x => x; h = (i, j) => { return i / j }",
    "a = b ? function () { } : c => { }; d = { e: f => g }; h = [i => j, k]",
    "x = a ? b : c ? d : e; y = a ?? b; z = a?.b?.[c]?.(d); w = a ? .5 : 1",
    "x = a?.b / 2; y = a?.[0] / 2; z = a?.(b) / 2",
    "x = a++ + ++b - --c - -d + +e; y = a-- > b; z = a < !--b; w = a - - b; v = a + + b; u = !~-+a",
    "x = 1 .toString() + 1..toString() + 1.5.toFixed() + 0x1F.toString() + 1e3 + 1e-3 + .5 + 5. + 0b11 + 0o17 + 1_000n",
    "x = 017 .toString() + 017.toString() + 08.5 + 0.5.toFixed() + 00 + 07",
    "x = 1 / 2 + 3e+5 - 4E-2 * 0.5 % 6",
    "x = a.b.c(d)[e].f`g${h}i`; y = new A.B(c); z = new (a.b()); w = new A / 2",
    "a = `x${ b }y${ `z${ c / d }` }w` / 2; e = tag`a${ { f: 1 }.f }b`; f = ``; g = `${a}`",
    "x = a in b; y = a instanceof B; z = 'k' in o; w = [a] in o; t = 1 in o; s = /r/ in o; r = /r/g in o",
    "a = b / c / d; e = (f) / g; h = i[j] / k; l = 'm' / n; o = 1 / 2 / /3/ / 4; p = q.r / s; t = this / u",
    "x = a.if / 2; y = a.return / 2; w = a.for(b) / 2; v = a.while (b) / 2; u = a.typeof / 2; t = a.of / 2",
    "var a = /[/]/, b = /\\//, c = /[\\]/]/g, d = /=/, e = /(?<n>a)\\k<n>/u; a /= b; c = d / e / f",
    "function* g() { const x = yield a; yield (b) / 2; yield\n/re/; return yield }",
    "async function f() { for await (const x of y) /re/.test(x); return await (x) / 2 }",
    "a = function* () { } ; b = async function () { } ; c = async () => { } ; d = async function* () { }",
    "import a, { b as c, default as d } from 'm'; import * as e from 'n'; export { a as default, c }; export * from 'o'",
    "export const f = import.meta.url / 2; export default class { static x = 1 }",
    "export default function* () { yield /re/; yield\n/re/ }",
    "var { a, b: [c, d = 1, ...e], ...f } = g, [h, , i] = j",
    "a ||= b; c &&= d; e ??= f; g **= h; i >>>= j; k <<= l; m >>= n; o %= p; q ^= r; s |= t; u &= v; w /= x; y *= z",
    "a = b < c > d <= e >= f == g != h === i !== j << k >> l >>> m & n | o ^ p && q || r ** s % t * u",
    "a = b\n++c\nd = e\n--f",
    "a = b\n(c || d).e()\nf = g\n[h, i].j()",
    "let x\nlet y = 1\nvar z\n+1\nconst w = `a`\n`b`",
    "function f() { return }\nfunction g() { return\n}\nthrow a\n",
    "a = b\n? c\n: d\n, e\n. f\n?. g\n&& i\n|| j; k = l\n?? m",
    "'use strict'\n;(function () { 'use strict'\nvar a })()",
    "a = 1\n;[b] = c\n;(d)\n;`e`\n;+f\n;-g\n;/h/.i",
    "a = !b; c = !!d; e = ! --f; g = - --h; i = + ++j; k = - -l; m = typeof typeof n; o = void void p",
    "x = { get\na() { }, set\nb(v) { }, async c() { }, async\n: 1 }",
    "x = a /* c */ / /* d */ b; y = a // e\n/ b",
    "if (a) { } /re/.test(b)",
    "x = { }.y; z = function () { } (); w = class { }; v = (function () { }) / 2; u = [ ] / 2",
    "#!/usr/bin/env node\n'use strict'\nconsole.log(1)",
    "x = a ? .5 : b ? .5 : c ?? .5",
    "debugger\nfoo()",
    "with (a) b\nc",
    "x = y\n/re/g.test(z)",
];

/// The tokens of `source` as acorn reports them while parsing (script first,
/// then module), without the end-of-input token; null if it parses as
/// neither.
function tokensOf(source) {
    for (const sourceType of ["script", "module"]) {
        try {
            const tokens = [];
            acorn.parse(source, {
                ecmaVersion: "latest", sourceType, allowHashBang: true, allowReturnOutsideFunction: true,
                onToken: tokens,
            });
            return tokens.filter((t) => t.type.label !== "eof");
        } catch {
            // Try the next source type.
        }
    }
    return null;
}

let tokenisedSnippets = null;

/// The snippets with their tokens. Throws if one doesn't parse: the list is
/// meant to hold valid programs only.
function snippetTokens() {
    if (tokenisedSnippets !== null) return tokenisedSnippets;
    tokenisedSnippets = snippets.map((source) => {
        const tokens = tokensOf(source);
        if (tokens === null) throw new Error(`fuzz.mjs: a snippet doesn't parse: ${JSON.stringify(source)}`);
        return { source, tokens };
    });
    return tokenisedSnippets;
}

/// One snippet, its tokens joined again with random gaps. Template text is
/// left alone: no gap goes next to a template text token (acorn reports one
/// for every piece, even an empty one). Two tokens that were apart in the
/// snippet always get a gap that holds something; two that touched may also
/// get nothing. A hashbang line is kept as it was.
export function respacedSnippet(random, nonASCIIOneIn = 0) {
    const { source, tokens } = random.pick(snippetTokens());
    let text = "";
    if (source.startsWith("#!")) text = source.slice(0, tokens[0].start);
    else text = gap(random, 0, nonASCIIOneIn);
    for (let k = 0; k < tokens.length; k++) {
        const token = tokens[k];
        text += source.slice(token.start, token.end);
        const next = tokens[k + 1];
        if (next === undefined) break;
        if (token.type.label === "template" || next.type.label === "template") continue;
        text += gap(random, token.end === next.start ? 3 : 0, nonASCIIOneIn);
    }
    return text + gap(random, 3, nonASCIIOneIn);
}

/// The `index`-th fuzz input: the token soup for even indexes, a respaced
/// snippet for odd ones, both drawn from `random`. One input in four may hold
/// non-ASCII: one gap in six, then.
export function fuzzInput(random, index) {
    const nonASCIIOneIn = random.below(4) === 0 ? 6 : 0;
    return index % 2 === 0 ? tokenSoup(random, nonASCIIOneIn) : respacedSnippet(random, nonASCIIOneIn);
}
