# Lunet Documentation

<img class="lunet-banner lunet-banner-ayu" src="assets/banner-ayu.svg" alt="Lunet">
<img class="lunet-banner lunet-banner-light" src="assets/banner-light.svg" alt="Lunet">

Lunet is a high-performance coroutine-based networking library for LuaJIT, built on libuv. This site contains the current user guides in English and Simplified Chinese.

[简体中文](index-CN.md)

## Start using Lunet

Download a self-contained [release archive](https://github.com/lua-lunet/lunet/releases) for your platform, then run a Lua application with the bundled `lunet-run`:

```bash
curl -fsSLO https://github.com/lua-lunet/lunet/releases/latest/download/lunet-macos.tar.gz
tar -xzf lunet-macos.tar.gz
./lunet-run path/to/app.lua
```

On Windows, download and unzip [`lunet-windows-amd64.zip`](https://github.com/lua-lunet/lunet/releases/latest/download/lunet-windows-amd64.zip) instead. See the [release layout](RELEASE-LAYOUT.md) for archive contents, platform requirements, and extension loading.

## Guides

| Topic | Guide |
|-------|-------|
| Design and motivation | [Overview](PHILOSOPHY.md) |
| Embed Lunet in a C application | [Embedding](EMBEDDING.md) |
| Build Lunet from source | [Build from source](XMAKE_INTEGRATION.md) |
| Structure a downstream xmake project | [Downstream workflow](DOWNSTREAM_WORKFLOW.md) |
| Build HTTP servers | [HTTP server](HTTP.md) |
| Make outbound HTTPS requests | [HTTP client](HTTPC.md) |
| Deploy behind an edge proxy | [Security architecture](SECURITY_ARCHITECTURE.md) |
| Encrypt UDP datagrams | [PAXE](PAXE.md) |
| Use crypto primitives | [Security](CRYPTO_SECURITY.md) |
| Sign tokens and encode JWTs | [Crypto and JWT](CRYPTO_SECURITY.md) |
| Override editor type hints | [Type overrides](TYPE_OVERRIDES.md) |
| Add project badges | [Badges](BADGES.md) |

## Documentation formats

- [Print view](print.html)
- [Whole book as plain text](plain.txt)
- [LLM discovery manifest](llms.txt)

## Project

- [Source repository](https://github.com/lua-lunet/lunet)
- [Releases](https://github.com/lua-lunet/lunet/releases)
- [Examples](https://github.com/lua-lunet/lunet/tree/main/examples)
- [Project README](https://github.com/lua-lunet/lunet/blob/main/README.md)
