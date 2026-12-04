---@meta

---lunet.security  -  the libsodium primitives (SHA-256, HMAC-SHA-256,
---random, base64, Argon2id pwhash) plus HMAC-SHA-256 sign/verify,
---base64url, and JWT HS256.
---
---The primitives are libsodium's, reached through the FFI from the
---standalone cdylib `liblunet_crypto`; HMAC-SHA-256 for arbitrary key
---lengths is composed in Lua on `security.sha256` per RFC 2104, and
---claims JSON goes through lunet.jsonic.
---Requires liblunet_crypto at load time; lunet.jsonic is jwt-only and
---loaded on first use. See `docs/CRYPTO_SECURITY.md`.
---
---Error convention: malformed arguments raise (bugs in the calling
---script); operational failures (libsodium could not be initialised)
---return nil plus a message. Token CONTENT is untrusted input and
---jwt.decode reports it as nil plus an error string naming the failure
---kind: malformed / sig / exp.
---
---Key handling: RFC 7518 HS256  -  the HMAC key is the RAW secret
---octets. `hmac_sha256` (the primitive) fixes the key at 32 bytes;
---`crypto.sign` composes HMAC-SHA-256 per RFC 2104 on
---`security.sha256` for any key length (a key longer than the 64-byte
---block is hashed first, every other key is used as-is and zero-padded
---to the block, exactly as HMAC pads). Tags are bit-identical to plain
---HMAC-SHA-256 for every key length  -  a short secret never sees a
---subkey derivation.
local security = {}

---Digest/tag size in bytes of `sha256` and `hmac_sha256` outputs (32).
---@type integer
security.BYTES = nil

---One-shot SHA-256. Returns the raw 32-byte digest.
---Malformed arguments raise; an operational failure (libsodium init)
---returns nil, message.
---@param data string Data to hash
---@return string digest 32 raw bytes
---@return string|nil error Set only on operational failure
---@usage
---```lua
---local security = require("lunet.security")
---local d = security.sha256("abc")
---```
function security.sha256(data) end

---One-shot HMAC-SHA-256  -  the JWT HS256 primitive. `key` must be
---exactly 32 bytes (libsodium's fixed key size; a wrong length raises).
---The key crosses the FFI as ordinary Lua string data  -  unguarded.
---For arbitrary-length keys use `crypto.sign`.
---@param data string Data to authenticate
---@param key string Exactly 32 bytes
---@return string tag 32 raw bytes
---@return string|nil error Set only on operational failure
---@usage
---```lua
---local security = require("lunet.security")
---local sig = security.hmac_sha256(payload, key32)
---```
function security.hmac_sha256(data, key) end

---Draw `n` unpredictable bytes from the cdylib's CSPRNG. `n` is a
---non-negative integer; 0 returns the empty string.
---@param n integer Number of bytes to draw
---@return string bytes n raw bytes
---@return string|nil error Set only on operational failure
---@usage
---```lua
---local security = require("lunet.security")
---local nonce = security.random(12)
---```
function security.random(n) end

---Encode `data` to base64 with the linked library's own transform.
---`variant` selects the alphabet and padding policy from the
---`security.BASE64_VARIANT_*` constants. Malformed arguments (non-string
---data, unknown variant) raise; an operational failure returns
---nil, message.
---@param data string Bytes to encode
---@param variant integer One of the BASE64_VARIANT constants
---@return string b64 Encoded text
---@return string|nil error Set only on operational failure
---@usage
---```lua
---local security = require("lunet.security")
---local b64 = security.base64_encode(data, security.BASE64_VARIANT_URLSAFE_NO_PADDING)
---```
function security.base64_encode(data, variant) end

---Decode base64 back to bytes with the linked library's own transform.
---The URL-safe variants accept either padded or unpadded input, per the
---library. Malformed input or an unknown variant raises with the
---library's diagnostic. The result is binary: its length, not a NUL,
---says where it ends.
---@param data string Encoded text
---@param variant integer One of the BASE64_VARIANT constants
---@return string bytes Decoded bytes
---@return string|nil error Set only on operational failure
---@usage
---```lua
---local security = require("lunet.security")
---local bin = security.base64_decode(token, security.BASE64_VARIANT_URLSAFE_NO_PADDING)
---```
function security.base64_decode(data, variant) end

---Base64 variant selection for `base64_encode` / `base64_decode`, with
---values fixed by libsodium itself.
---@type integer
security.BASE64_VARIANT_ORIGINAL = nil

---@type integer
security.BASE64_VARIANT_ORIGINAL_NO_PADDING = nil

---@type integer
security.BASE64_VARIANT_URLSAFE = nil

---@type integer
security.BASE64_VARIANT_URLSAFE_NO_PADDING = nil

---Argon2id password hashing (interactive limits by default).
---@param password string
---@param opts table|nil
---@return string|nil hash
---@return string|nil error
function security.pwhash_str(password, opts) end

---Verify an Argon2id password hash.
---@param password string
---@param hash string
---@return boolean|nil ok
---@return string|nil error
function security.pwhash_str_verify(password, hash) end

---HMAC/base64url helpers.
---@class lunet.security.crypto
local crypto = {}

---HMAC-SHA-256 over the raw secret octets, composed per RFC 2104 on
---the existing lunet.security.sha256 primitive.
---
---`key` may be any non-empty string: the tag is plain HMAC-SHA-256
---over the raw key bytes for every length (RFC 7518 HS256). Malformed
---arguments raise; an operational failure (libsodium init) returns
---nil, message.
---@param data string Data to authenticate
---@param key string Non-empty secret key
---@return string tag 32 raw tag bytes
---@return string|nil error Set only on operational failure
---@usage
---```lua
---local security = require("lunet.security")
---local tag = security.crypto.sign("payload", secret)
---```
function crypto.sign(data, key) end

---Verify the HMAC-SHA-256 tag of `data` under `key` in constant time:
---computes the expected tag and compares it byte-by-byte through an
---accumulated XOR difference. A `sig` of any other length than 32
---bytes is simply false. Malformed arguments raise; an operational
---failure (libsodium init) is re-raised rather than silently reported
---as a bad signature.
---@param data string Data that was signed
---@param key string Non-empty secret key (as passed to sign)
---@param sig string The 32-byte tag to check
---@return boolean ok True when the tag matches
---@usage
---```lua
---local security = require("lunet.security")
---assert(security.crypto.verify("payload", secret, tag))
---```
function crypto.verify(data, key, sig) end

---Encode `data` as unpadded base64url (the JWT profile) using the
---existing lunet.security URLSAFE base64 variant  -  the URL-safe alphabet
---(- and _) with no = padding. Malformed arguments raise with the
---underlying library's diagnostic, like lunet.security itself.
---@param data string Bytes to encode
---@return string b64 Encoded text
---@return string|nil error Set only on operational failure
---@usage
---```lua
---local security = require("lunet.security")
---local seg = security.crypto.b64url_encode('{"alg":"HS256"}')
---```
function crypto.b64url_encode(data) end

---Decode unpadded base64url back to bytes using the existing
---lunet.security URLSAFE base64 variant. Malformed input raises with the
---underlying library's diagnostic (the same convention as
---lunet.security.base64_decode)  -  jwt.decode converts that into its
---named "malformed" error because token bytes are untrusted input,
---while direct callers keep the raise.
---@param data string Encoded text
---@return string bytes Decoded bytes
---@return string|nil error Set only on operational failure
---@usage
---```lua
---local security = require("lunet.security")
---local raw = security.crypto.b64url_decode("Zm9vYg")
---```
function crypto.b64url_decode(data) end

---JWT HS256 encode/decode over lunet.jsonic claims.
---@class lunet.security.jwt
local jwt = {}

---Encode a JWT (HS256). The header is fixed at {alg="HS256",
---typ="JWT"} (encoded in a canonical byte order, so the header segment
---is always the same); the claims are the JSON of `payload` via
---lunet.jsonic.
---
---exp handling: `opts.expires_in` (positive integer seconds) injects
---exp = now + expires_in on a COPY of the payload  -  the caller's table
---is never mutated, and an exp set this way wins over one already in
---the payload. Without expires_in the payload passes through
---unchanged, exp claim or not. A token without an exp claim never
---expires on decode.
---
---Malformed arguments raise (a nil payload, an empty secret); JSON
---encoding failures (cycles, unsupported types) raise from jsonic.
---@param payload table Claims table
---@param secret string Non-empty secret key
---@param opts table|nil Optional table; expires_in (integer seconds) injects the exp claim
---@return string token The compact JWT
---@return string|nil error Set only on operational failure
---@usage
---```lua
---local security = require("lunet.security")
---local token = security.jwt.encode({ sub = "u1" }, secret, { expires_in = 3600 })
---```
function jwt.encode(payload, secret, opts) end

---Decode a JWT (HS256) and return its claims table. The token content
---is untrusted input, so every content failure is reported as nil plus
---an error string that names the kind of failure: `malformed` (not
---three dot-separated base64url segments, a segment that does not
---decode, a header/payload that is not a JSON object, a header whose
---alg is not HS256, or an exp claim that is not a number), `sig` (the
---signature does not match, compared in constant time), or `exp` (the
---token carries an exp claim strictly before the current time; a token
---without exp never expires). The signature is verified before any
---JSON is parsed. Malformed ARGUMENTS (a non-string or empty secret)
---raise  -  those are bugs in the calling script, not attacker input.
---@param token string The compact JWT (as produced by encode)
---@param secret string Non-empty secret key (as passed to encode)
---@return table payload Claims table
---@return string|nil error nil on success; otherwise names the failure
---@usage
---```lua
---local security = require("lunet.security")
---local claims, err = security.jwt.decode(token, secret)
---if not claims then return nil, err end
---```
function jwt.decode(token, secret) end

---Extract a bearer token from an Authorization header and verify it.
---The mechanism only: matches the scheme word against the accepted set
---(case-insensitive, one or more separator spaces, trailing whitespace
---tolerated), then decodes with jwt.decode. Every failure maps to a
---short kind word so each app keeps its own error messages and
---statuses:
---
---   * "missing" - the header is absent (nil) or the empty string
---   * "scheme" - a header was present, but its scheme word is not in
---     the accepted set, or no token followed it
---   * the decode kinds: "malformed", "sig", "exp"
---
---`schemes` is required: a string or a non-empty array of strings naming
---the scheme words the caller accepts. There is no default set, because
---picking one silently is a policy decision that belongs to the app.
---Omitting it, or passing an empty array, a non-string entry, or a
---value that is neither a string nor an array of strings, raises -
---those are caller bugs, not attacker input.
---
---If decode ever returns a diagnostic without the module error prefix,
---it is passed through unchanged. Malformed arguments (a non-string,
---non-nil header; a bad secret) raise - caller bugs, not attacker
---input.
---@param authorization string|nil The Authorization header value; nil means absent
---@param secret string Non-empty secret key (as passed to jwt.decode)
---@param schemes string|string[] Non-empty string or array of accepted scheme words
---@return table|nil claims The verified claims table, or nil on failure
---@return string|nil kind The failure kind word, or nil on success
---@usage
---```lua
---local security = require("lunet.security")
---local claims, kind = security.jwt.bearer(auth_header, secret, "Token")
---if not claims then return nil, kind end
---```
function jwt.bearer(authorization, secret, schemes) end

---@type lunet.security.crypto
security.crypto = crypto

---@type lunet.security.jwt
security.jwt = jwt

return security
