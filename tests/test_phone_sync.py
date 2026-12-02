"""Exercise real pinned TLS and sync against an isolated desktop library."""
from concurrent.futures import ThreadPoolExecutor
import hashlib
import http.client
import io
import json
from pathlib import Path
import ssl
import tempfile
import threading
import unittest
from urllib.parse import urlsplit
import zipfile

from textfold import local, notes, phone_sync, server, store
from textfold.storage import LocalDirectoryBackend


class PhoneSyncTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        root = Path(temp.name)
        context = store.use_backend(LocalDirectoryBackend(root / "library"))
        context.__enter__()
        self.addCleanup(context.__exit__, None, None, None)
        self.pid = local.import_text("# Graphs\n\nA graph has nodes.", "graphs.md")
        self.private = local.import_text("# Private\n\nKeep this on desktop.", "private.md")
        self.anchor = {"unit": None, "section": None, "on": "paper", "lang": "en", "level": 4,
                       "tokens": None, "sents": None, "quote": {"exact": ""}}
        self.now = 0
        self.folder = root / "sync"
        self.sync = self.new_sync()
        self.assertFalse(self.sync.status()["enabled"])

    def new_sync(self):
        sync = phone_sync.PhoneSync(self.folder, address=lambda: "127.0.0.1", clock=lambda: self.now)
        self.addCleanup(sync.stop)
        return sync

    def request(self, method, path, body=None, token=None, authority=None):
        endpoint = urlsplit(self.sync.url)
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
        context.check_hostname = False
        context.verify_mode = ssl.CERT_NONE
        conn = http.client.HTTPSConnection(endpoint.hostname, endpoint.port, context=context, timeout=3)
        try:
            conn.connect()
            pin = hashlib.sha256(conn.sock.getpeercert(binary_form=True)).hexdigest()
            self.assertEqual(pin, self.pin)
            headers = {"Authorization": f"Bearer {token}"} if token else {}
            headers.update(authority or {})
            conn.request(method, path, None if body is None else json.dumps(body), headers=headers)
            response = conn.getresponse()
            data = response.read()
            return response.status, json.loads(data) if response.headers.get_content_type() == "application/json" else data
        finally:
            conn.close()

    def start(self):
        self.sync.admin({"action": "start"})
        qr = self.sync.admin({"action": "pair"})
        self.pin = qr["pin"]
        return qr

    def pair(self, qr):
        return self.request("POST", "/v1/pair", {"ticket": qr["ticket"], "name": "iPhone"})

    def test_pairing_expiry_single_use_tls_and_persistent_revocation(self):
        qr = self.start()
        self.assertEqual(set(qr), {"v", "url", "pin", "ticket"})
        self.now = 300
        self.assertEqual(self.pair(qr)[0], 401)
        qr = self.sync.admin({"action": "pair"})
        with ThreadPoolExecutor(2) as callers:
            responses = list(callers.map(self.pair, (qr, qr)))
        self.assertEqual(sorted(status for status, _ in responses), [200, 401])
        token = next(result["token"] for status, result in responses if status == 200)
        self.assertEqual(self.request("GET", "/v1/documents")[0], 401)
        self.assertEqual(self.request("GET", "/api/phone-sync", token=token)[0], 404)
        self.assertEqual(self.request("GET", "/v1/documents", token=token,
                                      authority={"Origin": "https://example.com"})[0], 403)
        endpoint = urlsplit(qr["url"])
        plaintext = http.client.HTTPConnection(endpoint.hostname, endpoint.port, timeout=3)
        try:
            with self.assertRaises((OSError, http.client.RemoteDisconnected)):
                plaintext.request("GET", "/v1/documents", headers={"Authorization": "Bearer fake"})
                plaintext.getresponse()
        finally:
            plaintext.close()
        self.sync.stop()
        self.sync = self.new_sync()
        self.assertEqual(self.start()["url"], qr["url"])
        self.assertEqual(self.pin, qr["pin"])
        self.assertEqual(self.request("GET", "/v1/documents", token=token), (200, {"documents": []}))
        phone = self.sync.status()["clients"][0]
        self.sync.admin({"action": "revoke", "id": phone["id"]})
        self.sync.stop()
        self.sync = self.new_sync()
        self.start()
        self.assertEqual(self.request("GET", "/v1/documents", token=token)[0], 401)

    def test_bundle_allowlist_concurrent_retry_and_desktop_conflict(self):
        self.sync.admin({"action": "select", "documents": [self.pid]})
        token = self.pair(self.start())[1]["token"]
        other_token = self.pair(self.sync.admin({"action": "pair"}))[1]["token"]
        route = f"/v1/documents/{self.pid}"

        def export():
            status, body = self.request("GET", route + "/bundle", token=token)
            self.assertEqual(status, 200)
            with zipfile.ZipFile(io.BytesIO(body)) as archive:
                self.assertIn(f"documents/{self.pid}/reader.html", archive.namelist())
                return json.loads(archive.read("manifest.json"))

        def edits(manifest, text):
            return {"format": "textfold/mobile-edits", "version": 1, "bundle": manifest["bundle"],
                    "document": self.pid, "revision": manifest["documents"][0]["revision"],
                    "changes": [{"op": "update", "id": "n-test", "text": text, "shade": None}]}

        notes.put(self.pid, {"id": "n-test", "text": "Before", "anchor": self.anchor})
        manifest = export()
        status, data = self.request("GET", "/v1/documents", token=token)
        self.assertEqual((status, data["documents"][0]["revision"]), (200, manifest["documents"][0]["revision"]))
        self.assertEqual([doc["id"] for doc in data["documents"]], [self.pid])
        self.assertEqual(self.request("GET", f"/v1/documents/{self.private}/bundle", token=token)[0], 404)
        payload = edits(manifest, "From phone")
        self.assertEqual(self.request("POST", route + "/edits", payload, token=other_token)[0], 400)
        with ThreadPoolExecutor(2) as callers:
            responses = list(callers.map(lambda _: self.request("POST", route + "/edits", payload, token), range(2)))
        self.assertEqual(responses, [(200, {"ok": True})] * 2)
        self.assertEqual(notes.read(self.pid)["notes"][0]["text"], "From phone")
        next_bundle = export()
        notes.put(self.pid, {"id": "n-test", "text": "From desktop", "anchor": self.anchor})
        self.assertEqual(self.request("POST", route + "/edits", edits(next_bundle, "Stale"), token)[0], 409)
        self.sync.stop()
        self.sync = self.new_sync()
        self.start()
        self.assertEqual(self.request("POST", route + "/edits", payload, token), (200, {"ok": True}))
        self.assertEqual(notes.read(self.pid)["notes"][0]["text"], "From desktop")
        self.sync.admin({"action": "select", "documents": []})
        self.assertEqual(self.request("GET", route + "/bundle", token=token)[0], 404)

    def test_desktop_controls_stay_on_the_loopback_handler(self):
        desktop = server.ThreadingHTTPServer(("127.0.0.1", 0), server.make_handler(None, self.sync))
        self.addCleanup(desktop.server_close)
        thread = threading.Thread(target=desktop.serve_forever, daemon=True)
        thread.start()
        self.addCleanup(desktop.shutdown)

        def request(method, path, body=None, headers=None):
            conn = http.client.HTTPConnection("127.0.0.1", desktop.server_port, timeout=3)
            try:
                conn.request(method, path, body, headers or {})
                response = conn.getresponse()
                return response.status, json.loads(response.read())
            finally:
                conn.close()

        route = "/api/phone-sync"
        self.assertFalse(request("GET", route)[1]["enabled"])
        self.assertEqual(request("GET", route, headers={"Host": "example.com"})[0], 421)
        self.assertEqual(request("POST", route, '{"action":"start"}', {"Origin": "https://example.com"})[0], 403)
        self.assertTrue(request("POST", route, '{"action":"start"}')[1]["enabled"])
        qr = request("POST", route, '{"action":"pair"}')[1]
        self.pin = qr["pin"]
        self.assertEqual(self.pair(qr)[0], 200)
        self.assertFalse(request("POST", route, '{"action":"stop"}')[1]["enabled"])
