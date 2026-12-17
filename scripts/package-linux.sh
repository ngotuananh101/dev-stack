#!/usr/bin/env bash
set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"

cd "${ROOT_DIR}"

# Support Ayatana pkg-config fallback if extracted in /tmp
if [[ -d "/tmp/ayatana/root/usr/lib64/pkgconfig" ]]; then
  export PKG_CONFIG_PATH="/tmp/ayatana/root/usr/lib64/pkgconfig:${PKG_CONFIG_PATH}"
fi

echo "Collecting build metadata..."
dart run scripts/gen_build_info.dart

echo "Building DevStack for Linux..."
flutter build linux --release --dart-define-from-file=.dart_tool/build_info.json

mkdir -p dist

echo "Packaging into tarball..."
tar -czf dist/ponta-dev-stack-linux-x64.tar.gz -C build/linux/x64/release/bundle .
echo "Tarball complete: dist/ponta-dev-stack-linux-x64.tar.gz"

echo "Packaging into AppImage..."
APPDIR="build/AppDir"
rm -rf "${APPDIR}"
mkdir -p "${APPDIR}"

# Copy bundle contents
cp -r build/linux/x64/release/bundle/* "${APPDIR}/"

# Bundle Ayatana & dbusmenu shared libraries if available on host system
for libpath in /usr/lib64/libayatana* /usr/lib64/libdbusmenu* /usr/lib/x86_64-linux-gnu/libayatana* /usr/lib/x86_64-linux-gnu/libdbusmenu*; do
  if [[ -e "$libpath" ]]; then
    cp -P "$libpath" "${APPDIR}/lib/" 2>/dev/null || true
  fi
done

# Setup AppDir desktop & icon
cp assets/images/icon.png "${APPDIR}/com.ponta.dev_stack.png"
ln -sf com.ponta.dev_stack.png "${APPDIR}/.DirIcon"

cat << 'EOF' > "${APPDIR}/com.ponta.dev_stack.desktop"
[Desktop Entry]
Name=Ponta DevStack
Comment=Local development stack
Exec=dev_stack %U
Icon=com.ponta.dev_stack
Terminal=false
Type=Application
Categories=Development;
StartupWMClass=com.ponta.dev_stack
EOF

cat << 'EOF' > "${APPDIR}/AppRun"
#!/usr/bin/env bash
set -e
HERE="$(dirname "$(readlink -f "${0}")")"
export LD_LIBRARY_PATH="${HERE}/lib:${LD_LIBRARY_PATH}"
exec "${HERE}/dev_stack" "$@"
EOF
chmod +x "${APPDIR}/AppRun"

# Prefer an installed tool. Never run a preexisting executable from /tmp.
if command -v appimagetool >/dev/null 2>&1; then
  APPIMAGETOOL="appimagetool"
else
  echo "Downloading appimagetool..."
  APPIMAGETOOL_DIR="$(mktemp -d)"
  trap 'rm -rf -- "${APPIMAGETOOL_DIR}"' EXIT
  APPIMAGETOOL="${APPIMAGETOOL_DIR}/appimagetool-x86_64.AppImage"
  curl --disable --fail --show-error --location --proto '=https' --proto-redir '=https' \
    -o "${APPIMAGETOOL}" \
    https://github.com/AppImage/appimagetool/releases/download/continuous/appimagetool-x86_64.AppImage
  chmod +x "${APPIMAGETOOL}"
fi

OUTPUT_APPIMAGE="dist/ponta-dev-stack-linux-x64.AppImage"
rm -f "${OUTPUT_APPIMAGE}"

ARCH=x86_64 "${APPIMAGETOOL}" --appimage-extract-and-run --no-appstream "${APPDIR}" "${OUTPUT_APPIMAGE}"

# Also create symlink dev-stack-linux-x64.AppImage for convenience
ln -sf ponta-dev-stack-linux-x64.AppImage dist/dev-stack-linux-x64.AppImage

echo "AppImage complete: ${OUTPUT_APPIMAGE}"
