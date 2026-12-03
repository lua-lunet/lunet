#!/usr/bin/env bash
set -euo pipefail

# 1.0.22, not 1.0.21: 1.0.21's crypto_ipcrypt/ipcrypt_armcrypto.c does not
# compile on aarch64 with GCC. BYTESHL128 feeds a vextq_s8() result to
# vreinterpretq_u64_u8(), and pfx_shift_left() assigns uint8x16_t values to
# uint64x2_t locals. Clang accepts both (lax NEON vector conversions), GCC
# rejects them, so the arm64 CI leg died in "Install Dependencies (Linux)".
# Upstream fixed both in 1.0.22 (u8 intrinsics throughout).
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
VERSION="1.0.22"
SHA256="adbdd8f16149e81ac6078a03aca6fc03b592b89ef7b5ed83841c086191be3349"
TARBALL="libsodium-${VERSION}.tar.gz"
URL="https://download.libsodium.org/libsodium/releases/${TARBALL}"
PREFIX="${SODIUM_PREFIX:-$ROOT/.tmp/libsodium}"
WORKDIR="${SODIUM_WORKDIR:-$ROOT/.tmp/libsodium-build}"
JOBS="${NPROC:-$(nproc 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null || echo 4)}"
mkdir -p "$PREFIX" "$WORKDIR"
PREFIX="$(cd "$PREFIX" && pwd)"
WORKDIR="$(cd "$WORKDIR" && pwd)"
MARKER="$PREFIX/.lunet-sodium-cache"
MANIFEST="$PREFIX/.lunet-sodium-sha256"
CACHE_INPUT="${VERSION}|${SHA256}|--enable-static|--disable-shared"

sha256() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" | awk '{print $1}'
    else
        shasum -a 256 "$1" | awk '{print $1}'
    fi
}

verify_checksums() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum --check --strict "$1"
    else
        shasum -a 256 --check "$1"
    fi
}

write_manifest() {
    find "$PREFIX" -type f ! -name '.lunet-sodium-cache' ! -name '.lunet-sodium-sha256' -print0 \
        | sort -z \
        | while IFS= read -r -d '' file; do
            printf '%s  %s\n' "$(sha256 "$file")" "${file#"$PREFIX"/}"
          done > "$MANIFEST"
}

valid_cache() {
    [[ -f "$PREFIX/lib/libsodium.a" && -f "$PREFIX/include/sodium.h" && -f "$PREFIX/lib/pkgconfig/libsodium.pc" ]] || return 1
    [[ -f "$MARKER" && "$(cat "$MARKER")" == "$CACHE_INPUT" ]] || return 1
    [[ -f "$MANIFEST" ]] || return 1
    (cd "$PREFIX" && verify_checksums "$MANIFEST" >/dev/null 2>&1)
}

if valid_cache; then
    echo "Using cached libsodium ${VERSION} at ${PREFIX}"
    echo "SODIUM_PREFIX=${PREFIX}"
    exit 0
fi

if [[ -e "$PREFIX" ]]; then
    invalid="${PREFIX}.invalid.$(date +%s)"
    echo "Invalidating stale libsodium cache: ${PREFIX} -> ${invalid}"
    mv "$PREFIX" "$invalid"
fi

mkdir -p "$WORKDIR" "$PREFIX"
cd "$WORKDIR"

echo "=== Building libsodium ${VERSION} from source: ${PREFIX} ==="
echo "  Downloading ${URL}"
curl --retry 5 --retry-delay 2 --retry-all-errors --max-time 120 -fsSL -o "$TARBALL" "$URL"
echo "${SHA256}  ${TARBALL}" | verify_checksums -

if [[ ! -d "libsodium-${VERSION}" ]]; then
    echo "  Extracting"
    tar xzf "$TARBALL"
fi

cd "libsodium-${VERSION}"

echo "  Configuring"
./configure \
    --enable-static \
    --disable-shared \
    --prefix="${PREFIX}" \
    > /dev/null

echo "  Building (${JOBS} jobs)"
make -j"${JOBS}" > /dev/null

echo "  Installing"
make install > /dev/null

printf '%s\n' "$CACHE_INPUT" > "$MARKER"
write_manifest

echo ""
echo "  libsodium ${VERSION} installed to ${PREFIX}"
echo "  Static archive: ${PREFIX}/lib/libsodium.a"
echo "  pkg-config:     ${PREFIX}/lib/pkgconfig/libsodium.pc"
echo "  SODIUM_PREFIX=${PREFIX}"
