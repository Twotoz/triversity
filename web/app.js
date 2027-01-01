// Triversity web flasher: C5 firmware over Web Serial (esptool-js), the FPGA
// bitstream over WebUSB (fpga.js: openFPGALoader as WebAssembly) or as a download. Adapted from the C5VRX web flasher (web/app.js of
// https://github.com/Twotoz/C5VRX) by Twotoz and the C5VRX contributors: the
// download key, the bootloader handshake and the C5 watchdog reset are theirs.
import { ESPLoader, Transport } from './esptool.js';
import { connectTang, programTang, webUsbAvailable } from './fpga.js';

const $ = id => document.getElementById(id);
const wait = ms => new Promise(r => setTimeout(r, ms));
const logEl = $('log');
function log(msg, cls) {
  const line = document.createElement('div');
  if (cls) line.className = cls;
  line.textContent = msg;
  logEl.appendChild(line);
  logEl.scrollTop = logEl.scrollHeight;
}
const terminal = { clean() {}, writeLine: m => log(m), write: m => log(m) };

// ---- releases: same-origin mirror (firmware/releases.json, written by the Pages
// workflow); the GitHub API is only a development fallback ----
let releases = [];
async function loadReleases() {
  const sel = $('release');
  try {
    const r = await fetch('firmware/releases.json', { cache: 'no-store' });
    if (!r.ok) throw new Error(r.status);
    releases = await r.json();
  } catch {
    try {
      const r = await fetch('https://api.github.com/repos/Twotoz/triversity/releases?per_page=10');
      releases = (await r.json()).map(x => ({ tag: x.tag_name, name: x.name, published_at: x.published_at,
        assets: x.assets.map(a => ({ name: a.name, url: a.browser_download_url })) }));
    } catch { releases = []; }
  }
  for (const s of [sel, $('fpgaRelease')]) {
    s.innerHTML = '';
    const previews = document.createElement('optgroup');
    previews.label = 'Pull request previews';
    releases.forEach((rel, i) => {
      if (rel.preview && s === sel) return;
      const o = document.createElement('option');
      o.value = i;
      o.textContent = rel.preview ? rel.name : `${rel.tag}${i === 0 ? ' (latest)' : ''}`;
      (rel.preview ? previews : s).appendChild(o);
    });
    if (previews.children.length) s.appendChild(previews);
    if (!s.options.length) s.innerHTML = '<option>No Triversity builds published yet</option>';
  }
  showRelease();
  showFpga();
}
const current = () => releases[parseInt($('release').value, 10)] || null;
const asset = (rel, name) => rel && rel.assets.find(a => a.name === name);
const assetUrl = a => a.local_url || a.url;
const BITSTREAMS = [
  ['triversity_lcd.fs', 'LCD', 'The 800x480 RGB LCD, buffered (~3 ms), with the full menu.'],
  ['triversity_lcd_dvr.fs', 'LCD-DVR', 'The LCD line by line with the HQ DVR (every field as a colour JPEG to the TF card) and a compact OSD.'],
  ['triversity_hdmi.fs', 'HDMI', 'The HDMI port, 720x480p60 / 720x576p50, with the full menu.'],
  ['triversity_hdmi_dvr.fs', 'HDMI-DVR', 'HDMI with the HQ DVR and a compact OSD.'],
  ['triversity_hdmi90.fs', 'HDMI90', 'HDMI at 90 Hz for screens that need it.'],
  ['triversity_lcd_debug.fs', 'LCD-DEBUG', 'LCD with a live status on the Tang\'s USB serial.'],
  ['triversity_hdmi_debug.fs', 'HDMI-DEBUG', 'HDMI with a live status on the Tang\'s USB serial.'],
];
const currentFpga = () => releases[parseInt($('fpgaRelease').value, 10)] || null;
let fpgaSource = 'release', localFs = null;   // localFs: { name, bits } of a checked local .fs
const fpgaAsset = () => (fpgaSource === 'local' ? localFs : asset(currentFpga(), $('fpgaBuild').value));
// the FPGA section: its own version, one build, one button
function showFpga() {
  const rel = currentFpga(), sel = $('fpgaBuild'), keep = sel.value;
  sel.replaceChildren();
  for (const [name, label] of BITSTREAMS) {
    if (!asset(rel, name)) continue;
    const o = document.createElement('option');
    o.value = name; o.textContent = label;
    sel.appendChild(o);
  }
  if (!sel.options.length) sel.innerHTML = '<option value="">No bitstreams in this version</option>';
  if ([...sel.options].some(o => o.value === keep)) sel.value = keep;
  showFpgaBuild();
}
function showFpgaBuild() {
  const f = fpgaAsset(), b = BITSTREAMS.find(x => x[0] === $('fpgaBuild').value);
  const test = $('fpgaTest').checked, local = fpgaSource === 'local';
  $('fpgaBuildInfo').textContent = b ? b[2] : '';
  $('fpgaDownload').hidden = local;
  $('fpgaDownload').href = f && !local ? assetUrl(f) : '#';
  $('fpgaDownload').toggleAttribute('aria-disabled', !f);
  $('fpgaCli').hidden = !f || local;
  $('fpgaCommand').textContent = f ? `openFPGALoader -b tangnano20k ${test ? '' : '-f '}${f.name}` : '';
  $('btnFpga').textContent = test ? 'Load into the Tang' : 'Flash FPGA';
  $('btnFpga').disabled = busy || !f || !webUsbAvailable();
}
$('fpgaBuild').addEventListener('change', showFpgaBuild);
$('fpgaTest').addEventListener('change', showFpgaBuild);
$('fpgaRelease').addEventListener('change', showFpga);
// a local .fs: the Gowin text format, lines of 0 and 1 (Gowin's own tools put // comments first).
// Its 0x06 command holds the JTAG ID the bitstream is for
const TANG_IDCODE = 0x0000081b;
function checkFs(bits) {
  const head = new TextDecoder().decode(bits.subarray(0, 65536));
  const lines = head.split(/\r?\n/).map(l => l.trim()).filter(l => l && !l.startsWith('//'));
  lines.pop();                             // may be cut off
  if (!lines.length || !lines.every(l => /^[01]+$/.test(l))) throw new Error('This is not a Gowin .fs bitstream.');
  const id = lines.map(l => /^00000110[01]{24}([01]{32})$/.exec(l)).find(Boolean);
  if (!id) throw new Error('This .fs names no FPGA: it is incomplete or not a Tang Nano 20K bitstream.');
  const code = parseInt(id[1], 2);
  if (code !== TANG_IDCODE) {
    throw new Error(`This .fs is for another FPGA (ID 0x${code.toString(16).padStart(8, '0')}); the Tang Nano 20K is 0x0000081b.`);
  }
}
async function takeFs(f) {
  if (!f) return;
  localFs = null;
  let error = '';
  try {
    const bits = new Uint8Array(await f.arrayBuffer());
    checkFs(bits);
    localFs = { name: f.name, bits };
    $('fpgaLocalName').textContent = `${f.name} (${f.size.toLocaleString()} bytes)`;
  } catch (e) { error = `${f.name}: ${e.message || e}`; }
  $('fpgaLocalDetails').hidden = !localFs;
  $('fpgaLocalError').hidden = !error;
  $('fpgaLocalError').textContent = error;
  showFpgaBuild();
}
function setFpgaSource(which) {
  fpgaSource = which;
  for (const [tab, pane, name] of [['fpgaTabRelease', 'fpgaPaneRelease', 'release'], ['fpgaTabLocal', 'fpgaPaneLocal', 'local']]) {
    $(tab).classList.toggle('active', which === name);
    $(tab).setAttribute('aria-pressed', String(which === name));
    $(pane).classList.toggle('active', which === name);
  }
  showFpgaBuild();
}
$('fpgaTabRelease').addEventListener('click', () => setFpgaSource('release'));
$('fpgaTabLocal').addEventListener('click', () => setFpgaSource('local'));
$('btnBrowseFpga').addEventListener('click', () => $('fpgaLocalFile').click());
// cleared after each pick, so a rebuilt file of the same name can be picked again
$('fpgaLocalFile').addEventListener('change', e => { takeFs(e.target.files[0]); e.target.value = ''; });
const fdz = $('fpgaDropzone');
fdz.addEventListener('dragover', e => { e.preventDefault(); fdz.classList.add('dragover'); });
fdz.addEventListener('dragleave', () => fdz.classList.remove('dragover'));
fdz.addEventListener('drop', e => { e.preventDefault(); fdz.classList.remove('dragover'); takeFs(e.dataTransfer.files[0]); });
function showRelease() {
  const rel = current();
  $('infoName').textContent = rel ? (rel.name || rel.tag) : '-';
  $('infoDate').textContent = rel ? new Date(rel.published_at).toLocaleString() : '-';
  $('infoAssets').textContent = rel ? rel.assets.map(a => a.name).join(', ') : '-';
  updateButtons();
}
$('release').addEventListener('change', showRelease);

// ---- connection (C5VRX: the download key, then the ROM loader; USB reset otherwise) ----
const DOWNLOAD_KEY = 0x60;
const DOWNLOAD_ACK = 'download_boot=requested';
const LP_WDT_CONFIG0_REG = 0x600b1c00, LP_WDT_CONFIG1_REG = 0x600b1c04, LP_WDT_WPROTECT_REG = 0x600b1c18;
const LP_WDT_WKEY = 0x50d83aa1, LP_WDT_RESET_CONFIG = 0xd0000102;
let port = null, transport = null, esploader = null, busy = false;

async function sendDownloadKey(p) {
  await p.open({ baudRate: 115200 });
  try { await p.setSignals({ requestToSend: false }); await p.setSignals({ dataTerminalReady: false }); } catch { /* optional */ }
  const reader = p.readable.getReader(), writer = p.writable.getWriter();
  let seen = '', outcome = '', cancelling = false;
  const dec = new TextDecoder();
  const reading = (async () => {
    try {
      for (;;) {
        const { value, done } = await reader.read();
        if (done) { if (!cancelling) outcome = 'port closed'; return; }
        seen = (seen + dec.decode(value, { stream: true })).slice(-4096);
        if (seen.includes(DOWNLOAD_ACK)) { outcome = 'acknowledged'; return; }
      }
    } catch { if (!cancelling) outcome = 'port closed'; }
  })();
  try {
    await Promise.race([writer.write(new Uint8Array([DOWNLOAD_KEY])).catch(() => {}), wait(1000)]);
    await Promise.race([reading, wait(1000)]);
    if (outcome === 'acknowledged') await wait(500);
  } finally {
    cancelling = true;
    try { await Promise.race([writer.abort(), wait(500)]); } catch { /* gone */ }
    try { await Promise.race([reader.cancel(), wait(500)]); } catch { /* gone */ }
    try { reader.releaseLock(); } catch { /* reading */ }
    try { writer.releaseLock(); } catch { /* released */ }
    try { await Promise.race([p.close(), wait(1000)]); } catch { /* gone */ }
  }
  return outcome || (seen ? 'other output' : 'no reply');
}

async function handshake(p, mode) {
  class QuietTransport extends Transport {
    async connect(...args) {
      await super.connect(...args);
      try { await this.device.setSignals({ requestToSend: false }); await this.device.setSignals({ dataTerminalReady: false }); } catch { /* optional */ }
    }
  }
  transport = new QuietTransport(p);
  esploader = new ESPLoader({ transport, baudrate: parseInt($('baud').value, 10), terminal, romBaudrate: 115200, debugLogging: false });
  await esploader.main(mode);
}

async function connect() {
  if (!('serial' in navigator)) { alert('Web Serial is not available: use Chrome or Edge on a desktop.'); return; }
  busy = true; updateButtons();
  try {
    port = await navigator.serial.requestPort();
    $('status').textContent = 'Connecting… sending the download key';
    let key;
    try { key = await sendDownloadKey(port); } catch (e) { key = `not sent: ${e.message || e}`; }
    const restarted = key === 'acknowledged' || key === 'port closed';
    $('status').textContent = `Connecting… waiting for the restart (download key: ${key})`;
    await wait(2000);
    const ports = await navigator.serial.getPorts();
    if (!ports.includes(port)) throw new Error('The C5 did not come back on the same port: click Connect device and select it again.');
    let route = 'download key';
    try {
      await handshake(port, 'no_reset');
    } catch (e) {
      if (restarted) throw new Error(`The C5 restarted into the bootloader but did not answer (${e.message || e}). Unplug it, plug it back in and connect again.`);
      try { await transport.disconnect(); } catch { /* closed */ }
      await handshake(port, 'usb_reset');
      route = 'USB reset';
    }
    log(`Bootloader reached by ${route}.`);
    $('status').textContent = `${esploader.chip ? esploader.chip.CHIP_NAME : 'ESP32-C5'} connected · ready to flash`;
    $('btnConnectText').textContent = 'Disconnect';
  } catch (e) {
    if (e?.name !== 'NotFoundError') {
      log(`Connection failed: ${e.message || e}`, 'err');
      alert(`Failed to connect: ${e.message || e}\n\nIf it keeps failing: hold BOOT on the XIAO, tap RESET, release BOOT and try again.`);
    }
    await disconnect();
  } finally { busy = false; updateButtons(); }
}

async function disconnect(msg = 'No device connected') {
  try { if (transport) await transport.disconnect(); } catch { /* gone */ }
  port = transport = esploader = null;
  $('btnConnectText').textContent = 'Connect device';
  $('status').textContent = msg;
  updateButtons();
}
$('btnConnect').addEventListener('click', () => (esploader ? disconnect() : connect()));

// ---- source tabs and the local file ----
let source = 'release', localBin = null;
function setSource(which) {
  source = which;
  for (const [tab, pane, name] of [['tabRelease', 'paneRelease', 'release'], ['tabLocal', 'paneLocal', 'local']]) {
    $(tab).classList.toggle('active', which === name);
    $(tab).setAttribute('aria-pressed', String(which === name));
    $(pane).classList.toggle('active', which === name);
  }
  updateButtons();
}
$('tabRelease').addEventListener('click', () => setSource('release'));
$('tabLocal').addEventListener('click', () => setSource('local'));
async function takeFile(f) {
  localBin = f ? new Uint8Array(await f.arrayBuffer()) : null;
  $('localFileDetails').hidden = !f;
  if (f) $('localFileName').textContent = `${f.name} (${f.size.toLocaleString()} bytes)`;
  updateButtons();
}
$('btnBrowseFile').addEventListener('click', () => $('localFile').click());
$('localFile').addEventListener('change', e => takeFile(e.target.files[0]));
const dz = $('dropzone');
dz.addEventListener('dragover', e => { e.preventDefault(); dz.classList.add('dragover'); });
dz.addEventListener('dragleave', () => dz.classList.remove('dragover'));
dz.addEventListener('drop', e => { e.preventDefault(); dz.classList.remove('dragover'); takeFile(e.dataTransfer.files[0]); });
$('btnClearLog').addEventListener('click', () => { logEl.textContent = ''; });
if (!('serial' in navigator)) $('unsupportedWarning').hidden = false;

// ---- flashing ----
function updateButtons() {
  const haveFw = source === 'local' ? localBin : asset(current(), 'triversity_c5.bin');
  $('btnFlash').disabled = busy || !esploader || !haveFw;
  $('btnConnect').disabled = busy;
}
async function fetchBin(a) {
  log(`Downloading ${a.name}…`);
  const r = await fetch(assetUrl(a));
  if (!r.ok) throw new Error(`${a.name}: HTTP ${r.status}`);
  return new Uint8Array(await r.arrayBuffer());
}
async function images() {
  if (source === 'local') return [{ data: localBin, address: parseInt($('offset').value, 16) }];
  const rel = current();
  // offsets from the build's flasher_args.json
  const args = JSON.parse(new TextDecoder().decode(await fetchBin(asset(rel, 'flasher_args.json'))));
  const out = [];
  for (const [addr, path] of Object.entries(args.flash_files)) {
    const name = path.split('/').pop();
    const a = asset(rel, name);
    if (!a) throw new Error(`release has no ${name}`);
    out.push({ data: await fetchBin(a), address: parseInt(addr, 16) });
  }
  return out;
}
function progress(p, text) {
  $('progress').hidden = false;
  $('bar').style.width = `${p}%`;
  $('pct').textContent = `${p}%`;
  if (text) $('progressText').textContent = text;
}
$('btnFlash').addEventListener('click', async () => {
  if (!esploader) return;
  busy = true; updateButtons(); $('logBox').open = true;
  try {
    progress(0, 'preparing');
    const files = await images();
    await esploader.writeFlash({
      fileArray: files, flashSize: '8MB', flashMode: 'dio', flashFreq: '80m',
      eraseAll: $('eraseAll').checked, compress: false,   // the C5's USB serial fails in the compressed path
      reportProgress: (i, w, t) => progress(Math.floor(w / t * 100), `image ${i + 1}/${files.length}`)
    });
    progress(100, 'done, restarting');
    let resetting = false;
    try {
      await esploader.writeReg(LP_WDT_WPROTECT_REG, LP_WDT_WKEY);
      await esploader.writeReg(LP_WDT_CONFIG1_REG, 2000);
      resetting = true;
      await esploader.writeReg(LP_WDT_CONFIG0_REG, LP_WDT_RESET_CONFIG);
    } catch { /* resetting */ }
    if (resetting) await wait(1000);
    else { try { await esploader.after('hard_reset'); } catch { /* port closed */ } }
    log('Flashing completed. Next C5: connect it and flash again.');
    await disconnect('Flashed · the C5 is restarting. Connect the next one.');
  } catch (e) {
    log(`Flashing failed: ${e.message || e}`, 'err');
    alert(`Flashing error: ${e.message || e}`);
  } finally { busy = false; updateButtons(); }
});

// ---- the Tang Nano 20K over WebUSB (fpga.js), its own progress and log ----
const fpgaLogEl = $('fpgaLog');
function fpgaLog(msg, cls) {
  const line = document.createElement('div');
  if (cls) line.className = cls;
  line.textContent = msg;
  fpgaLogEl.appendChild(line);
  fpgaLogEl.scrollTop = fpgaLogEl.scrollHeight;
}
function fpgaProgress(p, text) {
  $('fpgaProgress').hidden = false;
  $('fpgaBar').style.width = `${p}%`;
  $('fpgaPct').textContent = `${p}%`;
  if (text) $('fpgaProgressText').textContent = text;
}
$('btnFpga').addEventListener('click', async () => {
  const f = fpgaAsset(), toFlash = !$('fpgaTest').checked;
  if (busy || !f) return;
  busy = true; updateButtons(); showFpgaBuild(); $('fpgaLogBox').open = true;
  try {
    fpgaProgress(0, 'Opening Tang Nano 20K USB interface…');
    const tang = await connectTang();
    let bits = f.bits?.slice();              // a local file: a copy, the worker takes it over
    if (!bits) {
      fpgaProgress(0, 'downloading');
      const r = await fetch(assetUrl(f));
      if (!r.ok) throw new Error(`${f.name}: HTTP ${r.status}`);
      bits = new Uint8Array(await r.arrayBuffer());
    }
    fpgaLog(`${toFlash ? 'Writing' : 'Loading'} ${f.name} (${bits.length} bytes)…`);
    fpgaProgress(0, toFlash ? 'Starting flash programmer…' : 'Starting SRAM load…');
    await programTang(tang, bits, toFlash, fpgaLog, (p, t) => fpgaProgress(Math.min(100, Math.round(p)), t));
    fpgaProgress(100, 'done');
    fpgaLog(toFlash ? 'Done: the Tang starts this build at every power-up.'
                    : 'Done: the Tang runs this build until the next power-up.');
  } catch (e) {
    fpgaProgress(0, 'Programming stopped');
    fpgaLog(`${e.message || e}`, 'err');
    if (e && e.name !== 'NotFoundError') alert(`Tang: ${e.message || e}`);
  } finally { busy = false; updateButtons(); showFpgaBuild(); }
});
if (!webUsbAvailable()) $('webusbWarning').hidden = false;

loadReleases();
