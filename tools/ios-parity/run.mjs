import assert from 'node:assert/strict';
import { execFileSync, spawn, spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import {
  closeSync, copyFileSync, cpSync, existsSync, mkdirSync, mkdtempSync, openSync,
  readFileSync, realpathSync, rmSync, writeFileSync,
} from 'node:fs';
import { homedir, release } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { setTimeout as delay } from 'node:timers/promises';
import { fileURLToPath, pathToFileURL } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const root = resolve(here, '../..');
const app = '/Applications/TextFold.app';
const contents = join(app, 'Contents');
const payload = join(contents, 'Resources/payload');
const executable = join(contents, 'MacOS/TextFold');
const python = join(payload, 'python/bin/python3');
const handlerScript = 'ObjC.import("AppKit"); ObjC.unwrap($.NSWorkspace.sharedWorkspace.URLForApplicationToOpenURL($.NSURL.URLWithString("textfold://sample")).path)';
const schemeHandler = () => execFileSync('/usr/bin/osascript', ['-l', 'JavaScript', '-e', handlerScript], { encoding: 'utf8' }).trim();
const hash = (data) => createHash('sha256').update(data).digest('hex');

const ids = ['reader', 'engine'].flatMap((name) => [...readFileSync(join(root, 'docs/ios', name + '-matrix.md'), 'utf8')
  .matchAll(/^\| ([RE]\d\d) \|/gm)].map((match) => match[1]));
assert.deepEqual(ids, [['R', 60], ['E', 15]].flatMap(([prefix, count]) =>
  Array.from({ length: count }, (_, i) => prefix + String(i + 1).padStart(2, '0'))));

if (process.platform !== 'darwin' || !process.argv[2] || typeof WebSocket === 'undefined') {
  process.exitCode = 2;
  throw new Error('Run on macOS with TextFold installed and Node 22+ as: node tools/ios-parity/run.mjs NEW_OUTPUT_DIR');
}
assert.equal(schemeHandler(), app, 'The installed app must already handle textfold:// before this run.');
const output = resolve(process.argv[2]);
mkdirSync(output);
const scratch = realpathSync(mkdtempSync('/tmp/textfold-parity-'));
const fixtures = join(scratch, 'fixtures');
const home = join(scratch, 'home');
const data = join(scratch, 'library');
const cliData = join(scratch, 'cli-library');
const temp = join(scratch, 'tmp');
for (const path of [fixtures, home, data, cliData, temp]) mkdirSync(path);
const realHome = realpathSync(homedir());
const darwinTemp = realpathSync(execFileSync('/usr/bin/getconf', ['DARWIN_USER_TEMP_DIR'], { encoding: 'utf8' }).trim());
const sandbox = '/usr/bin/sandbox-exec';
const profile = ['-D', 'REAL_HOME=' + realHome, '-D', 'SCRATCH=' + scratch, '-D', 'DARWIN_TEMP=' + darwinTemp,
  '-f', join(here, 'isolate.sb')];
const env = {
  HOME: home, CFFIXED_USER_HOME: home, TMPDIR: temp + '/', PATH: '/usr/bin:/bin', LANG: 'en_US.UTF-8',
  TEXTFOLD_DATA: data, TEXTFOLD_NO_MODELS: '1', TEXTFOLD_UPDATES: 'http://127.0.0.1:1',
  PYTHONPATH: join(payload, 'app'), PYTHONDONTWRITEBYTECODE: '1', PYTHONUTF8: '1',
};
const results = Object.fromEntries(ids.map((id) => [id, []]));
const errors = [];
const rendererErrors = [];
const metadata = {
  checkout: execFileSync('git', ['rev-parse', 'HEAD'], { cwd: root, encoding: 'utf8' }).trim(),
  os: execFileSync('/usr/bin/sw_vers', ['-productVersion'], { encoding: 'utf8' }).trim(),
  kernel: release(), architecture: process.arch, node: process.version,
  installedAsarSha256: hash(readFileSync(join(contents, 'Resources/app.asar'))),
};
let child;
let socket;
let send;

function stopGroup(signal) {
  if (!child?.pid) return;
  try {
    process.kill(-child.pid, signal);
  } catch (error) {
    if (error.code !== 'ESRCH') throw error;
  }
}
for (const [signal, status] of [['SIGINT', 130], ['SIGTERM', 143]]) {
  process.once(signal, () => {
    stopGroup('SIGKILL');
    rmSync(scratch, { recursive: true, force: true });
    process.exit(status);
  });
}

function jsonFile(name, value) {
  writeFileSync(join(output, name), JSON.stringify(value, null, 2) + '\n');
}

async function check(keys, layer, description, probe) {
  try {
    const observed = await probe();
    for (const id of keys) results[id].push({ layer, outcome: 'observed', description, ...(observed === undefined ? {} : { observed }) });
    console.log('PASS', keys.join('/'), layer, description);
  } catch (error) {
    for (const id of keys) results[id].push({ layer, outcome: 'failed', description, error: error.message });
    errors.push(error);
    console.error('FAIL', keys.join('/'), layer, description, error.message);
  }
}

async function until(probe, label, timeout = 8000) {
  const end = Date.now() + timeout;
  do {
    const result = await probe();
    if (result) return result;
    await delay(80);
  } while (Date.now() < end);
  throw new Error('Timed out waiting for ' + label);
}

async function connect(url) {
  assert.match(url, /^ws:\/\/127\.0\.0\.1:\d+\/devtools\/page\//);
  socket = new WebSocket(url);
  let next = 0;
  const pending = new Map();
  socket.addEventListener('message', ({ data: message }) => {
    const { id, result, error, method, params } = JSON.parse(message);
    if (method === 'Runtime.exceptionThrown') {
      const detail = params.exceptionDetails;
      rendererErrors.push(detail.exception?.description ?? detail.text);
    }
    pending.get(id)?.(error, result);
  });
  socket.addEventListener('close', () => {
    for (const settle of pending.values()) settle({ message: 'DevTools connection closed' });
  });
  await new Promise((resolve, reject) => {
    socket.addEventListener('open', resolve, { once: true });
    socket.addEventListener('error', reject, { once: true });
  });
  return (method, params = {}) => new Promise((resolve, reject) => {
    const id = ++next;
    const timer = setTimeout(() => {
      pending.delete(id);
      reject(new Error('DevTools timed out: ' + method));
    }, 18000);
    pending.set(id, (error, result) => {
      clearTimeout(timer);
      pending.delete(id);
      if (error) reject(new Error(method + ': ' + error.message));
      else resolve(result);
    });
    socket.send(JSON.stringify({ id, method, params }));
  });
}

async function evaluate(expression) {
  const { result, exceptionDetails } = await send('Runtime.evaluate', { expression, returnByValue: true, awaitPromise: true });
  if (exceptionDetails) throw new Error(exceptionDetails.exception?.description ?? exceptionDetails.text);
  return result.value;
}

const ready = (expression, label, timeout) => until(() => evaluate(expression), label, timeout);
const click = (selector) => evaluate(`document.querySelector(${JSON.stringify(selector)}).click()`);
const text = (selector) => evaluate(`document.querySelector(${JSON.stringify(selector)})?.innerText`);
const key = async (key, modifiers = 0) => {
  for (const type of ['keyDown', 'keyUp']) await send('Input.dispatchKeyEvent', { type, key, modifiers });
};
async function screenshot(name) {
  const { data: pixels } = await send('Page.captureScreenshot', { format: 'webp', quality: 85 });
  writeFileSync(join(output, name + '.webp'), Buffer.from(pixels, 'base64'));
}
async function navigate(url, expression) {
  await send('Page.navigate', { url });
  try {
    await ready(`location.href === ${JSON.stringify(url)} && (${expression})`, url);
  } catch (error) {
    const state = await evaluate('({ url: location.href, title: document.title, text: document.body.innerText.slice(0, 350), reader: !!window.__reader })');
    throw new Error(error.message + ': ' + JSON.stringify(state));
  }
}

function bundled(args, options = {}) {
  const result = spawnSync(sandbox, [...profile, python, '-s', ...args], {
    cwd: fixtures, env, encoding: 'utf8', timeout: 40000, ...options,
  });
  if (result.error) throw result.error;
  return result;
}

function cli(name) {
  const result = bundled(['-m', 'textfold', 'get', name, '--no-generate', '--json'], { env: { ...env, TEXTFOLD_DATA: cliData } });
  writeFileSync(join(output, 'cli-' + name + '.stderr'), result.stderr);
  return result;
}

async function run() {
  for (const name of ['prepare.py', 'paper.md']) copyFileSync(join(here, name), join(fixtures, name));
  const prepared = bundled(['prepare.py']);
  assert.equal(prepared.status, 0, prepared.stderr);
  const fixture = JSON.parse(prepared.stdout.trim().split('\n').at(-1));
  jsonFile('fixture.json', fixture);
  const { paper, first, second, translationGaps } = fixture;
  const unit = `[data-u="${first}"]`;
  const secondUnit = `[data-u="${second}"]`;
  for (const name of ['paper.md', 'original.pdf', 'convert.pdf', 'readings.xlsx', 'calibration.docx', 'gate.png']) {
    mkdirSync(join(output, 'inputs'), { recursive: true });
    copyFileSync(join(fixtures, name), join(output, 'inputs', name));
  }
  cpSync(join(data, 'papers', paper), join(output, 'prepared', 'papers', paper), { recursive: true });

  await check(['E01', 'E15', 'R01'], 'bundled CLI', 'Rich Markdown imports with locally derived levels', () => {
    const result = cli('paper.md');
    assert.equal(result.status, 0, result.stderr);
    const doc = JSON.parse(result.stdout);
    jsonFile('cli-paper.json', doc);
    assert.deepEqual(doc.levels, ['topic', 'takeaway', 'key', 'brief', 'full']);
    assert.equal(doc.provenance.ai_generated, false);
    assert.equal(doc.provenance.local, true);
    const units = doc.sections.flatMap((section) => section.units);
    assert(units.some((u) => u.full.includes('Café and 東京')));
    assert(units.some((u) => u.full.includes('$x^2 + 1$')));
    return { id: doc.id, levels: doc.levels, provenance: doc.provenance };
  });
  await check(['E05'], 'bundled CLI', 'Text PDF conversion retains the original bytes', () => {
    const result = cli('convert.pdf');
    assert.equal(result.status, 0, result.stderr);
    const doc = JSON.parse(result.stdout);
    jsonFile('cli-pdf.json', doc);
    const full = doc.sections.flatMap((section) => section.units.map((u) => u.full)).join(' ');
    assert.match(full, /water clarity/);
    assert.match(full, /across four tributaries/);
    const original = hash(readFileSync(join(cliData, 'papers', doc.id, 'source.pdf')));
    assert.equal(original, fixture.files['convert.pdf']);
    return { id: doc.id, originalSha256: original, extractedText: full,
      contiguousLeftColumn: full.includes('water clarity across four tributaries'),
      keptFootnote: full.includes('Only duplicate field readings'),
      keptRotatedPageText: full.includes('The second page is rotated') };
  });
  await check(['E06', 'R52'], 'bundled CLI', 'PNG without the optional engine reports the conversion dependency', () => {
    const result = cli('gate.png');
    assert.equal(result.status, 2);
    assert.match(result.stderr, /This picture needs the PDF engine/);
    return result.stderr.trim();
  });
  await check(['E07'], 'bundled CLI', 'Table-only XLSX survives in stored HTML and original, public JSON omits cells', () => {
    const result = cli('readings.xlsx');
    assert.equal(result.status, 0, result.stderr);
    const doc = JSON.parse(result.stdout);
    jsonFile('cli-xlsx.json', doc);
    const dir = join(cliData, 'papers', doc.id);
    assert.equal(hash(readFileSync(join(dir, 'original.xlsx'))), fixture.files['readings.xlsx']);
    assert.match(readFileSync(join(dir, 'source.html'), 'utf8'), /<td[^>]*>Offline<\/td>\s*<td[^>]*>24<\/td>/);
    const units = doc.sections.flatMap((section) => section.units);
    assert.equal(units.length, 0);
    return { id: doc.id, cells: ['Offline', '24'], publicUnits: units.length };
  });

  await check(['E07'], 'bundled CLI', 'DOCX import keeps its OMML square term and original bytes', () => {
    const result = cli('calibration.docx');
    assert.equal(result.status, 0, result.stderr);
    const doc = JSON.parse(result.stdout);
    const unit = doc.sections.flatMap((section) => section.units).find((u) => u.full.includes('calibration formula'));
    assert.match(unit.full, /\$x\^\{?2\}?\$/);
    assert.equal(hash(readFileSync(join(cliData, 'papers', doc.id, 'original.docx'))), fixture.files['calibration.docx']);
    jsonFile('cli-docx.json', doc);
    return { id: doc.id, full: unit.full };
  });

  const log = openSync(join(output, 'electron.log'), 'w');
  try {
    child = spawn(sandbox, [...profile, executable, '--no-sandbox', '--use-mock-keychain', '--remote-debugging-port=0'],
      { env, cwd: scratch, detached: true, stdio: ['ignore', log, log] });
  } finally {
    closeSync(log);
  }
  const active = join(data, 'DevToolsActivePort');
  const target = await until(async () => {
    if (child.exitCode !== null || child.signalCode) throw new Error('Electron exited during startup');
    if (!existsSync(active)) return;
    const port = parseInt(readFileSync(active, 'utf8'), 10);
    try {
      return (await (await fetch(`http://127.0.0.1:${port}/json/list`, { signal: AbortSignal.timeout(1000) })).json())
        .find((t) => t.type === 'page' && /^http:\/\/127\.0\.0\.1:\d+\//.test(t.url));
    } catch {
      // Chromium may publish the port before the debugger starts serving.
    }
  }, 'installed Electron landing page', 30000);
  send = await connect(target.webSocketDebuggerUrl);
  await send('Runtime.enable');
  await send('Network.enable');
  const base = new URL(target.url).origin;
  const reader = `${base}/p/${paper}`;
  const request = (path, body) => fetch(base + path, { signal: AbortSignal.timeout(16000), ...(body === undefined ? {} : {
    method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body),
  }) });
  const api = async (path, body) => {
    const response = await request(path, body);
    const value = await response.json();
    assert(response.ok, `${path}: ${JSON.stringify(value)}`);
    return value;
  };
  await check(['R55', 'R57'], 'Electron renderer + preload', 'Installed BrowserWindow boots its bundled sidecar and reports its version', async () => {
    const version = await evaluate('window.desktop.version()');
    assert.equal(version, readFileSync(join(data, 'version'), 'utf8'));
    assert((await api('/api/papers')).some((item) => item.id === paper));
    metadata.installedVersion = version;
    metadata.viewport = await evaluate('({width: innerWidth, height: innerHeight, scale: devicePixelRatio})');
    return { version, viewport: metadata.viewport };
  });
  await check(['R53'], 'bundled sidecar', 'Storage route reports the scratch library', async () => {
    const value = await api('/api/storage');
    assert(JSON.stringify(value).includes(data));
    return JSON.parse(JSON.stringify(value).replaceAll(scratch, '<scratch>'));
  });
  await evaluate('localStorage.setItem("textfold.tutorialDone", "1")');
  await navigate(reader, 'window.__reader && !!document.querySelector("#doc .u")');

  await check(['R01', 'R03', 'E08'], 'Electron renderer', 'Level buttons and keyboard switch between five distinct views', async () => {
    const snapshots = [];
    for (const level of [4, 3, 2, 1, 0, 4]) {
      await click(`#zoombar button[data-l="${level}"]`);
      await ready(`window.__reader.level === ${level} && Math.abs(window.__reader.pos - ${level}) < 0.001`, 'level ' + level);
      snapshots.push({ level, text: await text('#doc') });
    }
    jsonFile('electron-levels.json', snapshots);
    const compact = snapshots.map(({ text }) => text.replace(/\s+/g, ' '));
    assert.equal(new Set(compact.slice(0, 5)).size, 5);
    assert.match(compact[0], /ultraviolet sentinel/i);
    assert.doesNotMatch(compact[1], /ultraviolet sentinel/i);
    assert.match(compact[2], /Clarity surveyed/);
    assert.equal(compact[0].replaceAll(' ', ''), compact.at(-1).replaceAll(' ', ''));
    await key('3');
    await ready('window.__reader.level === 2', 'Key keyboard shortcut');
    await key('1');
    await ready('window.__reader.level === 4', 'Full keyboard shortcut');
    return { levels: snapshots.map((s) => s.level), distinct: 5, keyboard: ['3', '1'] };
  });
  await check(['R05'], 'Electron renderer', 'Topic toggles between cards and a populated mind map', async () => {
    await click('#zoombar button[data-l="0"]');
    await ready('window.__reader.level === 0 && window.__reader.pos === 0', 'Topic level');
    await click('.tview [data-view=map]');
    await ready('document.querySelector(".mmap:not([hidden])")?.innerText.includes("Survey method")', 'mind map');
    await click('.tview [data-view=cards]');
    await ready('document.querySelector(".mmap").hidden', 'cards view');
    await click('#zoombar button[data-l="4"]');
    await ready('window.__reader.level === 4 && window.__reader.pos === 4', 'Full level');
  });
  await check(['R01', 'E08'], 'bundled sidecar', 'Prepared layers expose stored provenance, exact author evidence and a relation', async () => {
    const doc = await api('/api/doc/' + paper);
    const u = doc.sections.flatMap((c) => c.units).find((u) => u.id === first);
    assert.deepEqual(u.brief, [u.sentences[0]]);
    assert.deepEqual(u.evidence, [0]);
    assert.match(u.full, /ultraviolet sentinel/);
    assert.equal(doc.provenance.model, 'fixture/manual');
    assert(doc.links.some((edge) => edge.from === first && edge.to === second && edge.rel === 'supports'));
    jsonFile('prepared-doc.json', doc);
    return { brief: u.brief, evidence: u.evidence, model: doc.provenance.model };
  });
  await check(['R06', 'R07'], 'Electron renderer', 'Math, wide table, Mermaid and packaged figure render in Full', async () => {
    await navigate(reader + '?lang=en&parity=rich', 'window.__reader && document.querySelector("#doc .u")');
    await click('#zoombar button[data-l="4"]');
    await ready('window.__reader.level === 4 && window.__reader.pos === 4', 'Full rich reader');
    await evaluate('scrollTo(0, 0)');
    const collect = `(() => {
      const table = [...document.querySelectorAll('#doc table')].find(t => t.textContent.includes('downstream-sentinel'));
      const frame = table?.closest('.fbody, .raw') || table?.parentElement;
      const svg = [...document.querySelectorAll('#doc svg')].find(s => s.textContent.includes('Estuary'));
      const image = [...document.querySelectorAll('#doc img')].find(i => i.naturalWidth === 96);
      const math = document.querySelectorAll('#doc .katex').length;
      const pan = frame && (() => {
        frame.scrollLeft = 120;
        const moved = frame.scrollLeft;
        frame.scrollLeft = 0;
        return moved;
      })();
      return { columns: table?.rows[0].cells.length, scrollWidth: frame?.scrollWidth, clientWidth: frame?.clientWidth,
        frame: frame?.className, pan, math, diagram: svg?.textContent.includes('Headwater'),
        image: image && [image.naturalWidth, image.naturalHeight], markers: [...document.querySelectorAll('#doc .numbered .mk')].map(e => e.textContent),
        equation: document.querySelector('#doc .eq')?.textContent };
    })()`;
    try {
      await ready(`(r => r.columns && r.diagram && r.image && r.math)(${collect})`, 'rendered KaTeX, table, Mermaid and PNG', 10000);
    } catch (error) {
      throw new Error(error.message + ': ' + JSON.stringify(await evaluate(collect)));
    }
    const render = await evaluate(collect);
    jsonFile('rich-metrics.json', render);
    assert(render.math >= 2);
    assert.equal(render.columns, 13);
    assert(render.scrollWidth > render.clientWidth);
    assert(render.diagram);
    assert.match(render.equation, /\(1\)/);
    assert.deepEqual(render.markers, ['1.', '1.', '2.']);
    assert.deepEqual(render.image, [96, 36]);
    await screenshot('electron-full');
    return render;
  });
  await check(['R07'], 'Electron renderer', 'Wide table scroll advances independently of semantic level', async () => {
    const render = JSON.parse(readFileSync(join(output, 'rich-metrics.json'), 'utf8'));
    assert(render.pan > 0, JSON.stringify(render));
    assert.equal(await evaluate('window.__reader.level'), 4);
    return { scrolled: render.pan, frame: render.frame };
  });
  await check(['R08'], 'Electron renderer', 'PNG opens in the figure lightbox and closes with Escape', async () => {
    await evaluate('[...document.querySelectorAll("#doc figure img")].find(i => i.naturalWidth === 96).click()');
    await ready('document.querySelector(".lightbox:not([hidden]) img")?.naturalWidth === 96', 'lightbox PNG');
    await key('Escape');
    await ready('document.querySelector(".lightbox").hidden', 'lightbox close');
  });
  await check(['R04', 'R10'], 'Electron renderer', 'Open and refold one unit while its neighbor and global level stay Key', async () => {
    await click('#zoombar button[data-l="2"]');
    await ready('window.__reader.level === 2 && window.__reader.pos === 2', 'Key level');
    const neighbor = await text(secondUnit);
    assert.doesNotMatch(await text(unit), /ultraviolet sentinel/);
    assert(await evaluate(`!!document.querySelector(${JSON.stringify(unit + ' .lk.rel-supports[data-to="' + second + '"]')})`));
    await click(unit + ' .tx');
    await ready(`document.querySelector(${JSON.stringify(unit)})?.innerText.includes("ultraviolet sentinel")`, 'one open unit');
    assert.equal(await evaluate('window.__reader.level'), 2);
    assert.equal(await text(secondUnit), neighbor);
    await ready('!document.documentElement.classList.contains("morphing")', 'unit expansion motion');
    await click(unit + ' .tx');
    await ready(`!document.querySelector(${JSON.stringify(unit)})?.innerText.includes("ultraviolet sentinel")`, 'one refolded unit');
    await ready('!document.documentElement.classList.contains("morphing")', 'unit refold motion');
  });
  await check(['R11'], 'Electron renderer', 'Find opens an omitted Full-text phrase while global level stays Key', async () => {
    await click('#zoombar button[data-l="2"]');
    await ready('window.__reader.level === 2 && window.__reader.pos === 2', 'Key level');
    await key('f', 4);
    await ready('document.activeElement.matches(".findbar input")', 'reader find field');
    await send('Input.insertText', { text: 'ultraviolet sentinel' });
    await ready('document.querySelector(".findbar .fd-n")?.innerText.includes("1")', 'one search match');
    await ready(`document.querySelector(${JSON.stringify(unit)})?.innerText.includes("ultraviolet sentinel")`, 'matched text opened');
    assert.equal(await evaluate('window.__reader.level'), 2);
    await key('Escape');
    await click('#zoombar button[data-l="4"]');
    await ready('window.__reader.level === 4 && window.__reader.pos === 4', 'Full level');
    return { hits: 1, globalLevel: 'Key' };
  });
  await check(['R13', 'R14', 'E08', 'E09'], 'Electron renderer', 'Stored German renders, missing paragraphs fall back and gap action is visible', async () => {
    await click('#langbtn');
    const language = await evaluate(`[...document.querySelectorAll('#langmenu .lm-item:not(.gen)')].find(b => b.innerText.includes('Deutsch')).innerText`);
    await evaluate(`[...document.querySelectorAll('#langmenu .lm-item:not(.gen)')].find(b => b.innerText.includes('Deutsch')).click()`);
    await ready('window.__reader.lang === "de"', 'German selection');
    assert.match(await text(unit), /Flussstudie/);
    assert.match(await text(secondUnit), /Café/);
    await click('#langbtn');
    const action = await text('#langmenu .lm-fill');
    assert(action);
    assert.equal(await evaluate('window.__reader.gaps.de'), translationGaps);
    await screenshot('electron-translation');
    await evaluate(`[...document.querySelectorAll('#langmenu .lm-item:not(.gen)')].find(b => b.innerText.includes('English')).click()`);
    return { language, missing: translationGaps, action };
  });
  await check(['R15', 'R16'], 'Electron renderer + sidecar', 'Cached original bytes match, PDF.js draws the page and finds a text match', async () => {
    const response = await request('/api/pdf/' + paper);
    assert(response.ok);
    assert.equal(hash(Buffer.from(await response.arrayBuffer())), fixture.files['original.pdf']);
    await click('.cmpbtn');
    const compared = await ready('window.__reader.compared', 'PDF word index', 20000);
    const canvases = await evaluate('[...document.querySelectorAll(".pdfpane canvas")].map(c => [c.width, c.height])');
    assert(canvases.some(([width, height]) => width > 0 && height > 0));
    assert(compared.words > 20);
    assert(compared.found > 0 && compared.found < compared.units);
    await screenshot('electron-original');
    await click('.pp-x');
    return { ...compared, canvases, originalSha256: fixture.files['original.pdf'] };
  });
  await check(['R22', 'R23', 'R24', 'R25', 'R26', 'R27', 'E11'], 'Electron renderer + sidecar', 'Notes menu reads seeded marks, legacy thread and lost anchor', async () => {
    const marks = await api('/api/notes/' + paper);
    assert.equal(marks.format, 'textfold/notes');
    assert.equal(marks.notes.length, 6);
    assert(marks.notes.find((n) => n.id === 'n-survey').fixture_extra.keep);
    assert(marks.notes.find((n) => n.id === 'n-lost').anchor.lost);
    assert.equal(marks.notes.find((n) => n.id === 'n-ask').thread.length, 2);
    await navigate(reader + '?lang=en', 'window.__reader && document.querySelector("#doc .u")');
    await click('#zoombar button[data-l="4"]');
    await ready('window.__reader.level === 4 && window.__reader.pos === 4 && !document.documentElement.classList.contains("morphing")', 'Full reader without animation');
    await ready('document.querySelector(".notesbtn")?.innerText.includes("5") || document.querySelector(".ncard[data-note=n-ask]")', 'loaded marks');
    await click('.notesbtn');
    const menu = await ready('document.querySelector(".nl-item[data-note=n-legacy]")?.innerText', 'legacy note menu item');
    assert.match(menu, /What was sampled\?|The river/);
    assert.match(await text('.nl-item[data-note="n-whole"]'), /Whole-paper field note/);
    await screenshot('electron-notes');
    await click('.notesbtn');
    await click('.ncard[data-note="n-ask"]');
    const twoTurns = await ready('document.querySelectorAll(".npop:not([hidden]) .np-turn").length === 2', 'two saved Ask turns');
    assert(twoTurns);
    assert.equal(await evaluate('document.querySelector(".npop:not([hidden]) .np-cite.in")?.dataset.to'), first);
    assert(await evaluate('!!document.querySelector(".npop:not([hidden]) .np-inf") && !!document.querySelector(".npop:not([hidden]) .np-cite.bad")'));
    await evaluate('document.querySelector(".npop").dispatchEvent(new KeyboardEvent("keydown", { key: "Escape", bubbles: true }))');
    jsonFile('prepared-notes.json', marks);
    return { ids: marks.notes.map((note) => note.id), legacyMenuText: menu };
  });
  await check(['R18'], 'Electron renderer', 'Focus mode enters by keyboard and exits with Escape', async () => {
    await evaluate('document.activeElement.blur()');
    await key('f');
    await ready('document.documentElement.classList.contains("focus")', 'focus mode');
    await key('Escape');
    await ready('!document.documentElement.classList.contains("focus")', 'focus mode exit');
  });
  await check(['R20'], 'bundled sidecar', 'Correct an existing translation and retain the other sentences', async () => {
    const path = '/api/translation/' + paper + '?lang=de';
    const original = await api(path);
    assert.match(original.text, /Die Flussstudie hat vier Nebenflüsse untersucht/);
    const edit = original.text.replace('Die Flussstudie hat vier Nebenflüsse untersucht.', 'Vier Nebenflüsse wurden geprüft.');
    const result = await api('/api/translation', { id: paper, lang: 'de', text: edit });
    assert.equal(result.changed, 1);
    assert.equal((await api(path)).text, edit);
    return { changed: result.changed };
  });
  await check(['R28', 'E11'], 'Electron renderer', 'Cross-library notebook loads the fixture note', async () => {
    await navigate(base + '/notes', 'document.querySelector("#nb-list .nb-ttitle")');
    await click('#nb-list .nb-ttitle');
    await ready('document.querySelector("#nb-list")?.innerText.includes("Calibration checked")', 'expanded notebook group');
    const list = await text('#nb-list');
    assert.match(list, /River survey field notes/);
    return { fixtureNote: 'Calibration checked in the field.' };
  });
  await check(['R30', 'R37', 'E13'], 'bundled sidecar', 'Raw Obsidian Markdown and local reading record retain the selected note', async () => {
    const items = [{ paper, note: 'n-survey' }];
    const raw = await api('/api/record/raw', { items, ui: 'en' });
    assert.match(raw.text, /Calibration checked in the field/);
    assert(raw.text.includes('textfold://open?paper=' + paper + '&n=n-survey&lang=en'));
    writeFileSync(join(output, 'obsidian.md'), raw.text);
    const job = await api('/api/record', { items, ui: 'en', kind: 'digest' });
    const complete = await until(async () => {
      const item = (await api('/api/jobs')).find((item) => item.id === job.id);
      return item && ['done', 'error'].includes(item.status) && item;
    }, 'local record job');
    assert.equal(complete.status, 'done', complete.error);
    const doc = await api('/api/doc/' + complete.pid);
    assert(doc.sections.flatMap((section) => section.units).some((u) => u.full.includes('Calibration checked')));
    return { paper: complete.pid, note: 'n-survey' };
  });
  await check(['R31'], 'bundled sidecar', 'Create, edit, then remove a record template', async () => {
    const path = '/api/record/templates';
    const added = await api(path, { op: 'put', name: 'Field summary', prompt: 'List the recorded observations.' });
    const custom = added.find((t) => t.name === 'Field summary');
    assert(custom?.own);
    const edit = await api(path, { op: 'put', id: custom.id, name: 'Field summary', prompt: 'List two observations.' });
    assert.equal(edit.find((t) => t.id === custom.id).prompt, 'List two observations.');
    const removed = await api(path, { op: 'delete', id: custom.id });
    assert(!removed.some((t) => t.id === custom.id));
    assert(removed.some((t) => t.id === 'recap'));
  });
  await check(['R19', 'R22', 'R25'], 'bundled sidecar', 'Edit a Markdown source in place and retain the anchored note', async () => {
    const before = '# Field journal\n\n## Station\n\nThe river survey sampled four tributaries.\n';
    const { paper: journal } = await api('/api/import', { name: 'journal.md', text: before });
    const doc = await api('/api/doc/' + journal);
    const section = doc.sections.find((section) => section.title === 'Station');
    const anchored = section.units[0].id;
    const anchor = { unit: anchored, section: section.id, lang: 'en', level: 4, tokens: [1, 2], sents: [0],
      quote: { exact: 'river survey', prefix: 'The ', suffix: ' sampled' } };
    const notesPath = '/api/notes/' + journal;
    await api(notesPath, { op: 'put', note: { id: 'n-journal', kind: 'highlight', anchor, text: '', thread: [] } });
    const after = before.replace('four tributaries', 'five tributaries');
    assert.equal((await api('/api/import', { id: journal, text: after })).paper, journal);
    assert.equal((await api('/api/text/' + journal)).text.trim(), after.trim());
    const retained = (await api(notesPath)).notes.find((n) => n.id === 'n-journal');
    assert.equal(retained.anchor.quote.exact, 'river survey');
    assert(!retained.anchor.lost);
    const newDoc = await api('/api/doc/' + journal);
    assert(newDoc.sections.flatMap((section) => section.units).some((u) => u.id === retained.anchor.unit && u.full.includes('five tributaries')));
    return { paper: journal, note: retained.id, anchor: retained.anchor };
  });
  await check(['R32', 'R38'], 'bundled sidecar + Electron file renderer', 'Export HTML with notes, languages and original and open it as a local file', async () => {
    const response = await request('/api/export', { paper, lang: 'en', langs: 'all', kinds: ['hl', 'note', 'ask'], pdf: true });
    assert(response.ok);
    const path = join(fixtures, 'exported.html');
    writeFileSync(path, await response.text());
    copyFileSync(path, join(output, 'exported.html'));
    await send('Network.setBlockedURLs', { urls: ['http://*', 'https://*'] });
    try {
      await navigate(pathToFileURL(path).href, 'window.__reader && !!document.querySelector("#doc .u")');
      const saved = await evaluate(`(() => {
        const d = JSON.parse(document.querySelector('#paper-data').textContent);
        return { app: d.app, notes: d.notes.length, hasPdf: Boolean(d.pdf), translated: d.meta.translated };
      })()`);
      assert.deepEqual(saved, { app: false, notes: 6, hasPdf: true, translated: ['de'] });
      assert.match(await text('#doc'), /River survey field notes/);
      await ready('[...document.querySelectorAll("#doc svg")].some(s => s.textContent.includes("Estuary"))', 'offline Mermaid');
      await click('.cmpbtn');
      await ready('window.__reader.compared', 'offline embedded PDF', 20000);
      await screenshot('electron-export');
      return { ...saved, rendererHttpBlocked: true };
    } finally {
      await send('Network.setBlockedURLs', { urls: [] });
    }
  });

  async function selectFile(name) {
    await navigate(base + '/', 'document.querySelector("#file") && document.querySelector("#dropzone-t")?.innerText');
    const { root: dom } = await send('DOM.getDocument');
    const { nodeId } = await send('DOM.querySelector', { nodeId: dom.nodeId, selector: '#file' });
    assert(nodeId);
    await send('DOM.setFileInputFiles', { nodeId, files: [join(fixtures, name)] });
  }
  await check(['R41', 'E07'], 'Electron renderer + sidecar', 'Landing file input imports XLSX and opens the displayed Office cells', async () => {
    await selectFile('readings.xlsx');
    const cells = await ready(`(() => {
      const rows = [...document.querySelectorAll('#doc tr')].map(r => [...r.cells].map(c => c.innerText));
      return rows.some(r => r.includes('Offline')) && rows;
    })()`, 'XLSX reader');
    assert.deepEqual(cells, [['Station', 'Count'], ['Offline', '24']]);
    await screenshot('electron-xlsx');
    const office = new URL(await evaluate('location.href')).pathname.split('/').at(-1);
    assert.equal(hash(readFileSync(join(data, 'papers', office, 'original.xlsx'))), fixture.files['readings.xlsx']);
    return { id: office, cells };
  });

  await check(['R41', 'E05'], 'Electron renderer + sidecar', 'Landing file input converts a new PDF and opens its extracted text', async () => {
    await selectFile('convert.pdf');
    const pdfId = 'pdf-' + fixture.files['convert.pdf'].slice(0, 16);
    await ready(`location.pathname === '/p/${pdfId}' && document.querySelector('#doc')?.innerText.includes('water clarity')`, 'converted PDF reader', 15000);
    const result = await request('/api/pdf/' + pdfId);
    assert(result.ok);
    assert.equal(hash(Buffer.from(await result.arrayBuffer())), fixture.files['convert.pdf']);
    return { id: pdfId, originalSha256: fixture.files['convert.pdf'] };
  });
  await check(['R44', 'R45', 'R46'], 'bundled sidecar', 'Nested folder and title survive batch trash and restore with original and notes', async () => {
    const folders = '/api/folders';
    const parent = (await api(folders, { op: 'new', name: 'Field work' })).folders.at(-1);
    const nested = (await api(folders, { op: 'new', name: 'Station one', parent: parent.id, papers: [paper] })).folders.at(-1);
    assert.equal(nested.parent, parent.id);
    const { paper: extra } = await api('/api/import', { name: 'control.md', text: '# Control\n\nOne control paragraph.' });
    await api('/api/papers/name', { paper, name: 'Named river survey' });
    const trashed = await api('/api/papers/delete', { papers: [paper, extra] });
    assert.deepEqual(trashed.deleted, [paper, extra]);
    assert.equal((await request('/api/doc/' + paper)).status, 404);
    const restore = await api('/api/papers/restore', { papers: [paper, extra] });
    assert.deepEqual(restore.restored, [paper, extra]);
    assert.equal(restore.folders.of[paper], nested.id);
    assert.equal(restore.papers.find((p) => p.id === paper).name, 'Named river survey');
    const original = await request('/api/pdf/' + paper);
    assert.equal(hash(Buffer.from(await original.arrayBuffer())), fixture.files['original.pdf']);
    assert.equal((await api('/api/notes/' + paper)).notes.length, 6);
    return { restored: restore.restored, name: 'Named river survey', folder: 'Field work / Station one' };
  });
  await check(['R42'], 'Electron renderer', 'Library search and sort expose the restored renamed document', async () => {
    await navigate(base + '/', 'document.querySelector(".sb-q")');
    await click('.sb-order [data-sort=added]');
    await ready('document.querySelector(".sb-order [data-sort=added]").getAttribute("aria-checked") === "true"', 'Added sort');
    await evaluate('document.querySelector(".sb-q").focus()');
    await send('Input.insertText', { text: 'Named river survey' });
    await ready('[...document.querySelectorAll(".sb-row:not([hidden]) .sb-t")].some(e => e.innerText === "Named river survey")', 'matching renamed title');
    const link = '.sb-row:not([hidden]) a[href^="/p/' + paper + '?"]';
    await click(link);
    await ready('document.querySelector("#doc")?.innerText.includes("Named river survey")', 'renamed paper opened');
  });

}

try {
  await run();
  assert.equal(schemeHandler(), app, 'The OS scheme handler changed during the run.');
} catch (error) {
  errors.push(error);
  console.error(error);
} finally {
  if (socket) {
    try {
      await Promise.race([send('Browser.close'), delay(1000)]);
    } catch {
      // A renderer websocket can disappear while Electron is closing.
    }
    socket.close();
  }
  if (child?.pid) {
    stopGroup('SIGTERM');
    await delay(200);
    stopGroup('SIGKILL');
  }
  const serverLog = join(data, 'server.log');
  if (existsSync(serverLog)) writeFileSync(join(output, 'server.log'), readFileSync(serverLog, 'utf8').replaceAll(scratch, '<scratch>'));
  jsonFile('results.json', {
    metadata, results: Object.fromEntries(Object.entries(results).map(([id, checks]) => [id, {
      state: checks.some((x) => x.outcome === 'failed') ? 'failed' : checks.length ? 'partial' : 'unrun',
      checks,
    }])), errors: errors.map((error) => error.message), rendererErrors,
  });
  rmSync(scratch, { recursive: true, force: true });
  if (errors.length) process.exitCode = 1;
}
