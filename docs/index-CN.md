# Lunet 文档

<img class="lunet-banner lunet-banner-ayu" src="assets/banner-ayu.svg" alt="Lunet">
<img class="lunet-banner lunet-banner-light" src="assets/banner-light.svg" alt="Lunet">

Lunet 是构建于 libuv 之上、面向 LuaJIT 的高性能协程网络库。本站提供英文与简体中文的当前用户指南。

[English](index.md)

## 开始使用 Lunet

为你的平台下载自包含的[发布压缩包](https://github.com/lua-lunet/lunet/releases)，然后使用随包的 `lunet-run` 运行 Lua 应用：

```bash
curl -fsSLO https://github.com/lua-lunet/lunet/releases/latest/download/lunet-macos.tar.gz
tar -xzf lunet-macos.tar.gz
./lunet-run path/to/app.lua
```

Windows 用户请改为下载并解压 [`lunet-windows-amd64.zip`](https://github.com/lua-lunet/lunet/releases/latest/download/lunet-windows-amd64.zip)。压缩包内容、平台要求与扩展加载机制见[发布包布局](RELEASE-LAYOUT-CN.md)。

## 指南

| 主题 | 指南 |
|------|------|
| 设计与动机 | [概览](PHILOSOPHY-CN.md) |
| 将 Lunet 嵌入 C 应用 | [嵌入式集成](EMBEDDING-CN.md) |
| 从源码构建 Lunet | [从源码构建](XMAKE_INTEGRATION-CN.md) |
| 组织下游 xmake 项目 | [下游项目工作流](DOWNSTREAM_WORKFLOW-CN.md) |
| 构建 HTTP 服务器 | [HTTP 服务器](HTTP-CN.md) |
| 发起出站 HTTPS 请求 | [HTTP 客户端](HTTPC-CN.md) |
| 部署到边缘代理之后 | [安全架构](SECURITY_ARCHITECTURE-CN.md) |
| 加密 UDP 数据报 | [PAXE](PAXE-CN.md) |
| 使用加密原语 | [Security](CRYPTO_SECURITY-CN.md) |
| 签名令牌与编码 JWT | [加密与 JWT](CRYPTO_SECURITY-CN.md) |
| 覆盖编辑器类型提示 | [类型提示覆盖](TYPE_OVERRIDES-CN.md) |
| 添加项目徽章 | [徽章](BADGES-CN.md) |

## 文档格式

- [打印视图](print.html)
- [整本书的纯文本版](plain.txt)
- [LLM 发现清单](llms.txt)

## 项目

- [源码仓库](https://github.com/lua-lunet/lunet)
- [发布页](https://github.com/lua-lunet/lunet/releases)
- [示例](https://github.com/lua-lunet/lunet/tree/main/examples)
- [项目 README](https://github.com/lua-lunet/lunet/blob/main/README-CN.md)
