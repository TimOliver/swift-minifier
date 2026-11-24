// The acorn meaning check (DESIGN.md, "Testing", item 3).
//
//     node Scripts/js-meaning-check/check.mjs [--self-test] [--max-files N] <file-or-folder>...
//     node Scripts/js-meaning-check/check.mjs --fuzz N [--seed S]
//
// Every .js, .mjs and .cjs file under the given paths is minified with
// keepBangComments off and on (by the Swift helper js-minify-batch, built
// once), and each output is compared with its input by compare.mjs, under
// each source type (script, module) the input parses as: same syntax tree,
// same tokens, and in keep mode the same /*! comments, in order. The output
// must also be no longer than the input.
//
// --fuzz N makes up N inputs from the seed instead (fuzz.mjs) and sends them
// through the same steps. An input acorn parses as neither a script nor a
// module is checked too: its output must not parse either.
//
// Exit status: 0 when nothing differs, 1 when something differs or the
// self-test fails, 2 for a usage or setup error, or when nothing could be
// compared at all.

import { spawnSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";

const here = path.dirname(fileURLToPath(import.meta.url));

let compareSources;
try {
    ({ compareSources } = await import("./compare.mjs"));
} catch (error) {
    // compare.mjs imports acorn; without it nothing can be checked.
    console.error(`check.mjs: cannot load compare.mjs (is acorn installed? run npm install in ${here}): ${error.message}`);
    process.exit(2);
}

// Pairs that prove the check can tell meaning apart: [input, output,
// expected status, keepBangComments].
const selfTestPairs = [
    ["a\n++b", "a++b", "different"],
    ["function f(){return\nx}", "function f(){return x}", "different"],
    ["a\n(b)", "a;(b)", "different"],
    ["x = a / b / c", "x = a / (b / c)", "different"],
    ['"use strict"; a', '("use strict"); a', "different"],
    ["a = /x/g", "a = /x/", "different"],
    ["`a ${b}`", "`a${b}`", "different"],
    ["1 .toString()", "1.0.toString()", "different"],
    ["a\nb", "a b", "different"],
    // Annex B.1.1: in a script, `<!--` starts a comment (a module reads the
    // same as the input), so one source type that differs is enough.
    ["a < ! --b", "a<!--b", "different"],
    ["a; b", "a; b; c", "different"],
    ["/*! k */ a", "a", "different", true],
    ["a ;\n b", "a;b", "same"],
    ["a\nb", "a\nb", "same"],
    ["a + b // c", "a+b", "same"],
    ['import a from "b" ;\nexport default a', 'import a from"b";export default a', "same"],
    ["#!x\nlet a = 1", "#!x\nlet a=1", "same"],
    ["/*! k */ a", "/*! k */a", "same", true],
    ["a b c", "a b c", "unparsed"],
];

const selfTestFiles = [
    // keepBangComments ignored: the keep output equals the drop output.
    ["/*! licence */\nvar a = 1;", "var a=1;", "var a=1;", ["keepBangComments on"]],
    ["/*! licence */\nvar a = 1;", "var a=1;", "/*! licence */var a=1;", []],
    ["var a = 1;", "var a=1;", "var a=1;", []],
    // Longer outputs are reported even where acorn parses nothing.
    ["a b", "a  b", "a b", ["keepBangComments off"]],
];

// The fuzz mode's extra check: an input acorn rejects whose output it
// accepts. [input, drop output, keep output, the labels that must be
// reported].
const selfTestFuzzFiles = [
    ["x = 1 .5", "x=1.5", "x=1 .5", ["keepBangComments off"]],
    ["x = 1 .5", "x=1 .5", "x=1 .5", []],
];

function runSelfTest() {
    let failures = 0;
    for (const [input, output, expected, keepBangComments = false] of selfTestPairs) {
        let result;
        try {
            result = compareSources(input, output, { keepBangComments });
        } catch (error) {
            result = { status: `threw ${error}`, detail: "" };
        }
        if (result?.status !== expected) {
            failures += 1;
            console.log(`FAIL ${JSON.stringify(input)} vs ${JSON.stringify(output)}` +
                `${keepBangComments ? " (keepBangComments on)" : ""}: ` +
                `expected ${expected}, got ${result?.status}${result?.detail ? ` (${result.detail})` : ""}`);
        }
    }
    console.log(`self-test: ${selfTestPairs.length - failures} of ${selfTestPairs.length} pairs as expected`);

    // The per-file path check.mjs runs for real files: [input, drop output,
    // keep output, the labels of the modes that must be reported].
    let fileFailures = 0;
    for (const [input, drop, keep, expected] of selfTestFiles) {
        const bytes = (text) => Buffer.from(text, "utf8");
        let labels;
        try {
            labels = checkFile(bytes(input), bytes(drop), bytes(keep)).problems.map((p) => p.label);
        } catch (error) {
            labels = [`threw ${error}`];
        }
        const want = [...expected].sort().join(", ");
        const got = [...new Set(labels)].sort().join(", ");
        if (want !== got) {
            fileFailures += 1;
            console.log(`FAIL file ${JSON.stringify(input)} (drop ${JSON.stringify(drop)}, keep ${JSON.stringify(keep)}): ` +
                `expected differences in [${want}], got [${got}]`);
        }
    }
    console.log(`self-test: ${selfTestFiles.length - fileFailures} of ${selfTestFiles.length} files as expected`);

    let fuzzFailures = 0;
    for (const [input, drop, keep, expected] of selfTestFuzzFiles) {
        const bytes = (text) => Buffer.from(text, "utf8");
        let labels;
        try {
            const result = checkFile(bytes(input), bytes(drop), bytes(keep), { checkUnparsed: true });
            labels = result.problems.map((p) => p.label);
            if ((labels.length > 0) !== result.invalidBecameValid) labels.push("invalidBecameValid is wrong");
        } catch (error) {
            labels = [`threw ${error}`];
        }
        const want = [...expected].sort().join(", ");
        const got = [...new Set(labels)].sort().join(", ");
        if (want !== got) {
            fuzzFailures += 1;
            console.log(`FAIL fuzz file ${JSON.stringify(input)} (drop ${JSON.stringify(drop)}, keep ${JSON.stringify(keep)}): ` +
                `expected differences in [${want}], got [${got}]`);
        }
    }
    console.log(`self-test: ${selfTestFuzzFiles.length - fuzzFailures} of ${selfTestFuzzFiles.length} unparsed inputs as expected`);
    return failures === 0 && fileFailures === 0 && fuzzFailures === 0;
}

function usage(message) {
    if (message) console.error(`check.mjs: ${message}`);
    console.error("usage: node check.mjs [--self-test] [--max-files N] <file-or-folder>...");
    console.error("       node check.mjs [--self-test] --fuzz N [--seed S]");
    console.error("  A run writes every minified output to a temporary folder before comparing, so it needs");
    console.error("  temporary disk space of about twice the size of the files checked.");
    process.exit(2);
}

const args = process.argv.slice(2);
let selfTest = false;
let maxFiles = null;
let fuzzCount = null;
let fuzzSeed = null;
const roots = [];
for (let i = 0; i < args.length; i++) {
    const argument = args[i];
    if (argument === "--self-test") {
        selfTest = true;
    } else if (argument === "--max-files") {
        const value = Number(args[++i]);
        if (!Number.isInteger(value) || value < 1) usage("--max-files needs a positive whole number");
        maxFiles = value;
    } else if (argument === "--fuzz") {
        const value = Number(args[++i]);
        if (!Number.isInteger(value) || value < 1) usage("--fuzz needs a positive whole number");
        fuzzCount = value;
    } else if (argument === "--seed") {
        const value = Number(args[++i]);
        if (!Number.isInteger(value) || value < 0 || value > 0xFFFFFFFF) usage("--seed needs a whole number from 0 to 4294967295");
        fuzzSeed = value;
    } else if (argument.startsWith("-")) {
        usage(`unknown option ${argument}`);
    } else {
        roots.push(argument);
    }
}
if (fuzzCount !== null && roots.length > 0) usage("--fuzz takes no files or folders");
if (fuzzSeed !== null && fuzzCount === null) usage("--seed needs --fuzz");
if (maxFiles !== null && fuzzCount !== null) usage("--max-files can't be used with --fuzz");
if (!selfTest && fuzzCount === null && roots.length === 0) usage();

/// Every .js, .mjs and .cjs file under `roots`, sorted. Symbolic links aren't
/// followed; folders named .git, .build, build and DerivedData are skipped
/// (node_modules is kept: it's the corpus). Exits with 2 if a root doesn't
/// exist.
function collectFiles(roots) {
    const skippedFolders = new Set([".git", ".build", "build", "DerivedData"]);
    const extensions = new Set([".js", ".mjs", ".cjs"]);
    const found = [];
    const pending = [];
    for (const root of roots) {
        const resolved = path.resolve(root.replace(/^~(?=$|\/)/, os.homedir()));
        let stats;
        try {
            stats = fs.statSync(resolved);
        } catch {
            usage(`no such file or folder: ${root}`);
        }
        if (stats.isDirectory()) pending.push(resolved);
        else if (stats.isFile()) found.push(resolved);
    }
    while (pending.length > 0) {
        const folder = pending.pop();
        let entries;
        try {
            entries = fs.readdirSync(folder, { withFileTypes: true });
        } catch (error) {
            console.log(`SKIP ${folder}: unreadable (${error.code ?? error.message})`);
            continue;
        }
        for (const entry of entries) {
            const full = path.join(folder, entry.name);
            if (entry.isDirectory()) {
                if (!skippedFolders.has(entry.name)) pending.push(full);
            } else if (entry.isFile() && extensions.has(path.extname(entry.name))) {
                found.push(full);
            }
        }
    }
    // Sorted by UTF-8 bytes, the order the Swift corpus test uses, so both
    // sample the same files.
    return [...new Set(found)]
        .map((file) => [file, Buffer.from(file, "utf8")])
        .sort((a, b) => Buffer.compare(a[1], b[1]))
        .map(([file]) => file);
}

/// An evenly spaced sample of `count` items, in order.
function evenlySpaced(items, count) {
    if (count === null || items.length <= count) return items;
    const sample = [];
    for (let i = 0; i < count; i++) sample.push(items[Math.floor((i * items.length) / count)]);
    return sample;
}

/// Builds the Swift helper and returns the path of its executable.
function buildHelper() {
    const build = ["build", "-c", "release", "--package-path", here];
    const result = spawnSync("swift", build, { encoding: "utf8", stdio: ["ignore", "pipe", "pipe"] });
    if (result.status !== 0) {
        console.error(`check.mjs: building the helper failed:\n${result.stdout ?? ""}${result.stderr ?? result.error ?? ""}`);
        process.exit(2);
    }
    const binPath = spawnSync("swift", [...build, "--show-bin-path"], { encoding: "utf8" });
    if (binPath.status !== 0) {
        console.error("check.mjs: cannot find the helper's build folder");
        process.exit(2);
    }
    return path.join(binPath.stdout.trim(), "js-minify-batch");
}

const strictUTF8 = new TextDecoder("utf-8", { fatal: true, ignoreBOM: true });

function decode(bytes) {
    try {
        return strictUTF8.decode(bytes);
    } catch {
        return null;
    }
}

/// Checks one file: its input bytes against its outputs with keepBangComments
/// off (`dropBytes`) and on (`keepBytes`). Returns `state` ("compared",
/// "unparsed" or "not UTF-8", the input's), `sourceTypes` (those the input
/// parses as), `problems`, a list of `{ label, detail }`, one per difference,
/// and `invalidBecameValid`. With `checkUnparsed`, an unparsed input whose
/// output parses is a difference (see compareSources).
function checkFile(inputBytes, dropBytes, keepBytes, { checkUnparsed = false } = {}) {
    const input = decode(inputBytes);
    if (input === null) return { state: "not UTF-8", sourceTypes: [], problems: [], invalidBecameValid: false };
    const problems = [];
    const modes = [[false, dropBytes], [true, keepBytes]];
    const label = (keepBangComments) => `keepBangComments ${keepBangComments ? "on" : "off"}`;
    // The length check comes first, for both modes, so it also covers files
    // acorn can't parse.
    for (const [keepBangComments, outputBytes] of modes) {
        if (outputBytes.length > inputBytes.length) {
            problems.push({ label: label(keepBangComments),
                detail: `the output is longer than the input (${outputBytes.length} > ${inputBytes.length} bytes)` });
        }
    }
    // Both modes are always compared, even when their outputs are equal: only
    // the keep comparison checks the /*! comments. The input is parsed once
    // (compare.mjs caches it).
    let state = "compared";
    let sourceTypes = [];
    let invalidBecameValid = false;
    for (const [keepBangComments, outputBytes] of modes) {
        const output = decode(outputBytes);
        if (output === null) {
            problems.push({ label: label(keepBangComments), detail: "the output isn't valid UTF-8" });
            continue;
        }
        let result;
        try {
            result = compareSources(input, output, { keepBangComments, checkUnparsed });
        } catch (error) {
            problems.push({ label: label(keepBangComments), detail: `the comparison threw: ${error?.message ?? error}` });
            continue;
        }
        sourceTypes = result.sourceTypes;
        if (result.sourceTypes.length === 0) state = "unparsed";
        if (result.invalidBecameValid) invalidBecameValid = true;
        // Without checkUnparsed there is nothing more to learn from an
        // unparsed input.
        if (result.status === "unparsed" && !checkUnparsed) break;
        if (result.status === "different") problems.push({ label: label(keepBangComments), detail: result.detail });
    }
    return { state, sourceTypes, problems, invalidBecameValid };
}

/// Checks every file under `roots` (an evenly spaced sample of `maxFiles`, if
/// given). Returns the exit status.
async function checkFiles(roots, maxFiles) {
    const all = collectFiles(roots);
    // The helper reads one path per line, so a path holding a line break
    // can't be passed to it. Such paths are counted, not checked.
    const usable = all.filter((file) => !/[\n\r]/.test(file));
    const lineBreakPaths = all.length - usable.length;
    const files = evenlySpaced(usable, maxFiles);
    if (files.length === 0) {
        console.error("check.mjs: no .js, .mjs or .cjs file found");
        return 2;
    }
    console.log(`${all.length} files found, checking ${files.length}`);

    const helper = buildHelper();
    const folder = fs.mkdtempSync(path.join(os.tmpdir(), "js-meaning-check-"));
    // Every output is written before any is compared, so the folder can grow
    // to about twice the size of the inputs. Remove it on an interrupt too.
    // (The comparison loop below yields now and then so that these run; a
    // signal that arrives while the helper is running is handled once it has
    // finished, or, for Ctrl-C, when the helper stops too.)
    const removeFolder = () => fs.rmSync(folder, { recursive: true, force: true });
    const onSignal = (signal) => {
        removeFolder();
        console.error(`check.mjs: stopped by ${signal}; the temporary folder was removed`);
        process.exit(signal === "SIGINT" ? 130 : 143);
    };
    process.on("SIGINT", onSignal);
    process.on("SIGTERM", onSignal);
    try {
        const results = runHelper(helper, folder, files);
        if (results === null) return 2;

        let compared = 0;
        let comparedAsBoth = 0;
        let unparsed = 0;
        let notUTF8 = 0;
        let unreadable = 0;
        let differences = 0;
        let bytesIn = 0;
        let bytesOut = 0;
        const started = Date.now();
        for (let i = 0; i < files.length; i++) {
            const file = files[i];
            if (results[i] !== "ok") {
                console.log(`UNREADABLE ${file}`);
                unreadable++;
                continue;
            }
            if (i % 200 === 0) await new Promise((resolve) => setImmediate(resolve));
            let inputBytes, dropBytes, result;
            try {
                inputBytes = fs.readFileSync(file);
                dropBytes = fs.readFileSync(path.join(folder, `${i}.drop.js`));
                const keepBytes = fs.readFileSync(path.join(folder, `${i}.keep.js`));
                result = checkFile(inputBytes, dropBytes, keepBytes);
            } catch (error) {
                differences++;
                console.log(`DIFFERENT ${file}: the check threw: ${error?.message ?? error}`);
                continue;
            }
            if (result.state === "not UTF-8") {
                notUTF8++;
                continue;
            }
            bytesIn += inputBytes.length;
            bytesOut += dropBytes.length;
            for (const problem of result.problems) {
                differences++;
                console.log(`DIFFERENT ${file} (${problem.label}): ${problem.detail}`);
            }
            if (result.state === "unparsed") unparsed++;
            else compared++;
            if (result.sourceTypes.length === 2) comparedAsBoth++;
            if ((i + 1) % 1000 === 0) {
                console.log(`... ${i + 1} of ${files.length} files, ${Math.round((Date.now() - started) / 1000)} s`);
            }
        }

        const saved = bytesIn === 0 ? 0 : (100 * (1 - bytesOut / bytesIn)).toFixed(1);
        console.log(`check.mjs: ${files.length} files, ${compared} compared (${comparedAsBoth} as both a script and a module), ${unparsed} unparsed, ` +
            `${notUTF8} not UTF-8, ${unreadable} unreadable, ${lineBreakPaths} paths with a line break left out, ` +
            `${differences} differences; ` +
            `${bytesIn} bytes in, ${bytesOut} out (${saved}% smaller, keepBangComments off)`);
        printLimits();
        if (differences > 0) return 1;
        if (compared === 0) {
            console.error("check.mjs: nothing was compared: acorn parsed none of the files");
            return 2;
        }
        return 0;
    } finally {
        process.off("SIGINT", onSignal);
        process.off("SIGTERM", onSignal);
        removeFolder();
    }
}

function printLimits() {
    console.log("Limits: files acorn can't parse (JSX, TypeScript, syntax newer than acorn knows, broken code) " +
        "aren't compared, and acorn " + acornVersion() + " also rejects some valid code, such as `a?.in / 2`; " +
        "it's one parser at one version, used as a black box; run --self-test to see that the check can fail.");
}

/// Runs the helper over `files`, writing their outputs to `folder`. Returns
/// one answer per file ("ok" or "unreadable"), or null after printing why
/// the helper failed.
function runHelper(helper, folder, files) {
    const run = spawnSync(helper, [folder], {
        input: files.join("\n") + "\n",
        encoding: "utf8",
        maxBuffer: 1 << 30,
        stdio: ["pipe", "pipe", "inherit"],
    });
    if (run.status !== 0) {
        console.error(`check.mjs: the helper failed (status ${run.status}${run.error ? `, ${run.error.message}` : ""})`);
        return null;
    }
    const lines = run.stdout.split("\n").filter(Boolean);
    if (lines.length !== files.length) {
        console.error(`check.mjs: the helper answered for ${lines.length} of ${files.length} files`);
        return null;
    }
    const results = [];
    for (let i = 0; i < lines.length; i++) {
        const [index, answer, ...extra] = lines[i].split("\t");
        if (index !== String(i) || !["ok", "unreadable"].includes(answer) || extra.length > 0) {
            console.error(`check.mjs: the helper's answer on line ${i} is ${JSON.stringify(lines[i])}, expected "${i}\tok" or "${i}\tunreadable"`);
            return null;
        }
        results.push(answer);
    }
    return results;
}

/// `text` as a JSON string with every character outside printable ASCII
/// escaped, so that non-ASCII white space shows.
function visible(text) {
    return JSON.stringify(text).replace(/[^\x20-\x7E]/g,
        (c) => `\\u${c.charCodeAt(0).toString(16).toUpperCase().padStart(4, "0")}`);
}

/// The seed a fuzz run uses when none is given.
const defaultFuzzSeed = 20261123;

/// How many fuzz inputs go to the helper at a time: their files are written,
/// minified, compared and removed before the next batch.
const fuzzBatchSize = 10000;

/// Makes up `count` inputs from `seed` (fuzz.mjs) and checks each one like a
/// file, as a script and as a module, and, if it parses as neither, that its
/// output doesn't parse either. Returns the exit status.
async function checkFuzz(count, seed) {
    let fuzzInput, makeRandom;
    try {
        ({ fuzzInput, makeRandom } = await import("./fuzz.mjs"));
    } catch (error) {
        console.error(`check.mjs: cannot load fuzz.mjs: ${error.message}`);
        return 2;
    }
    console.log(`fuzz: ${count} inputs from seed ${seed}`);
    const random = makeRandom(seed);
    const helper = buildHelper();
    const folder = fs.mkdtempSync(path.join(os.tmpdir(), "js-meaning-check-fuzz-"));
    const removeFolder = () => fs.rmSync(folder, { recursive: true, force: true });
    const onSignal = (signal) => {
        removeFolder();
        console.error(`check.mjs: stopped by ${signal}; the temporary folder was removed`);
        process.exit(signal === "SIGINT" ? 130 : 143);
    };
    process.on("SIGINT", onSignal);
    process.on("SIGTERM", onSignal);
    try {
        let parsed = 0;
        let asScript = 0;
        let asModule = 0;
        let comparisons = 0;
        let unparsed = 0;
        let invalidBecameValid = 0;
        let differences = 0;
        let differentInputs = 0;
        const started = Date.now();
        for (let first = 0; first < count; first += fuzzBatchSize) {
            const size = Math.min(fuzzBatchSize, count - first);
            const inputFolder = path.join(folder, "in");
            const outputFolder = path.join(folder, "out");
            fs.rmSync(inputFolder, { recursive: true, force: true });
            fs.rmSync(outputFolder, { recursive: true, force: true });
            fs.mkdirSync(inputFolder);
            fs.mkdirSync(outputFolder);
            const inputs = [];
            const files = [];
            for (let k = 0; k < size; k++) {
                const input = fuzzInput(random, first + k);
                const file = path.join(inputFolder, `${k}.js`);
                fs.writeFileSync(file, input, "utf8");
                inputs.push(input);
                files.push(file);
            }
            const results = runHelper(helper, outputFolder, files);
            if (results === null) return 2;
            for (let k = 0; k < size; k++) {
                if (k % 200 === 0) await new Promise((resolve) => setImmediate(resolve));
                const index = first + k;
                const input = inputs[k];
                let result, dropBytes, keepBytes;
                try {
                    if (results[k] !== "ok") throw new Error("the helper couldn't read the input");
                    dropBytes = fs.readFileSync(path.join(outputFolder, `${k}.drop.js`));
                    keepBytes = fs.readFileSync(path.join(outputFolder, `${k}.keep.js`));
                    result = checkFile(Buffer.from(input, "utf8"), dropBytes, keepBytes, { checkUnparsed: true });
                } catch (error) {
                    differences++;
                    differentInputs++;
                    console.log(`DIFFERENT fuzz input ${index}: the check threw: ${error?.message ?? error}`);
                    console.log(`  input: ${visible(input)}`);
                    continue;
                }
                if (result.sourceTypes.length > 0) {
                    parsed++;
                    comparisons += result.sourceTypes.length;
                    if (result.sourceTypes.includes("script")) asScript++;
                    if (result.sourceTypes.includes("module")) asModule++;
                } else {
                    unparsed++;
                }
                if (result.invalidBecameValid) invalidBecameValid++;
                if (result.problems.length > 0) {
                    differentInputs++;
                    for (const problem of result.problems) {
                        differences++;
                        console.log(`DIFFERENT fuzz input ${index} (${problem.label}): ${problem.detail}`);
                    }
                    // As JSON strings, so that invisible characters show.
                    console.log(`  input: ${visible(input)}`);
                    console.log(`  drop:  ${visible(dropBytes.toString("utf8"))}`);
                    console.log(`  keep:  ${visible(keepBytes.toString("utf8"))}`);
                }
            }
            if (first + size < count) {
                console.log(`... ${first + size} of ${count} inputs, ${Math.round((Date.now() - started) / 1000)} s`);
            }
        }
        console.log(`check.mjs --fuzz: ${count} inputs, ${parsed} parsed (${asScript} as a script, ${asModule} as a module), ` +
            `${comparisons} comparisons, ${unparsed} unparsed, ${invalidBecameValid} invalid became valid, ` +
            `${differences} differences in ${differentInputs} inputs; seed ${seed}`);
        printLimits();
        if (differences > 0) return 1;
        if (parsed === 0) {
            console.error("check.mjs: nothing was compared: acorn parsed none of the inputs");
            return 2;
        }
        return 0;
    } finally {
        process.off("SIGINT", onSignal);
        process.off("SIGTERM", onSignal);
        removeFolder();
    }
}

function acornVersion() {
    try {
        return JSON.parse(fs.readFileSync(path.join(here, "node_modules", "acorn", "package.json"), "utf8")).version;
    } catch {
        return "version unknown";
    }
}

let status = 0;
if (selfTest && !runSelfTest()) status = 1;
if (roots.length > 0) status = Math.max(status, await checkFiles(roots, maxFiles));
if (fuzzCount !== null) status = Math.max(status, await checkFuzz(fuzzCount, fuzzSeed ?? defaultFuzzSeed));
process.exit(status);
