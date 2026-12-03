#!/usr/bin/env bash
# Build the Windows installer and portable ZIP from Linux, no Windows needed.
#
#   sudo apt install cmake ninja-build mingw-w64 nsis zip python3-venv
#   installer/build-from-linux.sh            # version from CMakeLists.txt
#   installer/build-from-linux.sh 1.2.0      # or an explicit version
#
# Output: dist/MicroWork-Setup.exe, dist/MicroWork-Portable.zip, dist/SHA256SUMS-windows.txt
# Set MW_UPDATE_URL to the update.json URL to enable the launcher's auto-update.
# Downloads (once) Qt for Windows (MinGW) plus a matching Linux Qt for the
# build tools into $MW_WORK_DIR (default: build-win-cross/).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VERSION="${1:-$(sed -n 's/^set(MW_VERSION "\([0-9.]*\)".*/\1/p' "$ROOT/CMakeLists.txt")}"
QT_VERSION="${MW_QT_VERSION:-6.5.3}"   # Qt's MinGW build of 6.5 matches Ubuntu's MinGW runtime (msvcrt)
WORK="${MW_WORK_DIR:-$ROOT/build-win-cross}"
DIST="$ROOT/dist"
CXX=x86_64-w64-mingw32-g++-posix

for tool in cmake ninja "$CXX" makensis zip python3; do
  command -v "$tool" >/dev/null || { echo "Missing $tool (see the apt line at the top of this script)"; exit 1; }
done
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Version must look like 1.2.3, got '$VERSION'"; exit 1; }

mkdir -p "$WORK" "$DIST"
if [ ! -x "$WORK/venv/bin/aqt" ]; then
  python3 -m venv "$WORK/venv"
  "$WORK/venv/bin/pip" install --quiet aqtinstall
fi
WIN_QT="$WORK/qt/$QT_VERSION/mingw_64"
HOST_QT="$WORK/qt/$QT_VERSION/gcc_64"
[ -d "$WIN_QT" ]  || "$WORK/venv/bin/aqt" install-qt windows desktop "$QT_VERSION" win64_mingw --outputdir "$WORK/qt"
[ -d "$HOST_QT" ] || "$WORK/venv/bin/aqt" install-qt linux desktop "$QT_VERSION" gcc_64 --outputdir "$WORK/qt"

echo "==> Building MicroWork $VERSION for Windows"
cmake -S "$ROOT" -B "$WORK/build" -G Ninja -DCMAKE_BUILD_TYPE=Release \
      -DCMAKE_TOOLCHAIN_FILE="$ROOT/cmake/mingw-w64-cross.cmake" \
      -DCMAKE_PREFIX_PATH="$WIN_QT" -DQT_HOST_PATH="$HOST_QT" \
      -DMW_BUILD_TESTS=OFF -DMW_VERSION="$VERSION" \
      -DMW_UPDATE_URL="${MW_UPDATE_URL:-}" >/dev/null
cmake --build "$WORK/build"
x86_64-w64-mingw32-strip "$WORK/build/microwork.exe" "$WORK/build/microwork-launcher.exe"

echo "==> Collecting the runtime"
GCC_RT="$(dirname "$("$CXX" -print-file-name=libstdc++-6.dll)")"
PTHREAD_RT="$(dirname "$("$CXX" -print-file-name=libwinpthread-1.dll)")"
LC_ALL=C.UTF-8 python3 "$ROOT/installer/deploy_windows.py" \
  --exe "$WORK/build/microwork.exe" --exe "$WORK/build/microwork-launcher.exe" --qt "$WIN_QT" --host-qt "$HOST_QT" \
  --runtime "$GCC_RT" --runtime "$PTHREAD_RT" --runtime /usr/x86_64-w64-mingw32/lib \
  --out "$WORK/deploy"

echo "==> Packaging"
(cd "$ROOT/installer" && makensis -V2 -DVERSION="$VERSION" -DSOURCE_DIR="$WORK/deploy" \
                                  -DOUTFILE="$DIST/MicroWork-Setup.exe" MicroWork.nsi)
rm -f "$DIST/MicroWork-Portable.zip"
(cd "$WORK/deploy" && zip -qr9 "$DIST/MicroWork-Portable.zip" .)
(cd "$DIST" && sha256sum MicroWork-Setup.exe MicroWork-Portable.zip > SHA256SUMS-windows.txt)

ls -lh "$DIST"
