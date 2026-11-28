# swift-minifier

`swift-minifier` is a pure Swift library for minifying CSS and JavaScript. It strips out the comments and whitespace that browsers don't need, producing smaller files that load faster and behave exactly as the originals did.

Most minifiers chase every last byte by renaming variables and rewriting code. This one is deliberately conservative: it removes only what is provably safe to remove, and where it can't be certain, it leaves your code as written. In testing across 249,421 real-world JavaScript files, the output was about a quarter smaller and never once changed what a file meant.

It was built for [tim.dev](https://tim.dev), after it became apparent that Swift had no first-class minification library. Sites built with Swift either shipped their assets unminified or reached for Node or Python at build time. With `swift-minifier`, the whole build can stay in Swift, with no dependencies at all.

## Features
* **Meaning-preserving**: It only removes whitespace and comments, so the output always means exactly what the input meant.
* **Never guesses**: Where it can't be certain how the code reads, it leaves the code as written instead of taking a risk.
* **Verified against real parsers**: JavaScript output is checked with acorn and CSS output with WebKit, with 0 differences in meaning across 249,421 real-world JavaScript files.
* **Pure Swift**: No dependencies, no Foundation, and no Node or Python to shell out to.
* **Simple API**: One minify function each for CSS and JavaScript, taking a String or raw UTF-8 bytes.
* **Keeps licence headers**: Pass keepBangComments: true to keep /*! … */ comments.
* **Never throws or crashes**: Malformed input, such as an unclosed string or comment, is copied through unchanged from the point where it breaks.
* **Linear time**: Running time grows in step with input size, even on hostile input.
* **Unicode-safe**: It works on UTF-8 bytes without decoding, so non-ASCII text comes through byte for byte.
* **Built from the specs**: It's written from CSS Syntax Module Level 3 and ECMA-262, without reading the source code of any other minifier.

## Requirements

* Swift 6.0

_This library was confirmed working on macOS, iOS and tvOS. It should support all platforms that support Swift 6.0, but will need to be tested first._

## Installation

```swift
dependencies: [
    .package(url: "https://github.com/timoliver/swift-minifier.git", branch: "main")
]
```

Then add the product to your target:

```swift
.target(name: "MyApp", dependencies: [
    .product(name: "Minifier", package: "swift-minifier")
])
```

There's no tagged release yet, so this points at main. Once 0.1.0 is tagged, change it to from: "0.1.0".

## Usage

Import `Minifier`, then call `minify` on `CSSMinifier` or `JavaScriptMinifier`.

### Minify CSS

```swift
import Minifier

let css = """
/* Buttons */
.button {
    color: #ff0000;
    margin: 0 auto;
}
"""

let minified = CSSMinifier.minify(css)
// .button{color:#ff0000;margin:0 auto}
```

### Minify JavaScript

```swift
let js = """
// Greet someone
function greet(name) {
    return "Hello, " + name;
}
"""

let minified = JavaScriptMinifier.minify(js)
// function greet(name){return"Hello, "+name;}
```

### Keep licence comments

Comments that start with `/*!` usually hold licence headers. Pass `keepBangComments: true` to keep them.

```swift
let css = """
/*! MyLibrary 1.0 | MIT License */
.title { font-weight: bold; }
"""

CSSMinifier.minify(css, keepBangComments: true)
// /*! MyLibrary 1.0 | MIT License */.title{font-weight:bold}

CSSMinifier.minify(css)
// .title{font-weight:bold}
```

### Work with UTF-8 bytes

If you already hold the file as bytes, pass them in directly and get bytes back.

```swift
let bytes: [UInt8] = Array("a { color: red; }".utf8)
let minified: [UInt8] = CSSMinifier.minify(bytes)
// a{color:red}
```

## AI Usage Disclosure

Nearly all of this library's code was written by Claude (Fable 5.2, in Claude Code). I set the goals, made the design decisions and reviewed the result. Commits Claude authored carry a `Co-Authored-By: Claude` trailer.

Claude was instructed never to read the source code of other minifiers. The library is written from the [CSS Syntax Level 3](https://www.w3.org/TR/css-syntax-3/) and [ECMA-262](https://tc39.es/ecma262/) specifications, and [DESIGN.md](DESIGN.md) records every rule and decision.

AI-written code shouldn't be taken on trust, so the output is checked against real parsers: acorn for JavaScript and WebKit for CSS. The tools that run these checks are in [`Scripts/`](Scripts).

With CSS and JavaScript both being very complex languages, writing a minifier by hand purely for one website wouldn't have been practical. Agentic development changes that, and opens up whole categories of software that weren't worth the investment before.

## License

`swift-minifier` is licensed under the MIT License, please see the LICENSE file.
