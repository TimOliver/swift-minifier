// The comparison at the core of the acorn meaning check (DESIGN.md,
// "Testing", item 3). acorn is used as a black box, through its documented
// API only: `parse` with the `onToken` and `onComment` options, and the
// ESTree node shapes it returns.

import * as acorn from "acorn";

const baseOptions = {
    ecmaVersion: "latest",
    allowHashBang: true,
    allowReturnOutsideFunction: true,
};

/// Fields that only say where a node is, not what it means.
const positionFields = new Set(["start", "end", "loc", "range"]);

/// Parses `source` as `sourceType`, collecting acorn's tokens and comments.
/// Throws acorn's SyntaxError (or a RangeError on very deep nesting).
///
/// The tokens come from the parse itself (`onToken`), not from
/// `acorn.tokenizer`: acorn's README says the stand-alone tokenizer can only
/// guess at `/` and template boundaries and advises `onToken` instead, and a
/// guess there could differ between an input and its output for reasons that
/// have nothing to do with meaning.
function parse(source, sourceType) {
    const tokens = [];
    const comments = [];
    const tree = acorn.parse(source, {
        ...baseOptions,
        sourceType,
        onToken: tokens,
        onComment: comments,
    });
    return { tree, tokens, comments };
}

/// A leading byte order mark is set aside: acorn reads it as whitespace, so it
/// would hide a hashbang after it. Both sides must agree on it.
function splitByteOrderMark(source) {
    return source.startsWith("\uFEFF") ? { mark: true, body: source.slice(1) } : { mark: false, body: source };
}

/// The hashbang line (§12.5), without its line terminator, or "".
function hashbangLine(source) {
    if (!source.startsWith("#!")) return "";
    const end = source.search(/[\n\r\u2028\u2029]/);
    return end < 0 ? source : source.slice(0, end);
}

function describe(value) {
    if (typeof value === "bigint") return `${value}n`;
    if (value instanceof RegExp) return String(value);
    const text = JSON.stringify(value);
    if (text === undefined) return String(value);
    return text.length > 80 ? `${text.slice(0, 77)}...` : text;
}

/// Compares two scalar field values: strings, numbers, booleans, null,
/// BigInts and RegExps (a Literal's `value`; its `raw`, `bigint` and `regex`
/// fields are compared on their own).
function sameScalar(a, b) {
    if (a instanceof RegExp || b instanceof RegExp) {
        return a instanceof RegExp && b instanceof RegExp && String(a) === String(b);
    }
    return Object.is(a, b);
}

/// The first place where two syntax trees differ, as a path and the two
/// values there, or null. Every field is compared except the position fields.
/// It walks an explicit stack: a deeply nested file must not overflow ours.
export function firstTreeDifference(left, right) {
    const stack = [[left, right, ""]];
    while (stack.length > 0) {
        const [a, b, where] = stack.pop();
        const aIsObject = a !== null && typeof a === "object" && !(a instanceof RegExp);
        const bIsObject = b !== null && typeof b === "object" && !(b instanceof RegExp);
        if (!aIsObject || !bIsObject) {
            if (aIsObject !== bIsObject || !sameScalar(a, b)) {
                return `${where}: ${describe(a)} vs ${describe(b)}`;
            }
            continue;
        }
        if (Array.isArray(a) !== Array.isArray(b)) {
            return `${where}: ${Array.isArray(a) ? "a list" : "a node"} vs ${Array.isArray(b) ? "a list" : "a node"}`;
        }
        if (Array.isArray(a)) {
            if (a.length !== b.length) return `${where}: ${a.length} items vs ${b.length}`;
            for (let i = a.length - 1; i >= 0; i--) stack.push([a[i], b[i], `${where}[${i}]`]);
            continue;
        }
        const keys = [...new Set([...Object.keys(a), ...Object.keys(b)])].filter((key) => !positionFields.has(key));
        const label = a.type && a.type === b.type ? `${where}<${a.type}>` : where;
        // Pushed in reverse so the first field is compared first.
        for (let i = keys.length - 1; i >= 0; i--) {
            const key = keys[i];
            if (!(key in a) || !(key in b)) {
                return `${label}.${key}: ${key in a ? "present" : "missing"} vs ${key in b ? "present" : "missing"}`;
            }
            stack.push([a[key], b[key], `${label}.${key}`]);
        }
    }
    return null;
}

/// The first place where two token lists differ, or null. Tokens are compared
/// by acorn's type label and by their source text.
function firstTokenDifference(inputTokens, input, outputTokens, output) {
    const count = Math.min(inputTokens.length, outputTokens.length);
    for (let i = 0; i < count; i++) {
        const a = inputTokens[i];
        const b = outputTokens[i];
        const aText = input.slice(a.start, a.end);
        const bText = output.slice(b.start, b.end);
        if (a.type.label !== b.type.label || aText !== bText) {
            return `token ${i}: ${a.type.label} ${describe(aText)} vs ${b.type.label} ${describe(bText)}`;
        }
    }
    if (inputTokens.length !== outputTokens.length) {
        return `${inputTokens.length} tokens vs ${outputTokens.length}`;
    }
    return null;
}

/// The input's `/*!` comments that are missing from the output's block
/// comments (in order: the output's must contain them as a subsequence), or
/// null when all are there.
function missingBangComment(inputComments, outputComments) {
    const wanted = inputComments.filter((c) => c.type === "Block" && c.value.startsWith("!")).map((c) => c.value);
    const kept = outputComments.filter((c) => c.type === "Block").map((c) => c.value);
    let next = 0;
    for (const value of wanted) {
        while (next < kept.length && kept[next] !== value) next++;
        if (next === kept.length) return `the comment /*${describe(value).slice(1, -1)}*/ is missing or out of order`;
        next++;
    }
    return null;
}

// The last input parsed, kept so that comparing one input with its two
// outputs (keepBangComments off and on) parses the input once.
let cachedInput = null;
let cachedParses = null;

/// Parses the input as a script and as a module: a list of the parses that
/// worked, script first, each with its `sourceType`. Empty if neither did.
function parseInput(body) {
    if (body === cachedInput) return cachedParses;
    const parses = [];
    for (const sourceType of ["script", "module"]) {
        try {
            parses.push({ sourceType, ...parse(body, sourceType) });
        } catch {
            // Not this source type.
        }
    }
    cachedInput = body;
    cachedParses = parses;
    return parses;
}

/// The source types `source` parses as, script first.
function parsesAs(source) {
    const types = [];
    for (const sourceType of ["script", "module"]) {
        try {
            acorn.parse(source, { ...baseOptions, sourceType });
            types.push(sourceType);
        } catch {
            // Not this source type.
        }
    }
    return types;
}

/// Whether `output` means what `input` meant, to acorn. The input is parsed
/// as a script and as a module, and the output is compared under each source
/// type the input parses as.
///
/// - `unparsed`: acorn parses the input neither as a script nor as a module,
///   so there is nothing to compare against. With `checkUnparsed`, such an
///   input is `different` instead when its output parses as either
///   (`invalidBecameValid` is then true): whitespace removal must not mend a
///   broken input.
/// - `different`: under one of those source types, the output doesn't parse,
///   or its syntax tree (all fields but positions), its tokens (type and
///   text), its hashbang line or its byte order mark differ; or, with
///   `keepBangComments`, one of the input's `/*!` comments is missing from
///   the output or out of order. `detail` says where.
/// - `same`: none of that.
///
/// `sourceTypes` lists the source types the input parses as.
export function compareSources(input, output, { keepBangComments = false, checkUnparsed = false } = {}) {
    const inputParts = splitByteOrderMark(input);
    const outputParts = splitByteOrderMark(output);
    const parses = parseInput(inputParts.body);
    const sourceTypes = parses.map((p) => p.sourceType);
    const result = (status, detail, extra = {}) => ({ status, detail, sourceTypes, ...extra });
    if (parses.length === 0) {
        if (checkUnparsed) {
            const outputTypes = parsesAs(outputParts.body);
            if (outputTypes.length > 0) {
                return result("different", "invalid input became valid: acorn parses the input neither as a script nor as a " +
                    `module, but parses the output as a ${outputTypes.join(" and as a ")}`,
                    { invalidBecameValid: true });
            }
        }
        return result("unparsed", "acorn parses the input neither as a script nor as a module");
    }

    if (inputParts.mark !== outputParts.mark) {
        return result("different", `byte order mark: ${inputParts.mark ? "present" : "absent"} vs ${outputParts.mark ? "present" : "absent"}`);
    }
    if (hashbangLine(inputParts.body) !== hashbangLine(outputParts.body)) {
        return result("different", `hashbang line: ${describe(hashbangLine(inputParts.body))} vs ${describe(hashbangLine(outputParts.body))}`);
    }

    for (const before of parses) {
        const as = parses.length > 1 ? `as a ${before.sourceType}: ` : "";
        let after;
        try {
            after = parse(outputParts.body, before.sourceType);
        } catch (error) {
            return result("different", `the output doesn't parse as a ${before.sourceType}: ${error.message}`);
        }

        const treeDifference = firstTreeDifference(before.tree, after.tree);
        if (treeDifference !== null) return result("different", `${as}tree ${treeDifference}`);

        const tokenDifference = firstTokenDifference(before.tokens, inputParts.body, after.tokens, outputParts.body);
        if (tokenDifference !== null) return result("different", `${as}${tokenDifference}`);

        if (keepBangComments) {
            const missing = missingBangComment(before.comments, after.comments);
            if (missing !== null) return result("different", `${as}${missing}`);
        }
    }
    return result("same", sourceTypes.join(" and "));
}
