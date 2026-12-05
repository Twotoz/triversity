// Triversity web flasher: the Tang Nano 20K from the browser. openFPGALoader
// (tools/wasm/build_openfpgaloader.sh) runs as WebAssembly and reaches the
// Tang's onboard BL616 debugger (FTDI 0403:6010, JTAG on interface 0) through
// WebUSB; the same code as `openFPGALoader -b tangnano20k -m / -f`.
// Chrome / Edge only. On Windows interface 0 needs the WinUSB driver (Zadig).
const TANG = { vendorId: 0x0403, productId: 0x6010 };
const loaderDir = new URL('./fpga/', import.meta.url);

export function webUsbAvailable() { return 'usb' in navigator; }

let loaderScript = null;
function loadScript() {
  if (!loaderScript) {
    loaderScript = new Promise((resolve, reject) => {
      const s = document.createElement('script');
      s.src = new URL('openfpgaloader.js', loaderDir).href;
      s.onload = () => resolve(window.OpenFPGALoader);
      s.onerror = () => reject(new Error('openfpgaloader.js not found (the web FPGA loader is not built yet)'));
      document.head.appendChild(s);
    });
  }
  return loaderScript;
}

export async function connectTang() {
  if (!webUsbAvailable()) throw new Error('WebUSB is not available: use Chrome or Edge');
  const devices = (await navigator.usb.getDevices())
    .filter(d => d.vendorId === TANG.vendorId && d.productId === TANG.productId);
  const tang = devices.length === 1 ? devices[0] : await navigator.usb.requestDevice({ filters: [TANG] });
  try {
    await tang.open();
    if (!tang.configuration) await tang.selectConfiguration(1);
    await tang.claimInterface(0);
  } catch (error) {
    throw new Error(`Cannot open the Tang's JTAG USB interface: ${error.message || error}. ` +
      'Close any other programmer using the board and check that interface 0 uses WinUSB on Windows.',
      { cause: error });
  } finally {
    if (tang.opened) await tang.close();
  }
  return tang;
}

// Invoke main through ccall so WebUSB suspensions, the final result and errors
// all belong to the same promise. Emscripten's callMain returns on suspension.
async function runProgrammer(mod, args) {
  const encoded = args.map(arg => new TextEncoder().encode(arg));
  const pointerBytes = (args.length + 1) * Uint32Array.BYTES_PER_ELEMENT;
  const byteCount = encoded.reduce((size, arg) => size + arg.length + 1, pointerBytes);
  const argv = mod._malloc(byteCount);
  if (!argv) throw new Error('Could not allocate arguments for openFPGALoader');
  try {
    const pointers = new Uint32Array(mod.HEAPU8.buffer, argv, args.length + 1);
    let position = argv + pointerBytes;
    for (const [index, bytes] of encoded.entries()) {
      pointers[index] = position;
      mod.HEAPU8.set(bytes, position);
      position += bytes.length;
      mod.HEAPU8[position++] = 0;
    }
    pointers[args.length] = 0;
    return await mod.ccall('main', 'number', ['number', 'number'], [args.length, argv], { async: true });
  } finally {
    mod._free(argv);
  }
}

export async function programTang(tang, bitstream, flash, log, progress) {
  const factory = await loadScript();
  const say = text => {
    for (const line of text.split(/[\r\n]+/).filter(Boolean)) {
      log(line);
      const m = /(\d+(?:\.\d+)?)%/.exec(line);
      if (m && progress) progress(parseFloat(m[1]), line);
    }
  };
  const mod = await factory({
    print: say,
    printErr: say,
    // Emscripten requests openFPGALoader.wasm, but the Pages artifact is lowercase.
    locateFile: f => new URL(f.endsWith('.wasm') ? 'openfpgaloader.wasm' : f, loaderDir).href,
  });
  if (!mod.ccall) throw new Error('The WebUSB programmer has been updated. Reload this page and try again.');
  mod.FS.writeFile('/bitstream.fs', bitstream);
  const args = ['openFPGALoader', '-b', 'tangnano20k', flash ? '-f' : '-m'];
  if (tang.serialNumber) args.push('--usb-serial-num', tang.serialNumber);
  const code = await runProgrammer(mod, [...args, '/bitstream.fs']);
  if (code !== 0) throw new Error(`openFPGALoader exited with ${code}`);
}
