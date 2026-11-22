// css-meaning-check: the browser meaning check (DESIGN.md, "Testing", item 3).
//
//     swift run -c release --package-path Scripts/css-meaning-check \
//         css-meaning-check [--self-test] <file-or-folder>...
//
// Each stylesheet and its minified form (with `keepBangComments` off and on)
// are loaded into WebKit, and the parsed rules are compared. See Checker.swift.

import AppKit

// WKWebView's callbacks need a running main run loop, so the work runs as a
// task on the main actor while NSApplication drives the loop.
let application = NSApplication.shared
application.setActivationPolicy(.accessory)

Task { @MainActor in
    let status = await runCommand(Array(CommandLine.arguments.dropFirst()))
    exit(status)
}
application.run()
