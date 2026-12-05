#!/usr/bin/env bash
set -euo pipefail

LUAJIT_TAG="v2.1-20250117"
LUAROCKS_VERSION="3.13.0"
TEAL_VERSION="0.24.8-1"

usage() {
    echo "usage: $0 install|activate|validate <prefix>" >&2
    exit 2
}

write_config() {
    local prefix="$1"
    cat > "$prefix/config.lua" <<EOF
rocks_trees = { "$prefix/rocks" }
variables = {
    LUA_DIR = "$prefix",
    LUA_BINDIR = "$prefix/bin",
    LUA_INCDIR = "$prefix/include/luajit-2.1",
    LUA_LIBDIR = "$prefix/lib",
    LUA = "$prefix/bin/luajit"
}
EOF
}

validate() {
    local prefix="$1"
    [[ -x "$prefix/bin/luajit" ]] || return 1
    [[ -x "$prefix/bin/luarocks" ]] || return 1
    write_config "$prefix"
    eval "$(LUAROCKS_CONFIG="$prefix/config.lua" "$prefix/bin/luarocks" --lua-version=5.1 path)"
    "$prefix/bin/luajit" -e 'require("tl")'
    "$prefix/bin/luajit" -v
    LUAROCKS_CONFIG="$prefix/config.lua" "$prefix/bin/luarocks" --lua-version=5.1 show tl
}

activate() {
    local prefix="$1"
    validate "$prefix"
    if [[ -n "${GITHUB_PATH:-}" ]]; then
        printf '%s\n' "$prefix/bin" >> "$GITHUB_PATH"
    fi
    if [[ -n "${GITHUB_ENV:-}" ]]; then
        eval "$(LUAROCKS_CONFIG="$prefix/config.lua" "$prefix/bin/luarocks" --lua-version=5.1 path)"
        printf 'LUAROCKS_CONFIG=%s\n' "$prefix/config.lua" >> "$GITHUB_ENV"
        printf 'LUA_PATH=%s\n' "${LUA_PATH:-}" >> "$GITHUB_ENV"
        printf 'LUA_CPATH=%s\n' "${LUA_CPATH:-}" >> "$GITHUB_ENV"
    fi
}

install() {
    local prefix="$1"
    if validate "$prefix" 2>/dev/null; then
        echo "Release tooling already valid: $prefix"
        return
    fi
    if [[ -e "$prefix" ]]; then
        mv "$prefix" "$prefix-stale-$(date +%s)"
    fi

    if [[ "$(uname -s)" == "Darwin" && -z "${MACOSX_DEPLOYMENT_TARGET:-}" ]]; then
        MACOSX_DEPLOYMENT_TARGET="$(sw_vers -productVersion | awk -F. '{print $1 "." $2}')"
        export MACOSX_DEPLOYMENT_TARGET
    fi
    mkdir -p "$prefix" "$(dirname "$prefix")"
    local scratch
    scratch="$(mktemp -d "$(dirname "$prefix")/release-tools-src.XXXXXX")"

    git clone --depth 1 --branch "$LUAJIT_TAG" \
        https://github.com/openresty/luajit2.git "$scratch/luajit"
    make -C "$scratch/luajit" -j2
    make -C "$scratch/luajit" install PREFIX="$prefix"

    curl --max-time 120 -fsSL \
        "https://luarocks.org/releases/luarocks-${LUAROCKS_VERSION}.tar.gz" \
        -o "$scratch/luarocks.tar.gz"
    tar -C "$scratch" -xzf "$scratch/luarocks.tar.gz"
    (
        cd "$scratch/luarocks-${LUAROCKS_VERSION}"
        ./configure --prefix="$prefix" --with-lua="$prefix" --lua-version=5.1
        make -j2
        make install
    )

    write_config "$prefix"
    LUAROCKS_CONFIG="$prefix/config.lua" "$prefix/bin/luarocks" \
        --lua-version=5.1 install tl "$TEAL_VERSION"
    validate "$prefix"
}

[[ "$#" -eq 2 ]] || usage
mode="$1"
prefix="$(cd "$(dirname "$2")" 2>/dev/null && pwd)/$(basename "$2")"

case "$mode" in
    install) install "$prefix" ;;
    activate) activate "$prefix" ;;
    validate) validate "$prefix" ;;
    *) usage ;;
esac
