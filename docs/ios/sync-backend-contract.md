# Desktop paired sync backend

The desktop sidecar's existing loopback handler owns sync controls. A second,
HTTPS-only listener serves the phone API in the same process. Both listeners
use the existing local repository, revision checks, and mobile transfer format.

```mermaid
flowchart LR
    Desktop -->|Loopback controls| Sidecar
    Phone -->|Pinned HTTPS| Sidecar
    Sidecar -->|Transfer and revision checks| Library
```

## Desktop controls

- GET `/api/phone-sync` returns `{enabled,url,documents,clients}`. The URL is null
  while stopped. Documents is an array of selected IDs. Clients is an array
  of `{id,name}` records.
- POST `/api/phone-sync` accepts one action per request. `{"action":"start"}`
  starts the listener and returns status. `{"action":"stop"}` stops it and
  returns status. Sync starts off on every launch. Restarting reuses the
  saved port and identity. If the desktop's local IP changes, pair again
  to update the phone's saved address.
- `{"action":"select","documents":["document-id"]}` replaces the allowlist and
  returns status. Selection persists and applies to every paired client.
- `{"action":"pair"}` returns the QR payload directly while enabled. Serialize
  the object as JSON. A new code invalidates the previous code. Codes expire
  after five minutes and can be redeemed once.
- `{"action":"revoke","id":"client-id"}` revokes a client and returns status.
- Errors are JSON with an `error` string. The controls use the desktop
  handler's existing loopback Host and Origin checks.

## Phone API

The QR contains `{v:1,url,pin,ticket}`. The pin is the lowercase hex SHA-256
of the certificate's DER bytes. Use that pin for every connection and send
credentials only to the paired origin.

- POST `/v1/pair` accepts `{ticket,name}` and returns `{token}`. Other routes
  require `Authorization: Bearer <token>`.
- GET `/v1/documents` returns `{documents:[{id,title,revision}]}`.
- GET `/v1/documents/<id>/bundle` returns `application/zip` with
  `manifest.json` and `documents/` at the ZIP root.
- POST `/v1/documents/<id>/edits` accepts the existing mobile-edits JSON and
  returns `{ok:true}`. Retry the same payload after an uncertain response.
  A stale revision returns 409. Keep the edits and fetch a fresh bundle.
- Invalid credentials return 401. An unavailable document returns 404.
