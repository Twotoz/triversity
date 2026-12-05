// Triversity web flasher: the Tang Nano 20K from the browser. openFPGALoader
// (tools/wasm/build_openfpgaloader.sh) runs as WebAssembly and reaches the
// Tang's onboard BL616 debugger (FTDI 0403:6010, JTAG on interface 0) through
// WebUSB; the same code as `openFPGALoader -b tangnano20k -m / -f`.
// Chrome / Edge only. On Windows interface 0 needs the WinUSB driver (Zadig).
const TANG = { vendorId: 0x0403, productId: 0x6010 };
const workerUrl = new URL('./fpga-worker.js?v=compiled-wasm-cleanup', import.meta.url);
const wasmUrl = new URL('./fpga/openfpgaloader.wasm', workerUrl);
wasmUrl.search = workerUrl.search;

let compiledProgrammer;

function loadProgrammer() {
  if (!compiledProgrammer) {
    compiledProgrammer = fetch(wasmUrl).then(async response => {
      if (!response.ok) throw new Error(`Could not load openFPGALoader.wasm: HTTP ${response.status}`);
      if (response.headers.get('Content-Type')?.startsWith('application/wasm')) {
        return WebAssembly.compileStreaming(response);
      }
      return WebAssembly.compile(await response.arrayBuffer());
    }).catch(error => {
      compiledProgrammer = undefined;
      throw error;
    });
  }
  return compiledProgrammer;
}

export function webUsbAvailable() { return 'usb' in navigator; }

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

export async function programTang(tang, bitstream, flash, log, progress) {
  const module = await loadProgrammer();
  const worker = new Worker(workerUrl);
  let startupTimer;
  try {
    await new Promise((resolve, reject) => {
      // Programming starts only after this handshake, so a failed startup
      // can time out without interrupting an erase or write.
      startupTimer = setTimeout(() => reject(new Error('The FPGA programmer did not start')), 20000);
      worker.onmessage = ({ data }) => {
        if (data.type === 'ready') {
          clearTimeout(startupTimer);
          const buffer = bitstream.byteOffset === 0 && bitstream.byteLength === bitstream.buffer.byteLength
            ? bitstream.buffer : bitstream.slice().buffer;
          worker.postMessage({ serialNumber: tang.serialNumber, buffer, flash }, [buffer]);
        } else if (data.type === 'log') {
          log(data.line);
          const percent = /(\d+(?:\.\d+)?)%/.exec(data.line);
          if (percent && progress) progress(Math.min(99, parseFloat(percent[1])), data.line);
        } else if (data.type === 'done') {
          resolve();
        } else if (data.type === 'error') {
          reject(new Error(data.message));
        }
      };
      worker.onerror = event => reject(new Error(event.message || 'The FPGA programmer stopped unexpectedly'));
      worker.onmessageerror = () => reject(new Error('Could not read the FPGA programmer response'));
      worker.postMessage({ module });
    });
  } finally {
    clearTimeout(startupTimer);
    // The worker owns the WASM heap and virtual filesystem for this attempt.
    worker.terminate();
  }
}
