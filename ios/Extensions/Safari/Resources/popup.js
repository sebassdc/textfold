"use strict";

const capture = document.getElementById("capture");
const cancel = document.getElementById("cancel");
const status = document.getElementById("status");
const save = document.getElementById("share");
const download = document.getElementById("download");
let transfer;
let activeCapture;
let downloadURL;

const messages = {
  "not-web": "Open an HTTP or HTTPS page to capture it.",
  "no-page": "Safari didn’t return a page. Reload it and try again.",
  "page-changed": "The tab changed while capturing. Try again on the page you want to save.",
  "too-large": "This page is too large. Share its link or a text selection instead.",
  "invalid-snapshot": "TextFold couldn’t read the capture. Reload the page and try again.",
  "unsupported-version": "Update TextFold to save this page."
};

function offerFile(json) {
  const filename = `TextFold-${crypto.randomUUID()}.textfold-share.json`;
  transfer = new File([json], filename, { type: "application/json" });
  if (navigator.canShare?.({ files: [transfer] })) {
    save.hidden = false;
  }
  downloadURL = URL.createObjectURL(transfer);
  download.href = downloadURL;
  download.download = filename;
  download.hidden = false;
}

cancel.addEventListener("click", () => activeCapture?.abort());

capture.addEventListener("click", async () => {
  activeCapture = new AbortController();
  const { signal } = activeCapture;
  capture.disabled = true;
  cancel.hidden = false;
  status.textContent = "Capturing this page…";
  save.hidden = download.hidden = true;
  transfer = undefined;
  if (downloadURL) URL.revokeObjectURL(downloadURL);
  try {
    const [tab] = await browser.tabs.query({ active: true, currentWindow: true });
    if (!Number.isInteger(tab?.id) || tab.id < 0 || !tab.url) throw new Error("no-tab");
    const json = await capturePage(browser, tab, signal);
    signal.throwIfAborted();
    cancel.hidden = true;
    status.textContent = "Saving the capture…";
    let reply;
    try {
      reply = await browser.runtime.sendNativeMessage("app.textfold.capture", { capture: json });
    } catch {
      // The capture remains available for export if Safari cannot reach the native extension.
    }
    if (reply?.ok) {
      status.textContent = reply.alreadyQueued ? "Already waiting in TextFold." : "Saved to the inbox. Open TextFold to import it.";
    } else if (messages[reply?.error]) {
      status.textContent = messages[reply.error];
    } else {
      offerFile(json);
      status.textContent = "The inbox is unavailable. Save a transfer file, then import it in TextFold.";
    }
  } catch (error) {
    status.textContent = signal.aborted
      ? "Capture cancelled."
      : messages[error?.message] ??
        "Safari couldn’t read this tab. Allow TextFold on this website and try again.";
  } finally {
    activeCapture = undefined;
    cancel.hidden = true;
    capture.disabled = false;
  }
});

save.addEventListener("click", async () => {
  if (!transfer) return;
  try {
    await navigator.share({ files: [transfer] });
    status.textContent = "Import the transfer file in TextFold after saving it to Files.";
  } catch (error) {
    if (error?.name !== "AbortError") status.textContent = "Use Download transfer file, then import it in TextFold.";
  }
});
