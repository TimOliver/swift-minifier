# AGENTS.md

Notes for AI agents (and people) working on this repo. `DESIGN.md` is the
spec: read it before changing behaviour, and update it in the same change
when behaviour changes.

## Provenance

This package is built from the specs, CSS Syntax Module Level 3 and
ECMA-262, not from other minifiers. The rules in `DESIGN.md` ("Provenance")
bind every agent, including any subagent you start:

- **Don't read the source code of other minifiers:** rjsmin, rcssmin,
  jsmin, Terser, UglifyJS, esbuild, SWC, Lightning CSS, csso, clean-css and
  the like. Their documentation, published test inputs and command-line
  output are fine.
- Other projects' test inputs may be used as test cases, credited in
  `NOTICE` under their licences. Their expected outputs are never copied as
  ours.
- acorn is a black box for the JavaScript meaning check. Under
  `node_modules/`, read nothing but `node_modules/acorn/README.md`.
- Correct means "parses to the same thing", never "matches another tool".

## What the code must do

- Remove whitespace and comments, nothing else. The one exception is CSS
  dropping a `;` right before `}`.
- **Never guess.** If the minifier can't be certain what something means,
  it keeps the whitespace, or (in JavaScript) stops and copies the rest of
  the file as written. A byte or two of savings is never worth a risk to
  meaning.
- Pure Swift, Swift 6.0 or later, no dependencies, and no Foundation in
  `Sources/`. It must build on macOS and Linux.
- Linear time on any input, no recursion, and it never traps or throws,
  whatever bytes come in.
- Work on UTF-8 bytes and never decode.

## Tests

Swift Testing, in `Tests/`. Every rule in `DESIGN.md` (R1… for CSS, J1…
for JavaScript) has a named test with a minimal input and the exact
expected output. A new rule or a fix gets one too.

```bash
swift build
swift test
```

The meaning checks run locally, not in CI. Run them after any change to a
rule, the tokenizer or the lexer:

```bash
# JavaScript, against acorn (run `npm install` in Scripts/js-meaning-check first)
node Scripts/js-meaning-check/check.mjs --self-test
node Scripts/js-meaning-check/check.mjs <file-or-folder>...
node Scripts/js-meaning-check/check.mjs --fuzz 100000 --seed 1

# CSS, against WebKit (macOS only)
swift run -c release --package-path Scripts/css-meaning-check css-meaning-check --self-test
swift run -c release --package-path Scripts/css-meaning-check css-meaning-check <file-or-folder>...
```

The self-tests feed each check pairs that must compare as different, to
prove the check can fail.

Token-level corpus tests are off unless their variable names one or more
folders, separated by `:`:

```bash
CSS_CORPUS=<folders> swift test --filter CSSCorpusTests
JS_CORPUS=<folders> JS_CORPUS_MAX_FILES=20000 swift test --filter JavaScriptCorpusTests
```

Corpus files are someone else's code: use them as test input only, and
never copy them into the repo or into test fixtures.

## Git

- Don't commit `node_modules/`, `.build/`, or agent and plugin files
  (`.claude/`, `.superpowers/`, `docs/superpowers/`). Stage files by name.
- Mark AI-written commits with a `Co-Authored-By:` trailer.
