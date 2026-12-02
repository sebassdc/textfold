"""Drive the desktop library renderer and real sync service in an isolated browser.

From the repository root, with Chrome installed:
    uv run --with playwright --with pillow --with zxing-cpp python desktop/scripts/phone-sync-ui.py
Set TEXTFOLD_UI_BROWSER to a Playwright Chromium channel if needed.
"""
import hashlib
import http.client
import io
import json
import os
import ssl
import tempfile
from http.server import ThreadingHTTPServer
from pathlib import Path
from threading import Thread

from PIL import Image
from playwright.sync_api import expect, sync_playwright
import zxingcpp

def phone_request(pairing, method, path, body=None, token=None):
    connection = http.client.HTTPSConnection(
        pairing["url"].removeprefix("https://"),
        context=ssl._create_unverified_context(),
        timeout=4,
    )
    try:
        connection.connect()
        certificate = connection.sock.getpeercert(binary_form=True)
        assert hashlib.sha256(certificate).hexdigest() == pairing["pin"]
        headers = {"Content-Type": "application/json"}
        if token:
            headers["Authorization"] = f"Bearer {token}"
        connection.request(method, path, json.dumps(body) if body is not None else None, headers)
        response = connection.getresponse()
        return response.status, json.loads(response.read())
    finally:
        connection.close()


def exercise(base):
    with sync_playwright() as p:
        browser = p.chromium.launch(channel=os.getenv("TEXTFOLD_UI_BROWSER", "chrome"))
        context = browser.new_context(viewport={"width": 1280, "height": 1100},
                                      permissions=["clipboard-read", "clipboard-write"])
        page = context.new_page()
        page.set_default_timeout(5000)
        for title in ("Share this paper", "Keep this paper private"):
            response = page.request.post(f"{base}/api/import",
                                         data={"name": title + ".md", "text": f"# {title}\n\nA paragraph."})
            assert response.ok
        # A normal browser lacks the Electron preload sentinel.
        page.goto(base)
        expect(page.get_by_role("button", name="Connect iPhone")).to_have_count(0)
        context.add_init_script("window.desktop = {}; localStorage.setItem('textfold.tutorialDone', '1');")
        page.reload()
        page.get_by_role("button", name="Connect iPhone").click()
        dialog = page.get_by_role("dialog", name="Connect iPhone")
        status = dialog.get_by_role("status")
        button = dialog.get_by_role
        expect(status).to_have_text("Sync is off.")
        expect(button("button", name="Generate pairing code")).to_be_hidden()
        shared = button("checkbox", name="Share this paper")
        private = button("checkbox", name="Keep this paper private")
        expect(shared).not_to_be_checked()
        expect(private).not_to_be_checked()
        shared.check()
        button("button", name="Save shared papers").click()
        expect(button("button", name="Save shared papers")).to_be_disabled()

        button("button", name="Start sync").click()
        expect(status).to_have_text("Sync is on.")
        generated = button("button", name="Generate pairing code")
        generated.click()
        code = button("img", name="iPhone pairing QR code")
        expect(code).to_be_visible()
        decoded = zxingcpp.read_barcode(Image.open(io.BytesIO(code.screenshot())))
        assert decoded is not None
        button("button", name="Copy pairing payload").click()
        expect(status).to_have_text("Pairing payload copied.")
        copied = page.evaluate("navigator.clipboard.readText()")
        assert copied == decoded.text
        pairing = json.loads(copied)
        assert pairing["v"] == 1

        code_status, client = phone_request(pairing, "POST", "/v1/pair",
                                            {"ticket": pairing["ticket"], "name": "Fixture iPhone"})
        assert code_status == 200
        token = client["token"]
        code_status, manifest = phone_request(pairing, "GET", "/v1/documents", token=token)
        assert code_status == 200
        assert [doc["title"] for doc in manifest["documents"]] == ["Share this paper"]

        button("button", name="Refresh status").click()
        revoke = button("button", name="Revoke Fixture iPhone")
        expect(revoke).to_be_visible()
        expect(code).to_be_hidden()
        revoke.click()
        expect(revoke).to_be_hidden()
        assert phone_request(pairing, "GET", "/v1/documents", token=token)[0] == 401

        generated.click()
        expect(code).to_be_visible()
        page.evaluate("() => { navigator.clipboard.writeText = async () => { throw new Error('Clipboard denied'); }; }")
        button("button", name="Copy pairing payload").click()
        manual = button("textbox", name="Pairing payload")
        expect(manual).to_be_focused()
        second_payload = json.loads(manual.input_value())
        assert second_payload["ticket"] != pairing["ticket"]
        button("button", name="Stop sync").click()
        expect(status).to_have_text("Sync is off.")
        expect(code).to_be_hidden()
        expect(manual).to_be_hidden()
        button("button", name="Close").click()
        expect(dialog).to_have_count(0)
        page.get_by_role("button", name="Connect iPhone").click()
        expect(shared).to_be_checked()
        expect(private).not_to_be_checked()
        browser.close()


def main():
    with tempfile.TemporaryDirectory() as temporary:
        os.environ.update(HOME=temporary, USERPROFILE=temporary, TEXTFOLD_DATA=temporary,
                          TEXTFOLD_NO_MODELS="1")
        from textfold import server, store
        from textfold.phone_sync import PhoneSync

        store.initialize_storage()
        sync = PhoneSync(Path(temporary) / "phone-sync", address=lambda: "127.0.0.1")
        with ThreadingHTTPServer(("127.0.0.1", 0), server.make_handler(server.Jobs(), sync)) as httpd:
            thread = Thread(target=httpd.serve_forever)
            thread.start()
            try:
                exercise(f"http://127.0.0.1:{httpd.server_port}")
            finally:
                httpd.shutdown()
                thread.join()
                sync.stop()
    print("Desktop iPhone pairing UI passed")


if __name__ == "__main__":
    main()
