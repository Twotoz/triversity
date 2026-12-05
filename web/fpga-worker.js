// Each worker handles one programming attempt and owns its WASM instance.
const workerUrl = new URL(self.location.href);
const loaderDir = new URL('./fpga/', workerUrl);

function loaderAsset(name) {
  const url = new URL(name, loaderDir);
  url.search = workerUrl.search;
  return url.href;
}

function sendLog(text) {
  const plain = text.replace(/\x1b\[[0-?]*[ -/]*[@-~]/g, '');
  for (const line of plain.split(/[\r\n]+/)) {
    if (line.trim()) self.postMessage({ type: 'log', line });
  }
}

function nativeOutput() {
  let bytes = [];
  const decoder = new TextDecoder();
  const flush = () => {
    if (bytes.length) sendLog(decoder.decode(Uint8Array.from(bytes)));
    bytes = [];
  };
  return {
    flush,
    write(byte) {
      if (byte === null || byte === 10 || byte === 13) flush();
      else bytes.push(byte);
    },
  };
}

// Invoke main through ccall so WebUSB suspensions and the final result
// belong to the same promise. Emscripten's callMain returns on suspension.
async function runProgrammer(mod, args) {
  const encoder = new TextEncoder();
  const encoded = args.map(arg => encoder.encode(arg));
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

function sendError(error) {
  self.postMessage({ type: 'error', message: error?.message || String(error) });
}

self.addEventListener('unhandledrejection', event => {
  event.preventDefault();
  sendError(event.reason);
});

self.onmessage = async ({ data: { serialNumber, buffer, flash } }) => {
  const output = nativeOutput();
  const errors = nativeOutput();
  try {
    if (!navigator.usb) throw new Error('WebUSB in workers is not available in this browser');
    importScripts(loaderAsset('openfpgaloader.js'));
    const mod = await self.OpenFPGALoader({
      print: sendLog,
      printErr: sendLog,
      stdout: output.write,
      stderr: errors.write,
      // Emscripten requests openFPGALoader.wasm; the Pages artifact is lowercase.
      locateFile: name => loaderAsset(name.endsWith('.wasm') ? 'openfpgaloader.wasm' : name),
    });
    mod.FS.writeFile('/bitstream.fs', new Uint8Array(buffer), { canOwn: true });
    const args = ['openFPGALoader', '-b', 'tangnano20k', flash ? '-f' : '-m'];
    if (serialNumber) args.push('--usb-serial-num', serialNumber);
    const code = await runProgrammer(mod, [...args, '/bitstream.fs']);
    if (code !== 0) throw new Error(`openFPGALoader exited with ${code}`);
    output.flush();
    errors.flush();
    self.postMessage({ type: 'done' });
  } catch (error) {
    output.flush();
    errors.flush();
    sendError(error);
  }
};
