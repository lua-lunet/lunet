# ext/paxe — AGENTS

`ext/paxe` is the **UDP transport** of the PAXE protocol. It is a wrapper around
https://github.com/lua-lunet/paxe-core and exists solely to carry the UDP
message exchange defined by that protocol.

## Scope rule (hard)

This directory contains **only** the UDP protocol logic: the cdylib build
(`Cargo.toml`, `src/`), the Lua loader (`paxe.lua`), and the docs that
describe the UDP transport. paxe-core is a cargo git dependency pinned to
a released tag, not a vendored tree.

It does NOT own, and must never absorb, the generic libsodium crypto surface
(SHA-256, HMAC-SHA-256, randombytes, base64, Argon2id password hashing, …).
Those primitives live in `lunet.security` (`ext/security`, over the
`liblunet_crypto` cdylib) and are shared by every consumer, not just the PAXE
datagram path. Do not add crypto primitives here, and do not re-introduce a
standalone crypto loader into this directory.

## References

- Protocol core: https://github.com/lua-lunet/paxe-core
- This directory's upstream mirror: https://github.com/lua-lunet/lunet/tree/main/ext/paxe
- Crypto surface: `ext/security/` via `liblunet_crypto` (moved out of here)
