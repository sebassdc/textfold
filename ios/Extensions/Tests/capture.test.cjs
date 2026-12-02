const test = require("node:test");
const assert = require("node:assert/strict");
const { capturePage } = require("../Safari/Resources/capture.js");

const url = "https://example.com/article";
const tab = { id: 3, url: url + "#section" };
const top = {
  frameId: 0,
  result: {
    url: tab.url,
    title: "Article",
    html: '<body><article>Rendered page</article><div data-tf-frame-src="https://example.com/frame?a=1&amp;b=2"><!--TF-FRAME-0--></div></body>'
  }
};
const frame = {
  frameId: 1,
  result: {
    url: "https://example.com/frame?a=1&b=2",
    html: "<body>Rendered frame</body>"
  }
};

function browserFor(scripts) {
  return { scripting: { executeScript: scripts } };
}

test("captures the top frame and accessible child content, then adds the reading views", async () => {
  let readingInput;
  const browser = browserFor(async (call) => {
    if (call.world === "MAIN") {
      assert.equal(call.target.allFrames, true);
      return [];
    }
    if (call.files?.[0] === "snapshot.js") return [frame, top];
    if (call.files) {
      assert.deepEqual(call.files, ["defuddle.js", "Readability.js", "reader.js"]);
      return [];
    }
    readingInput = call.args;
    return [{ frameId: 0, result: { defuddle: { html: "<p>Rendered page</p>" } } }];
  });
  const result = JSON.parse(await capturePage(browser, tab));
  assert.equal(result.format, "textfold/snapshot");
  assert.equal(result.url, url);
  assert.equal(result.version, 1);
  assert.match(result.html, /Rendered page.*Rendered frame/);
  assert.equal(result.read.defuddle.html, "<p>Rendered page</p>");
  assert.deepEqual(readingInput, [result.html, url]);
});

test("falls back to the original top-page snapshot when frames and reading are unavailable", async () => {
  const browser = browserFor(async (call) => {
    if (call.target.allFrames) throw Error("Permission denied");
    if (call.files?.[0] === "snapshot.js") {
      assert.deepEqual(call.target.frameIds, [0]);
      return [top];
    }
    throw Error("Reader unavailable");
  });
  const result = JSON.parse(await capturePage(browser, tab));
  assert.equal(result.html, top.result.html);
  assert.equal(result.read, undefined);
});

test("rejects non-web and changed tabs", async () => {
  const browser = browserFor(async () => [top]);
  await assert.rejects(capturePage(browser, { ...tab, url: "about:blank" }), /not-web/);
  await assert.rejects(capturePage(browser, { ...tab, url: url + "/changed" }), /page-changed/);
});

test("enforces the UTF-8 transport limit and drops optional readings over the limit", async () => {
  const large = "🐱".repeat(2 * 1024 * 1024 + 1);
  const largePage = { ...top, result: { ...top.result, html: large } };
  await assert.rejects(capturePage(browserFor(async () => [largePage]), tab), /too-large/);
  const browser = browserFor(async (call) => {
    if (call.files?.[0] === "snapshot.js") return [top];
    if (call.args) return [{ result: { defuddle: { html: large } } }];
    return [];
  });
  const result = JSON.parse(await capturePage(browser, tab));
  assert.equal(result.html, top.result.html);
  assert.equal(result.read, undefined);
});

test("cancelling during the snapshot skips article extraction", async () => {
  const request = new AbortController();
  const browser = browserFor(async (call) => {
    if (call.world === "MAIN") return [];
    if (call.files?.[0] === "snapshot.js") {
      request.abort();
      return [top];
    }
    assert.fail("No scripts should be injected after cancellation");
  });
  await assert.rejects(capturePage(browser, tab, request.signal), { name: "AbortError" });
});
