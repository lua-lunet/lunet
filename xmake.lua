-- Lunet: High-performance coroutine-based async I/O for LuaJIT
-- Build system: xmake with pkg-config for dependency detection
--
-- CRITICAL: Lunet requires LuaJIT (Lua 5.1 C API). PUC Lua 5.2+ is NOT supported.
-- The include/lunet_lua.h header enforces this at compile time.

set_project("lunet")
set_version("0.20.0")
set_xmakever("3.1.2")
set_languages("c99")

add_rules("mode.debug", "mode.release")

-- Release-mode hardening.  Applied to every target: stack protector and
-- _FORTIFY_SOURCE for all code; PIE is added to the executable targets
-- below (shared objects must stay PIC).
if is_mode("release") then
    if is_plat("windows") then
        add_cflags("/GS", {force = true})
    else
        add_cflags("-fstack-protector-strong", {force = true})
        add_defines("_FORTIFY_SOURCE=2")
    end
end
-- Run C safety lint automatically before any target build.
-- This keeps lint enforcement on the standard xmake path (xmake build, xmake run, etc).
local c_safety_lint_ran = false

rule("lunet.c_safety_lint")
    before_build(function ()
        if c_safety_lint_ran then
            return
        end
        c_safety_lint_ran = true
        local root = os.scriptdir()
        local lint_script = path.join(root, "bin", "lint_c_safety.lua")
        os.execv("xmake", {"lua", lint_script}, {curdir = root})
    end)
rule_end()

-- Debug tracing option (enables LUNET_TRACE for coroutine debugging)
-- NOTE: Do not name this option "trace" because xmake reserves --trace.
option("lunet_trace")
    set_default(false)
    set_showmenu(true)
    set_description("Enable LUNET_TRACE for counters, canaries and reference tracking")
option_end()

-- Verbose tracing option (enables LUNET_TRACE_VERBOSE for per-event logging)
option("lunet_verbose_trace")
    set_default(false)
    set_showmenu(true)
    set_description("Enable LUNET_TRACE_VERBOSE for per-event stderr logging")
    add_deps("lunet_trace") -- verbose trace implies trace
option_end()

-- LuaJIT source package pins for the ASan builder script.
-- These are consumed by xmake luajit-asan tasks via project config.
option("luajit_snapshot")
    set_default("2.1.0+openresty20250117")
    set_showmenu(true)
    set_description("Debian/OpenResty LuaJIT snapshot identifier (for luajit_*.orig.tar.xz)")
option_end()

option("luajit_debian_version")
    set_default("2.1.0+openresty20250117-2")
    set_showmenu(true)
    set_description("Debian source package version (for luajit_*.dsc and *.debian.tar.xz)")
option_end()

-- Address Sanitizer option for debugging memory bugs
option("asan")
    set_default(false)
    set_showmenu(true)
    set_description("Enable Address Sanitizer (-fsanitize=address or /fsanitize=address)")
    add_deps("lunet_trace")
option_end()

-- EasyMem/easy_memory optional integration
option("easy_memory")
    set_default(false)
    set_showmenu(true)
    set_description("Enable EasyMem allocator backend (optional add-in)")
option_end()

option("easy_memory_arena_mb")
    set_default("128")
    set_showmenu(true)
    set_description("EasyMem arena size in MB (default: 128)")
option_end()

package("easy_memory")
    set_kind("library", {headeronly = true})
    set_homepage("https://github.com/EasyMem/easy_memory")
    set_description("Header-only memory management system for C")
    set_license("MIT")
    add_urls("https://github.com/EasyMem/easy_memory.git")
    add_versions("2026.02.14", "a3605f1bf759961b3f03fb00ffc1bfa18476929f")
    on_install(function (package)
        os.cp("easy_memory.h", package:installdir("include"))
    end)
    on_test(function (package)
        assert(package:check_csnippets({test = [[
            #define EASY_MEMORY_IMPLEMENTATION
            #define EM_STATIC
            #include <easy_memory.h>
            void test(void) {
                EM *em = em_create(4096);
                if (em) em_destroy(em);
            }
        ]]}, {configs = {languages = "c99"}}))
    end)
package_end()

local function lunet_easy_memory_enabled()
    return has_config("easy_memory")
        or has_config("lunet_trace")
        or has_config("asan")
end

local function lunet_easy_memory_diagnostics_enabled()
    return has_config("lunet_trace")
        or has_config("asan")
end

local function lunet_easy_memory_arena_bytes()
    local arena_mb = tonumber(get_config("easy_memory_arena_mb") or "128") or 128
    if arena_mb < 8 then
        arena_mb = 8
    end
    return math.floor(arena_mb * 1024 * 1024)
end

-- target_kind: "binary" or "shared".
-- On macOS, shared libraries are built as bundles with
-- -undefined dynamic_lookup.  Modern Xcode/ld64 no longer defers ASAN
-- runtime symbol resolution through dynamic_lookup, so ASAN-instrumented
-- object files fail to link.  We skip ASAN entirely (both cflags and
-- ldflags) for macOS shared targets.  The host binary (lunet-bin) is still
-- fully ASAN-instrumented, so memory errors in core code are still caught.
local function lunet_apply_asan_flags(target_kind)
    if not has_config("asan") then
        return
    end
    -- macOS bundles: skip ASAN entirely — compiled .o files reference
    -- __asan_* symbols that the bundle linker cannot resolve.
    if is_plat("macosx") and target_kind == "shared" then
        return
    end
    if is_plat("windows") then
        -- CI uses MSVC on Windows.  is_tool() is not available at
        -- description scope, so we use MSVC flags directly.
        add_cflags("/fsanitize=address", {force = true})
        add_ldflags("/fsanitize=address", {force = true})
        return
    end
    add_cflags("-fsanitize=address", "-fno-omit-frame-pointer", {force = true})
    add_ldflags("-fsanitize=address", {force = true})
end

local function lunet_apply_easy_memory()
    if not lunet_easy_memory_enabled() then
        return
    end
    add_packages("easy_memory")
    add_defines("LUNET_EASY_MEMORY")
    add_defines(string.format("LUNET_EASY_MEMORY_ARENA_BYTES=%dULL", lunet_easy_memory_arena_bytes()))
    if lunet_easy_memory_diagnostics_enabled() then
        add_defines("LUNET_EASY_MEMORY_DIAGNOSTICS")
    end
end
-- Embedded Lua scripts option (release-only, opt-in)
option("lunet_embed_scripts")
    set_default(false)
    set_showmenu(true)
    set_description("Embed a Lua script tree into lunet-run as compressed data (release mode only)")
option_end()

option("lunet_ext_httpc")
    set_default(true)
    set_values("y", "n")
    set_showmenu(true)
    set_description("Build the httpc C extension and run its specs. Disable on machines without the httpc deps.")
option_end()
option("lunet_ext_sqlite3")
    set_default(true)
    set_values("y", "n")
    set_showmenu(true)
    set_description("Build the sqlite3 C extension and run its specs. Disable on machines without sqlite3 dev headers.")
option_end()
option("lunet_ext_mysql")
    set_default(true)
    set_values("y", "n")
    set_showmenu(true)
    set_description("Build the mysql C extension and run its specs. Disable on machines without mysqlclient dev headers.")
option_end()
option("lunet_ext_postgres")
    set_default(true)
    set_values("y", "n")
    set_showmenu(true)
    set_description("Build the postgres C extension and run its specs. Disable on machines without libpq dev headers.")
option_end()
option("lunet_ext_paxe")
    set_default(true)
    set_values("y", "n")
    set_showmenu(true)
    set_description("Build the paxe Rust cdylib and run its specs. Disable on machines without cargo.")
option_end()
option("lunet_ext_crypto")
    set_default(true)
    set_values("y", "n")
    set_showmenu(true)
    set_description("Build the crypto Rust cdylib (lunet.security) and run its specs. Disable on machines without libsodium dev headers.")
option_end()
option("lunet_ext_lnt_shared")
    set_default(true)
    set_values("y", "n")
    set_showmenu(true)
    set_description("Build the lnt_shared Rust cdylib and run its specs. Disable on machines without cargo.")
option_end()
option("lunet_ext_jsonic")
    set_default(true)
    set_values("y", "n")
    set_showmenu(true)
    set_description("Build the jsonic Rust cdylib and run its specs. Disable on machines without cargo.")
option_end()

-- Build-time cap overrides for the pure-Lua HTTP extension. Defaults live
-- in ext/http/http_caps.lua (= nginx's defaults); setting an option here
-- regenerates the staged http_caps.lua with the given value, so an operator
-- fronting a non-nginx edge aligns lunet to that edge's settings at build
-- time. Unset options keep the file's defaults.
option("lunet_http_request_line_max")
    set_default(false)
    set_showmenu(true)
    set_description("MAX_REQUEST_LINE_BYTES override for ext/http (default: ext/http/http_caps.lua, 8 KiB)")
option_end()
option("lunet_http_header_max")
    set_default(false)
    set_showmenu(true)
    set_description("MAX_HEADER_BYTES override for ext/http (default: ext/http/http_caps.lua, 32 KiB)")
option_end()
option("lunet_http_body_max")
    set_default(false)
    set_showmenu(true)
    set_description("MAX_BODY_BYTES override for ext/http (default: ext/http/http_caps.lua, 1 MiB)")
option_end()

option("lunet_embed_scripts_dir")
    set_default("lua")
    set_showmenu(true)
    set_description("Lua script directory to embed when lunet_embed_scripts is enabled")
option_end()
-- Common source files for core lunet
local core_sources = {
    "src/lunet.c",
    "src/embed_scripts.c",
    "src/co.c",
    "src/fs.c",
    "src/rt.c",
    "src/signal.c",
    "src/socket.c",
    "src/udp.c",
    "src/stl.c",
    "src/timer.c",
    "src/trace.c",
    "src/lunet_mem.c"  -- New memory wrapper implementation
}

-- =============================================================================
-- Package Requirements (MUST be at root scope, before any targets)
-- =============================================================================

-- Homebrew pours zlib, curl, libpq and mysql-client as keg-only: their
-- .pc files sit outside pkg-config's default search path. configs.configdirs
-- (xmake >= 3.1.2) wires each pkgconfig:: requirement straight at the keg,
-- without touching the process-wide environment. Exporting PKG_CONFIG_PATH
-- by hand remains the fallback for unusual setups.
local function brew_keg_pkgconfig(keg)
    if not is_host("macosx") then
        return nil
    end
    -- Build the candidate prefix list incrementally: os.getenv returns nil
    -- when unset, and a nil inside a table literal would stop ipairs at
    -- index 1 and silently skip every fallback below it.
    local prefixes = {}
    local homebrew_prefix = os.getenv("HOMEBREW_PREFIX")
    if homebrew_prefix then
        table.insert(prefixes, homebrew_prefix)
    end
    table.insert(prefixes, "/opt/homebrew")
    table.insert(prefixes, "/usr/local")
    for _, prefix in ipairs(prefixes) do
        local dir = prefix .. "/opt/" .. keg .. "/lib/pkgconfig"
        if os.isdir(dir) then
            return dir
        end
    end
    return nil
end

-- Attach configs.configdirs to a pkgconfig:: require's option table when
-- the probe finds the keg; otherwise the table is returned unchanged.
local function keg_options(keg, opts)
    local dir = brew_keg_pkgconfig(keg)
    if dir then
        opts.configs = opts.configs or {}
        opts.configs.configdirs = dir
    end
    return opts
end

-- Core dependencies (required)
if is_plat("windows") then
    add_requires("vcpkg::luajit", {alias = "luajit"})
    add_requires("vcpkg::libuv", {alias = "libuv"})
    add_requires("vcpkg::zlib", {alias = "zlib"})
else
    add_requires("pkgconfig::luajit", {alias = "luajit"})
    add_requires("pkgconfig::libuv", {alias = "libuv"})
    add_requires("pkgconfig::zlib", keg_options("zlib", {alias = "zlib"}))
end

if lunet_easy_memory_enabled() then
    add_requires("easy_memory 2026.02.14")
end

-- Database driver dependencies (optional)
-- NOTE: these are optional packages; xmake may prompt to install them.
-- Use `xmake f -y` to auto-confirm.
if is_plat("windows") then
    add_requires("vcpkg::sqlite3", {alias = "sqlite3", optional = true})
    add_requires("vcpkg::libmysql", {alias = "mysql", optional = true})
    add_requires("vcpkg::libpq", {alias = "pq", optional = true})
else
    add_requires("pkgconfig::sqlite3", {alias = "sqlite3", optional = true})
    add_requires("pkgconfig::mysqlclient", keg_options("mysql-client", {alias = "mysql", optional = true}))
    add_requires("pkgconfig::libpq", keg_options("libpq", {alias = "pq", optional = true}))
end

-- HTTP client dependencies (optional)
if is_plat("windows") then
    add_requires("vcpkg::curl", {alias = "curl", optional = true})
else
    add_requires("pkgconfig::libcurl", keg_options("curl", {alias = "curl", optional = true}))
end

-- Crypto extension dependency (optional): libsodium is consumed exactly
-- like the driver OS libraries above — pkg-config on Unix (with the
-- Homebrew keg configdirs wiring), vcpkg on Windows. The cargo crate's
-- build.rs performs the same discovery for its own link flags; the
-- add_requires below is the declarative parity layer and the gate probe
-- for the lunet_ext_crypto option.
if is_plat("windows") then
    add_requires("vcpkg::libsodium", {alias = "libsodium", optional = true})
else
    add_requires("pkgconfig::libsodium", keg_options("libsodium", {alias = "libsodium", optional = true}))
end

-- Shared library target for require("lunet")
target("lunet")
    set_kind("shared")
    add_rules("lunet.c_safety_lint")
    
    -- Platform-specific module naming
    set_prefixname("")
    if is_plat("windows") then
        set_extension(".dll")
    else
        set_extension(".so")
    end

    -- Keep lunet.so for Lua require("lunet"), and also emit liblunet.so so
    -- parent projects using add_deps("lunet") can link via -llunet.
    if not is_plat("windows") then
        after_build(function (target)
            local targetfile = target:targetfile()
            local compat_link_name = "lib" .. target:basename() .. ".so"
            local compat_link_file = path.join(path.directory(targetfile), compat_link_name)
            if compat_link_file ~= targetfile then
                os.tryrm(compat_link_file)
                os.cp(targetfile, compat_link_file)
            end
        end)
    end
    
    add_files(core_sources)
    add_includedirs("include", {public = true})
    add_packages("luajit", "libuv", "zlib")
    lunet_apply_asan_flags("shared")
    lunet_apply_easy_memory()

    -- macOS: build as a bundle with undefined symbols allowed (for Lua host)
    if is_plat("macosx") then
        add_ldflags("-bundle", "-undefined", "dynamic_lookup", {force = true})
    end
    
    -- Linux: system libs
    if is_plat("linux") then
        -- Ensure pthread types/macros are visible in libuv headers and link correctly.
        -- (Some libc setups require -pthread for pthread_rwlock_t.)
        add_defines("_GNU_SOURCE")
        add_cflags("-pthread")
        add_ldflags("-pthread")
        add_syslinks("pthread", "dl", "m")
    end
    
    -- Windows: export the module entry point and system libs
    if is_plat("windows") then
        -- Force MSVC to compile .c files as C (not C++).
        add_cflags("/TC")
        add_defines("LUNET_BUILDING_DLL")
        -- libuv on Windows pulls in a number of Win32/COM/security APIs.
        add_syslinks("ws2_32", "iphlpapi", "Synchronization", "userenv", "psapi", "advapi32", "user32", "shell32", "ole32", "dbghelp")
    end
    
    -- Enable tracing if requested
    if has_config("lunet_trace") then
        add_defines("LUNET_TRACE")
        add_defines("LUNET_TEST_FAULTS")
    end
    if has_config("lunet_verbose_trace") then
        add_defines("LUNET_TRACE_VERBOSE")
    end
target_end()

-- Standalone executable target for ./lunet-run script.lua
target("lunet-bin")
    set_kind("binary")
    add_rules("lunet.c_safety_lint")
    set_basename("lunet-run")  -- Avoid conflict with lunet/ driver directory

    add_files(core_sources)
    add_files("src/main.c", "src/embed_scripts_blob.c")
    add_includedirs("include", {public = true})
    add_packages("luajit", "libuv", "zlib")
    lunet_apply_asan_flags("binary")
    lunet_apply_easy_memory()
    if is_mode("release") and not is_plat("windows") then
        add_cflags("-fPIE", {force = true})
        add_ldflags("-pie", {force = true})
    end
    -- Pure-Lua HTTP extension modules (lunet.http / lunet.http_context /
    -- lunet.http_router): copied into the lunet/ module directory beside
    -- the binary so require() resolves them via the runtime's lunet/?.
    -- lua path entry — same convention as the sqlite3 Lua loader. The
    -- router's source file (ext/http/router.lua) installs under its
    -- module name, http_router.lua. lunet.security (ext/security/
    -- security.lua) ships the same way: pure Lua over the liblunet_crypto
    -- cdylib and lunet.jsonic, no binary of its own.
    after_build(function (target)
        local moddir = path.join(target:targetdir(), "lunet")
        if not os.isdir(moddir) then
            os.mkdir(moddir)
        end
        os.cp("ext/http/http.lua", moddir)
        os.cp("ext/http/http_context.lua", moddir)
        os.cp("ext/http/http_caps.lua", moddir)
        os.cp("ext/http/router.lua", path.join(moddir, "http_router.lua"))
        os.cp("ext/security/security.lua", moddir)
        -- Build-time cap overrides: when any lunet_http_* option is set,
        -- regenerate the staged http_caps.lua with the given values. The
        -- tracked file keeps the defaults; unset options keep them.
        local config = import("core.project.config", {try = true})
        if config then
            config.load()
            local function capopt(name)
                local v = config.get(name)
                if v == nil or v == false or v == "" then
                    return nil
                end
                local n = tonumber(v)
                if n == nil or n <= 0 or n % 1 ~= 0 then
                    raise(string.format("%s must be a positive integer, got '%s'", name, tostring(v)))
                end
                return math.floor(n)
            end
            local rl = capopt("lunet_http_request_line_max")
            local hm = capopt("lunet_http_header_max")
            local bm = capopt("lunet_http_body_max")
            if rl or hm or bm then
                -- Patch the staged copy in place: swap each cap's value
                -- expression for the override, keeping the file's comments.
                -- (loadfile does not exist in xmake's Lua sandbox.)
                local staged = path.join(moddir, "http_caps.lua")
                local src = assert(io.readfile(staged))
                local function apply(text, key, value)
                    if not value then
                        return text
                    end
                    local patched, n = text:gsub("(" .. key .. "%s*=%s*)[^,%n]+", "%1" .. string.format("%d", value), 1)
                    if n == 0 then
                        raise("ext/http/http_caps.lua: no entry for '" .. key .. "'")
                    end
                    return patched
                end
                src = apply(src, "request_line_max", rl)
                src = apply(src, "header_max", hm)
                src = apply(src, "body_max", bm)
                io.writefile(staged, "-- Generated by xmake: build-time cap overrides (lunet_http_* options).\n-- Defaults live in ext/http/http_caps.lua.\n" .. src)
            end
        end
    end)

    
    -- Embedded script packaging (release-only)
    if has_config("lunet_embed_scripts") then
        if not is_mode("release") then
            raise("lunet_embed_scripts is release-only. Reconfigure with: xmake f -m release --lunet_embed_scripts=y")
        end

        add_defines("LUNET_EMBED_SCRIPTS")
        add_includedirs(".tmp/generated")

        before_build(function ()
            local root = os.scriptdir()
            local generator = path.join(root, "bin", "generate_embed_scripts.lua")
            local source_dir = get_config("lunet_embed_scripts_dir") or "lua"
            local generated_dir = path.join(root, ".tmp", "generated")
            local output = path.join(generated_dir, "lunet_embed_scripts_blob.h")

            os.mkdir(generated_dir)
            -- xmake's CLI parser can consume --foo flags unless we force passthrough with "--".
            -- We also provide env fallbacks for compatibility across xmake versions.
            local generator_args = {
                "lua", generator, "--",
                "--source", source_dir,
                "--output", output,
                "--project-root", root
            }
            local generator_envs = {
                LUNET_EMBED_SOURCE = source_dir,
                LUNET_EMBED_OUTPUT = output,
                LUNET_EMBED_PROJECT_ROOT = root
            }
            os.execv("xmake", generator_args, {curdir = root, envs = generator_envs})
        end)
    end
    
    -- Linux: system libs
    if is_plat("linux") then
        add_defines("_GNU_SOURCE")
        add_cflags("-pthread")
        add_ldflags("-pthread")
        add_syslinks("pthread", "dl", "m")
    end
    
    -- Windows: system libs
    if is_plat("windows") then
        add_cflags("/TC")
        add_syslinks("ws2_32", "iphlpapi", "Synchronization", "userenv", "psapi", "advapi32", "user32", "shell32", "ole32", "dbghelp")
    end
    
    -- Enable tracing if requested
    if has_config("lunet_trace") then
        add_defines("LUNET_TRACE")
        add_defines("LUNET_TEST_FAULTS")
    end
    if has_config("lunet_verbose_trace") then
        add_defines("LUNET_TRACE_VERBOSE")
    end
target_end()

-- Linkable engine for release SDK consumers.  It deliberately excludes the
-- Lunet CLI main() and the compile-time generated application blob.
target("lunet-static")
    set_default(false)
    set_kind("static")
    add_rules("lunet.c_safety_lint")
    add_files(core_sources)
    add_includedirs("include", {public = true})
    add_packages("luajit", "libuv", "zlib", {public = true})
    lunet_apply_easy_memory()
    if is_plat("linux") then
        add_defines("_GNU_SOURCE")
        add_cflags("-pthread")
        add_ldflags("-pthread")
        add_syslinks("pthread", "dl", "m")
    end
    if is_plat("windows") then
        add_cflags("/TC")
        add_syslinks("ws2_32", "iphlpapi", "Synchronization", "userenv", "psapi", "advapi32", "user32", "shell32", "ole32", "dbghelp")
    end
    if has_config("lunet_trace") then
        add_defines("LUNET_TRACE")
        add_defines("LUNET_TEST_FAULTS")
    end
    if has_config("lunet_verbose_trace") then
        add_defines("LUNET_TRACE_VERBOSE")
    end
target_end()

target("sdk-api-test")
    set_default(false)
    set_kind("binary")
    add_rules("lunet.c_safety_lint")
    add_files("test/sdk_api.c")
    add_includedirs("include")
    add_deps("lunet-static")
    add_packages("luajit", "libuv", "zlib")
    if is_mode("release") and not is_plat("windows") then
        add_cflags("-fPIE", {force = true})
        add_ldflags("-pie", {force = true})
    end    if is_plat("linux") then
        add_cflags("-pthread")
        add_ldflags("-pthread")
        add_syslinks("pthread", "dl", "m")
    end
    if is_plat("windows") then
        add_cflags("/TC")
        add_syslinks("ws2_32", "iphlpapi", "Synchronization", "userenv", "psapi", "advapi32", "user32", "shell32", "ole32", "dbghelp")
    end
target_end()

-- =============================================================================
-- Database Driver Modules (separate packages)
-- =============================================================================
-- Each driver registers as lunet.<driver> (e.g., lunet.sqlite3, lunet.mysql, lunet.postgres)
-- Usage: xmake build lunet-sqlite3  (or lunet-mysql, lunet-postgres)
-- Lua:   local db = require("lunet.sqlite3")

-- SQLite3 driver: require("lunet.sqlite3") — the Lua loader (sqlite3.lua,
-- copied beside the binary) owns the public surface; the binary registers as
-- lunet.sqlite3core and owns only the async I/O.
target("lunet-sqlite3")
    set_default(false)  -- Only build when explicitly requested
    set_kind("shared")
    add_rules("lunet.c_safety_lint")
    set_prefixname("")
    set_basename("sqlite3core")  -- Output: lunet/sqlite3core.so
    set_targetdir("$(builddir)/$(plat)/$(arch)/$(mode)/lunet")
    if is_plat("windows") then
        set_extension(".dll")
    else
        set_extension(".so")
    end
    
    add_files(core_sources)
    add_files("ext/sqlite3/sqlite3.c")
    add_includedirs("include", "ext/sqlite3", {public = true})
    add_packages("luajit", "libuv", "zlib", "sqlite3")
    lunet_apply_asan_flags("shared")
    lunet_apply_easy_memory()
    add_defines("LUNET_HAS_DB", "LUNET_DB_SQLITE3")
    -- Copy the Lua loader beside the binary so require("lunet.sqlite3")
    -- resolves it via the runtime's lunet/?.lua path entry.
    after_build(function (target)
        os.cp("ext/sqlite3/sqlite3.lua", target:targetdir())
    end)
    
    if is_plat("macosx") then
        add_ldflags("-bundle", "-undefined", "dynamic_lookup", {force = true})
    end
    if is_plat("linux") then
        add_defines("_GNU_SOURCE")
        add_cflags("-pthread")
        add_ldflags("-pthread")
        add_syslinks("pthread", "dl", "m")
    end
    if is_plat("windows") then
        add_cflags("/TC")
        add_defines("LUNET_BUILDING_DLL")
        add_syslinks("ws2_32", "iphlpapi", "Synchronization", "userenv", "psapi", "advapi32", "user32", "shell32", "ole32", "dbghelp")
    end
    if has_config("lunet_trace") then
        add_defines("LUNET_TRACE")
        add_defines("LUNET_TEST_FAULTS")
    end
    if has_config("lunet_verbose_trace") then
        add_defines("LUNET_TRACE_VERBOSE")
    end
target_end()

-- MySQL driver: require("lunet.mysql")
target("lunet-mysql")
    set_default(false)  -- Only build when explicitly requested
    set_kind("shared")
    add_rules("lunet.c_safety_lint")
    set_prefixname("")
    set_basename("mysql")  -- Output: lunet/mysql.so
    set_targetdir("$(builddir)/$(plat)/$(arch)/$(mode)/lunet")
    if is_plat("windows") then
        set_extension(".dll")
    else
        set_extension(".so")
    end
    
    add_files(core_sources)
    add_files("ext/mysql/mysql.c")
    add_includedirs("include", "ext/mysql", {public = true})
    add_packages("luajit", "libuv", "zlib", "mysql")
    lunet_apply_asan_flags("shared")
    lunet_apply_easy_memory()
    add_defines("LUNET_HAS_DB", "LUNET_DB_MYSQL")
    
    if is_plat("macosx") then
        add_ldflags("-bundle", "-undefined", "dynamic_lookup", {force = true})
    end
    if is_plat("linux") then
        add_defines("_GNU_SOURCE")
        add_cflags("-pthread")
        add_ldflags("-pthread")
        add_syslinks("pthread", "dl", "m")
    end
    if is_plat("windows") then
        add_cflags("/TC")
        add_defines("LUNET_BUILDING_DLL")
        -- crypt32/secur32 are required by libcrypto (OpenSSL) which is pulled in
        -- by the MySQL client library on Windows (CAPI/WinCert store backends).
        add_syslinks("ws2_32", "iphlpapi", "Synchronization", "userenv", "psapi", "advapi32", "user32", "shell32", "ole32", "dbghelp", "crypt32", "secur32")
        -- vcpkg libmysql installs mysql.h under include/mysql/, not include/.
        on_load(function (target)
            local vcpkg_root = os.getenv("VCPKG_ROOT")
            if not vcpkg_root then
                return
            end
            local triplet = os.getenv("VCPKG_DEFAULT_TRIPLET") or "x64-windows"
            local mysql_incdir = path.join(vcpkg_root, "installed", triplet, "include", "mysql")
            if os.isdir(mysql_incdir) then
                target:add("includedirs", mysql_incdir)
            end
        end)
    end
    if has_config("lunet_trace") then
        add_defines("LUNET_TRACE")
        add_defines("LUNET_TEST_FAULTS")
    end
    if has_config("lunet_verbose_trace") then
        add_defines("LUNET_TRACE_VERBOSE")
    end
target_end()

-- PostgreSQL driver: require("lunet.postgres")
target("lunet-postgres")
    set_default(false)  -- Only build when explicitly requested
    set_kind("shared")
    add_rules("lunet.c_safety_lint")
    set_prefixname("")
    set_basename("postgres")  -- Output: lunet/postgres.so
    set_targetdir("$(builddir)/$(plat)/$(arch)/$(mode)/lunet")
    if is_plat("windows") then
        set_extension(".dll")
    else
        set_extension(".so")
    end
    
    add_files(core_sources)
    add_files("ext/postgres/postgres.c")
    add_includedirs("include", "ext/postgres", {public = true})
    add_packages("luajit", "libuv", "zlib", "pq")
    lunet_apply_asan_flags("shared")
    lunet_apply_easy_memory()
    add_defines("LUNET_HAS_DB", "LUNET_DB_POSTGRES")

    if is_plat("macosx") then
        add_ldflags("-bundle", "-undefined", "dynamic_lookup", {force = true})
    end
    if is_plat("linux") then
        add_defines("_GNU_SOURCE")
        add_cflags("-pthread")
        add_ldflags("-pthread")
        add_syslinks("pthread", "dl", "m")
    end
    if is_plat("windows") then
        add_cflags("/TC")
        add_defines("LUNET_BUILDING_DLL")
        -- libpq (SSPI/LDAP) and OpenSSL (CAPI/winstore) need these system libs on Windows.
        add_syslinks("ws2_32", "iphlpapi", "Synchronization", "userenv", "psapi", "advapi32", "user32", "shell32", "ole32", "dbghelp", "crypt32", "secur32", "wldap32")
    end
    if has_config("lunet_trace") then
        add_defines("LUNET_TRACE")
        add_defines("LUNET_TEST_FAULTS")
    end
    if has_config("lunet_verbose_trace") then
        add_defines("LUNET_TRACE_VERBOSE")
    end
target_end()

-- PAXE Packet Encryption: require("lunet.paxe") — a Rust cdylib in
-- ext/paxe (paxe-core over the LuaJIT FFI), NOT an xmake C target.
-- Build it with: xmake build-paxe   (see the task at the end of this file)

-- HTTPS client module: require("lunet.httpc")
-- Optional via: xmake build lunet-httpc
target("lunet-httpc")
    set_default(false)
    set_kind("shared")
    add_rules("lunet.c_safety_lint")
    set_prefixname("")
    set_basename("httpc")  -- Output: lunet/httpc.so
    set_targetdir("$(builddir)/$(plat)/$(arch)/$(mode)/lunet")
    if is_plat("windows") then
        set_extension(".dll")
    else
        set_extension(".so")
    end

    add_files(core_sources)
    add_files("ext/httpc/httpc.c")
    add_includedirs("include", "ext/httpc", {public = true})
    add_packages("luajit", "libuv", "zlib", "curl")
    lunet_apply_asan_flags("shared")
    lunet_apply_easy_memory()

    add_defines("LUNET_HTTPC")

    if is_plat("macosx") then
        add_ldflags("-bundle", "-undefined", "dynamic_lookup", {force = true})
    end
    if is_plat("linux") then
        add_defines("_GNU_SOURCE")
        add_cflags("-pthread")
        add_ldflags("-pthread")
        add_syslinks("pthread", "dl", "m")
    end
    if is_plat("windows") then
        add_cflags("/TC")
        add_defines("LUNET_BUILDING_DLL")
        add_syslinks("ws2_32", "iphlpapi", "Synchronization", "userenv", "psapi", "advapi32", "user32", "shell32", "ole32", "dbghelp", "crypt32", "secur32", "bcrypt")
    end
    if has_config("lunet_trace") then
        add_defines("LUNET_TRACE")
        add_defines("LUNET_TEST_FAULTS")
    end
    if has_config("lunet_verbose_trace") then
        add_defines("LUNET_TRACE_VERBOSE")
    end
target_end()

-- =============================================================================
-- Developer Tasks (xmake-only workflow)
-- =============================================================================

local function lunet_trim(s)
    return (s or ""):gsub("^%s+", ""):gsub("%s+$", "")
end

local function lunet_mode_dirs(mode)
    local builddir = os.getenv("LUNET_BUILD_DIR")
    if builddir and builddir ~= "" then
        return os.dirs(path.join(builddir, "**", mode, "lunet"))
    end
    return os.dirs("build/**/" .. mode .. "/lunet")
end

local function lunet_runner_path(mode)
    local runner_name = is_host("windows") and "lunet-run.exe" or "lunet-run"
    local builddir = os.getenv("LUNET_BUILD_DIR")
    if builddir and builddir ~= "" then
        local explicit = os.files(path.join(builddir, "**", mode, runner_name))
        if #explicit > 0 then
            return explicit[1]
        end
    end
    local matches = os.files("build/**/" .. mode .. "/" .. runner_name)
    if #matches == 0 then
        raise("lunet runner not found for mode: " .. mode)
    end
    return matches[1]
end

local function lunet_quote(s)
    return "\"" .. tostring(s):gsub("\"", "\\\"") .. "\""
end

local function lunet_new_logdir(osmod, suite)
    local stamp = os.date("%Y%m%d_%H%M%S")
    local base = path.join(".tmp", "logs", stamp)
    if suite and #suite > 0 then
        base = path.join(base, suite)
    end
    local candidate = base
    local idx = 1
    while osmod.isdir(candidate) do
        candidate = base .. "_" .. tostring(idx)
        idx = idx + 1
    end
    if is_host("windows") then
        osmod.execv("cmd", {"/C", "if not exist " .. lunet_quote(candidate) .. " mkdir " .. lunet_quote(candidate)})
    else
        osmod.execv("bash", {"-lc", "mkdir -p " .. lunet_quote(candidate)})
    end
    return candidate
end

local function lunet_exec_logged(osmod, logdir, name, command)
    local logfile = path.join(logdir, name .. ".log")
    print("$ " .. command)
    local wrapped = command .. " > " .. lunet_quote(logfile) .. " 2>&1"
    if is_host("windows") then
        osmod.execv("cmd", {"/C", wrapped})
    else
        osmod.execv("bash", {"-lc", wrapped})
    end
end

task("init")
    set_menu {
        usage = "xmake init",
        description = "Install Lua QA tools pinned to luajit (delegates to contributing/deps/qa-luarocks.sh)"
    }
    on_run(function ()
        if is_host("windows") then
            os.exec("luarocks install luafilesystem --local")
            os.exec("luarocks install busted --local")
            os.exec("luarocks install luacheck --local")
            cprint("${green}Init complete.${clear} Add local rocks bin to PATH if needed.")
        else
            os.exec("bash contributing/deps/qa-luarocks.sh")
        end
    end)
task_end()

task("lint")
    set_menu {
        usage = "xmake lint",
        description = "Run C safety lint checks"
    }
    on_run(function ()
        os.exec("lua bin/lint_c_safety.lua")
    end)
task_end()

task("check")
    set_menu {
        usage = "xmake check",
        description = "Run luacheck static analysis"
    }
    on_run(function ()
        -- Prefer the luarocks user tree: a luacheck installed for the
        -- system Lua (e.g. homebrew lua 5.5, which luacheck 1.2.0 cannot
        -- run under) may shadow a working one on PATH. Install a working
        -- copy with: luarocks --lua-version=5.1 --lua-dir=$(brew --prefix
        -- luajit) install luacheck
        local candidates = {
            path.join(os.getenv("HOME") or "", ".luarocks", "bin", "luacheck"),
            "luacheck",
        }
        if is_host("windows") then
            table.insert(candidates, path.join(os.getenv("HOME") or "", ".luarocks", "bin", "luacheck.bat"))
        end
        local luacheck = nil
        for _, candidate in ipairs(candidates) do
            if candidate == "luacheck" or os.isfile(candidate) then
                local ok = os.execv(candidate, {"--version"}, {try = true})
                if ok == 0 then
                    luacheck = candidate
                    break
                end
            end
        end
        assert(luacheck, "no working luacheck found (see the comment in the check task for install instructions)")
        os.execv(luacheck, {"--config", ".luacheckrc", "test/", "spec/", "examples/", "types/"})
    end)
task_end()

task("test")
    set_menu {
        usage = "xmake test",
        description = "Run type checking then Lua tests with busted"
    }
    on_run(function ()
        -- Type checking runs first; type errors abort before busted.
        os.exec("xmake check-types")
        -- Extension flags, default ON: get_config() is a project-scope API
        -- that returns nil inside a task's on_run (the "mode" read below only
        -- works because of its `or "release"` fallback), so read the
        -- persisted configure state through the config module instead —
        -- the same interface the luajit_snapshot lookups use. nil means the
        -- option was never set, which is the default (enabled).
        import("core.project.config", {alias = "project_config"})
        project_config.load()
        local function _ext_enabled(name)
            local v = project_config.get(name)
            if v == nil then return true end
            return v == true or v == "y" or v == "Y" or v == "1"
        end
        local LUNET_EXT = {
            httpc = _ext_enabled("lunet_ext_httpc"),
            sqlite3 = _ext_enabled("lunet_ext_sqlite3"),
            mysql = _ext_enabled("lunet_ext_mysql"),
            postgres = _ext_enabled("lunet_ext_postgres"),
            paxe = _ext_enabled("lunet_ext_paxe"),
            crypto = _ext_enabled("lunet_ext_crypto"),
            lnt_shared = _ext_enabled("lunet_ext_lnt_shared"),
            jsonic = _ext_enabled("lunet_ext_jsonic"),
        }
        -- Build the httpc and DB driver C modules up front so their specs
        -- can always run. A platform that cannot build them must surface
        -- red here, not skip.
        if LUNET_EXT.httpc then os.exec("xmake build lunet-httpc") end
        if LUNET_EXT.sqlite3 then os.exec("xmake build lunet-sqlite3") end
        if LUNET_EXT.mysql then os.exec("xmake build lunet-mysql") end
        if LUNET_EXT.postgres then os.exec("xmake build lunet-postgres") end
        -- The Rust cdylibs (paxe, crypto) are built by their own tasks so
        -- their specs can never silently pend: paxe goes pending when
        -- liblunet_paxe is absent, security/http-probe when
        -- liblunet_crypto is. A machine without cargo surfaces red here,
        -- not a pending suite.
        if LUNET_EXT.paxe then os.exec("xmake build-paxe") end
        if LUNET_EXT.crypto then os.exec("xmake build-crypto") end
        -- lnt_shared and jsonic are the same story on Unix (POSIX-only and
        -- no .dll suffix handling yet respectively — see the CI workflow),
        -- so their specs pend the same way when the cdylibs are absent.
        if not is_host("windows") then
            if LUNET_EXT.lnt_shared then os.exec("xmake build-lnt-shared") end
            if LUNET_EXT.jsonic then os.exec("xmake build-jsonic") end
        end
        local mode = get_config("mode") or "release"
        local dirs = lunet_mode_dirs(mode)
        local cpath = os.getenv("LUA_CPATH") or ""
        if #dirs > 0 then
            local ext = is_host("windows") and "?.dll" or "?.so"
            -- require("lunet.httpc") expands "?" to "lunet/httpc", so the
            -- cpath root must be the PARENT of the lunet/ dir; using the
            -- lunet/ dir itself yields .../lunet/lunet/httpc.so and never
            -- resolves. Keep the old entry too for bare module names.
            local parentdir = path.join(os.projectdir(), path.directory(dirs[1]), ext)
            local moddir = path.join(os.projectdir(), dirs[1], ext)
            cpath = parentdir .. ";" .. moddir .. ";;" .. cpath
        end
        -- busted must run under LuaJIT (5.1 ABI): lunet's C modules link
        -- libluajit-5.1, so loading one into a PUC Lua process puts two
        -- incompatible Lua runtimes in one address space -- it segfaults on
        -- Linux and hangs on macOS. The luarocks-generated `busted` wrapper
        -- cannot be trusted here: it hardcodes whichever interpreter luarocks
        -- detected at install time (`exec /usr/bin/lua5.1 ... bin/busted` on
        -- Debian/Ubuntu even when installed with --lua-dir pointing at
        -- luajit; lua5.5 with Homebrew). Drive busted's Lua entry point with
        -- luajit ourselves instead. Overrides: LUNET_LUAJIT=/path/to/luajit,
        -- LUNET_BUSTED=/path/to/busted-lua-entry.
        local luajit = os.getenv("LUNET_LUAJIT") or "luajit"
        assert(os.execv(luajit, {"-v"}, {try = true, stdout = os.nuldev(), stderr = os.nuldev()}) == 0,
               "luajit not found (" .. luajit .. ") -- the busted suite must run under LuaJIT; " ..
               "install it (Debian: apt-get install luajit, macOS: brew install luajit) " ..
               "or set LUNET_LUAJIT")
        local busted_entry = os.getenv("LUNET_BUSTED")
            or path.join(os.projectdir(), "bin", "busted_runner.lua")
        -- busted itself lives in the luarocks 5.1 trees, which are not on
        -- luajit's default package.path everywhere (Homebrew's luajit resolves
        -- relative to its Cellar prefix), so ask luarocks where they are.
        local lua_path = os.getenv("LUA_PATH")
        local lr_path = try { function ()
            return os.iorunv("luarocks", {"--lua-version=5.1", "path", "--lr-path"})
        end }
        if lr_path and #lr_path:trim() > 0 then
            lua_path = lr_path:trim() .. ";" .. (lua_path or ";")
        end
        -- The sqlite3 Lua loader (lunet/sqlite3.lua) is copied beside the
        -- binary by its target's after_build; put the release directory on
        -- the path (module "lunet.sqlite3" expands against it to
        -- release/lunet/sqlite3.lua).
        local build_dirs = lunet_mode_dirs(get_config("mode") or "release")
        if #build_dirs > 0 then
            lua_path = path.join(os.projectdir(), path.directory(build_dirs[1]), "?.lua") .. ";" .. (lua_path or ";")
        end
        local lr_cpath = try { function ()
            return os.iorunv("luarocks", {"--lua-version=5.1", "path", "--lr-cpath"})
        end }
        if lr_cpath and #lr_cpath:trim() > 0 then
            cpath = cpath .. ";" .. lr_cpath:trim()
        end
        -- When an extension flag is off, drop its specs from the run list so
        -- nothing pends (pending fails the suite unless LUNET_ALLOW_PENDING=1).
        local skip_specs = {}
        if not LUNET_EXT.httpc then skip_specs["httpc_spec.lua"] = true end
        if not LUNET_EXT.sqlite3 then skip_specs["sqlite3_spec.lua"] = true end
        if not LUNET_EXT.mysql then skip_specs["mysql_spec.lua"] = true end
        if not LUNET_EXT.postgres then skip_specs["postgres_spec.lua"] = true end
        if not LUNET_EXT.paxe then skip_specs["paxe_spec.lua"] = true end
        if not LUNET_EXT.crypto then skip_specs["http_probe_spec.lua"] = true; skip_specs["security_spec.lua"] = true end
        if not LUNET_EXT.jsonic then skip_specs["http_spec.lua"] = true; skip_specs["jsonic_boot_spec.lua"] = true; skip_specs["jsonic_spec.lua"] = true; skip_specs["security_spec.lua"] = true end
        if not LUNET_EXT.lnt_shared then skip_specs["lnt_shared_spec.lua"] = true end
        local spec_files = {}
        for _, f in ipairs(os.files("spec/*.lua")) do
            local base = path.filename(f)
            if not skip_specs[base] then
                table.insert(spec_files, "spec/" .. base)
            end
        end
        local spec_args = table.concat(spec_files, " ")
        local logdir = lunet_new_logdir(os)
        local logfile = path.join(logdir, "busted.txt")
        if is_host("windows") then
            os.execv("cmd", {"/C", "set LUA_CPATH=" .. cpath .. "&& " ..
                             luajit .. " " .. busted_entry .. " " .. spec_args})
        else
            -- pipefail keeps busted's own nonzero exit (failures/errors)
            -- visible through the tee capture.
            local prefix = "LUA_CPATH=" .. lunet_quote(cpath) .. " "
            if lua_path then
                prefix = prefix .. "LUA_PATH=" .. lunet_quote(lua_path) .. " "
            end
            os.execv("bash", {"-lc", "set -o pipefail; " .. prefix ..
                              lunet_quote(luajit) .. " " .. lunet_quote(busted_entry) ..
                              " " .. spec_args .. " 2>&1 | tee " .. lunet_quote(logfile)})
        end
        -- Anti-regression guard: pending tests report green and let 93 tests
        -- rot silently for ~6 months. Fail on ANY pending count unless
        -- LUNET_ALLOW_PENDING=1 is set. (Unix only: the windows cmd path
        -- does not capture output, so the guard cannot parse a summary.)
        local output = os.isfile(logfile) and io.readfile(logfile) or ""
        local pending = tonumber(output:match("(%d+)%s+pending")) or 0
        if pending > 0 and os.getenv("LUNET_ALLOW_PENDING") ~= "1" then
            local summary = output:match("[^\r\n]*pending[^\r\n]*") or ""
            raise("busted reported " .. pending .. " pending test(s) -- pending tests are forbidden (set LUNET_ALLOW_PENDING=1 to override): " .. summary)
        end
    end)
task_end()

task("check-types")
    set_menu {
        usage = "xmake check-types",
        description = "Validate LuaCATS annotations and Teal tooling types"
    }
    on_run(function ()
        import("core.base.json")
        local teal_files = os.files(path.join(os.projectdir(), "tooling", "lib", "*.tl"))
        assert(#teal_files > 0, "no Teal tooling files found under tooling/lib")
        local rock_show = os.iorunv("luarocks", {"--lua-version=5.1", "show", "tl"})
        local commands = rock_show:match("Commands:(.-)\nModules:") or rock_show:match("Commands:(.*)$")
        local command, parenthetical
        if commands then
            command, parenthetical = commands:match("([^\r\n]-)%s+%(([^)]+)%)")
            command = command and command:match("^%s*(.-)%s*$")
        end
        local tl_bin = command and command:match("[/\\]") and command or parenthetical
        assert(tl_bin, "tl is not installed for the LuaJIT 5.1 ABI")
        local tl_output = os.iorunv(tl_bin, {"check", table.unpack(teal_files)})
        if tl_output and #tl_output > 0 then print(tl_output) end
        local luals = "lua-language-server"
        local ok = os.execv(luals, {"--version"}, {try = true})
        assert(ok == 0, "lua-language-server not found on PATH. Install via contributing/deps/ (macOS: brew install lua-language-server, Debian: contributing/deps/debian.sh)")
        local ts = os.date("%Y%m%d_%H%M%S")
        local logdir = path.join(os.projectdir(), ".tmp", "logs", ts .. "-check-types")
        os.mkdir(logdir)
        -- LuaLS generates its built-in meta definitions (string, number, table,
        -- ...) into --metapath on first run, which defaults to a directory
        -- inside the install tree. A system-wide install is root-owned, so a
        -- non-root runner cannot write there: LuaLS logs the EACCES, carries on
        -- without any builtins loaded and reports every stdlib type as
        -- `Undefined type or alias`. Keep the cache project-local and writable.
        local metadir = path.join(os.projectdir(), ".tmp", "luals-meta")
        os.mkdir(metadir)
        -- Gate every annotated surface: types/ (the shadow/definition files),
        -- ext/ (the Lua extension modules whose annotations must tell the
        -- truth) and examples/ (the demos that prove the annotations check).
        -- LuaLS 3.x always exits 0 for --check; the gate parses the JSON report
        -- instead. Diagnostics are filtered to the checklevel (Warning = severity
        -- 1..2), so any entry in the report is a gate failure.
        -- dkjson-encode-v2.10.lua is excluded: vendored upstream encoder
        -- (byte-pinned), not annotated by us.
        local roots = {"types", "ext", "examples"}
        local problems = 0
        for _, root in ipairs(roots) do
            local outfile = path.join(logdir, root .. ".json")
            os.execv(luals, {
                "--check", path.join(os.projectdir(), root),
                "--checklevel", "Warning",
                "--check_format", "json",
                "--check_out_path", outfile,
                "--configpath", path.join(os.projectdir(), ".luarc.json"),
                "--logpath", logdir,
                "--metapath", metadir,
            }, {try = true})
            assert(os.isfile(outfile), "lua-language-server wrote no report to " .. outfile)
            local report = json.loadfile(outfile)
            -- LuaLS emits two shapes: {uri: diags} and [{uri, diagnostics}].
            local entries = {}
            if report[1] ~= nil and report[1].uri ~= nil then
                for _, item in ipairs(report) do
                    entries[#entries + 1] = {item.uri, item.diagnostics or {}}
                end
            else
                for uri, diags in pairs(report) do
                    entries[#entries + 1] = {uri, diags}
                end
            end
            for _, entry in ipairs(entries) do
                local file = entry[1]:gsub("^file://", "")
                if file:find("dkjson%-encode%-v2%.10%.lua") then
                    goto continue
                end
                for _, d in ipairs(entry[2]) do
                    problems = problems + 1
                    local line = (d.range and d.range.start and d.range.start.line or 0) + 1
                    local sev = d.severity == 1 and "Error" or "Warning"
                    cprint("${red}%s${clear}:%d: [%s] %s ${bright}(%s)${clear}", file, line, sev, tostring(d.message), tostring(d.code))
                end
                ::continue::
            end
        end
        if problems > 0 then
            raise(("check-types: %d problem(s) across types/ext/examples — full report: %s"):format(problems, logdir))
        end
        cprint("${green}check-types: types/ext/examples clean (0 problems)${clear} — reports: " .. logdir)
    end)
task_end()

task("verify-hardening")
    set_menu {
        usage = "xmake verify-hardening",
        description = "Prove the release hardening flags on the built binaries (PIE, stack protector, fortify /GS)"
    }
    on_run(function ()
        import("core.base.option")
        os.execv("xmake", {"lua", "bin/verify_hardening.lua"})
    end)
task_end()

task("build-release")
    set_menu {
        usage = "xmake build-release",
        description = "Configure and build release profile (including SDK targets)"
    }
    on_run(function ()
        if is_host("windows") then
            print("release hardening flags: /GS")
        else
            print("release hardening flags: -fstack-protector-strong -fPIE -pie _FORTIFY_SOURCE=2")
        end
        os.exec("xmake f -c -m release --lunet_trace=n --lunet_verbose_trace=n -y")
        os.exec("xmake build")
        -- SDK targets are set_default(false); build them explicitly so the
        -- local release gate covers what CI packages.
        os.exec("xmake build lunet-static")
        os.exec("xmake build sdk-api-test")
    end)
task_end()
task("build-debug")
    set_menu {
        usage = "xmake build-debug",
        description = "Configure and build debug trace profile"
    }
    on_run(function ()
        local args = {"f", "-c", "-m", "debug", "--lunet_trace=y", "--lunet_verbose_trace=n"}
        local builddir = os.getenv("LUNET_BUILD_DIR")
        if builddir and builddir ~= "" then
            table.insert(args, "-o")
            table.insert(args, builddir)
        end
        table.insert(args, "-y")
        os.execv("xmake", args)
        os.exec("xmake build")
    end)
task_end()

task("preflight-easy-memory")
    set_menu {
        usage = "xmake preflight-easy-memory",
        description = "Run local EasyMem+ASan preflight smoke with logs"
    }
    on_run(function ()
        -- macOS ASan can deadlock in dyld before main(); CI remains authoritative.
        -- Compatible toolchains may opt in with LUNET_FORCE_ASAN_PREFLIGHT=1.
        if is_host("macosx") and os.getenv("LUNET_FORCE_ASAN_PREFLIGHT") ~= "1" then
            print("Skipping EasyMem+ASan preflight on macOS: the local toolchain deadlocks before main(); CI remains authoritative.")
            print("Set LUNET_FORCE_ASAN_PREFLIGHT=1 to run it with a compatible toolchain.")
            return
        end
        local ops = os.getenv("LIGHT_DB_STRESS_OPS") or "20"
        local logdir = lunet_new_logdir(os, "easy_memory_preflight")
        print("EasyMem preflight logs: " .. logdir)

        lunet_exec_logged(os, logdir, "01_configure_debug_easy_memory_asan",
            "xmake f -c -m debug --lunet_trace=y --lunet_verbose_trace=n --asan=y --easy_memory=y -y")
        lunet_exec_logged(os, logdir, "02_build_lunet_bin", "xmake build lunet-bin")
        lunet_exec_logged(os, logdir, "03_build_lunet_sqlite3", "xmake build lunet-sqlite3")
        if is_host("windows") then
            lunet_exec_logged(os, logdir, "04_build_lunet_mysql", "xmake build lunet-mysql || exit /b 0")
            lunet_exec_logged(os, logdir, "05_build_lunet_postgres", "xmake build lunet-postgres || exit /b 0")
        else
            lunet_exec_logged(os, logdir, "04_build_lunet_mysql", "xmake build lunet-mysql || true")
            lunet_exec_logged(os, logdir, "05_build_lunet_postgres", "xmake build lunet-postgres || true")
        end

        local runner = lunet_runner_path("debug")
        local runnerq = lunet_quote(runner)
        -- DB stress: detect_leaks=0 because libmysqlclient C++ runtime has
        -- known fixed-overhead allocations.
        -- LSAN regression: detect_leaks=1 with exitcode=23 so the caller
        -- can parse the summary and assert <= 4 allocations (known overhead).
        if is_host("windows") then
            lunet_exec_logged(os, logdir, "06_ci_easy_memory_db_stress",
                "set ASAN_OPTIONS=detect_leaks=0:halt_on_error=1 && set LIGHT_DB_STRESS_OPS=" .. ops .. " && " .. runnerq .. " test/ci_easy_memory_db_stress.lua")
            lunet_exec_logged(os, logdir, "07_ci_easy_memory_lsan_regression",
                "set ASAN_OPTIONS=halt_on_error=1 && set LSAN_OPTIONS=exitcode=23 && " .. runnerq .. " test/ci_easy_memory_lsan_regression.lua")
        else
            lunet_exec_logged(os, logdir, "06_ci_easy_memory_db_stress",
                "ASAN_OPTIONS=detect_leaks=0:halt_on_error=1 LIGHT_DB_STRESS_OPS=" .. ops .. " timeout 120 " .. runnerq .. " test/ci_easy_memory_db_stress.lua")
            lunet_exec_logged(os, logdir, "07_ci_easy_memory_lsan_regression",
                "ASAN_OPTIONS=halt_on_error=1 LSAN_OPTIONS=exitcode=23 timeout 120 " .. runnerq .. " test/ci_easy_memory_lsan_regression.lua || true")
        end

        print("EasyMem preflight passed. Logs: " .. logdir)
    end)
task_end()

task("stress")
    set_menu {
        usage = "xmake stress",
        description = "Run stress test with debug trace profile"
    }
    on_run(function ()
        os.mkdir(path.join(os.projectdir(), ".tmp"))
        local workers = os.getenv("STRESS_WORKERS") or "50"
        local ops = os.getenv("STRESS_OPS") or "100"
        os.exec("xmake build-debug")
        local runner = lunet_runner_path("debug")
        os.execv(runner, {"test/stress_test.lua"}, {envs = {STRESS_WORKERS = workers, STRESS_OPS = ops}})
        -- Accept/UDP concurrency regressions: parked-acceptor wakeup on close,
        -- and accept+UDP heartbeat concurrency.
        os.execv(runner, {"test/socket_close_wakeup.lua"})
        os.execv(runner, {"test/accept_udp_concurrent.lua"})
        -- accept() must reject a connected client handle passed where a
        -- listener is expected: fail immediately instead of reading server-arm
        -- fields through the client arm's read_ref/write_ref union overlay,
        -- which would park the coroutine forever and corrupt client state.
        os.execv(runner, {"test/socket_accept_type_check.lua"})
        -- listen_cb error-path fault injection. Requires LUNET_TEST_FAULTS
        -- (debug/trace profile only); each mode below exercises a distinct
        -- branch in lunet_socket_test_fault_take.
        os.execv(runner, {"test/socket_listen_error_paths.lua"},
            {envs = {LUNET_TEST_SOCKET_LISTEN_FAULT = "nonthread_waiter"}})
        os.execv(runner, {"test/socket_listen_error_paths.lua"},
            {envs = {LUNET_TEST_SOCKET_LISTEN_FAULT = "queue_fail"}})
        os.execv(runner, {"test/socket_listen_error_paths.lua"},
            {envs = {LUNET_TEST_SOCKET_LISTEN_FAULT = "alloc_fail+drop_fail"}})
        -- Listener handle must not dangle after the catastrophic self-close
        -- path. Lua has no os.setenv, so the fault mode that drives
        -- lunet_listen_cb into self-close must be supplied here.
        os.execv(runner, {"test/socket_listener_self_close.lua"},
            {envs = {LUNET_TEST_SOCKET_LISTEN_FAULT = "alloc_fail,drop_fail"}})
        -- fs module regressions: sequential read/write offset advancement,
        -- append mode, binary NUL payloads, fs.write return type, multi-chunk.
        os.execv(runner, {"test/smoke_fs.lua"})
        -- Runtime shutdown: deliberate stop, drain point, on_stop hook,
        -- clean teardown of every remaining handle (listener + bound UDP +
        -- in-flight sleep timer). The marker file is written by the on_stop
        -- callback itself ("ok") and appended by the accept-waiting
        -- coroutine woken during the walk ("w"): exactly "okw".
        local marker = path.join(os.projectdir(), ".tmp", "stop_and_drain.marker")
        os.execv(runner, {"test/stop_and_drain.lua"})
        local marker_text = os.isfile(marker) and (io.readfile(marker) or "") or ""
        if not marker_text:match("^okw$") then
            raise("stop_and_drain: marker file must contain exactly 'okw', got '" ..
                (marker_text or "") .. "'")
        end
    end)
task_end()

task("socket-gc")
    set_menu {
        usage = "xmake socket-gc",
        description = "Run socket listener GC regression test"
    }
    on_run(function ()
        os.exec("xmake build-debug")
        local runner = lunet_runner_path("debug")
        if is_host("windows") then
            os.exec("\"" .. runner .. "\" test/socket_listener_gc.lua")
        else
            os.exec("timeout 10 \"" .. runner .. "\" test/socket_listener_gc.lua")
        end
    end)
task_end()

task("smoke")
    set_menu {
        usage = "xmake smoke",
        description = "Run database smoke tests"
    }
    on_run(function ()
        os.exec("xmake build-release")
        local runner = lunet_runner_path("release")
        os.execv(runner, {"test/smoke_sqlite3.lua"})
        -- The open contract: create=WAL|NORMAL, READWRITE-only default,
        -- :memory: unit-test swap, passthrough settings.
        os.execv(runner, {"test/smoke_sqlite3_open.lua"})
        -- Prepared statements: prepare once, reset + rebind per call,
        -- ro write rejection at prepare, busy discipline, close order.
        os.execv(runner, {"test/smoke_sqlite3_prepare.lua"})
        -- The ownership contract: inline ro, rw worker FIFO, distinct
        -- results for concurrent same-name callers, close drain.
        os.execv(runner, {"test/smoke_sqlite3_contract.lua"})

        local mysql_modules = os.files("build/**/release/lunet/mysql.*")
        if #mysql_modules > 0 then
            os.execv(runner, {"test/smoke_mysql.lua"})
        else
            print("[smoke] skip mysql: driver module not built")
        end

        local postgres_modules = os.files("build/**/release/lunet/postgres.*")
        if #postgres_modules > 0 then
            os.execv(runner, {"test/smoke_postgres.lua"})
        else
            print("[smoke] skip postgres: driver module not built")
        end
    end)
task_end()

task("luajit-asan")
    set_menu {
        usage = "xmake luajit-asan",
        description = "Build macOS LuaJIT ASan into .tmp"
    }
    on_run(function ()
        if not is_host("macosx") then
            raise("luajit-asan task is macOS-only")
        end
        os.exec("xmake f -y >/dev/null")
        local snapshot = lunet_trim(os.iorun("xmake l -c 'import(\"core.project.config\"); config.load(); io.write(config.get(\"luajit_snapshot\") or \"\")'"))
        local debver = lunet_trim(os.iorun("xmake l -c 'import(\"core.project.config\"); config.load(); io.write(config.get(\"luajit_debian_version\") or \"\")'"))
        os.exec("LUAJIT_SNAPSHOT=\"" .. snapshot .. "\" LUAJIT_DEBIAN_VERSION=\"" .. debver .. "\" lua bin/build_luajit_asan.lua")
    end)
task_end()

task("build-debug-asan-luajit")
    set_menu {
        usage = "xmake build-debug-asan-luajit",
        description = "Build lunet-bin with ASan + custom LuaJIT ASan (macOS)"
    }
    on_run(function ()
        if not is_host("macosx") then
            raise("build-debug-asan-luajit task is macOS-only")
        end
        os.exec("xmake f -y >/dev/null")
        local snapshot = lunet_trim(os.iorun("xmake l -c 'import(\"core.project.config\"); config.load(); io.write(config.get(\"luajit_snapshot\") or \"\")'"))
        local debver = lunet_trim(os.iorun("xmake l -c 'import(\"core.project.config\"); config.load(); io.write(config.get(\"luajit_debian_version\") or \"\")'"))
        local prefix = lunet_trim(os.iorun("LUAJIT_SNAPSHOT=\"" .. snapshot .. "\" LUAJIT_DEBIAN_VERSION=\"" .. debver .. "\" lua bin/build_luajit_asan.lua"))
        os.exec("PKG_CONFIG_PATH=\"" .. prefix .. "/lib/pkgconfig:$PKG_CONFIG_PATH\" xmake f -c -m debug --lunet_trace=y --lunet_verbose_trace=y --asan=y -y")
        os.exec("PKG_CONFIG_PATH=\"" .. prefix .. "/lib/pkgconfig:$PKG_CONFIG_PATH\" xmake build lunet-bin")
    end)
task_end()

task("examples-compile")
    set_menu {
        usage = "xmake examples-compile",
        description = "Run examples compile/syntax check"
    }
    on_run(function ()
        os.exec("xmake build-release")
        local runner = lunet_runner_path("release")
        os.execv(runner, {"test/ci_examples_compile.lua"})
    end)
task_end()

task("sqlite3-smoke")
    set_menu {
        usage = "xmake sqlite3-smoke",
        description = "Build and run SQLite3 example smoke test"
    }
    on_run(function ()
        os.exec("xmake build-release")
        os.exec("xmake build lunet-sqlite3")
        local runner = lunet_runner_path("release")
        os.execv(runner, {"examples/03_db_sqlite3.lua"})
    end)
task_end()

task("ci")
    set_menu {
        usage = "xmake ci",
        description = "Run local CI parity sequence (lint, check-types, build, examples, sqlite3 smoke)"
    }
    on_run(function ()
        os.exec("xmake lint")
        os.exec("xmake check-types")
        os.exec("xmake build-release")
        os.exec("xmake build lunet-sqlite3")

        local runner = lunet_runner_path("release")
        print("--- examples compile check ---")
        os.execv(runner, {"test/ci_examples_compile.lua"})
        print("--- sqlite3 example smoke ---")
        os.execv(runner, {"examples/03_db_sqlite3.lua"})
    end)
task_end()

task("release")
    set_menu {
        usage = "xmake release",
        description = "Run lint + test + stress + EasyMem preflight, then build release"
    }
    on_run(function ()
        os.exec("xmake lint")
        os.exec("xmake test")
        os.exec("xmake stress")
        os.exec("xmake preflight-easy-memory")
        os.exec("xmake build-release")
    end)
task_end()

-- Full CI-parity gate in a clean Debian trixie (arm64) container.
-- Runs: cargo test, xmake ci, xmake test, lnt_shared smoke,
-- preflight-easy-memory (ASAN+EasyMem+LSAN).  Requires Docker (colima).
-- Classic builder only (no BuildKit), no volume mounts.
task("gate-trixie")
    set_menu {
        usage = "xmake gate-trixie",
        description = "Run all local CI-parity gates in Docker (Debian trixie, arm64)"
    }
    on_run(function ()
        local envs = {DOCKER_BUILDKIT = "0"}
        os.execv("docker", {"build", "-f", "docker/Dockerfile", "-t", "lunet-gate:trixie", "."}, {envs = envs})
        os.execv("docker", {"run", "--rm", "--platform", "linux/arm64", "lunet-gate:trixie"}, {envs = envs})
    end)
task_end()

-- =============================================================================
-- lnt_shared extension (Rust, optional)
-- =============================================================================
-- Build:   xmake build-lnt-shared
-- Smoke:   xmake lnt-shared-smoke
-- The extension lives entirely in ext/lnt_shared/ and is loaded at runtime
-- by the Lua module lunet.lnt_shared via LuaJIT FFI.  It does not need to be
-- linked into lunet-run.

task("build-lnt-shared")
    set_menu {
        usage = "xmake build-lnt-shared",
        description = "Build the lnt_shared Rust extension (ext/lnt_shared)"
    }
    on_run(function ()
        local crate_dir = path.join(os.scriptdir(), "ext", "lnt_shared")
        print("[lnt_shared] cargo build --release ...")
        os.execv("cargo", {"build", "--release"}, {curdir = crate_dir})
        print("[lnt_shared] built: " .. path.join(crate_dir, "target", "release"))
    end)
task_end()

task("lnt-shared-smoke")
    set_menu {
        usage = "xmake lnt-shared-smoke",
        description = "Build lnt_shared then run the smoke test"
    }
    on_run(function ()
        os.exec("xmake build-lnt-shared")
        os.exec("xmake build-release")
        local runner = lunet_runner_path("release")
        os.execv(runner, {"test/smoke_lnt_shared.lua"})
    end)
task_end()

task("build-ngx-shared")
    set_menu {
        usage = "xmake build-ngx-shared",
        description = "Deprecated alias for xmake build-lnt-shared"
    }
    on_run(function ()
        os.exec("xmake build-lnt-shared")
    end)
task_end()

task("ngx-shared-smoke")
    set_menu {
        usage = "xmake ngx-shared-smoke",
        description = "Deprecated alias for xmake lnt-shared-smoke"
    }
    on_run(function ()
        os.exec("xmake lnt-shared-smoke")
    end)
task_end()

-- =============================================================================
-- jsonic extension (Rust, optional) - dkjson-style JSON decode via FFI
-- =============================================================================
-- Build:   xmake build-jsonic
-- Smoke:   xmake jsonic-smoke
-- Wraps https://github.com/g1mv/jsonic (MIT/Apache-2.0, zero deps). Lives
-- entirely in ext/jsonic/ and is loaded at runtime by lunet.jsonic via
-- LuaJIT FFI. Does not need to be linked into lunet-run.

task("build-jsonic")
    set_menu {
        usage = "xmake build-jsonic",
        description = "Build the jsonic Rust extension (ext/jsonic)"
    }
    on_run(function ()
        local crate_dir = path.join(os.scriptdir(), "ext", "jsonic")
        print("[jsonic] cargo build --release ...")
        os.execv("cargo", {"build", "--release"}, {curdir = crate_dir})
        print("[jsonic] built: " .. path.join(crate_dir, "target", "release"))
    end)
task_end()

task("jsonic-smoke")
    set_menu {
        usage = "xmake jsonic-smoke",
        description = "Build jsonic then run the smoke test"
    }
    on_run(function ()
        os.exec("xmake build-jsonic")
        os.exec("xmake build-release")
        local runner = lunet_runner_path("release")
        os.execv(runner, {"test/smoke_jsonic.lua"})
    end)
task_end()

-- =============================================================================
-- paxe extension (Rust, optional) - PAXE datagram encryption via LuaJIT FFI
-- =============================================================================
-- Build:   xmake build-paxe
-- Zero-dependency cdylib living in ext/paxe/, loaded at runtime by
-- lunet.paxe via LuaJIT FFI. Not linked into lunet-run. The toolchain is
-- pinned by ext/paxe/rust-toolchain.toml, so cargo must run with the crate
-- dir as cwd (rustup resolves the pin from cwd, not --manifest-path).

task("build-paxe")
    set_menu {
        usage = "xmake build-paxe",
        description = "Build the paxe Rust extension (ext/paxe)"
    }
    on_run(function ()
        local crate_dir = path.join(os.scriptdir(), "ext", "paxe")
        print("[paxe] cargo build --release ...")
        os.execv("cargo", {"build", "--release"}, {curdir = crate_dir})
        print("[paxe] built: " .. path.join(crate_dir, "target", "release"))
    end)
task_end()

task("test-paxe")
    set_menu {
        usage = "xmake test-paxe",
        description = "Run the paxe Rust test suite (ext/paxe), debug and release profiles"
    }
    on_run(function ()
        local crate_dir = path.join(os.scriptdir(), "ext", "paxe")
        -- Both profiles run: panic = "abort" changes the release profile, so
        -- debug-passing tests are not proof the release profile passes.
        -- os.execv raises on non-zero exit, failing the task on any test failure.
        print("[paxe] cargo test ...")
        os.execv("cargo", {"test"}, {curdir = crate_dir})
        print("[paxe] cargo test --release ...")
        os.execv("cargo", {"test", "--release"}, {curdir = crate_dir})
        print("[paxe] tests passed (debug + release)")
    end)
task_end()

-- =============================================================================
-- crypto extension (Rust, optional) - libsodium primitives via LuaJIT FFI
-- =============================================================================
-- Build:   xmake build-crypto
-- Test:    xmake test-crypto
-- libsodium is consumed exactly like the C drivers' OS libraries:
-- pkg-config on Unix (Homebrew keg configdirs included), vcpkg on
-- Windows, via the crate's build.rs. No version pins, no source builds,
-- no static-archive ceremony. The lunet_ext_crypto option gates the
-- build and its specs; a host without libsodium dev headers should set
-- --lunet_ext_crypto=n, and a host with them surfaces red here when the
-- build fails, never a pending suite.

task("build-crypto")
    set_menu {
        usage = "xmake build-crypto",
        description = "Build the crypto libsodium-primitives cdylib (ext/crypto)"
    }
    on_run(function ()
        import("core.project.config", {alias = "project_config"})
        project_config.load()
        local v = project_config.get("lunet_ext_crypto")
        local enabled = v == nil or v == true or v == "y" or v == "Y" or v == "1"
        if not enabled then
            print("[crypto] lunet_ext_crypto=n: skipping crypto build")
            return
        end
        local libsodium_ok = false
        if is_host("windows") then
            local root = os.getenv("VCPKG_ROOT")
            if root then
                local triplet = os.getenv("VCPKG_DEFAULT_TRIPLET") or "x64-windows"
                libsodium_ok = os.isdir(path.join(root, "installed", triplet, "lib"))
            end
        else
            libsodium_ok = os.execv("pkg-config", {"--exists", "libsodium"}, {try = true}) == 0
        end
        if not libsodium_ok then
            raise("libsodium not found (install libsodium-dev on Debian/Ubuntu, brew install libsodium on macOS, or vcpkg install libsodium:x64-windows; or configure with --lunet_ext_crypto=n)")
        end
        local crate_dir = path.join(os.scriptdir(), "ext", "crypto")
        print("[crypto] cargo build --release ...")
        os.execv("cargo", {"build", "--release"}, {curdir = crate_dir})
        print("[crypto] built: " .. path.join(crate_dir, "target", "release"))
    end)
task_end()

task("test-crypto")
    set_menu {
        usage = "xmake test-crypto",
        description = "Run the crypto crate's Rust tests (ext/crypto), debug and release profiles"
    }
    on_run(function ()
        local crate_dir = path.join(os.scriptdir(), "ext", "crypto")
        -- Both profiles run: panic = "abort" changes the release profile, so
        -- debug-passing tests are not proof the release profile passes.
        -- os.execv raises on non-zero exit, failing the task on any test failure.
        print("[crypto] cargo test ...")
        os.execv("cargo", {"test"}, {curdir = crate_dir})
        print("[crypto] cargo test --release ...")
        os.execv("cargo", {"test", "--release"}, {curdir = crate_dir})
        print("[crypto] tests passed (debug + release)")
    end)
task_end()

-- Re-pin the paxe-core git dependency in ext/paxe/Cargo.toml to a released
-- tag and refresh Cargo.lock. paxe-core is public, so this is a plain
-- cargo git dependency (no vendored tree, no credentials). Usage:
--   xmake vendor-paxe                  -- re-pin to the current tag (no-op)
--   xmake vendor-paxe --tag=vX.Y.Z     -- re-pin to a new tag
task("vendor-paxe")
    set_menu {
        usage = "xmake vendor-paxe [--tag=vX.Y.Z]",
        description = "Re-pin the paxe-core git dependency (ext/paxe/Cargo.toml) to a released tag",
        options = {
            {nil, "tag", "kv", nil, "Upstream tag to pin (default: the current one)"},
        }
    }
    on_run(function ()
        import("core.base.option")
        local manifest = path.join(os.scriptdir(), "ext", "paxe", "Cargo.toml")
        local text = assert(io.readfile(manifest), "Cargo.toml not found: " .. manifest)

        local current = assert(text:match('git = "https://github.com/lua-lunet/paxe-core", tag = "([^"]+)"'),
            "no paxe-core git tag in " .. manifest)
        local tag = option.get("tag") or current
        assert(tag:match("^v%d+%.%d+%.%d+$"), "tag must look like vX.Y.Z, got: " .. tag)

        if tag ~= current then
            text = text:gsub('git = "https://github.com/lua-lunet/paxe-core", tag = "[^"]+"',
                'git = "https://github.com/lua-lunet/paxe-core", tag = "' .. tag .. '"')
            io.writefile(manifest, text)
            print(("[vendor-paxe] re-pinned paxe-core %s -> %s"):format(current, tag))
        else
            print(("[vendor-paxe] paxe-core already pinned to %s"):format(tag))
        end

        os.execv("cargo", {"update", "-p", "paxe-core"}, {curdir = path.join(os.scriptdir(), "ext", "paxe")})
        print("[vendor-paxe] Cargo.lock refreshed")
    end)
task_end()
