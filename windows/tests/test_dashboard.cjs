// Run the exact in-app export script against an isolated DOM and synthetic replies.
const { test } = require("node:test");
const assert = require("node:assert/strict");
const { readFileSync } = require("node:fs");
const { join } = require("node:path");
const { createHash, webcrypto } = require("node:crypto");
const { runInNewContext } = require("node:vm");
const script = readFileSync(join(__dirname, "../native/History.js"), "utf8");

async function run({origin = "https://cursor.com", pathname = "/dashboard/usage",
                    status = true, type = "text/csv", account = "One@Example.invalid",
                    after = account, length = "100"} = {}) {
    const messages = [], calls = [];
    const menu = { textContent: account };
    const context = {
        location: {origin, pathname},
        crypto: webcrypto, TextEncoder,
        document: { querySelector: selector => selector.includes("menu") ? menu : null },
        chrome: { webview: { postMessage: m => messages.push(m) } },
        fetch: async (url, options) => {
            calls.push([url, options]);
            menu.textContent = after;
            return { ok: status, headers: { get: k => k === "content-type" ? type : length },
                     text: async () => "Date,Model\nexample,model" };
        },
        setTimeout: f => f()
    };
    await runInNewContext(script, context);
    return {messages, calls};
}

test("only the official CSV and a normalized account hash leave the dashboard", async () => {
    const {messages, calls} = await run();
    const digest = createHash("sha256").update("one@example.invalid").digest("hex").slice(0, 24);
    assert.deepEqual(messages, ["tts-history:" + digest + "\nDate,Model\nexample,model"]);
    assert.equal(calls.length, 1);
    assert.match(calls[0][0], /^\/api\/dashboard\/export-usage-events-csv\?startDate=\d+&endDate=\d+&strategy=tokens$/);
    assert.equal(calls[0][1].redirect, "error");
    assert.equal(calls[0][1].credentials, "same-origin");
});

test("no requests or bridge messages outside the permitted origin and path", async () => {
    for (const args of [{origin:"https://example.invalid"}, {origin:"http://cursor.com"},
                        {origin:"https://cursor.com:8443"}, {pathname:"/dashboard-copy"}]) {
        assert.deepEqual(await run(args), {messages:[], calls:[]});
    }
});

test("ignore account changes, ambiguous accounts, sign-in HTML and oversized data", async () => {
    for (const args of [{after:"other@example.invalid"}, {account:"one@example.invalid two@example.invalid"},
                        {status:false}, {type:"text/html"}, {length:"40000000"}]) {
        assert.deepEqual((await run(args)).messages, ["tts-history:"]);
    }
});
