// js-minify-batch: the Swift half of the acorn meaning check (DESIGN.md,
// "Testing", item 3). check.mjs runs it; it isn't meant to be run by hand.
//
//     js-minify-batch <output-folder> < list-of-paths
//
// Reads file paths from standard input, one per line. For the file on line i
// (counted from 0) it writes `<folder>/<i>.drop.js` and `<folder>/<i>.keep.js`,
// the file's raw bytes minified with `keepBangComments` off and on, and prints
// `<i>\tok`, or `<i>\tunreadable` if the file can't be read.

import Foundation
import Minifier

let arguments = CommandLine.arguments.dropFirst()
guard arguments.count == 1, let folderPath = arguments.first else {
    FileHandle.standardError.write(Data("usage: js-minify-batch <output-folder> < paths\n".utf8))
    exit(2)
}
let folder = URL(fileURLWithPath: folderPath, isDirectory: true)

var index = 0
while let line = readLine(strippingNewline: true) {
    defer { index += 1 }
    guard let data = FileManager.default.contents(atPath: line) else {
        print("\(index)\tunreadable")
        continue
    }
    let input = [UInt8](data)
    do {
        for (mode, keep) in [("drop", false), ("keep", true)] {
            let output = JavaScriptMinifier.minify(input, keepBangComments: keep)
            try Data(output).write(to: folder.appendingPathComponent("\(index).\(mode).js"))
        }
        print("\(index)\tok")
    } catch {
        FileHandle.standardError.write(Data("js-minify-batch: \(error)\n".utf8))
        exit(2)
    }
}
