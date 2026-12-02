"""The opt-in phone listener, hosted by the same process as the desktop writer."""
from datetime import datetime, timedelta, timezone
import hashlib
import hmac
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import ipaddress
import json
from pathlib import Path
import re
import secrets
import shutil
import socket
import ssl
import tempfile
import threading
import time
import zipfile

from . import library, mobile_transfer as transfer, notes, store
from .documents import ConflictError


class RequestError(ValueError):
    def __init__(self, status, message):
        super().__init__(message)
        self.status = status


def local_address():
    # Connecting a UDP socket picks the route without sending a packet.
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as probe:
        probe.connect(("192.0.2.1", 9))
        address = probe.getsockname()[0]
    ip = ipaddress.IPv4Address(address)
    if not ip.is_private or ip.is_loopback or ip.is_unspecified or ip.is_link_local:
        raise ValueError("Connect the desktop to a private Wi-Fi network first.")
    return address


def private_write(path, data):
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as stream:
        temporary = Path(stream.name)
    try:
        temporary.write_bytes(data)
        temporary.replace(path)
    finally:
        temporary.unlink(missing_ok=True)


def tls_identity(folder, address):
    from cryptography import x509
    from cryptography.hazmat.primitives import hashes, serialization
    from cryptography.hazmat.primitives.asymmetric import ec
    from cryptography.x509.oid import NameOID

    path = folder / "identity.pem"
    if not path.exists():
        key = ec.generate_private_key(ec.SECP256R1())
        name = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, "TextFold Phone Sync")])
        now = datetime.now(timezone.utc)
        certificate = (x509.CertificateBuilder().subject_name(name).issuer_name(name)
                       .public_key(key.public_key()).serial_number(x509.random_serial_number())
                       .not_valid_before(now - timedelta(days=1)).not_valid_after(now + timedelta(days=3650))
                       .add_extension(x509.SubjectAlternativeName([x509.IPAddress(ipaddress.ip_address(address))]),
                                      critical=False)
                       .sign(key, hashes.SHA256()))
        private_write(path, certificate.public_bytes(serialization.Encoding.PEM) + key.private_bytes(
            serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8, serialization.NoEncryption()))
    certificate = x509.load_pem_x509_certificate(path.read_bytes())
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.minimum_version = ssl.TLSVersion.TLSv1_2
    context.load_cert_chain(path)
    return context, certificate.fingerprint(hashes.SHA256()).hex()


class PhoneListener(ThreadingHTTPServer):
    def __init__(self, address, port, context, sync):
        self.context = context
        self.sync = sync
        super().__init__((address, port), PhoneHandler)

    def get_request(self):
        connection, peer = super().get_request()
        try:
            connection.settimeout(15)
            return self.context.wrap_socket(connection, server_side=True, do_handshake_on_connect=False), peer
        except Exception:
            connection.close()
            raise


    def finish_request(self, request, client_address):
        try:
            request.do_handshake()
        except OSError:
            return
        super().finish_request(request, client_address)


class PhoneSync:
    def __init__(self, folder, address=local_address, clock=time.monotonic):
        self.folder = folder
        self.address = address
        self.clock = clock
        self.lock = threading.RLock()
        self.listener = None
        self.url = self.pin = self.ticket = None
        self._state = None

    @property
    def state(self):
        if self._state is None:
            path = self.folder / "state.json"
            if path.exists():
                self._state = json.loads(path.read_bytes())
            else:
                self._state = {"key": secrets.token_hex(32), "clients": {}, "documents": []}
        return self._state

    def save(self, **updates):
        state = {**self.state, **updates}
        self.folder.mkdir(mode=0o700, parents=True, exist_ok=True)
        private_write(self.folder / "state.json", transfer.json_bytes(state))
        self._state = state

    def status(self):
        with self.lock:
            return {"enabled": self.listener is not None, "url": self.url,
                    "documents": self.state["documents"],
                    "clients": [{"id": identity, "name": client["name"]}
                                for identity, client in self.state["clients"].items()]}

    def stop(self):
        with self.lock:
            listener = self.listener
            self.listener = self.url = self.pin = self.ticket = None
            if listener:
                # Worker threads are daemon threads. The accept loop can stop
                # even with an in-flight request waiting for this lock.
                listener.shutdown()
                listener.server_close()

    def admin(self, body):
        if not isinstance(body, dict):
            raise ValueError("Expected a sync action.")
        action = body.get("action")
        with self.lock:
            if action == "start":
                if self.listener is None:
                    address = self.address()
                    self.folder.mkdir(mode=0o700, parents=True, exist_ok=True)
                    context, pin = tls_identity(self.folder, address)
                    listener = PhoneListener(address, self.state.get("port", 0), context, self)
                    try:
                        if "port" not in self.state:
                            self.save(port=listener.server_port)
                        threading.Thread(target=listener.serve_forever, daemon=True).start()
                    except Exception:
                        listener.server_close()
                        raise
                    self.listener, self.pin = listener, pin
                    self.url = f"https://{address}:{listener.server_port}"
            elif action == "stop":
                self.stop()
            elif action == "pair":
                if self.listener is None:
                    raise ValueError("Start phone sync before pairing.")
                ticket = secrets.token_urlsafe(32)
                self.ticket = (self.digest("ticket", ticket), self.clock() + 300)
                return {"v": 1, "url": self.url, "pin": self.pin, "ticket": ticket}
            elif action == "select":
                ids = body.get("documents")
                if not isinstance(ids, list) or not all(isinstance(pid, str) and store.valid_id(pid) for pid in ids):
                    raise ValueError("Choose valid document IDs.")
                self.save(documents=list(dict.fromkeys(ids)))
            elif action == "revoke":
                client_id = body.get("id")
                if not isinstance(client_id, str) or client_id not in self.state["clients"]:
                    raise ValueError("Choose a paired phone to revoke.")
                self.save(clients={key: value for key, value in self.state["clients"].items() if key != client_id})
            else:
                raise ValueError("Unknown phone sync action.")
            return self.status()

    def digest(self, *values):
        data = transfer.json_bytes(values)
        return hmac.new(bytes.fromhex(self.state["key"]), data, hashlib.sha256).hexdigest()

    def pair(self, body):
        ticket, name = body.get("ticket"), body.get("name")
        if not isinstance(ticket, str) or not isinstance(name, str) or not name.strip() or len(name) > 100:
            raise ValueError("Provide a pairing code and phone name.")
        if (self.ticket is None or self.clock() >= self.ticket[1]
                or not hmac.compare_digest(self.ticket[0], self.digest("ticket", ticket))):
            raise RequestError(401, "Pairing code expired or unavailable. Generate a new code on desktop.")
        token = secrets.token_urlsafe(32)
        clients = {**self.state["clients"], secrets.token_hex(16): {"name": name.strip(),
                                                                 "digest": self.digest("client", token)}}
        self.save(clients=clients)
        self.ticket = None
        return {"token": token}

    def authenticate(self, authorization):
        scheme, _, token = authorization.partition(" ")
        if scheme.lower() == "bearer" and re.fullmatch(r"[A-Za-z0-9_-]{43}", token):
            digest = self.digest("client", token)
            for identity, client in self.state["clients"].items():
                if hmac.compare_digest(client["digest"], digest):
                    return identity
        raise RequestError(401, "Pair this phone again from the desktop.")

    def documents(self):
        documents = []
        for pid in self.state["documents"]:
            try:
                info = store.repository().info(pid)
                if info.readable and info.meta.get("id") == pid:
                    documents.append({"id": pid, "title": library.name_of(pid) or info.meta["title"],
                                      "revision": transfer.revision_of(info)})
            except FileNotFoundError:
                continue
        return {"documents": documents}

    def bundle(self, client, pid, archive):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            with notes._LOCK:
                document = transfer.local_document(pid)
                revision = transfer.revision_of(document)
                bundle_id = self.digest("bundle", client, pid, revision)[:32]
                info = transfer.export_document(document, root / "documents" / pid, bundle_id)
                if transfer.revision_of(transfer.local_document(pid)) != revision:
                    raise ConflictError("The document changed during export. Fetch the bundle again.")
            (root / "manifest.json").write_bytes(transfer.json_bytes({
                "format": transfer.BUNDLE, "version": transfer.VERSION, "bundle": bundle_id, "documents": [info],
            }))
            with zipfile.ZipFile(archive, "w", compression=zipfile.ZIP_DEFLATED) as zipped:
                for file in sorted(root.rglob("*")):
                    if file.is_file():
                        zipped.write(file, file.relative_to(root).as_posix())

    def edits(self, client, pid, payload):
        transfer.shape(payload, transfer.EDITS)
        revision, bundle = payload.get("revision"), payload.get("bundle")
        if (payload.keys() != {"format", "version", "bundle", "document", "revision", "changes"}
                or payload["document"] != pid or not isinstance(payload["changes"], list)
                or not isinstance(revision, str) or not transfer.HEX.fullmatch(revision)
                or not isinstance(bundle, str) or not re.fullmatch(r"[a-f0-9]{32}", bundle)
                or not hmac.compare_digest(bundle, self.digest("bundle", client, pid, revision)[:32])):
            raise ValueError("Edits must match a bundle downloaded by this phone.")
        # Desktop annotation writes take the notes lock; storage commits take
        # the backend lock. Keep the receipt in the same atomic write as notes.
        canonical = json.dumps(payload, sort_keys=True, ensure_ascii=True, allow_nan=False)
        receipt = self.digest("edits", client, canonical)
        with notes._LOCK, store.repository().backend._lock:
            document = transfer.local_document(pid)
            data = document.notes if document.notes is not None else notes.read(pid)
            receipts = data.get("phoneSyncReceipts", [])
            changes = payload["changes"]
            if not changes or receipt in receipts:
                return {"ok": True}
            if transfer.revision_of(document) != revision:
                raise ConflictError("The desktop document changed. Keep your edits and fetch a fresh bundle.")
            has_add = any(isinstance(change, dict) and change.get("op") == "add" for change in changes)
            data = transfer.apply_changes(data, changes, store.assemble(pid) if has_add else None)
            data["phoneSyncReceipts"] = [*receipts, receipt]
            document.notes = data
            store.repository().save(document)
        return {"ok": True}


class PhoneHandler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def read_json(self, limit):
        lengths = self.headers.get_all("Content-Length", [])
        if self.headers.get("Transfer-Encoding") or len(lengths) != 1 or not re.fullmatch(r"[0-9]{1,10}", lengths[0]):
            raise ValueError("Send a JSON body with a content length.")
        size = int(lengths[0])
        if size > limit:
            raise RequestError(413, "The request is too large.")
        body = self.rfile.read(size)
        if len(body) != size:
            raise ValueError("Incomplete JSON body.")

        def unique_object(pairs):
            obj = dict(pairs)
            if len(obj) != len(pairs):
                raise ValueError("Duplicate JSON field.")
            return obj

        try:
            obj = json.loads(body, object_pairs_hook=unique_object)
        except (ValueError, RecursionError) as error:
            raise ValueError("Send valid JSON.") from error
        if not isinstance(obj, dict):
            raise ValueError("Send a JSON object.")
        return obj

    def headers_for(self, status, size, kind):
        self.send_response(status)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(size))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()

    def json(self, status, body):
        data = json.dumps(body).encode("utf-8")
        self.headers_for(status, len(data), "application/json")
        self.wfile.write(data)

    def handle_phone(self):
        sync = self.server.sync
        try:
            if self.headers.get("Origin"):
                raise RequestError(403, "Use the TextFold phone app.")
            if self.command == "POST" and self.path == "/v1/pair":
                payload = self.read_json(4096)
                with sync.lock:
                    self.require_active(sync)
                    result = sync.pair(payload)
                return self.json(200, result)
            match = re.fullmatch(r"/v1/documents/([\w.-]+)/(bundle|edits)", self.path)
            listing = self.command == "GET" and self.path == "/v1/documents"
            if not listing and (not match or (self.command, match[2]) not in (("GET", "bundle"), ("POST", "edits"))):
                raise RequestError(404, "Unknown phone sync route.")
            with sync.lock:
                self.require_active(sync)
                client = sync.authenticate(self.headers.get("Authorization", ""))
            payload = self.read_json(transfer.MAX_EDITS_BYTES) if self.command == "POST" else None
            with tempfile.TemporaryFile() as archive:
                with sync.lock:
                    self.require_active(sync)
                    sync.authenticate(self.headers.get("Authorization", ""))
                    if listing:
                        result = sync.documents()
                    else:
                        pid = match[1]
                        if pid not in sync.state["documents"]:
                            raise RequestError(404, "This document is unavailable for phone sync.")
                        if payload is not None:
                            result = sync.edits(client, pid, payload)
                        else:
                            sync.bundle(client, pid, archive)
                            result = None
                if result is not None:
                    return self.json(200, result)
                size = archive.tell()
                archive.seek(0)
                self.headers_for(200, size, "application/zip")
                shutil.copyfileobj(archive, self.wfile)
        except RequestError as error:
            self.json(error.status, {"error": str(error)})
        except ConflictError as error:
            self.json(409, {"error": str(error)})
        except FileNotFoundError:
            self.json(404, {"error": "This document is unavailable for phone sync."})
        except (ValueError, RecursionError):
            self.json(400, {"error": "Invalid phone sync request or document. Check the bundle and try again."})
        except (ConnectionError, TimeoutError):
            return
        except OSError:
            self.json(500, {"error": "Phone sync could not read or save the library. Check desktop storage."})

    do_GET = do_POST = handle_phone

    def require_active(self, sync):
        if self.server is not sync.listener:
            raise RequestError(503, "Start phone sync on desktop.")
