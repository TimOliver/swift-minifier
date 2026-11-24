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
   breaks. So is JavaScript from the first point where the lexer can't be
   certain what a `/` means, or meets a non-ASCII character or a backslash
   outside strings, templates, regular expressions and comments (see
   "Decisions").

## Non-goals

- **Renaming anything:** JS identifiers, CSS classes, custom properties.
- **Rewriting anything:** shortening colours, dropping units from zeros,
  merging rules, removing dead code, rewriting numbers.
- **HTML.** Brotli already shrinks HTML whitespace to almost nothing (on
  tim.dev even an unsafe "remove every bit of whitespace" pass saves only
  0.2–0.6 KB of compressed size per page), and HTML is the riskiest format
  to minify.
- **Source maps, bundling, vendor prefixes.**
- **JSX, TypeScript and Flow.** They aren't JavaScript as ECMA-262 defines
  it. Lexed as JavaScript, their text would be damaged, so compile them
  first.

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
matters is ASCII. A byte ≥ 0x80 is never changed, and what the minifier
does around one depends on the language:

- **CSS:** a non-ASCII byte is a name byte, as CSS Syntax 3 defines it, and
  the ordinary rules apply around it: `é , ü{}` gives `é,ü{}`. Two names
  still can't run together, because the rule that keeps tokens apart (R3)
  always keeps the space between two idents.
- **JavaScript:** inside strings, templates, regular expressions and
  comments, non-ASCII bytes are copied like any others. Anywhere else, **the
  lexer stops at the first one** (J8) and the rest of the file is copied as
  written. Such a byte may be part of a name (`é`), or it may be whitespace
  or a line terminator (U+00A0, U+FEFF, U+2028, U+2029). Telling them apart
  takes decoding and the Unicode tables, and reading on without knowing
  would need a special case for every place where a hidden space or line
  break changes the meaning. A backslash in code, which can only be the
  `\u` escape of a name, stops the lexer the same way.
- **U+2028 and U+2029** (the bytes E2 80 A8 and E2 80 A9) are the two
  non-ASCII characters the JavaScript lexer recognises, because ECMA-262
  §12.3 makes them line terminators. They end a `//` comment and a hashbang
  line, make a `/* */` comment count as a line break, and can't appear in
  a regular expression (J8). Without that, a `//` comment would run on and
  swallow the code after it.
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

The lexer follows ECMA-262 §12 and turns the input into tokens that cover
every byte. The minifier copies every significant token byte for byte and
decides what to write for each gap between two of them: nothing, one space,
or one line break. No token is ever added, removed or changed, and that
includes semicolons.

ECMA-262 decides what a `/` means from the grammar around it, which takes a
parser. This lexer has none. It reads a `/` only where the previous token
settles the question, and where it doesn't, it stops (J8) and copies the
rest of the file as written. It never guesses.

### Words the rules use

- A **significant token** is any token except whitespace and comments.
- A **gap** is the whitespace and comments between two significant tokens,
  A before it and B after it.
- A **line break** is LF or CR in whitespace, or a `/* */` comment that
  contains LF, CR, U+2028 or U+2029 (§12.4). The line end after a `//`
  comment is whitespace like any other.
- A **word byte** is an ASCII letter, a digit, `_` or `$`.
- A **word** is an identifier name, keyword or reserved word (§12.7), made
  of word bytes. A **private name** is `#` and a word.
- A **property name** is a word right after `.` or `?.`. It's never a
  keyword.
- A token **ends an expression** if it's:
  - a word that isn't a reserved word (§12.7.2) and isn't `of`
  - one of `this` `null` `true` `false`
  - a property name or a private name
  - a number, a string, a regular expression, or a template or the last
    part of one
  - `]`
  - a `)` that doesn't close a statement head
- A **statement head** is the `( … )` after `if`, `while`, `for`,
  `for await` or `with`, where the keyword isn't a property name. A
  statement follows its `)`.

### The lexer

- **Whitespace** is tab, vertical tab, form feed, space, LF and CR.
- **Comments:** `//` to the next LF, CR, U+2028 or U+2029, and `/* … */`.
- **A hashbang line** (`#!`, §12.5) only at the very start, after a byte
  order mark if there is one.
- **Words and private names.** A name written with a `\u` escape isn't
  read: the backslash stops the lexer (J8).
- **Numbers** (§12.9.3): `0x`, `0o` and `0b` forms, decimals with a
  fraction and an exponent, `_` separators and the `n` suffix. A number
  takes every ASCII word byte that follows it directly, so text that isn't
  a valid number stays in one piece. A legacy octal literal (`0` followed
  only by digits `0` to `7`, Annex B.1.1) takes no fraction and no
  exponent: `017.toString()` is `017`, then `.`, then a name.
- **Strings** (§12.9.4), where a backslash takes the next character with
  it, and a backslash before CR LF takes both.
- **Punctuators** (§12.8), longest match first. `?.` isn't taken when a
  digit follows.
- **Templates** (§12.9.6). An explicit stack tracks each open `(`, `{` and
  `${`, so the `}` that closes a `${ … }` carries on with the template's
  text, to any depth, without recursion. The code inside `${ … }` is lexed
  and minified like any other code.
- **Regular expressions** (§12.9.5): a backslash takes the next character
  with it, a `/` inside `[ … ]` doesn't end the body, the class ends at the
  first `]` whatever the flags, and the flags are the ASCII word bytes that
  follow.

### The rules

**J1. Tokens are copied byte for byte.** That covers strings, template
text, regular expressions, numbers and the hashbang line.

**J2. What a `/` means.** `//` and `/*` always start comments. Any other
`/` is read from the previous significant token:

- **A regular expression** follows:
  - the start of the input, or the hashbang line
  - any punctuator except `)` `]` `}` `++` `--` `.` `?.`
  - the `${` that opens a template substitution
  - the `)` of a statement head
  - one of the words `case` `default` `delete` `do` `else` `extends` `in`
    `instanceof` `new` `return` `throw` `typeof` `void`, when it isn't a
    property name
- **A division** (`/` or `/=`) follows a token that ends an expression,
  when no line break lies between them.
- **Anything else is uncertain**, and the lexer stops (J8):
  - after `}`: it may close a block or an object literal
  - after `++` or `--`: either may be a prefix or a postfix operator
  - after a token that ends an expression, with a line break between:
    `var x⏎/re/.test(y)` starts a new statement in practice, and
    `a = b⏎/hi/g` is a division (§12.10.3.1)
  - after `yield`, `await` or `of`, which are keywords in some places and
    plain names in others
  - after any other reserved word, `.` or `?.`

**J3. Tokens that would merge stay apart.** When the gap isn't empty and
J4 writes no line break, one space is written if removing the gap would
make the bytes lex differently:

1. A ends with a word byte and B starts with a word byte. That covers
   names, keywords, numbers, private names and the flags of a regular
   expression.
2. A is a number and B starts with a word byte or `.` (`1 .toString()`).
   Or the three pieces of an exponent would meet: A is a number that ends
   in `e` or `E` and B starts with `+` or `-` (`1e +5`), or A is a `+` or
   `-` written directly after an `e` or `E` and B starts with a digit
   (`1e+ 5`).
3. A is `.` or `?.` and B starts with a digit. Or A is `.` and B is a
   number that starts with `.`: with another `.` right before A, the three
   would read as `...`.
4. A is a regular expression and B starts with a word byte, which would
   read as a flag (`/re/ in x`).
5. A ends with `/` and B starts with `/` or `*`, which would start a
   comment.
6. A and B are both punctuators, and A followed by the first byte of B is
   the start of a longer punctuator or of `//`, `/*`, `<!--` or `-->`:
   `+ +`, `- --`, `= >`, `? .`, `. .`, `< !`, `-- >` and the like.
7. A is `!` and B is `--`, so that an adjacent `<!` can never be completed
   to `<!--`.

`= -1` becomes `=-1` and `a-- - b` becomes `a---b`, because both lex the
same way without the space. The second half of rule 2 doesn't check that a
number stands before the sign, so `e+ 5` after a name that ends in `e`
keeps its space too.

**J4. Line breaks that may end a statement stay.** Automatic semicolon
insertion (§12.10) depends on line breaks. When the gap contains one, a
single `\n` is written, unless one of these holds:

- **A can't end a statement:** A is a punctuator other than `)` `]` `}`
  `++` `--`, or the `${` of a template.
- **B can't start a statement or a class element:** B is a punctuator
  other than `{` `(` `[` `+` `-` `*` `!` `~` `++` `--` `=>`, or B is the
  `}` that closes a template substitution.

When either holds, no semicolon could have been inserted there, so the
line break goes and J3 decides between a space and nothing.

This keeps more line breaks than the spec strictly needs, such as the one
between `}` and the next statement, and it can never change where a
statement ends. It covers every restricted production (`return⏎x`,
`a⏎++b`, `yield⏎*x`, `async⏎function`, `using⏎x`), and these cases, each
with its own test:

- `var x⏎+1` and `import "a"⏎-1`: `+` and `-` can start a statement, so
  the break stays even though A looks like the end of an expression.
- `x⏎*gen(){}` and `x⏎[y]=1` in a class body: a field, then another
  element.
- A line break before `=>` stays. It's a syntax error with the break, and
  must not become valid code without it.

**J5. Comments are dropped.** One that contains a line break counts as a
line break for J4. With `keepBangComments`, each `/*! … */` comment is
written as it stands, in order, where the gap was. Then, if J4 keeps the
gap's line break and no kept comment contains one, `\n` follows. A kept
comment keeps A and B apart, so J3 writes no space. If A is the `/`
operator, one space goes in front of the first kept comment, or the two
would read as `//`.

**J6. The start and the end of the file.**

- A byte order mark at the very start is copied, and the rest is minified
  as if it were the whole input.
- A hashbang line is copied, and the line break after it (LF, CR or CR LF)
  is written as `\n`. If the line ends with U+2028 or U+2029 instead, the
  lexer stops there (J8) and those bytes are copied with the rest.
- The gap before the first token and the gap after the last one write only
  kept comments.

**J7. Annex B HTML-like comments.** In a script, `<!--` starts a comment
that runs to the end of the line, and so does a `-->` that comes first on
its line. In a module they're ordinary operators. The minifier can't know
which it has, so:

- it never creates either sequence (J3.6, J3.7), and
- it stops (J8) at a `<!--` anywhere, and at a `-->` that has no token
  before it on its line or that starts the input. `x --> 0` on one line is
  `x-- > 0` in both, and is minified.

**J8. Where the lexer stops.** From the end of the last significant token
before the trouble, everything is copied as written, to the end of the
input. If there's no such token, copying starts after the hashbang line and
its line break, or at the very start. The lexer stops at:

1. a `/` whose meaning is uncertain (J2)
2. a string or regular expression that reaches a line end (LF, CR, and for
   a regular expression U+2028 or U+2029) or the end of the input, or
   template text or a `/*` comment that reaches the end of the input
3. `<!--`, or a `-->` as J7 describes
4. a byte that can start no token: `#` without a name after it (other than
   the hashbang), `@`, or a control character
5. a `)` or `}` that doesn't match the innermost open `(`, `{` or `${`
6. a non-ASCII byte or a backslash outside strings, templates, regular
   expressions and comments ("Working on bytes"). A token that ends right
   before it is still copied as a token: nothing after it is read, so
   whatever it really is, the gap before it was decided the same way.

A `(`, `{` or `${` that is still open when the input ends isn't a stop: the
tokens just end there. The input is broken either way, and removing
whitespace inside it can't mend it.

What stopping costs is measured: `JavaScriptCorpusTests` reports how many
files stop early, how many bytes went through unminified, and which of the
six causes stopped them.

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
   - **JS:** `Scripts/js-meaning-check` parses input and output with acorn
     (`ecmaVersion: "latest"`, as a script first, then as a module) and
     compares the syntax trees with `start`, `end` and location info
     removed. It also compares the tokens acorn reports while parsing, and
     with `keepBangComments` checks that every `/*!` comment is still
     there, in order. The syntax tree records neither the hashbang line nor
     a byte order mark, so the tool checks those two itself. It also checks
     that no output is longer than its input.
     Run it over a large real-world set, e.g. every `.js` file under
     a few `node_modules` folders. An earlier check of this kind over about
     1,200 files found three real bugs in another minifier: a regex after
     `=>`, private class fields, and the hashbang line. Its limits:
     - A file acorn can't parse (JSX, TypeScript, syntax newer than acorn
       knows, or broken code) isn't compared. The tool counts those files.
       acorn 8.19.0 also rejects some valid code, such as `a?.in / 2`.
     - Real files hold little unusual code. `check.mjs --fuzz N` makes up
       token sequences with ASCII and non-ASCII whitespace between them and
       checks those the same way, as a script and as a module. It also
       reports an input acorn rejects whose output acorn accepts. The Swift
       fuzz test can't stand in for it: it judges the output with the
       minifier's own lexer, so it can't see what that lexer misreads.
     - It's one parser at one version. acorn is used as a black box, and
       it's a parser, not a minifier.
     - A self-test feeds it pairs that must compare as different, such as
       `a⏎++b` against `a++b`, to prove the check can fail.
     - `JavaScriptCorpusTests` checks at token level, with the minifier's
       own lexer, every script under the folders in `JS_CORPUS`, or an
       evenly spaced sample of them (`JS_CORPUS_MAX_FILES`). It's run by
       hand, like the CSS one.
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
    JavaScriptLexer.swift      // tokens, regex or division, templates, where it stops
    JavaScriptTokenPairs.swift // J3 and J4: what a gap must keep
    JavaScriptMinifier.swift
    ByteClass.swift            // byte classes and the byte order mark, shared by both
Tests/                         // the MinifierTests target (path: "Tests")
    CSSTokenizerTests.swift
    CSSTokenPairsTests.swift
    CSSRuleTests.swift
    CSSCorpusTests.swift       // token-level check over stylesheets on disk (CSS_CORPUS)
    JavaScriptLexerTests.swift
    JavaScriptTokenPairsTests.swift
    JavaScriptRuleTests.swift
    JavaScriptPropertyTests.swift // seeded fuzz and hostile inputs
    JavaScriptCorpusTests.swift // token-level check over scripts on disk (JS_CORPUS)
    PublicSuiteTests.swift
    PropertyTests.swift
    GoldenTests.swift
    Fixtures/
Scripts/
    js-meaning-check/          // acorn syntax tree comparison (Node)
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
- **JavaScript never guesses what a `/` means.** Telling a regular
  expression from a division in every case takes a parser. Where the
  previous token doesn't settle it (after `}`, after `++` or `--`, at the
  start of a line, after `yield`, `await` or `of`), the minifier stops and
  copies the rest of the file as written. That loses some savings in the
  few files that do this and can't change what any file means. The
  alternative, tracking blocks and expressions on a brace stack, is a
  small parser whose mistakes would be silent.
- **JavaScript stops at a non-ASCII character in code.** Outside strings,
  templates, regular expressions and comments, a byte ≥ 0x80 may belong to
  a name, or it may be whitespace or a line terminator, and the minifier
  doesn't decode. Reading past it as part of a name was tried first. It
  needed its own rule for every place where a hidden space or line break
  matters (after a number, before a keyword, before a digit, before
  `-->`), and each was found only after the one before. Stopping needs
  none. In a sample of 20,000 real files, 12 stop for this reason and 0.2%
  of all bytes go through unminified.
