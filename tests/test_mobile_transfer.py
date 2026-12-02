"""Exercise the desktop transfer command against an isolated real library."""
import base64
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import unittest

from textfold import local, notes, store
from textfold.storage import LocalDirectoryBackend


class TransferCLI(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.data = self.root / 'library'
        self.bundle = self.root / 'for-phone'
        self.edits = self.root / 'return.json'
        context = store.use_backend(LocalDirectoryBackend(self.data))
        context.__enter__()
        self.addCleanup(context.__exit__, None, None, None)
        self.first = local.import_text('# Graphs\n\nA graph has nodes. Edges join them.\n\n| Set | Size |\n| --- | --- |\n| A | 3 |\n', 'graphs.md')
        self.second = local.import_text('# Paths\n\nA path visits each node once.\n', 'paths.md')
        self.third = local.import_text('# Trees\n\nA tree has no cycle.\n', 'trees.md')
        self.anchor = {'unit': None, 'section': None, 'on': 'paper', 'lang': 'en', 'level': 4,
                       'tokens': None, 'sents': None, 'quote': {'exact': ''}}
        notes.put(self.first, {'id': 'n-kept', 'kind': 'note', 'text': 'Desktop note', 'anchor': self.anchor})
        notes.put(self.first, {'id': 'n-delete', 'kind': 'note', 'text': 'Remove me', 'anchor': self.anchor})
        with store.edit(self.first) as doc:
            doc.source.originals['docx'] = b'original-office-file'
            doc.images['attachment.bin'] = b'original-attachment'
            doc.extensions['future/data.bin'] = b'opaque-extension'
            doc.processing.replies['model'] = b'private-prompt-cache'

    def cli(self, *args, code=0):
        result = subprocess.run([sys.executable, '-m', 'textfold.mobile_transfer', *map(str, args)],
                                env={**os.environ, 'TEXTFOLD_DATA': str(self.data), 'TEXTFOLD_NO_MODELS': '1'},
                                capture_output=True, text=True, timeout=30)
        self.assertEqual(result.returncode, code, result.stdout + result.stderr)
        return result

    def snapshot(self):
        return {path.relative_to(self.data): path.read_bytes() for path in self.data.rglob('*') if path.is_file()}

    def export(self):
        self.cli('export', '--output', self.bundle, self.first, self.second)
        return json.loads((self.bundle / 'manifest.json').read_text())

    def write_edits(self, package, pid, changes):
        document = next(item for item in package['documents'] if item['id'] == pid)
        self.edits.write_text(json.dumps({'format': 'textfold/mobile-edits', 'version': 1,
                                          'bundle': package['bundle'], 'document': pid,
                                          'revision': document['revision'], 'changes': changes}))

    def test_export_and_annotate_two_documents(self):
        before = self.snapshot()
        package = self.export()
        self.assertEqual(self.snapshot(), before)
        self.assertEqual([doc['id'] for doc in package['documents']], [self.first, self.second])
        for doc in package['documents']:
            folder = self.bundle / 'documents' / doc['id']
            for file in doc['files']:
                data = (folder / file['path']).read_bytes()
                self.assertEqual((file['sha256'], file['size']), (hashlib.sha256(data).hexdigest(), len(data)))
        folder = self.bundle / 'documents' / self.first
        self.assertIn('A graph has nodes', (folder / 'files/source.md').read_text())
        self.assertEqual((folder / 'files/original.docx').read_bytes(), b'original-office-file')
        self.assertEqual((folder / 'files/img/attachment.bin').read_bytes(), b'original-attachment')
        self.assertEqual((folder / 'files/future/data.bin').read_bytes(), b'opaque-extension')
        self.assertFalse((folder / 'files/llm-cache').exists())
        rich = json.loads((folder / 'document.json').read_text())
        self.assertTrue(rich['units'])
        self.assertTrue(any('<table' in block.get('html', '') for block in rich['blocks']))
        reader = (folder / 'reader.html').read_text()
        self.assertIn('Desktop note', reader)
        self.assertIn('window.textfoldTransferEdits', reader)
        self.assertIn('Export desktop edits', reader)
        script = next(script for script in re.findall(r'<script>(.*?)</script>', reader, re.S)
                      if 'window.textfoldTransferEdits' in script)
        digest = base64.b64encode(hashlib.sha256(script.encode('utf-8')).digest()).decode()
        self.assertIn(f"'sha256-{digest}'", reader)
        self.assertEqual(json.loads((folder / 'notes.json').read_text())['notes'], notes.read(self.first)['notes'])

        self.write_edits(package, self.first, [
            {'op': 'update', 'id': 'n-kept', 'text': 'Edited on phone', 'shade': 3},
            {'op': 'delete', 'id': 'n-delete'},
            {'op': 'add', 'note': {'id': 'n-new', 'kind': 'note', 'text': 'New on phone', 'anchor': self.anchor}},
        ])
        self.cli('import-notes', self.bundle, self.first, self.edits)
        first = notes.read(self.first)['notes']
        self.assertEqual([(n['id'], n['text']) for n in first], [('n-kept', 'Edited on phone'), ('n-new', 'New on phone')])
        self.assertEqual(first[0]['anchor'], self.anchor)
        self.assertEqual(first[0]['shade'], 3)
        self.assertEqual(notes.read(self.second)['notes'], [])

        self.write_edits(package, self.second, [
            {'op': 'add', 'note': {'id': 'n-paths', 'kind': 'note', 'text': 'Paths on phone', 'anchor': self.anchor}},
        ])
        self.cli('import-notes', self.bundle, self.second, self.edits)
        self.assertEqual(notes.read(self.second)['notes'][0]['id'], 'n-paths')
        after = self.snapshot()
        changed = {key.as_posix() for key in before.keys() | after.keys() if before.get(key) != after.get(key)}
        self.assertEqual(changed, {f'papers/{pid}/notes.json' for pid in [self.first, self.second]})

    def test_stale_edits_cannot_overwrite_desktop_notes_or_changed_source(self):
        package = self.export()
        self.write_edits(package, self.first, [{'op': 'update', 'id': 'n-kept', 'text': 'Phone', 'shade': None}])
        notes.put(self.first, {'id': 'n-kept', 'kind': 'note', 'text': 'Newer desktop note', 'anchor': self.anchor})
        before = self.snapshot()
        self.assertIn('changed since export', self.cli('import-notes', self.bundle, self.first, self.edits, code=3).stderr)
        self.assertEqual(self.snapshot(), before)
        self.write_edits(package, self.second, [{'op': 'add', 'note': {'id': 'n-phone', 'kind': 'note',
                                                                        'text': 'Phone', 'anchor': self.anchor}}])
        with store.edit(self.second) as doc:
            doc.source.html = doc.source.html.replace('visits', 'contains')
        before = self.snapshot()
        self.cli('import-notes', self.bundle, self.second, self.edits, code=3)
        self.assertEqual(self.snapshot(), before)

    def test_wrong_target_invalid_changes_and_traversal_leave_library_untouched(self):
        package = self.export()
        self.write_edits(package, self.first, [{'op': 'delete', 'id': 'n-kept'}])
        before = self.snapshot()
        self.cli('import-notes', self.bundle, self.second, self.edits, code=2)
        self.cli('import-notes', self.bundle, self.third, self.edits, code=2)
        self.cli('import-notes', self.bundle, '../library', self.edits, code=2)
        self.write_edits(package, self.first, [
            {'op': 'delete', 'id': 'n-kept'},
            {'op': 'update', 'id': 'n-delete', 'text': 'Alter source', 'shade': None, 'path': '../source.md'},
        ])
        self.cli('import-notes', self.bundle, self.first, self.edits, code=2)
        self.assertEqual(self.snapshot(), before)

    def test_export_failure_does_not_publish_a_partial_bundle(self):
        self.cli('export', '--output', self.bundle, self.first, 'md-missing', code=2)
        self.assertFalse(self.bundle.exists())

    @unittest.skipUnless(shutil.which('node'), 'Node is needed to execute the static reader hook')
    def test_reader_emits_a_return_file_the_cli_accepts(self):
        self.export()
        page = (self.bundle / 'documents' / self.first / 'reader.html').read_text()
        payload = re.search(r'<script type="application/json" id="paper-data">(.*?)</script>', page, re.S)[1]
        hook = page[page.index('  let transferNotesReady'):page.index('  function notesJson(kinds)')]
        program = f'''const D = {payload};
const window = {{}}, nmenu = {{ addEventListener() {{}} }}, NOTES_KEY = 'fixture';
const store = {{ get: () => "not JSON" }};
let notes = [], popDraft = false, popNote = null, saveTimer;
const npop = {{querySelector: () => ({{value: 'Unfinished draft'}})}};
function closeNote() {{ popNote = null; }}
function saveNote(note) {{ notes = [...notes, note]; }}
{hook}
try {{ window.textfoldTransferEdits(); throw new Error('Export worked before loading notes'); }}
catch (e) {{ if (!e.message.includes('Wait for')) throw e; }}
notes = transferStoredNotes();
transferNotesReady = true;
if (JSON.parse(window.textfoldTransferEdits()).changes.length) throw new Error('Invalid cache deleted notes');
const [uid, unit] = Object.entries(D.units)[0];
const anchor = {{unit: uid, section: unit.chunk, lang: D.meta.lang, level: 4,
                 tokens: [0, 0], sents: [0], quote: {{exact: unit.toks[0].t}}}};
notes = [{{...notes[0], text: 'Made by reader'}}, notes[1],
         {{id: 'n-reader', kind: 'highlight', text: '', anchor, ask: null}}];
popDraft = true;
popNote = {{id: 'n-draft', kind: 'note', text: '', anchor: D.notes[0].anchor}};
process.stdout.write(window.textfoldTransferEdits());'''
        result = subprocess.run(['node'], input=program, capture_output=True, text=True, check=True, timeout=15)
        self.edits.write_text(result.stdout)
        self.cli('import-notes', self.bundle, self.first, self.edits)
        desktop = notes.read(self.first)['notes']
        self.assertEqual(desktop[0]['text'], 'Made by reader')
        self.assertEqual((desktop[-2]['id'], desktop[-2]['anchor']['tokens']), ('n-reader', [0, 0]))
        self.assertEqual((desktop[-1]['id'], desktop[-1]['text']), ('n-draft', 'Unfinished draft'))
