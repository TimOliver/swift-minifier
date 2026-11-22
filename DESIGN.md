# swift-minifier: design

CSS and JavaScript minification for Swift.

- Repo: `swift-minifier`
- Module: `Minifier`
- Types: `CSSMinifier`, `JavaScriptMinifier`

## What it is

A pure-Swift package that makes CSS and JavaScript smaller by removing
whitespace and comments, and nothing else. Its output always means exactly
what its input meant.

No Swift static site generator has a minifier you can trust: Ignite,
Publish, Saga and Toucan don't. Sites built with them either ship
unminified files or shell out to Node or Python.

## Provenance: built from the specs, not from other minifiers

This package is an independent implementation. It's built from two
public specifications:

- **CSS:** W3C [CSS Syntax Module Level 3](https://www.w3.org/TR/css-syntax-3/),
  especially §4 (Tokenization) and §9 (Serialization).
- **JavaScript:** ECMA-262 [ECMAScript Language Specification](https://tc39.es/ecma262/),
  especially §12 (ECMAScript Language: Lexical Grammar), including §12.10
  (Automatic Semicolon Insertion), plus Annex B.1.1 (HTML-like Comments).

Rules for anyone, human or AI, working on this repo:

1. **Don't read the source code of other minifiers.** That means rjsmin,
   rcssmin, jsmin, Terser, UglifyJS, esbuild, SWC, Lightning CSS, csso,
   clean-css and the like. Their documentation, their published test
   inputs and their command-line output are fine. Their implementation
   isn't.
2. **Other projects' test inputs can be used as test cases**, credited in
   `NOTICE` under their licences. Their *expected outputs* are never copied
   as our expected outputs. At most they're a size reference: "is ours
   about as small?"
3. **What counts as correct is defined by meaning, not by matching
   another tool.** The output must parse to the same thing as the input
   (see Testing).

## Goals

1. **Meaning is preserved.** For JS, the output parses to the same syntax
   tree as the input. For CSS, the output produces the same parsed
   stylesheet in a browser. If in doubt, keep the whitespace.
2. **Pure Swift with no dependencies.** It builds with SwiftPM on macOS and
   Linux, with no Foundation in the library.
3. **Linear time on any input**, including malformed or hostile input.
4. **Fast enough not to notice:** well under 10 ms for a 100 KB file on an
   M-series Mac.
5. **It never throws.** Input that doesn't lex cleanly, such as an unclosed
   string or comment, is copied through unchanged from the point where it
   breaks.

## Non-goals

- **Renaming anything:** JS identifiers, CSS classes, custom properties.
- **Rewriting anything:** shortening colours, dropping units from zeros,
  merging rules, removing dead code, rewriting numbers.
- **HTML.** Brotli already shrinks HTML whitespace to almost nothing (on
  tim.dev even an unsafe "remove every bit of whitespace" pass saves only
  0.2–0.6 KB of compressed size per page), and HTML is the riskiest format
  to minify.
- **Source maps, bundling, vendor prefixes.**

One small exception to "whitespace and comments only": the CSS minifier may
drop the `;` right before a `}`. The CSS grammar makes it optional, and
removing it can't change meaning.

## API

```swift
import Minifier

let css = CSSMinifier.minify(source)
let js = JavaScriptMinifier.minify(source, keepBangComments: true)
```

```swift
public enum CSSMinifier {
    /// - Parameter keepBangComments: Keep `/*! ... */` comments, which
    ///   usually hold licence headers.
    public static func minify(_ source: String, keepBangComments: Bool = false) -> String
    /// For callers that already hold UTF-8 data.
    public static func minify(_ source: some Collection<UInt8>, keepBangComments: Bool = false) -> [UInt8]
}

public enum JavaScriptMinifier {
    public static func minify(_ source: String, keepBangComments: Bool = false) -> String
    public static func minify(_ source: some Collection<UInt8>, keepBangComments: Bool = false) -> [UInt8]
}
```

The naming follows Apple's own packages (`swift-format`, `swift-markdown`):
the repo is `swift-` plus a description, the module drops the prefix, and the
type names spell everything out (`JavaScript`, not `JS`).

## Working on bytes

Both minifiers work on UTF-8 bytes and never decode. All of the syntax that
matters is ASCII. **Any byte ≥ 0x80 is treated as part of a word** (an
identifier, or for CSS a name) and copied as is. That's always safe:

- Whitespace is never removed next to a non-ASCII byte, so non-ASCII
  identifiers can't run together.
- Non-ASCII whitespace and line terminators (U+00A0, U+FEFF, U+2028,
  U+2029) are left exactly where they are. U+2028 and U+2029 matter for
  automatic semicolon insertion, so leaving them in place keeps the meaning.

The cost is a few bytes kept around non-ASCII text, which is rare in code.

## CSS: how it works

1. **Tokenize** following CSS Syntax 3 §4 exactly. The token types are:
   ident, function, at-keyword, hash, string, bad-string, url, bad-url,
   delim, number, percentage, dimension, whitespace, CDO, CDC, colon,
   semicolon, comma, and the `[ ] ( ) { }` brackets. Comments are consumed
   during tokenizing. Strings and url tokens are copied byte for byte from
   the source, so escapes survive untouched.
2. **Walk the tokens, keeping track of a little context:**
   - Are we in a selector (a qualified rule's prelude), an at-rule prelude,
     or a declaration value?
   - Are we inside a math function (`calc()`, `min()`, `max()`, `clamp()`
     and the rest of the CSS Values 4 math functions)?
   - Is this a custom property (`--name`) value?
3. **Decide each whitespace run: drop it, or collapse it to one space.**
   It must stay (as one space) when either of these holds:
   - **Tokens would merge.** Without it, the two neighbouring tokens would
     re-tokenize differently. §9 has the table of token pairs that need
     something between them: ident followed by ident, `(`, number or `-`;
     number followed by ident or `%`; and so on. That table is the rule;
     don't reinvent it. Example: `and (` must not become `and(`, which
     would turn it into a function.
   - **The whitespace means something:**
     - In a selector, whitespace between two compound selectors is the
       descendant combinator: `a .b` is not `a.b`, and `a :hover` is not
       `a:hover`. It can only go when it's next to an explicit combinator
       (`>`, `+`, `~`) or a `,`.
     - Inside a math function, the whitespace around `+` and `-` is
       required.
     - Between component values in a declaration, keep one space, except
       next to `,` `/` `:` `;` `{` `}` and `!` (as in `!important`).
       Brackets `(` `)` are deliberately not on that list in v1, to stay
       conservative.
     - In a custom property value, collapse internal whitespace to one
       space but never remove it completely. Remove it at the ends.
4. **Comments:** dropped. With `keepBangComments`, `/*! … */` is kept
   exactly as written.
5. **Malformed input:** bad-string and bad-url tokens, and anything after
   an unclosed comment or block, are copied through as written.

## JavaScript: how it works

1. **Lex** following ECMA-262 §12:
   - comments
   - identifiers and reserved words, including `\u` escapes and private
     names (`#x`)
   - punctuators
   - numeric literals (`1_000`, `0x`, `1n`, `.5`, `1e3`)
   - string literals
   - template literals, with a stack so `${ … }` and templates nested
     inside them work to any depth
   - regular expression literals, including `/[/]/` classes and flags
   - a hashbang comment at the very start (§12.5)
2. **Regex or division.** The spec decides whether `/` starts a regex from
   the syntax around it. Without a full parser, decide from the previous
   significant token:
   - **Regex** after:
     - the start of input
     - any punctuator except `)`, `]` and `}`, including `=>`, `>`, `>=`
       and `=`
     - the keywords `return typeof instanceof in of new delete void throw
       case do else yield await` (but not as a property name: after a `.`,
       a keyword is just a name, so `a.return / 2` is division)
   - **Division** after: identifiers, literals, `]`, and the postfix
     `++`/`--`.
   - **After `)`:** it's a regex if that `)` closes the condition of
     `if`, `while`, `for` or `with`. Track the keyword before each `(` on
     a small stack. Otherwise it's division.
   - **After `}`:** it's a regex if that `}` closes a *block*, division if
     it closes an *expression* (an object literal, a function expression
     or class body used as a value, or a template substitution). Track on
     the brace stack whether each `{` opened a block or an expression,
     based on the token before it.
3. **Decide each whitespace run.** Remove it unless one of these holds:
   - **Tokens would merge:**
     - two word characters (identifier, keyword or number parts)
     - `+ +`, `- -`, `+ ++` and `- --`
     - `/` followed by `/` or `*`, which would start a comment
     - a number followed by `.` (`1 .toString()`)
     - `< !--` and `-- >`, which would form HTML-like comments in scripts
       (Annex B.1.1)
     - the hashbang line, which is always followed by its newline
   - **A line break matters for automatic semicolon insertion (§12.10).**
     Keep one `\n` (instead of a space or nothing) when the original
     whitespace had a line terminator, and:
     - the previous token can end a statement (an identifier, literal, `)`,
       `]`, `}`, postfix `++`/`--`, or a keyword like `return`, `break`,
       `continue`, `throw`, `yield`, `this`, `null`, `true`, `false`), and
     - the next token can start one (an identifier, literal, `(`, `[`, `{`,
       `+`, `-`, `++`, `--`, `!`, `~`, a regex, a template, a private name,
       or a keyword).

     This is deliberately broader than the spec's exact rules. It keeps a
     few newlines that aren't strictly needed, but it can never change
     where a statement ends. The restricted productions in §12.10.1
     (`return⏎x`, `a⏎++b`, `async⏎function`, a newline before `=>`) are
     all covered by it. Each one gets its own test.
4. **Comments:** dropped, but a multi-line comment that contains a line
   terminator counts as a line terminator for rule 3. With
   `keepBangComments`, `/*! … */` is kept.
5. **Copied byte for byte:** strings, templates (including the code inside
   `${ … }`, which is minified recursively by the same rules) and regex
   bodies.

## Testing

1. **Unit tests per rule.** Every rule above gets a named test with a
   minimal input and the exact expected output, so a failure tells you
   which rule broke.
2. **Public test inputs.** Use the published test inputs of rjsmin
   (`tests/js`) and rcssmin (`tests/main`, `tests/yui`; the YUI ones are
   BSD-licensed) as extra cases.
   - Copy only those input files. Fetch them file by file from the
     projects' GitHub repos, not by downloading the packages, which
     include the source.
   - Credit them in `NOTICE`.
   - The test checks that each output keeps the input's meaning, using
     test 3. Their expected outputs are only used for a size report.
3. **Meaning check, the core of the project:**
   - **JS:** parse input and output with acorn (`ecmaVersion: "latest"`,
     trying script first, then module). Compare the ASTs with `start`,
     `end` and location info removed. Run it over a large real-world set,
     e.g. every `.js` file under a few `node_modules` folders. An earlier
     check of this kind over about 1,200 files found three real bugs in
     another minifier: a regex after `=>`, private class fields, and the
     hashbang line.
   - **CSS:** load input and output into a real browser (WebKit via
     WKWebView, or Chromium via Playwright). Compare
     `document.styleSheets[0].cssRules` serialized as `cssText`, rule by
     rule. Browsers' CSSOM is the reference for what CSS means.
     Run it over a large set too: Bootstrap, normalize.css, Tailwind's
     built CSS, and stylesheets found on disk.
   - Both checks are scripts under `Scripts/` that run locally. They're
     not needed in CI.
4. **Property tests in CI:**
   - Running the minifier twice gives the same output as running it once.
   - The output is never longer than the input, give or take kept
     newlines.
   - It never crashes on random bytes, or on mutations of the test files.
   - Its running time grows linearly: double the input, roughly double the
     time, including for hostile input (thousands of unclosed strings,
     comments or `${`).
5. **Real files as golden tests:** tim.dev's own `Assets/css` and
   `Assets/js` (public domain), with their minified output reviewed by hand
   once, then pinned.

## Repo layout

```
Package.swift                  // swift-tools-version 6.0, macOS + Linux
Sources/                       // the Minifier target (path: "Sources")
    CSSTokenizer.swift
    CSSMinifier.swift
    JavaScriptLexer.swift
    JavaScriptMinifier.swift
    ByteClass.swift            // ASCII character classes shared by both
Tests/                         // the MinifierTests target (path: "Tests")
    CSSRuleTests.swift
    JavaScriptRuleTests.swift
    PublicSuiteTests.swift
    PropertyTests.swift
    GoldenTests.swift
    Fixtures/
Scripts/
    js-meaning-check.mjs       // acorn AST comparison
    css-meaning-check.*        // browser CSSOM comparison
NOTICE                         // credits for third-party test inputs
CHANGELOG.md
```

## Milestones

1. **CSS tokenizer**, tested against the examples in CSS Syntax 3.
2. **CSS minifier**, plus the browser meaning check, run over the real-world
   CSS set.
3. **JavaScript lexer**, including regex-vs-division and templates.
4. **JavaScript minifier**, plus the acorn meaning check, run over the
   real-world JS set.
5. **Property tests and CI**, on macOS and on Linux with the oldest
   supported Swift version.
6. **tim.dev switches over:**
   - Replace `Scripts/minify-assets.py` with the package.
   - Run both meaning checks on its deployed `Build/` files.
   - The output will differ slightly from today's rcssmin/rjsmin output.
     That's expected; it only has to mean the same.
7. **0.1.0**, then the Swift Package Index. A `minify` command-line tool
   and a SwiftPM command plugin can come later.

## Open questions

- **Oldest Swift version:** 6.0, or 5.10 to reach more people?
- **Dropping `;` before `}` in CSS:** keep this one exception, or stay
  strictly whitespace and comments only?
