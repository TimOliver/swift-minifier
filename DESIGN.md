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

- **CSS:** a non-ASCII byte is a name byte, as CSS Syntax 3 defines it, and
  the ordinary rules apply around it: `é , ü{}` gives `é,ü{}`. Two names
  still can't run together, because the rule that keeps tokens apart (R3)
  always keeps the space between two idents.
- **JavaScript:** whitespace is never removed next to a non-ASCII byte, so
  non-ASCII identifiers can't run together. The cost is a few bytes kept
  around non-ASCII text, which is rare in code.
- Non-ASCII whitespace and line terminators (U+00A0, U+FEFF, U+2028,
  U+2029) are left exactly where they are. U+2028 and U+2029 matter for
  automatic semicolon insertion, so leaving them in place keeps the meaning.
- A byte order mark (U+FEFF, the bytes EF BB BF) at the very start of the
  input is copied through, and the rest is minified as if it were the
  whole input. Anywhere else, its bytes are ordinary non-ASCII bytes.

## CSS: how it works

1. **Tokenize** following CSS Syntax 3 §4 exactly. The token types are:
   ident, function, at-keyword, hash, string, bad-string, url, bad-url,
   delim, number, percentage, dimension, whitespace, CDO, CDC, colon,
   semicolon, comma, and the `[ ] ( ) { }` brackets. Two things differ from
   the spec's tokenizer: comments come out as tokens too (so a `/*! … */`
   comment can be kept), and the tokens cover every byte of the input, with
   no end-of-file token. Strings and url tokens are copied byte for byte
   from the source, so escapes survive untouched.
2. **Pair the brackets.** One pass with a stack finds each opening
   bracket's partner: `(` and a function token pair with `)`, `[` with
   `]`, `{` with `}`. A closer pairs only with an opener of its own kind on
   top of the stack. Otherwise it's an ordinary token and pops nothing. The
   partners let any later decision jump over a whole bracketed group in one
   step, so nothing is scanned twice and the time stays linear.
3. **Walk the significant tokens.** Copy each one byte for byte, keep track
   of which statement it's in (see "Classifying statements") and how deep
   in brackets it is, and decide what to write for each gap, by the rules
   below.

There's no tracking of math functions (`calc()`, `min()` and the rest): no
rule depends on it. `+` and `-` are never on R6's list, so the spaces
around them in `calc(1px + 2px)` always stay.

### Words the rules use

- A **significant token** is any token that isn't whitespace or a comment.
- A **gap** is the run of whitespace and comments between two neighbouring
  significant tokens, A before it and B after it.
- **Depth** is how many brackets (`(`, `[`, `{` or a function token) are
  open inside the current statement.
- A **kept comment** is a `/*! … */` comment when `keepBangComments` is on.
  Every other comment is dropped.

### The rules

- **R1. Tokens are copied byte for byte.** Nothing inside a significant
  token is ever changed, so strings, urls and escapes survive untouched.
- **R2. What a gap becomes.** In order:
  1. If A is the delim `\`, copy the whole gap as written and stop. That
     delim only exists in front of a newline, and any change would turn it
     into an escape.
  2. Write each kept comment exactly as written.
  3. If the gap has whitespace, and either A and B must be kept apart (R3)
     or the context keeps the whitespace (R4 to R7), write one space. If A
     ends with an open hex escape (`\31` with no whitespace after its
     digits) and no kept comment was written, write `/**/` before the
     space, or the escape would swallow it.
  4. Otherwise, if the gap had a comment, no kept comment was written, and
     A and B must be kept apart (R3), write `/**/`: `a/* c */b` gives
     `a/**/b`.
  5. Otherwise write nothing.

  A gap at the very start or end of the input writes only its kept
  comments (but see "The start of the file").
- **R3. Tokens that must be kept apart.** These are the pairs in the table
  in CSS Syntax 3 §9: ident followed by ident, function, url, `-`, number
  or `(`; number followed by ident or `%`; and so on. That table is the
  rule; don't reinvent it. Example: `and (` must not become `and(`, which
  would turn it into a function. Three pairs are added, because their
  bytes would join into `<!--` or `-->`:
  - delim `<` before delim `!`;
  - delim `!` before an ident, function or `-->` that starts with `--`, so
    `<!/**/--x` doesn't become `<!--x`;
  - an ident that is exactly `--` before delim `>`, so `-- >` doesn't
    become `-->`. `a-- >` isn't affected: its `--` is part of the name.

  R3 wins over everything below. When it says two tokens must be kept
  apart, the gap keeps its space.
- **Statement boundaries.** A gap before the first token of a statement,
  or between a block's last statement and its `}` (including an empty
  block's `{ }`), writes only its kept comments. A value kept as written
  (R7) is the one exception.
- **R4. Selectors** (the prelude of a qualified rule or a nested rule).
  Whitespace here is the descendant combinator: `a .b` is not `a.b`, and
  `a :hover` is not `a:hover`. It's kept, as one space, except:
  - next to a `,`, unless inside `[…]`;
  - next to a delim `>`, `+` or `~`, at depth 0 only;
  - before the rule's `{`.

  `a > b , c {}` gives `a>b,c{}`. Inside `:is()`, `:not()` and the like,
  the spaces around `>`, `+` and `~` stay. That costs a few bytes, and it
  can't turn an invalid `:nth-child(+ n)` into a valid one.
- **R5. At-rule preludes.** Whitespace is kept, except next to a `,` at
  depth 0, and before the `{` or `;` that ends the prelude. So
  `(min-width : 1px)` keeps its spaces: a prelude can hold a selector
  (`@scope`, `@supports selector()`), where a space matters. The comma rule
  wins over the space after the at-keyword: `@x , y;` gives `@x,y;`.
- **R6. Declarations** (any statement in a `{}` block that isn't a nested
  rule or an at-rule). Whitespace is kept, except when A or B is one of
  `,` `:` `;` `{` `}`, delim `/` or delim `!` (as in `!important`). This
  applies at any depth. `font : 12px / 1.5 a , b` gives
  `font:12px/1.5 a,b`. Brackets `(` `)` are deliberately not on that list,
  to stay conservative: `rgb( 0 , 0 , 0 )` gives `rgb( 0,0,0 )`.

  Inside the parentheses of a **raw function**, every gap keeps its
  whitespace as one space. The raw functions are `if()`, `style()` and
  `selector()` (ASCII case-insensitive), and any function whose name has a
  backslash in it: an escaped name isn't decoded, so it might spell one of
  them. In `if(style(--x : a) : red ; else : blue)` every space stays.
- **R7. Values kept as written.** In these declarations, the value's
  whitespace is always kept as one space, except right after the colon and
  right before the terminator (the first `;` at depth 0, or the block's
  `}`):
  - a custom property: its name starts with `--` once unescaped, so
    `\2d-x` counts;
  - a declaration named `initial-value` (the `@property` descriptor) or
    `result` (the `@function` descriptor), ASCII case-insensitive, or one
    whose name has a backslash in it;
  - a declaration whose value is one `{}` block (see "Classifying
    statements").

  `--x : a , b / c ;` gives `--x:a , b / c`. A value with no significant
  tokens but some whitespace keeps one space: `--x: ;` gives `--x: `. The
  space after the colon also stays when the value starts with a delim `!`,
  because that whitespace is then the whole value: `--x: !important` keeps
  it. R8 doesn't apply inside the value.
- **R8. Semicolons.** In a `{}` block, a `;` at depth 0 that ends a
  declaration, or stands alone as an empty statement, is held back. When
  the next significant token arrives, the held semicolons are dropped if
  it's the block's `}`, and written otherwise. A `;` is never held when it
  ends an at-rule, sits inside brackets or inside a value kept as written
  (R7), or is at the top level, so `a{@import "a.css";}` keeps its `;`.
  `a{b:c;;}` gives `a{b:c}`, and `a{;;b:c}` keeps both. They're held rather
  than found by looking ahead for the `}`, which would make a long run of
  `;` quadratic. A kept comment between held semicolons is written ahead of
  them.
- **R9. Malformed input.** Find the first of: a bad-string, a bad-url, an
  unclosed comment, or an opening bracket with no partner. Everything from
  the end of the last significant token before it is copied as written.
  That's stricter than copying just the bad part through: one stray bad
  url, or one unclosed `(`, turns off minification for the rest of the
  file. `a  b url(c d)  e{}` gives `a b url(c d)  e{}`.

### Classifying statements

At the top level, a statement that starts with an at-keyword is an at-rule.
A CDO (`<!--`) or CDC (`-->`) token that starts a statement is a statement
of its own, since the spec's parser skips them there: `<!-- a{} -->` gives
`<!--a{}-->`. Anything else is a qualified rule, whose prelude runs to the
next `{` at depth 0.

Inside a `{}` block, a statement that starts with an at-keyword is an
at-rule. Otherwise, the first of these that fits decides:

1. A custom name followed by a colon (`--x:`) is a custom property. It runs
   to the first `;` at depth 0 or the block's `}`, past any `{}` block.
2. An ident, a colon and a `{}` block, where the block's `}` is followed by
   the statement's end (a `;`, or the enclosing block's `}`) or by a delim
   `!` (which is how `!important` is written), is a declaration whose value
   is that block (R7). It runs to its terminator, like a custom property.
   Gaps may come between any of these. `b : { c : d ; } ;` gives
   `b:{ c : d ; };`, and `b:{ c ; } !important` keeps its spaces. That's
   how the spec's "consume a declaration" reads it, and such a value is
   read back as written, so the `;` inside it must stay. Accepting any `!`,
   not just `!important`, is deliberately a little wider than the spec: a
   value kept as written only keeps whitespace, so it can't hurt. One look
   at the token after the block's partner decides this.
3. Otherwise, look ahead from the statement's first token to the first `;`
   at depth 0, `{` at depth 0, or the block's `}`, jumping over brackets by
   their partners. If `{` comes first, it's a nested rule (CSS Nesting),
   and its prelude follows R4: in `a :hover {…}` the space is a descendant
   combinator. `b : { c } d {…}` is one too: something follows the block,
   so step 2 doesn't fit. Otherwise it's a declaration (R6, or R7 for the
   names listed there), where `color :red;` loses its space.

This is meant to give the same answer as the spec's "consume a block's
contents". The lookahead only visits the statement's own top-level tokens,
so it stays linear.

### Values that are only collapsed

Some values are read back or compared exactly as written: custom
properties, `initial-value`, `result`, a value that is one `{}` block, and
the insides of `if()`, `style()` and `selector()`. Removing a space there
could change the value, or turn an invalid selector into a valid one, so
their whitespace is only ever collapsed to one space. They're recognised by
name, so these lists will need extending as CSS grows.

### The start of the file

- **Byte order mark.** One at the very start is copied, and the rest is
  minified as if it were the whole input (see "Working on bytes").
- **Nothing is moved to the start.** A token is never brought to the very
  start of the file when being there changes its meaning. If the input had
  whitespace or comments before its first token, nothing was written for
  them, and that token starts with the bytes of a byte order mark (a
  browser drops one there), one space stays in front of it. A comment,
  then U+FEFF and `a{}`, gives a space, then U+FEFF and `a{}`.
- **`@charset`.** A browser honours it only as the exact bytes
  `@charset "…";` at the very start of the file, and never after a byte
  order mark. The minifier must never turn an ignored `@charset` into an
  honoured one. So when the input has no byte order mark and its first
  statement starts with the at-keyword `@charset` (those lowercase bytes
  exactly), every gap inside that statement, through the gap before its
  `;` or its `{`, is copied as written. If the input had bytes before it
  and nothing was written for them, one space stays.
  `  @charset "utf-8";` gives ` @charset "utf-8";`,
  `@charset "utf-8" ;` stays as it is, and an input
  that starts with `@charset` at byte 0 keeps every byte through its `;`.
  Anywhere later, `@charset` is an ordinary at-rule (R5).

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
       `+`, `-`, `*`, `++`, `--`, `!`, `~`, a regex, a template, a private
       name, or a keyword).

     This is deliberately broader than the spec's exact rules. It keeps a
     few newlines that aren't strictly needed, but it can never change
     where a statement ends. The restricted productions in §12.10.1
     (`return⏎x`, `a⏎++b`, `async⏎function`, a newline before `=>`) are
     all covered by it. Each one gets its own test.

     `*` is on the list because of class bodies: `x⏎*gen(){}` is a field
     followed by a generator method, and without the line break it's a
     syntax error. It gets its own test too.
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
     built CSS, and stylesheets found on disk. Its limits:
     - A declaration whose value holds `var()`, `env()` or `attr()` is
       compared with the spacing next to `,` and `/` ignored. WebKit can't
       parse such a value before substitution, so it reports it as written,
       and that spacing means nothing once it's parsed. Values kept as
       written (R7) and the insides of raw functions (R6) are still
       compared space for space.
     - Constructs WebKit doesn't parse (such as `-moz-` and `-ms-`
       properties and selectors) are dropped on both sides and never
       compared.
     - Encoding never reaches the comparison: the CSS goes into the page as
       text, so `@charset` and a byte order mark are covered by unit tests
       only.
     - It's one engine at one version.
     - A token-level check covers some of what the browser can't see:
       `CSSCorpusTests` checks that the output has the input's significant
       tokens, over every stylesheet under the folders in `CSS_CORPUS`. It
       uses the minifier's own tokenizer, and it's run by hand
       (`CSS_CORPUS=~/Developer swift test --filter CSSCorpusTests`).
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
    CSSTokenPairs.swift        // the token pairs that must stay separated
    CSSStructure.swift         // bracket partners and the malformed-input cut-off
    CSSContext.swift           // which context keeps a gap's whitespace
    CSSMinifier.swift
    JavaScriptLexer.swift
    JavaScriptMinifier.swift
    ByteClass.swift            // byte classes and the byte order mark, shared by both
Tests/                         // the MinifierTests target (path: "Tests")
    CSSTokenizerTests.swift
    CSSTokenPairsTests.swift
    CSSRuleTests.swift
    CSSCorpusTests.swift       // token-level check over stylesheets on disk (CSS_CORPUS)
    JavaScriptRuleTests.swift
    PublicSuiteTests.swift
    PropertyTests.swift
    GoldenTests.swift
    Fixtures/
Scripts/
    js-meaning-check.mjs       // acorn AST comparison
    css-meaning-check/         // browser CSSOM comparison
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

## Decisions

- **Oldest Swift version: 6.0.** It matches the tools version in the repo
  layout. Lowering the minimum later isn't a breaking change; raising it
  would be.
- **Dropping `;` before `}` in CSS: kept.** It's the one exception to
  "whitespace and comments only". The grammar makes that `;` optional, and
  the browser meaning check covers it.
