#!/usr/bin/env bash
# openFPGALoader for the browser (web/fpga/): libusb (WebUSB backend), libftdi1
# and openFPGALoader built with emscripten, only what the Tang Nano 20K needs
# (FTDI-based cable, Gowin). Runs in the emscripten/emsdk container:
#     tools/wasm/build_openfpgaloader.sh <out_dir>
# Output: <out_dir>/openfpgaloader.js and .wasm (MODULARIZE, async ccall, FS).
set -euo pipefail
SCRIPT_DIR="$(cd -- "$(dirname -- "$0")" && pwd)"
OUT="$(realpath -m "${1:-web/fpga}")"
LIBUSB_TAG=v1.0.30
LIBUSB_PATCH="$SCRIPT_DIR/libusb-webusb-event-wait.patch"
LIBFTDI_VER=1.5
OFL_TAG=v1.2.0
WORK="${WORK:-/tmp/ofl-wasm}"
P="$WORK/prefix"
mkdir -p "$WORK" "$P" "$OUT"
cd "$WORK"
export PKG_CONFIG_PATH="$P/lib/pkgconfig"
export EM_PKG_CONFIG_PATH="$PKG_CONFIG_PATH"
# libusb's WebUSB backend runs its async calls through Asyncify and embind
COMMON_LDFLAGS="-sASYNCIFY -sALLOW_MEMORY_GROWTH=1 -lembind"

# ---- libusb (WebUSB backend) ----
if [ ! -f "$P/lib/libusb-1.0.a" ] || ! cmp -s "$LIBUSB_PATCH" "$P/lib/libusb-webusb-event-wait.patch"; then
  rm -rf libusb && git clone --depth 1 -b "$LIBUSB_TAG" https://github.com/libusb/libusb.git
  git -C libusb apply "$LIBUSB_PATCH"
  (cd libusb && ./autogen.sh --help >/dev/null 2>&1 || true
   [ -x configure ] || autoreconf -fi
   emconfigure ./configure --host=wasm32-unknown-emscripten --prefix="$P" --disable-shared --enable-static \
     --disable-udev --disable-examples-build --disable-tests-build
   emmake make -j"$(nproc)" install)
  cp "$LIBUSB_PATCH" "$P/lib/libusb-webusb-event-wait.patch"
fi

# ---- libftdi1 ----
if [ ! -f "$P/lib/libftdi1.a" ]; then
  rm -rf libftdi1-$LIBFTDI_VER
  curl -fsSL "https://www.intra2net.com/en/developer/libftdi/download/libftdi1-$LIBFTDI_VER.tar.bz2" | tar xj
  (cd libftdi1-$LIBFTDI_VER && mkdir -p build && cd build &&
   emcmake cmake .. -DCMAKE_INSTALL_PREFIX="$P" -DCMAKE_BUILD_TYPE=Release \
     -DSTATICLIBS=ON -DBUILD_SHARED_LIBS=OFF -DFTDIPP=OFF -DFTDI_EEPROM=OFF -DEXAMPLES=OFF -DPYTHON_BINDINGS=OFF \
     -DLINK_PYTHON_LIBRARY=OFF -DDOCUMENTATION=OFF -DBUILD_TESTS=OFF \
     -DLIBUSB_INCLUDE_DIR="$P/include/libusb-1.0" -DLIBUSB_LIBRARIES="$P/lib/libusb-1.0.a" &&
   emmake make -j"$(nproc)" ftdi1-static && emmake make install || true)
  # some libftdi1 versions install only the shared target: copy the static one
  [ -f "$P/lib/libftdi1.a" ] || cp "$(find libftdi1-$LIBFTDI_VER/build -name 'libftdi1.a' | head -1)" "$P/lib/"
  mkdir -p "$P/include/libftdi1" && cp libftdi1-$LIBFTDI_VER/src/ftdi.h "$P/include/libftdi1/"
  cat > "$P/lib/pkgconfig/libftdi1.pc" <<EOF
prefix=$P
libdir=\${prefix}/lib
includedir=\${prefix}/include
Name: libftdi1
Description: libftdi1 (static, emscripten)
Version: $LIBFTDI_VER
Requires: libusb-1.0
Libs: -L\${libdir} -lftdi1
Cflags: -I\${includedir}/libftdi1
EOF
fi

# ---- zlib (openFPGALoader reads .gz bitstreams) ----
if [ ! -f "$P/lib/libz.a" ]; then
  rm -rf zlib-1.3.1 && curl -fsSL https://github.com/madler/zlib/releases/download/v1.3.1/zlib-1.3.1.tar.gz | tar xz
  (cd zlib-1.3.1 && emconfigure ./configure --prefix="$P" --static && emmake make -j"$(nproc)" install)
fi

# ---- openFPGALoader: FTDI cables and Gowin only ----
# Keep the final Asyncify link at -O1: optimizing the exception-enabled
# module at Release's default -O3 can dominate the browser build time.
rm -rf openFPGALoader && git clone --depth 1 -b "$OFL_TAG" https://github.com/trabucayre/openFPGALoader.git
# Backport the GW2A SPI read buffer sizing from openFPGALoader 67f5defc.
git -C openFPGALoader apply "$SCRIPT_DIR/openfpgaloader-gw2a-spi-bounds.patch"
cd openFPGALoader && mkdir -p build && cd build
emcmake cmake .. -DCMAKE_BUILD_TYPE=Release -DBUILD_STATIC=ON -DENABLE_UDEV=OFF -DENABLE_USB_SCAN=OFF \
  -DENABLE_CABLE_ALL=OFF -DENABLE_FTDI_BASED_CABLE=ON -DENABLE_CMSISDAP=OFF -DENABLE_LIBGPIOD=OFF \
  -DENABLE_REMOTEBITBANG=OFF -DENABLE_XILINX_VIRTUAL_CABLE_CLIENT=OFF -DENABLE_XILINX_VIRTUAL_CABLE_SERVER=OFF \
  -DENABLE_VENDORS_ALL=OFF -DENABLE_GOWIN_SUPPORT=ON -DZLIB_ROOT="$P" \
  -DCMAKE_CXX_FLAGS="-fexceptions" \
  -DCMAKE_EXE_LINKER_FLAGS="$COMMON_LDFLAGS -O1 -fexceptions -sASYNCIFY_STACK_SIZE=65536 \
     -sMODULARIZE=1 -sEXPORT_NAME=OpenFPGALoader -sINVOKE_RUN=0 -sENVIRONMENT=web,worker \
     -sEXPORTED_FUNCTIONS=_main,_malloc,_free -sEXPORTED_RUNTIME_METHODS=FS,ccall -sFORCE_FILESYSTEM=1"
emmake make -j"$(nproc)" openFPGALoader
cp openFPGALoader.js "$OUT/openfpgaloader.js"
cp openFPGALoader.wasm "$OUT/openfpgaloader.wasm"
ls -la "$OUT"
