# 二进制发布包布局

每个发布版本都会与 SDK 一同发布按平台区分的二进制压缩包：

- `lunet-linux-amd64.tar.gz`
- `lunet-linux-arm64.tar.gz`
- `lunet-macos.tar.gz`
- `lunet-windows-amd64.zip`

这是一个自包含的部署包：解压到任意目录后直接运行 `lunet-run` 即可，无需其他
安装步骤。

## 压缩包布局

```text
lunet-run                           # 独立可执行文件（Windows 上为 lunet-run.exe）
lunet.so                            # 核心动态库，用于 require("lunet")
                                    #   （Windows 上为 lunet.dll）
lunet/                              # 扩展模块
  httpc.so                          # HTTPS 客户端（libcurl）
  sqlite3core.so / postgres.so      # 数据库驱动动态库
  mysql.so                          #   （Windows 上为 .dll）
  sqlite3.lua                       # sqlite3 加载器（二进制注册为
                                    #   lunet.sqlite3core）
  postgres_tx.lua                  # 数据库事务封装
  mysql_tx.lua
  http.lua                          # HTTP/1.1 请求解析 + 响应构建、可选 CORS
                                    #   （lunet.http）
  http_context.lua                  # 每请求上下文对象（lunet.http_context）
  http_router.lua                   # 带 :参数与方法中间件的方法+路径路由器
                                    #   （lunet.http_router）
  http_caps.lua                     # 能力常量（lunet.http_caps）
  security.lua                      # 加密 + JWT HS256 辅助模块
                                    #   （lunet.security）
  liblnt_shared.so                  # lnt_shared 共享字典（Linux）
  liblnt_shared.dylib               #   （macOS）
  lnt_shared.dll                    #   （Windows）
  lnt_shared.lua                    # lnt_shared Lua FFI 加载器
  liblunet_jsonic.so                # jsonic 流式 JSON 解码器（Linux）
  liblunet_jsonic.dylib             #   （macOS）
  lunet_jsonic.dll                  #   （Windows）
  jsonic.lua                        # jsonic Lua FFI 加载器 + 编码器
  dkjson-encode-v2.10.lua           # 有序 JSON 编码器（jsonic 依赖）
  liblunet_paxe.so                  # PAXE 数据报加密（Linux）
  liblunet_paxe.dylib               #   （macOS）
  lunet_paxe.dll                    #   （Windows）
  paxe.lua                          # PAXE Lua FFI 加载器
  liblunet_crypto.so                # libsodium 原语 cdylib（Linux）：
  liblunet_crypto.dylib             #   SHA-256 / HMAC / randombytes /
  lunet_crypto.dll                  #   base64 / Argon2id（macOS .dylib、
  sodium.lua                        #   Windows .dll）及其 lunet.sodium
                                    #   加载器
types/                              # LuaCATS 类型注解（---@meta，纯文档，无运行时代码）
  lunet.lua                         #   每个注解都有 Teal 对应文件（*.d.tl）
  lunet/
    db.lua                          # 统一数据库后端
    fs.lua                          # 文件系统操作
    httpc.lua                       # HTTPS 客户端（libcurl）
    jsonic.lua                      # 流式 JSON 编解码器
    lnt_shared.lua                  # 共享字典（LntSharedDict）
    mysql.lua                       # MySQL 驱动
    postgres.lua                    # PostgreSQL 驱动
    paxe.lua                        # AES-256-GCM 加密
    security.lua                    # 加密 + JWT HS256 辅助模块
    signal.lua                      # 操作系统信号处理
    socket.lua                      # TCP 套接字操作
    sodium.lua                      # SHA-256 / HMAC / random / base64 / pwhash
    sqlite3.lua                     # sqlite3 加载器（二进制：lunet.sqlite3core）
    udp.lua                         # UDP 套接字操作
*.md                                # 随包文档（见下文"随包文档"一节）
```

`types/` 目录包含 LuaCATS `---@meta` 注解 - 纯文档，无运行时代码。这些文件声明了
上述每个模块的参数类型、返回值、类结构和错误约定。将此目录放入编辑器的
workspace library 即可获得代码补全和签名提示：

```json
{ "workspace.library": ["/path/to/lunet/types"] }
```

## 随包文档

压缩包顶层默认包含仓库中每一个 `docs/*.md` 文件（以及对应的 `-CN.md` 中文
版本），由发布工作流自动复制。这是一条"默认全部复制、按需排除"的规则，而
不是白名单：在 `docs/` 下新增的任何文档都会被自动打包，除非将其加入
`.github/workflows/build.yml` 中的 `DOC_EXCLUDES` 列表。PAXE 协议与 Lua 集成
参考（`PAXE.md` / `PAXE-CN.md`）正是为此放在 `docs/` 下，随该规则一并打包。

当前从二进制压缩包中排除的文档（仅供内部使用或仅用于网站，不适合随二进制发布）：

- `CONTRIBUTING-INTERNALS.md` / `CONTRIBUTING-INTERNALS-CN.md` - 面向在
  运行时本身工作的贡献者的 C 代码约定与调试方法论。
- `BADGES.md` / `BADGES-CN.md` - 供下游项目 README 使用的徽标代码片段。
- `EASY_MEMORY_REPORT.md` / `EASY_MEMORY_REPORT-CN.md` - 面向运行时自身
  构建的 EasyMem 集成与内存分析报告。
- `WORKFLOW.md` / `WORKFLOW-CN.md` - 面向从源码构建的贡献者的开发工作流
  与 xmake 任务参考。
- `XMAKE_INTEGRATION.md` / `XMAKE_INTEGRATION-CN.md` - 从源码构建并嵌入
  Lunet 的指南；二进制压缩包无需任何构建步骤。
- `index.md` / `index-CN.md` / `SUMMARY.md` - 在线文档站点的 mdBook
  入口页与导航。

此规则不适用于 SDK 压缩包（`*-sdk.tar.gz` / `*-sdk.zip`），后者只随包携带
`docs/EMBEDDING.md` / `docs/EMBEDDING-CN.md`，并重命名为
`README.md` / `README-CN.md` - SDK 布局详见
[`docs/EMBEDDING-CN.md`](EMBEDDING-CN.md)。

## 发布验证

带标签的发布分两个阶段进行：先发布七个 Unix/macOS 资产，再发布两个 Windows
资产。每个阶段之前，发布验证器都会检查精确的文件名集合、SHA-256 校验和、
大小、GitHub 摘要以及标签对应的提交身份。最终门禁要求九个资产全部存在；
缺失、重复、过期或不匹配的资产都会使发布失败关闭。

## 扩展加载机制

`lunet-run` 启动时会自动将 `<可执行文件目录>/lunet/?.lua` 加入 `package.path`，
并将 `<可执行文件目录>/lunet/?.so` 加入 `package.cpath`（使用正确的平台后缀）。
这意味着只要保持压缩包的目录结构不变，以下代码可以从任意工作目录正常运行：

```lua
local cache = require("lunet.lnt_shared")
local json  = require("lunet.jsonic")
```

每个 Lua 加载器（`lnt_shared.lua`、`jsonic.lua`）会相对于自身所在目录解析
编译后的库文件，因此无需手动配置。

如果将 `.so`/`.dylib` 文件移动到其他位置，请设置对应加载器检查的环境变量：

| 扩展       | 环境变量                     |
|------------|------------------------------|
| lnt_shared | `LUNET_LNT_SHARED_LIB`       |
| jsonic     | `LUNET_JSONIC_LIB`           |
| sodium     | `LUNET_CRYPTO_LIB`                            |
| paxe       | `LUNET_PAXE_LIB`             |

## 独立使用扩展（不依赖 lunet-run）

以下章节记录的扩展都导出了稳定的 C ABI，任何 LuaJIT 程序都可以通过
`ffi.load()` 直接加载。内容包括完整的 FFI API 接口 - cdef 声明、错误码和
值类型常量。

无需头文件：以下声明使用 LuaJIT FFI cdef 语法编写，可以直接粘贴到
`ffi.cdef[[...]]` 块中使用。

---

## lnt_shared - 共享字典

跨平台（Linux / macOS / Windows）。基于匿名共享区域的内存键值存储 —— Unix 上
为 `mmap(MAP_SHARED|MAP_ANONYMOUS)`，Windows 上为页文件后备的 section
（`CreateFileMappingA`/`MapViewOfFile`）—— 支持 TTL 过期机制。

### FFI 声明

```lua
ffi.cdef[[
  /* 不透明字典句柄 */
  typedef void* ngx_shared_handle_t;

  /* 生命周期 */
  ngx_shared_handle_t ngx_shared_open(const char* name, uint64_t size_bytes);
  void                ngx_shared_close(ngx_shared_handle_t h);

  /* CRUD 操作 */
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

  /* 数值递增 */
  int  ngx_shared_incr(ngx_shared_handle_t h,
                       const uint8_t* key, size_t klen,
                       double delta, double init, int has_init,
                       double ttl_secs, double* result);

  /* TTL 管理 */
  int  ngx_shared_expire(ngx_shared_handle_t h,
                         const uint8_t* key, size_t klen,
                         double ttl_secs);
  int  ngx_shared_ttl(ngx_shared_handle_t h,
                      const uint8_t* key, size_t klen,
                      double* out_ttl);

  /* 批量操作 */
  void ngx_shared_flush_all(ngx_shared_handle_t h);
  int  ngx_shared_flush_expired(ngx_shared_handle_t h, int max);

  /* 统计 */
  uint64_t ngx_shared_capacity(ngx_shared_handle_t h);
  uint64_t ngx_shared_free_space(ngx_shared_handle_t h);
]]
```

### 错误码

| 代码  | 常量                     | 含义               |
|-------|--------------------------|---------------------|
| `0`   | `NGX_SHARED_OK`          | 成功               |
| `-1`  | `NGX_SHARED_NOT_FOUND`   | 键不存在           |
| `-2`  | `NGX_SHARED_ERR_EXISTS`  | 键已存在           |
| `-3`  | `NGX_SHARED_ERR_NOMEM`   | 内存不足           |
| `-4`  | `NGX_SHARED_ERR_TYPE`    | 值类型不匹配       |
| `-5`  | `NGX_SHARED_ERR_FULL`    | 哈希表已满         |
| `-6`  | `NGX_SHARED_ERR_INVAL`   | 参数无效           |

### 值类型

| 常量    | 值   | 存储格式                  |
|---------|------|---------------------------|
| bytes   | `0`  | 原始字节                  |
| f64     | `1`  | IEEE 754 双精度，小端序   |
| bool    | `2`  | 单字节（0 或 1）          |

### 内存所有权

`ngx_shared_get` 会在堆上分配一个缓冲区来存放返回值。调用者**必须**使用
`ngx_shared_free_bytes(ptr, len)` 释放该缓冲区。`lnt_shared.lua` 中的 Lua
封装层会自动处理释放；独立 FFI 用户需要自行调用 `free_bytes`。

### 符号命名

FFI 符号使用 `ngx_shared_*` 前缀（而非 `lnt_shared_*`）。这是为保持 ABI
兼容性而沿用的旧名；这些符号是稳定的，不会变更。

### 最小示例（独立 FFI）

```lua
local ffi = require("ffi")
ffi.cdef[[ /* 粘贴上方 cdef 块 */ ]]
local lib = ffi.load("./lunet/liblnt_shared.so")  -- macOS 上为 .dylib

local h = lib.ngx_shared_open("my_dict", 65536)
assert(h ~= nil)

-- 设置一个字符串值
local rc = lib.ngx_shared_set(h, "greeting", 8, "hello", 5, 0, 0)
assert(rc == 0)

-- 读取回来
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

## jsonic - 流式 JSON 编解码器

跨平台（Linux / macOS / Windows）。提供流式 JSON 解码器（搭配 Lua 端编码器）。

### FFI 声明

```lua
ffi.cdef[[
  int  lunet_jsonic_decode(const uint8_t* json, size_t len,
                           uint8_t** out, size_t* out_len);
  void lunet_jsonic_free_bytes(uint8_t* p, size_t len);
]]
```

### 错误码

| 代码  | 常量               | 含义           |
|-------|--------------------|----------------|
| `0`   | `JSONIC_OK`        | 成功           |
| `-1`  | `JSONIC_ERR_PARSE` | 解析错误       |
| `-2`  | `JSONIC_ERR_INVAL` | 参数无效       |

### 二进制传输格式

`lunet_jsonic_decode` 返回的是二进制编码（非 JSON 文本）。`jsonic.lua` 中的
Lua 加载器会将其解码为 Lua 表。需要解码后的 Lua 值的独立 FFI 用户应使用
Lua 封装层，而不是直接调用 FFI - 二进制格式属于编解码器内部实现。

### 内存所有权

与 lnt_shared 相同：`lunet_jsonic_decode` 在堆上分配输出缓冲区，调用者必须
使用 `lunet_jsonic_free_bytes` 释放。

---

## lunet.sodium - 加密原语（SHA-256 / HMAC / random / base64 / pwhash）

跨平台（Linux / macOS / Windows）。从独立的 crypto cdylib `liblunet_crypto` 导出的极简 libsodium 原语接口，该库像其他操作系统库一样链接系统 libsodium。导出面为七个 `lunet_sodium_*` 原语，外加用于错误消息的 `lunet_crypto_last_error` 与 `lunet_crypto_version`。完整的 ABI 承诺、Lua API 与安全说明见 [`docs/SODIUM-CN.md`](SODIUM-CN.md)。

### FFI 声明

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

### 错误码

| 代码 | 常量           | 含义                                            |
|------|----------------|-------------------------------------------------|
| `0`  | 成功           | `out` 中为摘要/标签/随机字节                     |
| `-2` | 畸形参数       | 在需要字节处传了空指针，或 HMAC 密钥不是恰好 32 字节 |
| `-1` | 操作性失败     | libsodium 初始化失败                             |

输出缓冲区归调用者所有：两个哈希输出为 32 字节，random 为 `out_len` 字节。
长度为 0 的 `lunet_sodium_randombytes` 是成功的空操作。

### 最小示例（独立 FFI）

```lua
local ffi = require("ffi")
ffi.cdef[[ /* 粘贴上面的 cdef 块 */ ]]
local lib = ffi.load("./lunet/liblunet_crypto.so")  -- 或 .dylib / lunet_crypto.dll

local out = ffi.new("uint8_t[32]")
assert(lib.lunet_sodium_sha256("abc", 3, out) == 0)
-- out 现在持有 ba7816bf...（"abc" 的 FIPS 180-4 SHA-256 摘要）
```

---

## 数据库驱动

`lunet/` 目录下的 `.so`/`.dll` 文件会在首次访问对应 Lua 模块时由 `require()`
自动加载。事务封装（`*_tx.lua`）是纯 Lua 模块，为原生驱动连接添加了
`conn:begin()`、`conn:commit()` 和 `conn:rollback()` 方法。

---

## 平台说明

- **Linux (amd64 / arm64)**：包含所有扩展。在 Ubuntu 24.04 runner 镜像上构建，
  链接系统 `glibc` 和 `openssl`。
- **macOS (arm64)**：包含所有扩展。在 `macos-latest` GitHub runner（arm64）
  上构建。
- **Windows (amd64)**：包含所有扩展。`lnt_shared` 与 `jsonic` 在 Windows
  runner 上构建其 cdylib（页文件后备 section 与 MSVC 链接的 Rust）。数据库
  驱动和事务封装正常提供。

### 运行时依赖

发布压缩包**并非**对其依赖完全静态链接。
纯二进制消费者需要安装运行时软件包 - 不是 `-dev` 变体。

**Debian/Ubuntu (Linux)**：

```sh
# 核心（始终需要）
apt-get install -y libluajit-5.1-2 libuv1 zlib1g

# 按你实际 require() 的驱动安装 - 不需要的可跳过
apt-get install -y libcurl4          # lunet.httpc
apt-get install -y libpq5            # lunet.postgres (requires libpq CLIENT >= 17; server can be pg16+)
apt-get install -y libmariadb3       # lunet.mysql（在 Debian trixie 上提供 libmysqlclient.so）
apt-get install -y libsqlite3-0      # lunet.sqlite3
apt-get install -y libsodium23       # lunet.sodium
```

**macOS**：

```sh
# 核心（始终需要）
brew install luajit libuv

# 按你实际使用的驱动安装
brew install libpq          # lunet.postgres (requires libpq CLIENT >= 17; server can be pg16+)
brew install mysql-client   # lunet.mysql
# sqlite3 使用系统库 - 无需额外安装
brew install libsodium      # lunet.sodium
```

macOS 上不存在非版本化符号链接问题；Homebrew 已提供正确的 `*.dylib` 名称。

**Windows**：核心运行时无需额外的系统软件包。
数据库驱动（`postgres.dll`、`mysql.dll`、`sqlite3core.dll`）
链接各自的客户端库，如果你 `require()` 它们，则需要单独安装
并确保在 `PATH` 中可用。`lunet.sodium` 同样需要 `sodium.dll`
（libsodium）位于 `PATH`。
