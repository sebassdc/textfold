"use strict";

const maxSnapshotBytes = 8 * 1024 * 1024;
const encoder = new TextEncoder();

function withFrames(top, frames) {
  const remaining = [...frames];
  return top.html.replace(
    /<div([^>]*?) data-tf-frame-src="([^"]*)"([^>]*)><!--TF-FRAME-(\d+)--><\/div>/g,
    (whole, before, src, after) => {
      const url = src.replace(/&quot;/g, '"').replace(/&amp;/g, "&");
      const index = remaining.findIndex((frame) => frame.url === url);
      if (index < 0) return whole;
      const [frame] = remaining.splice(index, 1);
      const body = /<body[^>]*>([\s\S]*)<\/body>/.exec(frame.html);
      return `<div${before} data-tf-frame-src="${src}"${after}>${body?.[1] ?? ""}</div>`;
    }
  );
}

// Safari injects this in the page's world to read the sources MathJax used.
function mathSources() {
  const mathJax = window.MathJax;
  const mark = (element, source, mathml, display) => {
    if (!element?.setAttribute || typeof source !== "string" || !source.trim()) return;
    element.setAttribute("data-tf-math", source.trim());
    element.setAttribute("data-tf-math-in", mathml ? "mathml" : "tex");
    if (display) element.setAttribute("data-tf-math-display", "block");
  };
  const math = mathJax?.startup?.document?.math;
  if (math) {
    for (const item of math) {
      mark(item.typesetRoot, item.math, /mathml/i.test(item.inputJax?.name ?? ""), item.display);
    }
  } else if (mathJax?.Hub?.getAllJax) {
    for (const jax of mathJax.Hub.getAllJax()) {
      const frame = document.getElementById(`${jax.inputID}-Frame`);
      const display = jax.root?.Get?.("display") === "block";
      mark(display && frame ? frame.parentNode : frame, jax.originalText, /mathml/i.test(jax.inputJax), display);
    }
  }
}

function webURL(raw) {
  try {
    const url = new URL(raw);
    if (!["http:", "https:"].includes(url.protocol) || url.username || url.password) return null;
    url.hash = "";
    return url.href;
  } catch {
    return null;
  }
}

async function capturePage(api, tab, signal) {
  signal?.throwIfAborted();
  const target = { tabId: tab.id, allFrames: true };
  const topTarget = { tabId: tab.id, frameIds: [0] };
  const url = webURL(tab.url);
  if (!url) throw new Error("not-web");

  try {
    await api.scripting.executeScript({ target, world: "MAIN", func: mathSources });
  } catch {
    // Some pages deny main-world access. Their drawn formulas can still be captured.
  }

  signal?.throwIfAborted();
  let results;
  try {
    results = await api.scripting.executeScript({ target, files: ["snapshot.js"] });
  } catch {
    signal?.throwIfAborted();
    results = await api.scripting.executeScript({ target: topTarget, files: ["snapshot.js"] });
  }
  signal?.throwIfAborted();
  const top = results.find(({ frameId }) => frameId === 0)?.result;
  if (!top?.html) throw new Error("no-page");
  if (url !== webURL(top.url)) throw new Error("page-changed");
  const frames = results.filter(({ frameId, result }) => frameId !== 0 && result?.html).map(({ result }) => result);
  if ([top, ...frames].reduce((size, frame) => size + frame.html.length, 0) > maxSnapshotBytes) {
    throw new Error("too-large");
  }

  const html = withFrames(top, frames);
  const snapshot = {
    format: "textfold/snapshot", version: 1, url, title: top.title,
    html, taken: new Date().toISOString(), how: "extension"
  };
  const raw = JSON.stringify(snapshot);
  if (encoder.encode(raw).byteLength > maxSnapshotBytes) throw new Error("too-large");

  try {
    await api.scripting.executeScript({
      target: topTarget, files: ["defuddle.js", "Readability.js", "reader.js"]
    });
    signal?.throwIfAborted();
    const [reading] = await api.scripting.executeScript({
      target: topTarget,
      func: (page, address) => location.href.split("#")[0] === address ? self.tfRead(page, address) : null,
      args: [html, url]
    });
    signal?.throwIfAborted();
    if (reading?.result) {
      const enriched = JSON.stringify({ ...snapshot, read: reading.result });
      if (encoder.encode(enriched).byteLength <= maxSnapshotBytes) return enriched;
    }
  } catch {
    // The app can prepare the original snapshot if a reading view fails.
  }
  signal?.throwIfAborted();
  return raw;
}

if (typeof module !== "undefined") module.exports = { capturePage, withFrames };
