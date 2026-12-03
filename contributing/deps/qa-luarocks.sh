#!/usr/bin/env bash
set -euo pipefail

for arg in "$@"; do
    case "$arg" in
        --ci) ;;
        *) echo "Unknown argument: $arg" >&2; exit 1 ;;
    esac
done

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
LOCK="${QA_ROCKS_LOCK:-$ROOT/contributing/deps/qa-rocks.lock}"
MARKER="$HOME/.luarocks/.lunet-qa-cache"

if [[ ! -f "$LOCK" ]]; then
    echo "ERROR: QA rock lockfile not found: $LOCK" >&2
    exit 1
fi

LUAJIT_BIN=$(command -v luajit 2>/dev/null || true)
if [[ -z "$LUAJIT_BIN" ]]; then
    echo "ERROR: luajit not found on PATH. Install it first:" >&2
    echo "  macOS:   brew install luajit" >&2
    echo "  Debian:  sudo apt-get install luajit libluajit-5.1-dev" >&2
    exit 1
fi
LUAJIT_PREFIX="$(dirname "$(dirname "$LUAJIT_BIN")")"

if command -v sha256sum >/dev/null 2>&1; then
    LOCK_HASH=$(sha256sum "$LOCK" | awk '{print $1}')
else
    LOCK_HASH=$(shasum -a 256 "$LOCK" | awk '{print $1}')
fi

load_paths() {
    eval "$(luarocks --lua-version=5.1 --lua-dir="$LUAJIT_PREFIX" --local path)"
}

install_rock() {
    local name="$1" version="$2"
    echo "Installing $name $version against LuaJIT at $LUAJIT_PREFIX ..."
    luarocks --lua-version=5.1 --lua-dir="$LUAJIT_PREFIX" --local install "$name" "$version"
}

validate() {
    load_paths || return 1
    luajit -e 'require("busted.runner"); require("lfs")' || return 1
    "$HOME/.luarocks/bin/luacheck" --version || return 1
    "$HOME/.luarocks/bin/busted" --version || return 1
    "$HOME/.luarocks/bin/tl" --version || return 1
}

export_paths() {
    if [[ -n "${GITHUB_PATH:-}" ]]; then
        echo "$HOME/.luarocks/bin" >> "$GITHUB_PATH"
        echo "LUA_PATH=$LUA_PATH" >> "$GITHUB_ENV"
        echo "LUA_CPATH=$LUA_CPATH" >> "$GITHUB_ENV"
    else
        echo "Hint: add ~/.luarocks/bin to PATH if not already:"
        echo "  export PATH=\"\$HOME/.luarocks/bin:\$PATH\""
    fi
}

if [[ -f "$MARKER" ]] && [[ "$(cat "$MARKER")" == "$LOCK_HASH" ]]; then
    echo "Using cached Lua QA rocks ($LOCK_HASH)."
    if validate; then
        export_paths
        exit 0
    fi
    echo "Cached Lua QA rocks failed validation; reinstalling."
fi

while read -r name version; do
    [[ -z "$name" || "$name" == \#* ]] && continue
    install_rock "$name" "$version"
done < "$LOCK"

validate
mkdir -p "$HOME/.luarocks"
printf '%s\n' "$LOCK_HASH" > "$MARKER"
export_paths
