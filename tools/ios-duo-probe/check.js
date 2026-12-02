// Executed in the bundled WebKit page after navigation.
function until(predicate, description) {
  return new Promise((resolve, reject) => {
    const observer = new MutationObserver(check);
    const timer = setTimeout(() => {
      observer.disconnect();
      reject(new Error("Timed out waiting for " + description));
    }, 15000);
    function check() {
      if (!predicate()) return;
      observer.disconnect();
      clearTimeout(timer);
      resolve();
    }
    observer.observe(document.documentElement, {subtree: true, childList: true, attributes: true});
    check();
  });
}

const doc = document.getElementById("doc");
const formula = () => doc.querySelector(".katex-html");
const diagram = () => doc.querySelector(".pf-diagram svg");
await document.fonts.ready;
await until(() => formula() && diagram(), "KaTeX and Mermaid on the Full page");

const levels = [];
for (const level of [4, 3, 2, 1, 0, 4]) {
  const control = document.querySelector('#zoombar button[data-l="' + level + '"]');
  control.click();
  await until(() => doc.dataset.level === String(level) &&
    !document.documentElement.classList.contains("morphing"), "zoom level " + level);
  levels.push({
    level: Number(doc.dataset.level),
    text: doc.innerText.trim(),
    overflow: document.documentElement.scrollWidth - innerWidth
  });
}
return {levels, width: innerWidth, height: innerHeight, math: Boolean(formula()), diagram: Boolean(diagram())};
