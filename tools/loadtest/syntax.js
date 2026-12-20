// Syntax check of every addon Lua file (libraries included, generator tools excluded).
//
// luaparse's Lua 5.1 mode wrongly rejects `break;` (valid in 5.1 and used by the addon), so files
// are parsed as Lua 5.2 and what 5.2 accepts but WoW's Lua 5.1 doesn't is rejected separately:
// goto/labels, a `break` that is not the last statement of its block, and empty statements (`;;`,
// a `;` at the start of a block). Lua 5.1 allows one `;` after each statement only.
//
// It also flags `Unsecret(f(...))` in the addon's own files: with a call as the only argument, the
// call's second return value becomes Unsecret's fallback, which is just as secret as the first
// (Unsecret(UnitCreatureType("target")) crashed on the live client).
//
// Usage: node syntax.js

const fs = require("fs");
const path = require("path");
const luaparse = require("luaparse");

const REPO = path.resolve(__dirname, "..", "..");
const files = [];
(function walk(dir) {
    for (const e of fs.readdirSync(dir, { withFileTypes: true })) {
        if (e.name === ".git" || e.name === "node_modules" || e.name === "tools") continue;
        const p = path.join(dir, e.name);
        if (e.isDirectory()) walk(p);
        else if (e.name.endsWith(".lua")) files.push(p);
    }
})(REPO);

const CALL_TYPES = new Set(["CallExpression", "StringCallExpression", "TableCallExpression"]);

/** Unsecret calls whose only argument is a call; returns their line numbers. (luaparse doesn't record
 * parentheses, so `Unsecret((f()))` is flagged too: take the value into a local instead.) */
function multiValueUnsecret(ast) {
    const lines = [];
    (function visit(node) {
        if (Array.isArray(node)) { node.forEach(visit); return; }
        if (!node || typeof node !== "object") return;
        if (node.type === "CallExpression") {
            const callee = node.base;
            const name = callee.type === "Identifier" ? callee.name : callee.type === "MemberExpression" ? callee.identifier.name : "";
            const args = node.arguments;
            if (name === "Unsecret" && args.length === 1 && CALL_TYPES.has(args[0].type)) {
                lines.push(node.loc.start.line);
            }
        }
        for (const key in node) if (key !== "loc") visit(node[key]);
    })(ast);
    return lines;
}

/** Lua 5.2 syntax that Lua 5.1 rejects, besides goto: a break followed by another statement in its
 * block, and a `;` that doesn't end a statement. Returns { line, what } for each. */
function lua51Problems(src, ast) {
    const problems = [];
    const statementEnds = new Set(); // and table fields, which `;` may separate too
    (function visit(node) {
        if (Array.isArray(node)) { node.forEach(visit); return; }
        if (!node || typeof node !== "object") return;
        if (node.type === "TableKey" || node.type === "TableKeyString" || node.type === "TableValue") statementEnds.add(node.range[1]);
        if (Array.isArray(node.body)) {
            node.body.forEach((stat, i) => {
                statementEnds.add(stat.range[1]);
                if (stat.type === "BreakStatement" && i < node.body.length - 1) {
                    problems.push({ line: stat.loc.start.line, what: "break is not the last statement of its block" });
                }
            });
        }
        for (const key in node) if (key !== "loc" && key !== "range") visit(node[key]);
    })(ast);
    // luaparse leaves `;` out of the tree (a return statement's range includes it): find them among the tokens
    luaparse.parse(src, { wait: true, luaVersion: "5.2" });
    let previous = null;
    for (;;) {
        const token = luaparse.lex();
        if (token.type === luaparse.tokenTypes.EOF) break;
        if (token.type === luaparse.tokenTypes.Punctuator && token.value === ";" && !statementEnds.has(token.range[1])
            && (!previous || !statementEnds.has(previous.range[1]))) {
            problems.push({ line: token.line, what: "empty statement (a ; that doesn't end a statement)" });
        }
        previous = token;
    }
    return problems;
}

function parse(src) {
    return luaparse.parse(src, { luaVersion: "5.2", comments: false, locations: true, ranges: true });
}

// The check itself: what Lua 5.1 rejects must be found, what it accepts must not.
for (const [snippet, expected] of [["while true do break; local x = 1 end", 1], ["local x = 1;; local y = 2", 1], ["; local x = 1", 1],
    ["do ; end", 1], ["local t = { 1; 2, x = 3; [4] = 5; }", 0], ["local t = { f = function() ; end }", 1],
    ["while true do local x = 1; break; end; f(); return", 0], ["local function f() return 1; end; repeat until f();", 0]]) {
    const found = lua51Problems(snippet, parse(snippet)).length;
    if (found !== expected) {
        console.log(`SELF-TEST the Lua 5.1 check finds ${found} problems in "${snippet}", expected ${expected}`);
        process.exit(1);
    }
}

let bad = 0;
for (const f of files) {
    const rel = path.relative(REPO, f);
    const src = fs.readFileSync(f, "utf8").replace(/^﻿/, "");
    if (/\bgoto\b|::[A-Za-z_]+::/.test(src.replace(/--.*$/gm, ""))) {
        bad++;
        console.log(`GOTO (not Lua 5.1) ${rel}`);
    }
    try {
        const ast = parse(src);
        for (const p of lua51Problems(src, ast)) {
            bad++;
            console.log(`NOT LUA 5.1 ${rel}:${p.line}: ${p.what}`);
        }
        if (!rel.startsWith("libs" + path.sep)) {
            for (const line of multiValueUnsecret(ast)) {
                bad++;
                console.log(`UNSECRET ${rel}:${line}: only argument is a call, its second return value becomes the fallback; use a local`);
            }
        }
    } catch (e) {
        bad++;
        console.log(`SYNTAX ${rel}: ${e.message}`);
    }
}
console.log(`${files.length} Lua files parsed, ${bad} with errors`);
process.exit(bad ? 1 : 0);
