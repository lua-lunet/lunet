# Binary Release Layout

Each release publishes a platform-specific binary archive alongside the SDK:

- `lunet-linux-amd64.tar.gz`
- `lunet-linux-arm64.tar.gz`
- `lunet-macos.tar.gz`
- `lunet-windows-amd64.zip`

This archive is a self-contained deployment: extract it anywhere and run
`lunet-run` directly. No other installation steps are needed.

## Archive layout

```text
lunet-run                           # standalone executable (lunet-run.exe on Windows)
lunet.so                            # core shared library for require("lunet")
                                    #   (lunet.dll on Windows)
lunet/                              # extension modules
  httpc.so                          # HTTPS client (libcurl)
  sqlite3core.so / postgres.so      # DB driver shared libraries
  mysql.so                          #   (.dll on Windows)
  sqlite3.lua                       # sqlite3 loader (the binary registers
                                    #   as lunet.sqlite3core)
  postgres_tx.lua                  # DB transaction wrapper
  mysql_tx.lua
  http.lua                          # HTTP/1.1 request framing + responses,
                                    #   opt-in CORS (lunet.http)
  http_context.lua                  # per-request context object
                                    #   (lunet.http_context)
  http_router.lua                   # method+path router with :params and
                                    #   middleware (lunet.http_router)
  http_caps.lua                     # capability constants (lunet.http_caps)
  security.lua                      # crypto + JWT HS256 helpers
                                    #   (lunet.security)
  liblnt_shared.so                  # lnt_shared shared dictionary (Linux)
  liblnt_shared.dylib               #   (macOS)
  lnt_shared.dll                    #   (Windows)
  lnt_shared.lua                    # lnt_shared Lua FFI loader
  liblunet_jsonic.so                # jsonic streaming JSON decoder (Linux)
  liblunet_jsonic.dylib             #   (macOS)
  lunet_jsonic.dll                  #   (Windows)
  jsonic.lua                        # jsonic Lua FFI loader + encoder
  dkjson-encode-v2.10.lua           # ordered-JSON encoder (used by jsonic)
  liblunet_paxe.so                  # PAXE datagram encryption (Linux)
  liblunet_paxe.dylib               #   (macOS)
  lunet_paxe.dll                    #   (Windows)
  paxe.lua                          # PAXE Lua FFI loader
  liblunet_crypto.so                # libsodium-primitives cdylib (Linux):
  liblunet_crypto.dylib             #   SHA-256 / HMAC / randombytes /
  lunet_crypto.dll                  #   base64 / Argon2id (macOS .dylib,
                                    #   Windows .dll); loaded by the
                                    #   security.lua loader below
types/                              # LuaCATS type annotations (---@meta, documentation only)
  lunet.lua                         #   each has a Teal counterpart (*.d.tl)
  lunet/
    db.lua                          # unified DB backend
    fs.lua                          # filesystem operations
    httpc.lua                       # HTTPS client (libcurl)
    jsonic.lua                      # streaming JSON codec
    lnt_shared.lua                  # shared dictionary (LntSharedDict)
    mysql.lua                       # MySQL driver
    postgres.lua                    # PostgreSQL driver
    paxe.lua                        # AES-256-GCM encryption
    security.lua                    # crypto primitives + crypto + JWT HS256 helpers
    signal.lua                      # OS signal handling
    socket.lua                      # TCP socket operations
    sqlite3.lua                     # sqlite3 loader (binary: lunet.sqlite3core)
    udp.lua                         # UDP socket operations
*.md                                # bundled docs (see "Bundled documentation" below)
```

The `types/` directory contains LuaCATS `---@meta` annotations - pure
documentation with no runtime surface. These files declare parameter types,
return values, class shapes, and error conventions for every module listed
above. Place the directory in your editor's workspace library for completion
and signature help:

```json
{ "workspace.library": ["/path/to/lunet/types"] }
```

## Bundled documentation

The archive's top level includes every `docs/*.md` file (and its `-CN.md`
Chinese counterpart) from the repository, copied in by the release workflow
by default. This is a default-copy-with-exclusions rule, not an allow-list:
any new doc added under `docs/` is automatically bundled unless it is added
to the `DOC_EXCLUDES` list in `.github/workflows/build.yml`. The PAXE
protocol and Lua integration reference (`PAXE.md` / `PAXE-CN.md`) lives
under `docs/` precisely so it rides this rule.

Currently excluded from binary archives (internal-only or website-only
material that does not belong in a binary release):

- `CONTRIBUTING-INTERNALS.md` / `CONTRIBUTING-INTERNALS-CN.md` - C code
  conventions and debugging methodology for contributors working on the
  runtime itself.
- `BADGES.md` / `BADGES-CN.md` - README badge snippets for downstream
  projects.
- `EASY_MEMORY_REPORT.md` / `EASY_MEMORY_REPORT-CN.md` - EasyMem
  integration and memory-profiling report for the runtime's own builds.
- `WORKFLOW.md` / `WORKFLOW-CN.md` - developer workflow and xmake task
  reference for contributors building from source.
- `XMAKE_INTEGRATION.md` / `XMAKE_INTEGRATION-CN.md` - guide to building
  and embedding Lunet from source; the binary archive needs no build
  steps.
- `index.md` / `index-CN.md` / `SUMMARY.md` - mdBook landing pages and
  navigation for the hosted documentation site.

This does not apply to the SDK archives (`*-sdk.tar.gz` / `*-sdk.zip`), which
ship only `docs/EMBEDDING.md` / `docs/EMBEDDING-CN.md`, renamed to
`README.md` / `README-CN.md` - see [`docs/EMBEDDING.md`](EMBEDDING.md) for
the SDK layout.

## Release verification

Tagged releases publish in two stages: seven Unix/macOS assets first, then two
Windows assets. Before each stage, the release verifier checks the exact
filename set, SHA-256 checksums, sizes, GitHub digests, and the tagged commit
identity. The final gate requires all nine assets; a missing, duplicate, stale,
or mismatched asset fails the release closed.

## How extensions are loaded

`lunet-run` automatically adds `<executable_dir>/lunet/?.lua` to `package.path`
and `<executable_dir>/lunet/?.so` to `package.cpath` at startup (with correct
platform suffixes). This means the following work from any working directory
as long as the archive directory tree is preserved:

```lua
local cache = require("lunet.lnt_shared")
local json  = require("lunet.jsonic")
```

Each Lua loader (`lnt_shared.lua`, `jsonic.lua`) resolves its compiled library
relative to its own directory, so no manual configuration is required.

If you move the `.so`/`.dylib` files elsewhere, set the environment variable
that the corresponding loader checks:

| Extension  | Environment variable         |
|------------|------------------------------|
| lnt_shared | `LUNET_LNT_SHARED_LIB`       |
| jsonic     | `LUNET_JSONIC_LIB`           |
| security     | `LUNET_CRYPTO_LIB`                                 |
| paxe       | `LUNET_PAXE_LIB`             |

## Using extensions standalone (without lunet-run)

The extensions documented below export a stable C ABI and can be loaded
directly by any LuaJIT program via `ffi.load()`. The sections below document
the complete FFI API surface - cdef declarations, error codes, and value type
constants.

No header files are needed: the declarations below are written in LuaJIT FFI
cdef syntax and can be pasted directly into a `ffi.cdef[[...]]` block.

---

## lnt_shared - shared dictionary

Cross-platform (Linux / macOS / Windows). Provides an in-memory key-value
store backed by an anonymous shared region - `mmap(MAP_SHARED|MAP_ANONYMOUS)`
on Unix, a page-file-backed section (`CreateFileMappingA`/`MapViewOfFile`) on
Windows - with TTL-based expiry.

### FFI declarations

```lua
ffi.cdef[[
  /* Opaque dictionary handle */
  typedef void* ngx_shared_handle_t;

  /* Lifecycle */
  ngx_shared_handle_t ngx_shared_open(const char* name, uint64_t size_bytes);
  void                ngx_shared_close(ngx_shared_handle_t h);

  /* CRUD */
  int  ngx_shared_get(ngx_shared_handle_t h,
                      const uint8_t* key, size_t klen,
                      uint8_t** out_val, size_t* out_len, int* out_type);
  void ngx_shared_free_bytes(uint8_t* p, size_t len);

  int  ngx_shared_set(ngx_shared_handle_t h,
                      const uint8_t* key, size_t klen,
                      const uint8_t* val, size_t vlen,
                      int val_type, double ttl_secs);
  int  ngx_shared_add(ngx_shared_handle_t h,
                      const uint8_t* key, size_t klen,
                      const uint8_t* val, size_t vlen,
                      int val_type, double ttl_secs);
  int  ngx_shared_replace(ngx_shared_handle_t h,
                          const uint8_t* key, size_t klen,
                          const uint8_t* val, size_t vlen,
                          int val_type, double ttl_secs);
  int  ngx_shared_delete(ngx_shared_handle_t h,
                         const uint8_t* key, size_t klen);

  /* Numeric increment */
  int  ngx_shared_incr(ngx_shared_handle_t h,
                       const uint8_t* key, size_t klen,
                       double delta, double init, int has_init,
                       double ttl_secs, double* result);

  /* TTL management */
  int  ngx_shared_expire(ngx_shared_handle_t h,
                         const uint8_t* key, size_t klen,
                         double ttl_secs);
  int  ngx_shared_ttl(ngx_shared_handle_t h,
                      const uint8_t* key, size_t klen,
                      double* out_ttl);

  /* Bulk operations */
  void ngx_shared_flush_all(ngx_shared_handle_t h);
  int  ngx_shared_flush_expired(ngx_shared_handle_t h, int max);

  /* Stats */
  uint64_t ngx_shared_capacity(ngx_shared_handle_t h);
  uint64_t ngx_shared_free_space(ngx_shared_handle_t h);
]]
```

### Error codes

| Code | Constant                | Meaning               |
|------|-------------------------|-----------------------|
| `0`  | `NGX_SHARED_OK`         | Success               |
| `-1` | `NGX_SHARED_NOT_FOUND`  | Key not found         |
| `-2` | `NGX_SHARED_ERR_EXISTS` | Key already exists    |
| `-3` | `NGX_SHARED_ERR_NOMEM`  | Out of memory         |
| `-4` | `NGX_SHARED_ERR_TYPE`   | Value type mismatch   |
| `-5` | `NGX_SHARED_ERR_FULL`   | Hash table full       |
| `-6` | `NGX_SHARED_ERR_INVAL`  | Invalid argument      |

### Value types

| Constant | Value | Storage format              |
|----------|-------|-----------------------------|
| bytes    | `0`   | Raw bytes                   |
| f64      | `1`   | IEEE 754 double, LE         |
| bool     | `2`   | Single byte (0 or 1)        |

### Memory ownership

`ngx_shared_get` heap-allocates a buffer for the returned value. The caller
**must** free it with `ngx_shared_free_bytes(ptr, len)`. The Lua wrapper in
`lnt_shared.lua` handles this automatically; standalone FFI users must call
`free_bytes` themselves.

### Symbol naming

FFI symbols use the `ngx_shared_*` prefix (rather than `lnt_shared_*`). This
is a legacy name retained for ABI compatibility; the symbols are stable and
will not change.

### Minimal example (standalone FFI)

```lua
local ffi = require("ffi")
ffi.cdef[[ /* paste cdef block above */ ]]
local lib = ffi.load("./lunet/liblnt_shared.so")  -- or .dylib on macOS

local h = lib.ngx_shared_open("my_dict", 65536)
assert(h ~= nil)

-- Set a string value
local rc = lib.ngx_shared_set(h, "greeting", 8, "hello", 5, 0, 0)
assert(rc == 0)

-- Get it back
local out_val = ffi.new("uint8_t*[1]")
local out_len = ffi.new("size_t[1]")
local out_type = ffi.new("int[1]")
rc = lib.ngx_shared_get(h, "greeting", 8, out_val, out_len, out_type)
assert(rc == 0)
print(ffi.string(out_val[0], out_len[0]))  --> "hello"
lib.ngx_shared_free_bytes(out_val[0], out_len[0])

lib.ngx_shared_close(h)
```

---

## jsonic - streaming JSON codec

Cross-platform (Linux / macOS / Windows). Provides a streaming JSON decoder
(with an Lua-side encoder).

### FFI declarations

```lua
ffi.cdef[[
  int  lunet_jsonic_decode(const uint8_t* json, size_t len,
                           uint8_t** out, size_t* out_len);
  void lunet_jsonic_free_bytes(uint8_t* p, size_t len);
]]
```

### Error codes

| Code | Constant              | Meaning           |
|------|-----------------------|-------------------|
| `0`  | `JSONIC_OK`           | Success           |
| `-1` | `JSONIC_ERR_PARSE`    | Parse error       |
| `-2` | `JSONIC_ERR_INVAL`    | Invalid argument  |

### Binary wire format

`lunet_jsonic_decode` returns a binary encoding (not JSON text). The Lua
loader in `jsonic.lua` decodes this into Lua tables. Standalone FFI users
who want decoded Lua values should use the Lua wrapper rather than calling
the FFI directly - the binary format is internal to the codec pair.

### Memory ownership

Same as lnt_shared: `lunet_jsonic_decode` heap-allocates the output buffer;
the caller must free it with `lunet_jsonic_free_bytes`.

---

## lunet.security - crypto primitives (SHA-256 / HMAC / random / base64 / pwhash)

Cross-platform (Linux / macOS / Windows). The minimal libsodium primitive
surface of `lunet.security`, exposed from the standalone crypto cdylib
`liblunet_crypto`, which links the system libsodium like any other OS library.
The cdylib exports the seven `lunet_sodium_*` primitives plus
`lunet_crypto_last_error` (error messages) and `lunet_crypto_version`. The
full ABI promise, the Lua API and security notes are in
[`docs/CRYPTO_SECURITY.md`](CRYPTO_SECURITY.md).

### FFI declarations

```lua
ffi.cdef[[
  int lunet_sodium_sha256(const uint8_t* input, size_t input_len, uint8_t* out);
  int lunet_sodium_hmac_sha256(const uint8_t* input, size_t input_len,
                               const uint8_t* key, size_t key_len, uint8_t* out);
  int lunet_sodium_randombytes(uint8_t* out, size_t out_len);
  int lunet_sodium_pwhash_str(const uint8_t* passwd, size_t passwd_len,
                              unsigned long long opslimit, size_t memlimit,
                              uint8_t* out, size_t out_cap);
  int lunet_sodium_pwhash_str_verify(const uint8_t* hash, size_t hash_len,
                                     const uint8_t* passwd, size_t passwd_len);
  const uint8_t* lunet_crypto_last_error(size_t* len);
]]
```

### Error codes

| Code | Constant          | Meaning                                          |
|------|-------------------|--------------------------------------------------|
| `0`  | success           | `out` holds the digest/tag/random bytes          |
| `-2` | malformed argument| null pointer where bytes are required, or an HMAC key that is not exactly 32 bytes |
| `-1` | operational failure | libsodium initialisation failed                |

Output buffers are caller-owned: 32 bytes for the two hash outputs,
`out_len` bytes for random. `lunet_sodium_randombytes` with a zero length
is a successful no-op.

### Minimal example (standalone FFI)

```lua
local ffi = require("ffi")
ffi.cdef[[ /* paste cdef block above */ ]]
local lib = ffi.load("./lunet/liblunet_crypto.so")  -- or .dylib / lunet_crypto.dll

local out = ffi.new("uint8_t[32]")
assert(lib.lunet_sodium_sha256("abc", 3, out) == 0)
-- out now holds ba7816bf... (the FIPS 180-4 SHA-256 digest of "abc")
```

---

## Database drivers

The `.so`/`.dll` files in `lunet/` are loaded automatically by `require()`
when the corresponding Lua module is first accessed. Transaction wrappers
(`*_tx.lua`) are plain Lua modules that add `conn:begin()`, `conn:commit()`,
and `conn:rollback()` methods to the native driver connections.

---

## Platform notes

- **Linux (amd64 / arm64)**: All extensions are included. The archive is
  built on the Ubuntu 24.04 runner images and links against system `glibc`
  and `openssl`.
- **macOS (arm64)**: All extensions are included. The archive is built on
  the `macos-latest` GitHub runner (arm64).
- **Windows (amd64)**: All extensions are included. `lnt_shared` and
  `jsonic` build their cdylibs on the Windows runner (page-file-backed
  section and MSVC-linked Rust). Database drivers and transaction wrappers
  are shipped.

### Runtime dependencies

The release archives are **not** statically linked against their
dependencies. A binary-only consumer needs the runtime packages installed -
not the `-dev` variants.

**Debian/Ubuntu (Linux)**:

```sh
# Core (always needed)
apt-get install -y libluajit-5.1-2 libuv1 zlib1g

# Per driver you actually use - skip the ones you don't require()
apt-get install -y libcurl4          # lunet.httpc
apt-get install -y libpq5            # lunet.postgres (requires libpq CLIENT >= 17; server can be pg16+)
apt-get install -y libmariadb3       # lunet.mysql (provides libmysqlclient.so on Debian trixie)
apt-get install -y libsqlite3-0      # lunet.sqlite3
apt-get install -y libsodium23       # lunet.security
```

**macOS**:

```sh
# Core (always needed)
brew install luajit libuv

# Per driver you actually use
brew install libpq          # lunet.postgres (requires libpq CLIENT >= 17; server can be pg16+)
brew install mysql-client   # lunet.mysql
# sqlite3 uses the system lib - no extra package needed
brew install libsodium      # lunet.security
```

No unversioned-symlink gotcha on macOS; Homebrew already provides the
correct `*.dylib` names.

**Windows**: The release archive includes the vcpkg client libraries,
`sodium.dll`, and the MSVC runtime DLLs required by the shipped executable
and extensions. Extract it as a directory and run `lunet-run.exe` from there;
no build-machine vcpkg path or separate database/crypto DLL installation is
needed. Source builds still require the corresponding vcpkg runtime tree.
