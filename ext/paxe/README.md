# `lunet.paxe` — UDP transport of the PAXE protocol

`ext/paxe` is a wrapper around
[https://github.com/lua-lunet/paxe-core](https://github.com/lua-lunet/paxe-core).
The extension is **only** about the UDP transport of that protocol: sealing and
opening datagrams, per-socket UDP protection, and the counters that diagnose
drops. It is not a general crypto module.

The generic crypto primitives (SHA-256, HMAC-SHA-256, randombytes, base64,
and password hashing) live in `lunet.security` (`ext/security`) and are
**not** part of this transport. Do not grow this directory into a shadow
crypto surface — see `docs/CRYPTO_SECURITY.md` for the sanctioned growth
rule, which applies to the crypto extension, not here.

See `docs/PAXE.md` for the full Lua API and wire format.
