"""Export an offline document bundle and apply explicit phone annotation edits."""
import argparse
import base64
import hashlib
import json
from pathlib import Path, PurePosixPath
import re
import shutil
import tempfile
import unicodedata
import uuid

from . import build, ids, library, notes, pdffigs, store
from .documents import ConflictError
from .fetch import image_name

BUNDLE = 'textfold/mobile-bundle'
EDITS = 'textfold/mobile-edits'
VERSION = 1
NOTE_ID = re.compile(r'n-[A-Za-z0-9_-]{1,100}')
HEX = re.compile(r'[a-f0-9]{64}')
MAX_EDITS_BYTES = 16 * 1024 * 1024

# This runs inside the static reader so it can flush an open note and include
# hidden anchors, independent of the reader's filtered notes export.
RETURN_EDITS = '''
  let transferNotesReady = false;
  function transferStoredNotes() {
    try {
      const cached = JSON.parse(store.get(NOTES_KEY));
      if (Array.isArray(cached) && cached.every((n) => n && typeof n.id === 'string' && n.anchor)
          && new Set(cached.map((n) => n.id)).size === cached.length) return cached;
    } catch { /* An unreadable cache must not become a deletion of all bundled notes. */ }
    return D.notes;
  }
  window.textfoldTransferEdits = () => {
    if (!transferNotesReady) throw new Error('Wait for the document notes to load.');
    if (popDraft && popNote && popNote.kind === 'note') {
      const field = npop.querySelector('.np-text');
      if (field && field.value.trim()) {
        clearTimeout(saveTimer);
        saveNote({ ...popNote, text: field.value });
      }
    }
    closeNote();
    const baseline = new Map(D.notes.map((n) => [n.id, n]));
    const changes = [];
    for (const n of notes) {
      const old = baseline.get(n.id);
      if (!old) {
        if (n.kind === 'note' || n.kind === 'highlight') changes.push({ op: 'add', note: n });
        continue;
      }
      baseline.delete(n.id);
      const text = n.text || '', shade = n.shade ?? null;
      if (old.kind !== 'ask' && (text !== (old.text || '') || shade !== (old.shade ?? null))) {
        changes.push({ op: 'update', id: n.id, text, shade });
      }
    }
    for (const id of baseline.keys()) changes.push({ op: 'delete', id });
    return JSON.stringify({ ...D.transfer, changes });
  };
  nmenu.addEventListener('click', (event) => {
    if (!event.target.closest('[data-x="desktop-transfer"]')) return;
    download(`${D.meta.id}.mobile-edits.json`, window.textfoldTransferEdits(), 'application/json');
    nmenu.hidden = true;
  });
'''


def json_bytes(value):
    return json.dumps(value, ensure_ascii=False, allow_nan=False, indent=2).encode('utf-8')


def read_json(path, limit=MAX_EDITS_BYTES):
    with path.open('rb') as stream:
        data = stream.read(limit + 1)
    if len(data) > limit:
        raise ValueError(f'{path.name} exceeds the transfer size limit')

    def object_pairs(pairs):
        value = dict(pairs)
        if len(value) != len(pairs):
            raise ValueError(f'Duplicate JSON key in {path.name}')
        return value

    return json.loads(data, object_pairs_hook=object_pairs)


def revision_of(document):
    # This command uses the configured local backend. Keep its opaque token
    # out of the wire format while binding edits to every file in the revision.
    return hashlib.sha256(json_bytes(document.revision)).hexdigest()


def local_document(pid):
    if not isinstance(pid, str) or not store.valid_id(pid):
        raise ValueError(f'Invalid document ID: {pid}')
    path = store.pdir(pid)
    if path.resolve() != path.absolute() or (path / 'notes.json').is_symlink():
        raise ValueError(f'Document or notes path is a symbolic link: {pid}')
    document = store.document(pid)
    if not document.meta or document.meta.get('id') != pid or document.source.html is None:
        raise ValueError(f'Document has no readable source: {pid}')
    return document


def file_entry(root, path):
    rel = path.relative_to(root).as_posix()
    if (any(not part or part in ('.', '..') for part in rel.split('/'))
            or any(char in '\\:' or unicodedata.category(char) in ('Cc', 'Cf') for char in rel)):
        raise ValueError(f'Unsupported transfer path: {rel}')
    digest = hashlib.sha256()
    with path.open('rb') as stream:
        for data in iter(lambda: stream.read(1024 * 1024), b''):
            digest.update(data)
    return {'path': rel, 'size': path.stat().st_size, 'sha256': digest.hexdigest()}


def offline_page(doc, saved, workspace):
    # The shared renderer uses its normal image cache. Exclude cache misses
    # to keep export offline and avoid passing any document URL to a fetcher.
    cache = workspace / 'img'
    doc['images'] = [src for src in doc['images'] if (name := image_name(src)) not in ('', '.', '..')
                     and any((cache / candidate).is_file() for candidate in (name, name + '.webp'))]
    kept = cache / pdffigs.KEPT
    if kept.is_file():
        records = read_json(kept)
        if not isinstance(records, dict) or any(
            item is not None and (not isinstance(item, dict) or not isinstance(item.get('file'), str)
                                  or PurePosixPath(item['file']).name != item['file']
                                  or '\\' in item['file'] or ':' in item['file'])
            for item in records.values()
        ):
            raise ValueError('Invalid cached PDF figure path')
    page = build.page(doc, app=False, saved=saved)
    menu = '<div class="nl-x"><button type="button" class="lm-item" data-x="save">'
    button = '<button type="button" class="lm-item" data-x="desktop-transfer"><span>Export desktop edits</span></button>'
    hook = '  function notesJson(kinds) {'
    boot = '  loadNotes();'
    load = "JSON.parse(store.get(NOTES_KEY) || 'null') || D.notes || []"
    if any(page.count(marker) != 1 for marker in (menu, hook, boot, load)):
        raise ValueError('The static reader no longer exposes its notes export controls')
    page = page.replace(menu, '<div class="nl-x">' + button + menu.removeprefix('<div class="nl-x">'), 1)
    page = page.replace(hook, RETURN_EDITS + hook, 1)
    page = page.replace(load, 'transferStoredNotes()', 1)
    page = page.replace(boot, '  loadNotes().then(() => { transferNotesReady = true; });', 1)
    tags = re.findall(r'<script([^>]*)>(.*?)</script>', page.replace('\r\n', '\n').replace('\r', '\n'), re.S)
    hashes = ' '.join("'sha256-" + base64.b64encode(hashlib.sha256(script.encode('utf-8')).digest()).decode() + "'"
                      for attributes, script in tags if not attributes)
    policy = (f"default-src 'none'; script-src {hashes}; style-src 'unsafe-inline'; img-src data: blob:; "
              "font-src data:; base-uri 'none'; form-action 'none'")
    return page.replace('<head>', f'<head>\n<meta http-equiv="Content-Security-Policy" content="{policy}">', 1)


def export_document(document, root, bundle_id):
    pid = document.id
    root.mkdir(parents=True)
    revision = revision_of(document)
    envelope = {'format': EDITS, 'version': VERSION, 'bundle': bundle_id, 'document': pid, 'revision': revision}
    name = library.name_of(pid)
    with store.repository().workspace(pid, write=False) as workspace:
        if revision_of(store.document(pid)) != revision:
            raise ConflictError(f'{pid} changed while preparing the bundle. Export it again.')
        doc = store.assemble(pid)
        if name:
            doc['meta']['name'] = name
        gone = ids.load(pid)
        if gone['units'] or gone['sections']:
            doc['gone'] = gone
        data = notes.read(pid)
        for path in workspace.rglob('*'):
            if not path.is_file():
                continue
            relative = path.relative_to(workspace)
            if relative.parts[0] in ('llm-cache', 'previous', 'history', 'notes.json'):
                continue
            destination = root / 'files' / relative
            destination.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(path, destination)
        (root / 'document.json').write_bytes(json_bytes(doc))
        (root / 'notes.json').write_bytes(json_bytes(data))
        saved = {'notes': data['notes'], 'saved': bundle_id, 'lang': doc['meta']['lang'], 'transfer': envelope}
        (root / 'reader.html').write_text(offline_page(doc, saved, workspace), encoding='utf-8')
    files = [file_entry(root, path) for path in sorted(root.rglob('*')) if path.is_file()]
    if len({unicodedata.normalize('NFC', item['path']).casefold() for item in files}) != len(files):
        raise ValueError(f'{pid} has file names that collide on a case-insensitive filesystem')
    return {'id': pid, 'title': name or document.meta['title'], 'revision': revision, 'files': files}


def export_bundle(destination, pids):
    if len(set(pids)) != len(pids):
        raise ValueError('Choose each document once')
    destination = destination.absolute()
    if destination.resolve().is_relative_to(store.library_root() / 'papers'):
        raise ValueError('Choose an export folder outside the library papers directory')
    if destination.exists() or destination.is_symlink():
        raise FileExistsError(f'Export folder already exists: {destination}')
    bundle_id = uuid.uuid4().hex
    with tempfile.TemporaryDirectory(prefix='.textfold-transfer-', dir=destination.parent) as temp:
        root = Path(temp) / 'bundle'
        documents = [export_document(local_document(pid), root / 'documents' / pid, bundle_id) for pid in pids]
        (root / 'manifest.json').write_bytes(json_bytes({'format': BUNDLE, 'version': VERSION,
                                                        'bundle': bundle_id, 'documents': documents}))
        if destination.exists() or destination.is_symlink():
            raise FileExistsError(f'Export folder already exists: {destination}')
        root.rename(destination)


def shape(payload, format_name):
    if (not isinstance(payload, dict) or payload.get('format') != format_name
            or type(payload.get('version')) is not int or payload['version'] != VERSION):
        raise ValueError(f'Expected {format_name} version {VERSION}')


def note_text(value):
    if not isinstance(value, str) or len(value) > 100_000:
        raise ValueError('Annotation text must be plain text of at most 100,000 characters')
    return value


def note_shade(value):
    if value is not None and (type(value) is not int or value not in (1, 2, 3)):
        raise ValueError('Annotation shade must be 1, 2, 3, or null')
    return value


def note_anchor(anchor, doc):
    def positions(value, limit, pair=False):
        return (isinstance(value, list) and all(type(i) is int and 0 <= i < limit for i in value)
                and (not pair or (len(value) == 2 and value[0] <= value[1])))

    allowed = {'unit', 'section', 'on', 'lang', 'level', 'tokens', 'sents', 'quote', 'shown', 'eq'}
    if not isinstance(anchor, dict) or anchor.keys() - allowed:
        raise ValueError('Invalid annotation anchor')
    unit, section, on = anchor.get('unit'), anchor.get('section'), anchor.get('on')
    lang = anchor.get('lang')
    if not isinstance(lang, str) or lang not in [doc['meta']['lang'], *doc['meta']['langs']]:
        raise ValueError('Annotation language does not match the document')
    token_count = sentence_count = brief_count = 0
    if on == 'paper' and unit is None and section is None:
        pass
    elif on in ('title', 'summary') and unit is None:
        chunk = next((chunk for chunk in doc['chunks'] if chunk['id'] == section), None)
        if chunk is None:
            raise ValueError('Annotation section does not match the document')
        if on == 'summary':
            translated = chunk.get('tr', {}).get(lang) or {}
            token_count = len(((translated.get('lad') or chunk.get('lad')) or {}).get('take', []))
    elif on is None and isinstance(unit, str) and unit in doc['units'] and section == doc['units'][unit].get('chunk'):
        source = doc['units'][unit]
        line = source.get('tr', {}).get(lang) or source
        token_count, sentence_count = len(line['toks']), len(line['sents'])
        brief_count = len((line.get('lad') or {}).get('brief', []))
    else:
        raise ValueError('Annotation anchor does not match the document')
    quote = anchor.get('quote')
    shown = anchor.get('shown')
    eq = anchor.get('eq')
    if (type(anchor.get('level')) is not int or not 0 <= anchor['level'] <= 4
            or not isinstance(quote, dict) or 'exact' not in quote or quote.keys() - {'exact', 'prefix', 'suffix'}
            or not all(isinstance(text, str) for text in quote.values())
            or (anchor.get('tokens') is not None and not positions(anchor['tokens'], token_count, pair=True))
            or (anchor.get('sents') is not None and not positions(anchor['sents'], sentence_count))
            or (shown is not None and (not isinstance(shown, dict) or shown.keys() != {'words', 'exact'}
                                       or not positions(shown['words'], brief_count, pair=True)
                                       or not isinstance(shown['exact'], str)))
            or (eq is not None and (not isinstance(eq, str) or not any(
                block['k'] == 'eq' and block.get('id') == eq for block in doc['blocks'])))):
        raise ValueError('Annotation anchor does not match the document')
    return anchor


def apply_changes(data, changes, doc):
    by_id = {note['id']: note for note in data['notes']}
    touched = set()
    when = notes.now()
    for change in changes:
        if not isinstance(change, dict):
            raise ValueError('Invalid annotation operation')
        op = change.get('op')
        if op == 'add' and change.keys() == {'op', 'note'}:
            note = change['note']
            if not isinstance(note, dict) or note.keys() - {'id', 'kind', 'text', 'anchor', 'shade', 'thread', 'ask', 'created', 'updated'}:
                raise ValueError('Invalid new annotation')
            nid = note.get('id')
            if not isinstance(nid, str) or not NOTE_ID.fullmatch(nid) or nid in by_id or nid in touched:
                raise ValueError(f'Invalid or duplicate new annotation ID: {nid}')
            if note.get('kind') not in ('note', 'highlight') or note.get('ask') is not None or note.get('thread') not in (None, []):
                raise ValueError('New annotations must be notes or highlights')
            new = {'id': nid, 'kind': note['kind'], 'anchor': note_anchor(note.get('anchor'), doc),
                   'text': note_text(note.get('text')), 'thread': [], 'created': when, 'updated': when}
            shade = note_shade(note.get('shade'))
            if shade is not None:
                new['shade'] = shade
            by_id[nid] = new
        elif ((op == 'update' and change.keys() == {'op', 'id', 'text', 'shade'})
              or (op == 'delete' and change.keys() == {'op', 'id'})):
            nid = change['id']
            if not isinstance(nid, str) or nid not in by_id or nid in touched:
                raise ValueError(f'Unknown or duplicate annotation ID: {nid}')
            if op == 'delete':
                del by_id[nid]
            else:
                old = by_id[nid]
                if old.get('kind') == 'ask':
                    raise ValueError('Conversation contents cannot be edited from a transfer')
                modified = {**old, 'text': note_text(change['text']), 'updated': when}
                shade = note_shade(change['shade'])
                if shade is None:
                    modified.pop('shade', None)
                else:
                    modified['shade'] = shade
                by_id[nid] = modified
        else:
            raise ValueError('Invalid annotation operation')
        touched.add(nid)
    return {**data, 'notes': list(by_id.values())}


def import_notes(bundle, pid, return_file):
    manifest = read_json(bundle / 'manifest.json')
    payload = read_json(return_file)
    shape(manifest, BUNDLE)
    shape(payload, EDITS)
    expected = [doc for doc in manifest['documents'] if doc['id'] == pid]
    if len(expected) != 1 or payload.get('document') != pid:
        raise ValueError('Choose the same document in the original desktop bundle and the returned edits file')
    revision = expected[0]['revision']
    if (payload.keys() != {'format', 'version', 'bundle', 'document', 'revision', 'changes'}
            or not isinstance(manifest.get('bundle'), str) or not re.fullmatch(r'[a-f0-9]{32}', manifest['bundle'])
            or payload['bundle'] != manifest['bundle'] or not isinstance(revision, str) or not HEX.fullmatch(revision)
            or payload['revision'] != revision or not isinstance(payload['changes'], list)):
        raise ValueError('Returned edits do not match the original desktop bundle revision')
    document = local_document(pid)
    if revision_of(document) != revision:
        raise ConflictError(f'{pid} changed since export. Keep the returned edits and export a fresh bundle.')
    changes = payload['changes']
    if changes:
        doc = store.assemble(pid) if any(isinstance(change, dict) and change.get('op') == 'add' for change in changes) else None
        data = document.notes if document.notes is not None else notes.read(pid)
        document.notes = apply_changes(data, changes, doc)
        store.repository().save(document)
    return len(changes)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    subcommands = parser.add_subparsers(dest='command', required=True)
    export = subcommands.add_parser('export', help='write a new folder with one or more desktop documents')
    export.add_argument('--output', required=True, type=Path)
    export.add_argument('documents', nargs='+', metavar='ID')
    pull = subcommands.add_parser('import-notes', help='apply returned notes for one explicitly selected document')
    pull.add_argument('bundle', type=Path, help='original bundle kept on the desktop')
    pull.add_argument('document', metavar='ID')
    pull.add_argument('edits', type=Path)
    args = parser.parse_args(argv)
    try:
        if args.command == 'export':
            export_bundle(args.output, args.documents)
            print(f'Exported {len(args.documents)} document(s) to {args.output}')
        else:
            count = import_notes(args.bundle, args.document, args.edits)
            print(f'Applied {count} annotation change(s) to {args.document}')
    except ConflictError as error:
        parser.exit(3, f'{parser.prog}: {error}\n')
    except (OSError, ValueError, KeyError, TypeError) as error:
        parser.exit(2, f'{parser.prog}: {error}\n')


if __name__ == '__main__':
    main()
