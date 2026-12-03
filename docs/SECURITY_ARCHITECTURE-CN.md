# 安全架构

lunet 推荐 qmail 风格的进程隔离架构 - 这正是让 qmail 在十多年间成为最安全邮件服务器的方法。

核心原则：将系统分解为信任边界，每个进程具有最小权限，并通过受限接口进行通信。面向互联网的攻击面由经过加固、久经考验的软件处理 - 云负载均衡器、API 网关，或本地 sidecar（nginx、OpenResty、HAProxy、Traefik、Caddy、Envoy）；lunet 永远不直接接触恶意网络。

```mermaid
flowchart TB
    hostile["恶意互联网"]

    edge["面向互联网的边缘层（您的选择）\l
    nginx · Envoy · OpenResty · Apache httpd · HAProxy · Caddy · Traefik\l
    AWS ALB/NLB · GCP Load Balancer · Azure App Gateway\l
    Cloudflare · Fastly · Kong · Kubernetes Ingress\l\l
    TLS 终止 · 协议验证 · 速率限制 · WAF/DDoS · 证书管理"]

    lunet["lunet（每个关注点一个进程）\l
    仅监听 Unix 套接字或 TCP 环回地址\l
    把读到的每一个字节都当作恶意的"]

    hostile --> edge
    edge -->|"Unix 套接字或 TCP 环回（您的选择）"| lunet
```

可在各角色中使用的软件：

| 角色 | 可使用的软件 |
|------|----------------------|
| 面向互联网的边缘层 | nginx · Envoy · OpenResty · Apache httpd · HAProxy · Caddy · Traefik · Kong |
| 云负载均衡 / 网关 | AWS ALB/NLB · GCP Load Balancer · Azure App Gateway |
| 托管边缘 / WAF | Cloudflare · Fastly · Kubernetes Ingress |

## 边缘层，谈一谈

> **在示例中我们点名 nginx。OpenResty、Envoy 以及许多其他优秀产品同样存在；我们只是举一个常见的产品作为说明。**

代理背后的理念是它理解协议：它终止 TLS，解析它所说的协议，检查请求，并转发一个完整、良构的载荷。一个好的边缘服务可以终止 TLS，还能适配 HTTP/1.1 之上的协议（HTTP/2、HTTP/3），因此互联网上的流量可以协商到客户端所支持的最优形式，再以普通 HTTP/1.1 经由本地套接字交给 lunet。我们对由哪个产品来做这件事刻意保持不可知：要求在于职责，而不在于品牌。

边缘层还拥有面向客户端的连接：它管理加密的终止，并且可以在互联网上维持连接的 keep-alive - 在客户端的节奏下经由一条连接服务多个请求 - 而 lunet 只看到本地套接字。使之成为可能的连接预算（文件描述符上限、worker 连接数、keep-alive 超时）是契约中边缘的一侧；可落地的设置位于 [ext/http/README.md](https://github.com/lua-lunet/lunet/blob/main/ext/http/README.md)。

产品与默认值都会变化。**请始终阅读你所部署边缘的最新文档**，以了解它当前的行为。

这一点之所以重要，原因在于分片。nginx 在转发客户端请求之前会将其缓冲。依据其文档，在 `proxy_request_buffering` 开启（默认值）时，"在将请求发送到被代理服务器之前，会从客户端读取完整的请求体"；请求行与头字段在边缘解析（超过单个缓冲区的请求行答 414，超大的字段答 400），而在 `client_header_timeout` 之内没有传完整个头的客户端会被以 408 切断。一个发送单字节、一个分片一个分片地滴灌请求以占住连接并拖垮后端的攻击者，会被边缘吸收：它的超时终结该连接，lunet 永远看不到滴灌。边缘根本不会放行某些恶意分片流量集合；畸形的成帧死在边缘自己的解析器手里。这层保护正是这套架构的意义所在。

选择边缘时有一个值得知道的差异：整请求缓冲是 nginx 的默认行为（可显式关闭），而 Traefik 与 Envoy 默认对请求体流式转发 - 在这两者上必须显式安装缓冲（中间件或过滤器），否则后端自己的请求体上限就成了实际生效的上限。已测试的示例随其前置的演示应用一起维护 - [realworld-lua 的 specs/edge](https://github.com/lua-lunet/realworld-lua/tree/main/specs/edge) - 其中是 nginx、OpenResty、Traefik 与 Envoy 的已打标签、经 hurl 验证的配置，每种都对同一应用运行完整的 API 一致性套件以及边缘行为检查。开启请求缓冲 - 在你的边缘暴露该选项的地方 - 正是抵御病理性滴灌流量的手段；当主边缘不具备该能力时，sidecar 代理可以承担这一角色。

## nginx 示例

nginx 可以通过 Unix 域套接字转发 HTTP/1.1：

```nginx
location / {
    proxy_pass http://unix:/run/lunet/lunet.sock;
    proxy_http_version 1.1;   # 自 1.29.7 起的默认值 - 写明以免版本歧义
    proxy_set_header Connection "";
}
```

套接字的文件系统权限就是访问控制：套接字由专用的 lunet 账户拥有（模式 `0660`），nginx 工作进程以该组成员的身份连接 - 下方的部署运行手册载有确切设置。以这种方式锁死后，nginx 是唯一绑定网络的进程，而 lunet 完全不绑定任何网络接口：Unix 域套接字是 lunet 监听 HTTP/1.1 的唯一途径。

明确地、有意地重复一遍：**这不是在推荐 nginx 是最好的边缘代理。** 它只是一个可落地的示例 - 一个让 lunet 完全远离网络、由可获得主流软件更新与安全修复的软件来充当前沿的示例。完整的带注解设置块 - 与 lunet 对齐的上限、防滴灌超时、有意写明的请求缓冲 - 位于 [ext/http/README.md](https://github.com/lua-lunet/lunet/blob/main/ext/http/README.md)。

> 依作者之见，运行一个随主流 Linux 发行版发布、并获得多年安全更新的非常常见的边缘软件产品，远好于安装一个可能多一些特性、但你无法获得自动软件更新的定制产品；因此，作者继续选择保守的边缘服务器。YMMV。

## 这套架构里验证在哪里发生

边缘层移除的是 lunet 的**网络暴露面**：互联网上未认证的攻击者根本够不到 lunet 的套接字。对于边缘层原生讲的协议（HTTP/1.1、HTTP/2、HTTP/3、WebSocket），它在交接之前验证协议，所以到达 lunet 的东西已经由一个讲该协议的组件检查过了。这正是 qmail 模型的核心。

对于其他一切，边缘层只转发字节：L4 负载均衡器看到的是包，不是协议；L7 代理只验证它自己讲的协议，不验证 lunet 讲的协议。在这些部署里，lunet 自己的协议层做验证。这样的分工是有意为之：每条线上的协议只被检查一次，由该跳上讲它的那个组件检查。

lunet 读到的每一个字节，无论部署在哪里，都遵守这条常备纪律：

- **先边界，后分配。** 声明的长度设上限，永不信任；长度前缀与帧检查在分配或复制之前运行。
- **约束进程。** 以专用非根 UID/GID 运行 lunet；让 Unix 套接字的文件系统权限匹配它；平台允许之处施加 seccomp 或等效的系统调用过滤。
- **让探针保持绿色。** 解析器套件与 Http11Probe 装置固化了文档化结果；新增解码器时保持模糊测试覆盖增长。

用 qmail 的话说：边缘层是面向网络的守卫，而每个组件仍假设自己的输入是恶意的。纵深防御正是这套架构的意义：边缘层是第一道边界，不是唯一一道。

## 约束进程：部署运行手册

上文“约束进程”条目是策略；本节是具体操作。在每台主机上三层都要落实。

### 专用非根 UID/GID

为 lunet 进程创建专用账户与组；永远不要以 root 运行，也不要与其他服务共享该账户。

```sh
groupadd --system lunet
useradd --system --gid lunet --home-dir /var/lib/lunet --create-home --shell /usr/sbin/nologin lunet
```

macOS 使用 `dscl`/`sysadminctl` 等效命令；Windows 使用具有“作为服务登录”权限的专用服务账户。升级时保持该账户的 UID/GID 稳定，以免套接字属主漂移。

### Unix 套接字权限

将 lunet 绑定到由专用账户拥有的 Unix 套接字，模式 `0660`，放在同属该账户、模式 `0750` 的目录中：

```sh
install -d -o lunet -g lunet -m 0750 /run/lunet
# lunet 创建 /run/lunet/lunet.sock，模式 0660，属主 lunet:lunet
```

边缘层（nginx、HAProxy 等）以 `lunet` 组成员身份连接，或以同一专用账户运行。其他本地用户无法打开该套接字。启动时 lunet 仅在套接字属己时才移除陈旧路径；退出时移除该路径。用 `ls -l /run/lunet/` 验证。

### 系统调用过滤（seccomp 及等效机制）

平台允许的最大严格度：

- Linux：seccomp-bpf，`SCMP_ACT_KILL_PROCESS`（或 `SECCOMP_RET_TRAP`）模式，仅放行 lunet 所需的系统调用（read、write、epoll_wait、accept4、close、mmap、mprotect、futex、clock_gettime 等）。用 `scmp_sys_resolver` 或更上层的工具构建配置：systemd 的 `SystemCallFilter=`、s6 的 `s6-applyuidgid` 加 seccomp 辅助，或自定义 libseccomp 程序。拒绝 `execve`、`ptrace`、`mount`、`reboot` 以及已绑定套接字之外的网络系统调用。
- macOS：`sandbox-exec` 配置文件（或 Seatbelt API），将文件与网络访问限制在套接字路径与环回地址。
- Windows：带受限令牌的作业对象与 `PROCESS_CREATION_MITIGATION_POLICY`（DEP、ASLR、严格句柄检查）；可行时在低完整性或 AppContainer 配置下运行。
- FreeBSD/OpenBSD：`capsicum` / `pledge` / `unveil`，最小能力集。

过滤是纵深防御的一层：它不替代输入校验，输入校验也不替代过滤。

### 发布构建的运行时加固标志

`xmake build-release` 为所有 C 目标编译时使用以下标志（构建日志中可见 `release hardening flags: ...`）：

- Linux：`-fstack-protector-strong`、`_FORTIFY_SOURCE=2`，以及可执行目标上的 `-fPIE`/`-pie`（共享对象保持 PIC）。验证：`readelf -h <binary>`（类型 `ET_DYN`，PIE）与 `nm -D <binary> | grep stack_chk`（动态表；普通 `nm` 读取的是被剥离的常规符号表）。
- macOS：相同标志；验证：`otool -hv <binary> | grep PIE` 与 `nm <binary> | grep stack_chk`。
- Windows：`/GS`（栈 canary）。PIE/ASLR 由链接器默认的 `/DYNAMICBASE` 提供；`/GS` 是 lunet 显式设置的标志。
- 所有平台：`src/` 与 `ext/` 下的 C 模块每个 C 目标均带有栈 canary。

直接验证已发布的二进制：

```sh
# macOS
otool -hv /path/to/lunet-run | grep PIE
nm /path/to/lunet-run | grep stack_chk

# Linux
readelf -h /path/to/lunet-run | grep 'Type:.*DYN'
nm -D /path/to/lunet-run | grep stack_chk
```

CI 在每个平台构建之后运行 `xmake verify-hardening`：在 Linux 上断言 PIE、栈保护引用与加固的 `__*_chk` 符号；在 macOS 上断言 PIE 与栈保护引用；在 Windows 上断言 DYNAMICBASE 与 `/GS` 安全 cookie - 对 `lunet-run` 与每个发布的共享模块 - 任一断言不成立即构建失败。同一任务也可在本地对发布构建运行。

这些标志仅在发布模式（`is_mode("release")`）下应用；非发布构建不包含这些显式标志。注意，发布构建即使启用 `--lunet_trace=y` / `--lunet_verbose_trace=y` 也保留这些标志，因为追踪与构建模式相互独立。文档仅陈述构建实际应用的标志——没有 aspirational 条目。

### 示例单元

systemd（`/etc/systemd/system/lunet.service`）：

```ini
[Unit]
Description=lunet application server
After=network.target

[Service]
Type=simple
User=lunet
Group=lunet
RuntimeDirectory=lunet
RuntimeDirectoryMode=0750
ExecStart=/usr/local/bin/lunet-run /opt/lunet/app.lua
Restart=on-failure
NoNewPrivileges=yes
PrivateTmp=yes
ProtectSystem=strict
ProtectHome=yes
ReadWritePaths=/run/lunet /var/lib/lunet
SystemCallFilter=@system-service
SystemCallErrorNumber=EPERM

[Install]
WantedBy=multi-user.target
```

s6（`/etc/s6/sv/lunet/run`）：

```sh
#!/bin/execlineb -P
s6-setuidgid lunet
/usr/local/bin/lunet-run /opt/lunet/app.lua
```

launchd（`/Library/LaunchDaemons/de.example.lunet.plist`）：

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>de.example.lunet</string>
    <key>ProgramArguments</key>
    <array>
        <string>/usr/local/bin/lunet-run</string>
        <string>/opt/lunet/app.lua</string>
    </array>
    <key>UserName</key>
    <string>lunet</string>
    <key>GroupName</key>
    <string>lunet</string>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
</dict>
</plist>
```

## 传输选项：Unix 套接字或 TCP 环回

两者都让 lunet 不接触网络；按你想让边界强制执行什么来选择：

| 选项 | 强制执行什么 | 考量 |
|------|------|------|
| TCP 环回（`127.0.0.1` / `::1`） | 无网络暴露；任何本地进程都可连接 | IP 形态：契合既有工具链与共享环回的容器；被攻击的本地服务、容器逃逸或配置错误的防火墙规则都可能够到它 |
| Unix 域套接字 | 无网络暴露；只有具有正确 UID/GID 的进程才能连接 | 文件系统权限就是边界：让套接字属主匹配 lunet 进程的专用 UID/GID；需要边缘层与 lunet 同处一个文件系统 |

## 出站 TLS 客户端（可选）

本文档中“在边缘终止 TLS”的建议针对的是**入站暴露面**，并不禁止出站 HTTPS 客户端流量。

某些应用（例如调用 LLM 提供商的 MCP 服务器）需要出站 HTTPS，但不需要接收入站的公网 HTTPS 连接。
此时应保持入站绑定仅限 Unix 套接字或 `127.0.0.1`，并通过出站客户端模块访问远程 API。

Lunet 支持一个可选的**仅客户端** HTTPS 模块：
- `lunet.httpc`（libcurl），用于出站 `https://...` 请求

默认开启 TLS 校验。仅用于开发的逃生阀可通过 `LUNET_HTTPC_INSECURE=1` 启用（生产环境不要使用）。
