-- lunet.security: libsodium primitives, HMAC-SHA-256 sign/verify,
-- base64url, JWT HS256.
--
-- The seven crypto primitives (one-shot SHA-256, one-shot HMAC-SHA-256,
-- randombytes, base64 encode/decode, Argon2id password hashing) are
-- loaded from the standalone crypto cdylib (liblunet_crypto) through the
-- LuaJIT FFI -- the same jsonic loader model as lunet.paxe and
-- lunet.jsonic. This module binds through the dylib HANDLE returned by
-- ffi.load below, never through ffi.C / RTLD_DEFAULT, so a user-owned
-- libsodium in the same process can never capture the lookup.
--
-- WHY THIS EXISTS: without it every consumer ships its own libsodium FFI
-- boilerplate (or loads a SECOND libsodium -- homebrew, distro -- with
-- dlsym(RTLD_DEFAULT) ambiguity).
--
-- ABI PROMISE (deliberately narrow): the lunet_sodium_* symbols below.
-- No wholesale export of the libsodium namespace -- the vendored sodium
-- version is not a public ABI promise, and a full export would be a
-- symbol-collision hazard with user-loaded sodiums. No streaming or
-- incremental variants; no keyring or guarded key memory.
--
-- ERROR CONVENTION: malformed arguments RAISE a Lua error (they are bugs
-- in the calling script); operational failures (libsodium could not be
-- initialised) return nil, message. TYPE CHECKS RUN HERE: by the time a
-- value crosses the FFI its Lua type is invisible to Rust, so this
-- module validates every argument before the call.
--
-- SECURITY BOUNDARY: stateless hashing crosses no secrets; the HMAC key
-- is ordinary Lua string data and DOES cross the FFI unguarded -- a
-- documented boundary.
--
-- KEY HANDLING: RFC 7518 HS256 -- the HMAC key is the raw secret
-- octets. hmac_sha256 (the primitive) fixes the key at 32 bytes and
-- refuses other lengths; crypto.sign composes HMAC-SHA-256 in pure Lua
-- (RFC 2104) on sha256 for any key length: a key longer than the
-- 64-byte block is hashed first, every other key is zero-padded to the
-- block exactly as HMAC pads. Tags are bit-identical to plain
-- HMAC-SHA-256 for every key length.

local ffi = require("ffi")
local bit = require("bit")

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
  int lunet_sodium_base64_encode(const uint8_t* input, size_t input_len,
                                 int variant, uint8_t* out, size_t out_cap);
  int lunet_sodium_base64_decode(const uint8_t* input, size_t input_len,
                                 int variant, uint8_t* out, size_t out_cap,
                                 size_t* written);
  const uint8_t* lunet_crypto_last_error(size_t* len);
]]

-- Return codes, mirroring src/lib.rs (the crypto cdylib's ABI).
local RC_OK = 0     -- success
local RC_OK_ABSENT = 1 -- informational: pwhash verification did not match
local RC_ERR = -1   -- operational failure -> nil, last_error()
local RC_INVAL = -2 -- malformed argument -> raise last_error()

-- Digest/tag size of both hash primitives (crypto_hash_sha256_BYTES and
-- crypto_auth_hmacsha256_BYTES are both 32 in every libsodium release).
local BYTES = 32

-- Find the crypto cdylib: environment override first, then this
-- loader's own directory and its cargo output tree, then the sibling
-- crypto crate's cargo output tree in a dev checkout. The returned
-- handle is what every symbol below binds through -- never ffi.C, never
-- a bare name.
local function find_lib()
  local env = os.getenv("LUNET_CRYPTO_LIB")
  if env and env ~= "" then return env end
  local suffix, prefix = "so", "lib"
  if package.config:sub(1, 1) == "\\" then
    -- Windows: the cdylib is lunet_crypto.dll (no "lib" prefix)
    suffix, prefix = "dll", ""
  else
    local ok_popen, uname = pcall(io.popen, "uname -s 2>/dev/null")
    if ok_popen and uname then
      local sys = uname:read("*l") or ""
      uname:close()
      if sys == "Darwin" then suffix = "dylib" end
    end
  end
  local script = debug.getinfo(2, "S").source
  -- Separator-agnostic split: Windows source paths may carry backslashes.
  local dir = script:match("^@(.+)[/\\][^/\\]+$") or "."
  for _, p in ipairs({
    dir .. "/target/release/" .. prefix .. "lunet_crypto." .. suffix,
    dir .. "/" .. prefix .. "lunet_crypto." .. suffix,
    dir .. "/../crypto/target/release/" .. prefix .. "lunet_crypto." .. suffix,
    dir .. "/../crypto/" .. prefix .. "lunet_crypto." .. suffix,
  }) do
    local f = io.open(p, "rb")
    if f then f:close(); return p end
  end
  error("lunet.security: cannot find " .. prefix .. "lunet_crypto." .. suffix, 3)
end

-- THE dylib handle: every primitive binds through it, so the lookup can
-- never be captured by a user-loaded libsodium in the same process.
local C = ffi.load(find_lib())

local len_box = ffi.new("size_t[1]")

local function last_error()
  local p = C.lunet_crypto_last_error(len_box)
  if p == nil then return "lunet.security: unknown error" end
  return ffi.string(p, tonumber(len_box[0]))
end

local function check_string(v, name)
  if type(v) ~= "string" then
    error(("bad argument '%s' (string expected, got %s)"):format(name, type(v)), 3)
  end
  return v
end

local function check_count(v, name)
  if type(v) ~= "number" or v ~= v or v % 1 ~= 0 or v < 0 then
    error(("bad argument '%s' (expected a non-negative integer, got %s)")
      :format(name, tostring(v)), 3)
  end
  return v
end

local M = {}
M.crypto = {}
M.jwt = {}

local crypto = M.crypto
local jwt = M.jwt

local BLOCK_BYTES = 64

local jsonic_mod
local function claims_json()
  if not jsonic_mod then
    local ok, mod = pcall(require, "lunet.jsonic")
    if not ok then
      error("lunet.security: jwt claims need lunet.jsonic, which could not be loaded: "
        .. tostring(mod), 2)
    end
    jsonic_mod = mod
  end
  return jsonic_mod
end

-- Constant-time equality; the loop count is fixed by the tag length.
local function ct_equal(a, b)
  local diff = 0
  for i = 1, #a do
    diff = bit.bor(diff, bit.bxor(a:byte(i), b:byte(i)))
  end
  return diff == 0
end

--- Digest size in bytes of both `sha256` and `hmac_sha256` outputs (32).
--- Read from this loader's allocation, which the Rust side writes with
--- the linked library's digest -- the constant can never drift.
M.BYTES = BYTES

--- One-shot SHA-256. Returns the raw 32-byte digest as a string.
--- Malformed arguments raise; an operational failure (libsodium init)
--- returns nil, message.
---@param data string Data to hash
---@return string|nil digest 32 raw bytes, nil plus a message on operational failure
---@return string|nil error Set only on operational failure
---@usage
---```lua
---local security = require("lunet.security")
---local d = security.sha256("abc")
---```
function M.sha256(data)
  data = check_string(data, "data")
  local out = ffi.new("uint8_t[?]", BYTES)
  local rc = C.lunet_sodium_sha256(data, #data, out)
  if rc == RC_INVAL then error(last_error(), 2) end
  if rc ~= RC_OK then return nil, last_error() end
  return ffi.string(out, BYTES)
end

--- One-shot HMAC-SHA-256 -- the JWT HS256 primitive. `key` must be
--- exactly 32 bytes (libsodium's fixed HMAC-SHA-256 key size; a wrong
--- length raises). Returns the raw 32-byte tag as a string.
---
--- SECURITY: the key crosses the FFI as ordinary Lua string data --
--- unguarded. For arbitrary-length keys use `crypto.sign`, which
--- composes plain HMAC-SHA-256 per RFC 2104 for any key length.
---@param data string Data to authenticate
---@param key string Exactly 32 bytes
---@return string|nil tag 32 raw bytes, nil plus a message on operational failure
---@return string|nil error Set only on operational failure
---@usage
---```lua
---local security = require("lunet.security")
---local sig = security.hmac_sha256(payload, key32)
---```
function M.hmac_sha256(data, key)
  data = check_string(data, "data")
  key = check_string(key, "key")
  local out = ffi.new("uint8_t[?]", BYTES)
  local rc = C.lunet_sodium_hmac_sha256(data, #data, key, #key, out)
  if rc == RC_INVAL then error(last_error(), 2) end
  if rc ~= RC_OK then return nil, last_error() end
  return ffi.string(out, BYTES)
end

--- Draw `n` unpredictable bytes from the cdylib's CSPRNG. `n` is a
--- non-negative integer; 0 returns the empty string. Returns the raw
--- bytes as a string.
---@param n integer Number of bytes to draw
---@return string|nil bytes n raw bytes, nil plus a message on operational failure
---@return string|nil error Set only on operational failure
---@usage
---```lua
---local security = require("lunet.security")
---local nonce = security.random(12)
---```
function M.random(n)
  n = check_count(n, "n")
  if n == 0 then return "" end
  local out = ffi.new("uint8_t[?]", n)
  local rc = C.lunet_sodium_randombytes(out, n)
  if rc == RC_INVAL then error(last_error(), 2) end
  if rc ~= RC_OK then return nil, last_error() end
  return ffi.string(out, n)
end

--- Base64 variant selection. The values are libsodium's own macro
--- values, mirrored here and in the Rust constants.
--- URLSAFE_NO_PADDING (7) is the JWT profile: tokens travel in headers
--- and never carry `=`.
M.BASE64_VARIANT_ORIGINAL = 1
M.BASE64_VARIANT_ORIGINAL_NO_PADDING = 3
M.BASE64_VARIANT_URLSAFE = 5
M.BASE64_VARIANT_URLSAFE_NO_PADDING = 7

--- Encoded length of `n` raw bytes under ANY variant, NUL included: the
--- linked library's `sodium_base64_ENCODE_LEN` formula. The 4-byte slack
--- covers the per-group padding maximum across all variants.
local function base64_encoded_len(n)
  return math.floor(n / 3) * 4 + 5
end

--- Decoded upper bound of `n` encoded bytes under ANY variant: every 4
--- encoded characters carry at most 3 raw bytes, plus headroom for the
--- trailing group.
local function base64_decoded_len(n)
  return (math.floor(n / 4) + 1) * 3
end

local function check_variant(v, name)
  check_count(v, name)
  if v ~= M.BASE64_VARIANT_ORIGINAL and
     v ~= M.BASE64_VARIANT_ORIGINAL_NO_PADDING and
     v ~= M.BASE64_VARIANT_URLSAFE and
     v ~= M.BASE64_VARIANT_URLSAFE_NO_PADDING then
    error(("bad argument '%s' (unknown base64 variant %d)"):format(name, v), 3)
  end
  return v
end

--- Encode `data` with the linked library's own base64 under `variant`
--- (one of the BASE64_VARIANT_* constants above; an unknown variant
--- raises -- a bug in the calling script). URLSAFE_NO_PADDING is the JWT
--- profile. Returns the encoded text.
---
--- SECURITY: base64 crosses no secrets -- a plain, stateless transform;
--- bytes that are secret remain secret while encoded.
---@param data string Bytes to encode
---@param variant integer One of the BASE64_VARIANT_* constants
---@return string|nil b64 Encoded text, nil plus a message on operational failure
---@return string|nil error Set only on operational failure
---@usage
---```lua
---local security = require("lunet.security")
---local b64 = security.base64_encode(data, security.BASE64_VARIANT_URLSAFE_NO_PADDING)
---```
function M.base64_encode(data, variant)
  data = check_string(data, "data")
  variant = check_variant(variant, "variant")
  local needed = base64_encoded_len(#data)
  local out = ffi.new("uint8_t[?]", needed)
  local rc = C.lunet_sodium_base64_encode(data, #data, variant, out, needed)
  if rc == RC_INVAL then error(last_error(), 2) end
  if rc ~= RC_OK then return nil, last_error() end
  return ffi.string(out)
end

--- Decode base64 back to bytes with the linked library's own transform
--- under the same `variant` selection. Decode failures -- malformed input
--- for the variant, unknown variant, or trailing garbage after the
--- payload -- raise with the library's own diagnostic (a bug in the
--- calling script). Returns the decoded bytes; the result is binary, so
--- length -- not a NUL -- says where it ends.
---@param data string Encoded text
---@param variant integer One of the BASE64_VARIANT_* constants
---@return string|nil bytes Decoded bytes, nil plus a message on operational failure
---@return string|nil error Set only on operational failure
---@usage
---```lua
---local security = require("lunet.security")
---local bin = security.base64_decode(token, security.BASE64_VARIANT_URLSAFE_NO_PADDING)
---```
function M.base64_decode(data, variant)
  data = check_string(data, "data")
  variant = check_variant(variant, "variant")
  if #data == 0 then return "" end
  local out = ffi.new("uint8_t[?]", base64_decoded_len(#data))
  local written = ffi.new("size_t[1]")
  local rc = C.lunet_sodium_base64_decode(data, #data, variant, out,
    base64_decoded_len(#data), written)
  if rc == RC_INVAL then error(last_error(), 2) end
  if rc ~= RC_OK then return nil, last_error() end
  return ffi.string(out, tonumber(written[0]))
end

local PWHASH_DEFAULTS = { opslimit = 2, memlimit = 67108864 }

--- Argon2id password hashing (libsodium crypto_pwhash_str). Hashes
--- `password` with the interactive limits by default; `opts` may
--- override `opslimit` and/or `memlimit` (bytes). Unknown opts keys,
--- wrong types and malformed arguments raise; an operational failure
--- returns nil plus message. The salt is embedded in the returned
--- self-describing string.
---@param password string Password to hash
---@param opts table|nil Optional overrides: `opslimit` (default 2),
---   `memlimit` (default 67108864 bytes)
---@return string|nil hash Self-describing Argon2id hash string
---@return string|nil error Set only on operational failure
function M.pwhash_str(password, opts)
  password = check_string(password, "password")
  if opts == nil then opts = {} end
  if type(opts) ~= "table" then
    error(("bad argument 'opts' (table expected, got %s)"):format(type(opts)), 2)
  end
  local opslimit = opts.opslimit
  if opslimit == nil then opslimit = PWHASH_DEFAULTS.opslimit end
  local memlimit = opts.memlimit
  if memlimit == nil then memlimit = PWHASH_DEFAULTS.memlimit end
  for k, _ in pairs(opts) do
    if k ~= "opslimit" and k ~= "memlimit" then
      error(("bad argument 'opts' (unknown option '%s')"):format(k), 2)
    end
  end
  opslimit = check_count(opslimit, "opts.opslimit")
  memlimit = check_count(memlimit, "opts.memlimit")
  local need = 128
  local out = ffi.new("uint8_t[?]", need)
  local rc = C.lunet_sodium_pwhash_str(password, #password, opslimit,
    memlimit, out, need)
  if rc == RC_INVAL then error(last_error(), 2) end
  if rc ~= RC_OK then return nil, last_error() end
  return ffi.string(out)
end

--- Verify `password` against a self-describing Argon2id hash string.
--- Returns true on match, false on mismatch or malformed hash. Malformed
--- arguments raise; an operational failure returns nil, message.
---@param password string Password to verify
---@param hash string Self-describing hash string
---@return boolean|nil ok True on match, false on mismatch, nil on operational failure
---@return string|nil error Set only on operational failure
function M.pwhash_str_verify(password, hash)
  password = check_string(password, "password")
  hash = check_string(hash, "hash")
  local rc = C.lunet_sodium_pwhash_str_verify(hash, #hash, password, #password)
  if rc == RC_INVAL then error(last_error(), 2) end
  if rc == RC_ERR then return nil, last_error() end
  return rc == RC_OK
end

-- RFC 2104 HMAC-SHA-256 over the raw key octets (see the header note).
-- Returns the raw 32-byte tag, or nil plus a message on operational
-- failure -- crypto.sign's and jwt's shared authority.
local function hmac_sha256(data, key)
  if #key > BLOCK_BYTES then
    local reduced, err = M.sha256(key)
    if not reduced then return nil, err end
    key = reduced
  end
  local inner, outer = {}, {}
  for i = 1, BLOCK_BYTES do
    local b = i <= #key and key:byte(i) or 0
    inner[i] = string.char(bit.bxor(b, 0x36))
    outer[i] = string.char(bit.bxor(b, 0x5c))
  end
  local digest, derr = M.sha256(table.concat(inner) .. data)
  if not digest then return nil, derr end
  return M.sha256(table.concat(outer) .. digest)
end

---HMAC-SHA-256 over the raw secret octets, composed per RFC 2104 on
---the existing lunet.security.sha256 primitive. Malformed arguments
---raise; an operational failure (libsodium init) returns nil, message.
---@param data string Data to authenticate
---@param key string Non-empty secret key
---@return string|nil tag 32 raw tag bytes, nil plus a message on operational failure
---@return string|nil error Set only on operational failure
---@usage
---```lua
---local security = require("lunet.security")
---local tag = security.crypto.sign("payload", secret)
---```
function crypto.sign(data, key)
  data = check_string(data, "data")
  key = check_string(key, "key")
  if #key == 0 then
    error("bad argument 'key' (must be a non-empty string)", 2)
  end
  return hmac_sha256(data, key)
end

---Verify the HMAC-SHA-256 tag of `data` under `key` in constant time.
---Malformed arguments raise; an operational failure (libsodium init)
---is re-raised rather than silently reported as a bad signature.
---@param data string Data that was signed
---@param key string Non-empty secret key (as passed to sign)
---@param sig string The 32-byte tag to check
---@return boolean ok True when the tag matches
---@usage
---```lua
---local security = require("lunet.security")
---assert(security.crypto.verify("payload", secret, tag))
---```
function crypto.verify(data, key, sig)
  data = check_string(data, "data")
  key = check_string(key, "key")
  sig = check_string(sig, "sig")
  if #key == 0 then
    error("bad argument 'key' (must be a non-empty string)", 2)
  end
  local tag, err = crypto.sign(data, key)
  if not tag then error(err, 2) end
  if #sig ~= #tag then return false end
  return ct_equal(sig, tag)
end

---Encode `data` as unpadded base64url (the JWT profile) using the
---existing lunet.security URLSAFE base64 variant -- the URL-safe alphabet
---(- and _) with no = padding. Malformed arguments raise with the
---underlying library's diagnostic, like lunet.security itself.
---@param data string Bytes to encode
---@return string|nil b64 Encoded text, nil plus a message on operational failure
---@return string|nil error Set only on operational failure
---@usage
---```lua
---local security = require("lunet.security")
---local seg = security.crypto.b64url_encode('{"alg":"HS256"}')
---```
function crypto.b64url_encode(data)
  data = check_string(data, "data")
  return M.base64_encode(data, M.BASE64_VARIANT_URLSAFE_NO_PADDING)
end

---Decode unpadded base64url back to bytes using the existing
---lunet.security URLSAFE base64 variant. Malformed input raises with the
---underlying library's diagnostic (the same convention as
---lunet.security.base64_decode) -- jwt.decode converts that into its
---named "malformed" error because token bytes are untrusted input,
---while direct callers keep the raise.
---@param data string Encoded text
---@return string|nil bytes Decoded bytes, nil plus a message on operational failure
---@return string|nil error Set only on operational failure
---@usage
---```lua
---local security = require("lunet.security")
---local raw = security.crypto.b64url_decode("Zm9vYg")
---```
function crypto.b64url_decode(data)
  data = check_string(data, "data")
  return M.base64_decode(data, M.BASE64_VARIANT_URLSAFE_NO_PADDING)
end

-- ---------------------------------------------------------------------------
-- JWT (HS256)
-- ---------------------------------------------------------------------------

-- Named decode errors. The kind is the word after the module prefix, so
-- callers can match on it: malformed / sig / exp.
local ERR = {
  token = "lunet.security.jwt: malformed: token must be a non-empty string",
  shape = "lunet.security.jwt: malformed: expected header.payload.signature as three base64url segments",
  sig_b64 = "lunet.security.jwt: malformed: signature segment is not valid base64url",
  sig = "lunet.security.jwt: sig: signature verification failed",
  header_b64 = "lunet.security.jwt: malformed: header segment is not valid base64url",
  header = "lunet.security.jwt: malformed: header is not a JSON object",
  alg = "lunet.security.jwt: malformed: header alg is not HS256",
  payload_b64 = "lunet.security.jwt: malformed: payload segment is not valid base64url",
  payload = "lunet.security.jwt: malformed: payload is not a JSON object",
  exp_type = "lunet.security.jwt: malformed: exp claim is not a number",
  exp = "lunet.security.jwt: exp: token expired",
}

---Encode a JWT (HS256). The header is fixed at {alg="HS256",
---typ="JWT"} (encoded in a canonical byte order, so the header segment
---is always the same); the claims are the JSON of `payload` via
---lunet.jsonic. Signature verification is the decode-side twin, so a
---token from encode always round-trips through decode.
---
---exp handling: `opts.expires_in` (integer seconds) injects exp = now +
---expires_in on a COPY of the payload (never mutated); without it the
---payload passes through unchanged. A token without an exp claim never
---expires on decode.
---
---Malformed arguments raise (a nil payload, an empty secret); JSON
---encoding failures (cycles, unsupported types) raise from jsonic.
---@param payload table Claims table
---@param secret string Non-empty secret key
---@param opts table|nil Optional table; expires_in (integer seconds) injects the exp claim
---@return string|nil token The compact JWT, nil plus a message on operational failure
---@return string|nil error Set only on operational failure
---@usage
---```lua
---local security = require("lunet.security")
---local token = security.jwt.encode({ sub = "u1" }, secret, { expires_in = 3600 })
---```
function jwt.encode(payload, secret, opts)
  if type(payload) ~= "table" then
    error("bad argument 'payload' (table expected, got " .. type(payload) .. ")", 2)
  end
  secret = check_string(secret, "secret")
  if #secret == 0 then
    error("bad argument 'secret' (must be a non-empty string)", 2)
  end
  if opts ~= nil and type(opts) ~= "table" then
    error("bad argument 'opts' (table expected, got " .. type(opts) .. ")", 2)
  end
  local claims = payload
  if opts and opts.expires_in ~= nil then
    local ttl = opts.expires_in
    if type(ttl) ~= "number" or ttl ~= ttl or ttl % 1 ~= 0 or ttl <= 0 then
      error("bad argument 'opts' (expires_in must be a positive integer number of seconds)", 2)
    end
    claims = {}
    for k, v in pairs(payload) do claims[k] = v end
    claims.exp = os.time() + ttl
  end
  local json = claims_json()
  local header_b64 = crypto.b64url_encode(
    json.encode({ alg = "HS256", typ = "JWT" }, { keyorder = { "alg", "typ" } }))
  local payload_b64 = crypto.b64url_encode(json.encode(claims))
  local message = header_b64 .. "." .. payload_b64
  local sig, err = crypto.sign(message, secret)
  if not sig then return nil, err end
  return message .. "." .. crypto.b64url_encode(sig)
end

---Decode a JWT (HS256) and return its claims table. The token content
---is untrusted input, so every content failure is reported as nil plus
---an error string that names the kind of failure:
---
---  * malformed  --  not three dot-separated base64url segments, a segment
---    that does not decode, a header/payload that is not a JSON object,
---    a header whose alg is not HS256 (the alg-confusion defence: a
---    token is only ever accepted under the algorithm it was issued
---    with), or an exp claim that is not a number.
---  * sig  --  the signature over header.payload does not match, compared
---    in constant time.
---  * exp  --  the token carries an exp claim that is strictly before the
---    current time. A token without an exp claim never expires.
---
---The signature is verified before any JSON is parsed, so no byte of
---the token body influences anything but the bytes the MAC covers.
---Malformed ARGUMENTS (a non-string secret, an empty secret) raise --
---those are bugs in the calling script, not attacker input.
---@param token string The compact JWT (as produced by encode)
---@param secret string Non-empty secret key (as passed to encode)
---@return table|nil payload Claims table, nil plus an error string (malformed / sig / exp)
---@return string|nil error nil on success; otherwise names the failure
---@usage
---```lua
---local security = require("lunet.security")
---local claims, err = security.jwt.decode(token, secret)
---if not claims then return nil, err end
---```
function jwt.decode(token, secret)
  secret = check_string(secret, "secret")
  if #secret == 0 then
    error("bad argument 'secret' (must be a non-empty string)", 2)
  end
  if type(token) ~= "string" or #token == 0 then
    return nil, ERR.token
  end
  local header_b64, payload_b64, sig_b64 = token:match("^([^.]+)%.([^.]+)%.([^.]+)$")
  if not header_b64 then
    return nil, ERR.shape
  end
  local json = claims_json()

  local ok_sig, sig = pcall(crypto.b64url_decode, sig_b64)
  if not ok_sig then
    return nil, ERR.sig_b64
  end
  local message = header_b64 .. "." .. payload_b64
  local expected, serr = crypto.sign(message, secret)
  if not expected then return nil, serr end
  if #sig ~= #expected or not ct_equal(sig, expected) then
    return nil, ERR.sig
  end

  local ok_hb, header_json = pcall(crypto.b64url_decode, header_b64)
  if not ok_hb then
    return nil, ERR.header_b64
  end
  local ok_h, header = pcall(json.decode, header_json)
  if not ok_h or type(header) ~= "table" then
    return nil, ERR.header
  end
  if header.alg ~= "HS256" then
    return nil, ERR.alg
  end

  local ok_pb, payload_json = pcall(crypto.b64url_decode, payload_b64)
  if not ok_pb then
    return nil, ERR.payload_b64
  end
  local ok_p, claims = pcall(json.decode, payload_json)
  if not ok_p or type(claims) ~= "table" then
    return nil, ERR.payload
  end

  if claims.exp ~= nil then
    if type(claims.exp) ~= "number" then
      return nil, ERR.exp_type
    end
    if claims.exp < os.time() then
      return nil, ERR.exp
    end
  end
  return claims
end

--- Extract and verify a bearer token from an Authorization header:
--- match the scheme word (case-insensitive, one or more separator
--- spaces, trailing whitespace tolerated), then decode the token with
--- jwt.decode. This is the mechanism only: every failure maps to a
--- short kind word so each app keeps its own error messages, statuses
--- and fallback identities.
---
--- Returns the claims table and nil on success. On failure returns nil
--- plus a kind word:
---
---   * "missing" - the header is absent (nil) or the empty string
---   * "scheme" - a header was present, but no known scheme word
---     followed by a token
---   * the jwt.decode kinds: "malformed", "sig", "exp"
---
--- If decode ever returns a diagnostic that does not carry the module
--- error prefix, it is passed through unchanged rather than squashed.
--- Malformed arguments (a non-string, non-nil header; a bad secret)
--- raise - those are caller bugs, not attacker input.
---@param authorization string|nil The Authorization header value; nil means absent
---@param secret string Non-empty secret key (as passed to jwt.decode)
---@return table|nil claims The verified claims table, or nil on failure
---@return string|nil kind The failure kind word, or nil on success
---@usage
---```lua
---local claims, kind = security.jwt.bearer(auth_header, secret)
---if not claims then return nil, kind end
---```
function jwt.bearer(authorization, secret, schemes)
  secret = check_string(secret, "secret")
  if authorization == nil then
    return nil, "missing"
  end
  if type(authorization) ~= "string" then
    error(("bad argument 'authorization' (string expected, got %s)")
      :format(type(authorization)), 3)
  end
  if #authorization == 0 then
    return nil, "missing"
  end
  -- schemes is required: no default accepted set. A string pins one
  -- scheme; an array pins exactly those. Malformed input raises.
  if type(schemes) == "string" then
    schemes = { schemes }
  end
  if type(schemes) ~= "table" then
    error(("bad argument 'schemes' (string or an array of strings expected, got %s)")
      :format(type(schemes)), 3)
  end
  if #schemes == 0 then
    error("bad argument 'schemes' (must be a non-empty array of scheme words)", 3)
  end
  local accepted = {}
  for i, scheme in ipairs(schemes) do
    if type(scheme) ~= "string" then
      error(("bad argument 'schemes[%d]' (string expected, got %s)")
        :format(i, type(scheme)), 3)
    end
    accepted[scheme:lower()] = true
  end
  local scheme, token = authorization:match("^(%S+)%s+(%S+)%s*$")
  if not scheme or not accepted[scheme:lower()] then
    return nil, "scheme"
  end
  local claims, err = jwt.decode(token, secret)
  if claims then
    return claims, nil
  end
  local kind = err and err:match("^lunet%.security%.jwt:%s*([%a]+):")
  if kind then
    return nil, kind
  end
  return nil, err
end

return M
