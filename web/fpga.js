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

// Ask for the Tang (a user gesture is needed for this), then run openFPGALoader
// on the bitstream. flash: write the SPI flash (-f), else load the SRAM (-m).
export async function programTang(bitstream, flash, log, progress) {
  if (!webUsbAvailable()) throw new Error('WebUSB is not available: use Chrome or Edge');
  const granted = await navigator.usb.getDevices();
  if (!granted.some(d => d.vendorId === TANG.vendorId && d.productId === TANG.productId))
    await navigator.usb.requestDevice({ filters: [TANG] });
  const factory = await loadScript();
  let done;
  const exited = new Promise(r => { done = r; });
  const say = line => {
    log(line);
    const m = /(\d+(?:\.\d+)?)%/.exec(line);
    if (m && progress) progress(parseFloat(m[1]), line);
  };
  const mod = await factory({
    print: say,
    printErr: say,
    onExit: code => done(code),
    // Emscripten requests openFPGALoader.wasm, but the Pages artifact is lowercase.
    locateFile: f => new URL(f.endsWith('.wasm') ? 'openfpgaloader.wasm' : f, loaderDir).href,
  });
  mod.FS.writeFile('/bitstream.fs', new Uint8Array(bitstream));
  try {
    mod.callMain(['-b', 'tangnano20k', flash ? '-f' : '-m', '/bitstream.fs']);
  } catch (e) {
    if (!(e && e.name === 'ExitStatus')) throw e;
    done(e.status);
  }
  const code = await exited;
  if (code !== 0) throw new Error(`openFPGALoader exited with ${code}`);
}
