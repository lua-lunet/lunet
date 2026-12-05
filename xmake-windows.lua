-- Windows dependency overlay. Included from xmake.lua on windows only;
-- the pkgconfig:: branches there remain the Unix path and are untouched.
--
-- This file declares the same package names against the vcpkg
-- installation tree that contributing/deps/windows.ps1 fills (and that
-- its binary cache restores in ~31s). No package manager runs at
-- configure time: add_requires(..., {system = true}) consults only the
-- on_fetch hooks below, so the configure step can never shell out to
-- vcpkg, never picks a different triplet, and never rebuilds
-- dependencies from source.
--
-- Import library names are resolved from the installed tree instead of
-- being hardcoded, so port file naming cannot rot into a silent
-- mismatch. A missing required library fails the configure step with a
-- named error; an optional driver returns nil so it stays optional,
-- exactly like the Unix pkgconfig:: optionality.

local function installed_tree()
    local root = os.getenv("VCPKG_ROOT")
    if not root then
        raise("xmake-windows.lua: VCPKG_ROOT is not set (run contributing/deps/windows.ps1 first)")
    end
    local triplet = os.getenv("VCPKG_DEFAULT_TRIPLET") or "x64-windows"
    return path.join(root, "installed", triplet)
end

-- Returns the first import library that exists in the installed tree.
-- Optional packages get a warning and nil; required packages raise.
local function resolve_link(libdir, names, package_name, optional)
    for _, name in ipairs(names) do
        if os.isfile(path.join(libdir, name .. ".lib")) then
            return name
        end
    end
    local message = "xmake-windows.lua: none of " .. table.concat(names, ", ") ..
        ".lib found in " .. libdir .. " for package " .. package_name
    if optional then
        print("warning: " .. message)
        return nil
    end
    raise(message)
end

local function fetch_info(tree, libnames, package_name, optional, extra_includedirs)
    local libdir = path.join(tree, "lib")
    local link = resolve_link(libdir, libnames, package_name, optional)
    if not link then
        return nil
    end
    local includedirs = {path.join(tree, "include")}
    for _, dir in ipairs(extra_includedirs or {}) do
        table.insert(includedirs, path.join(tree, dir))
    end
    return {links = {link}, linkdirs = {libdir}, includedirs = includedirs}
end

-- Core dependencies (required): the runtime links these on every build.
package("luajit")
    on_fetch(function (package, opt)
        return fetch_info(installed_tree(), {"lua51", "luajit"}, package:name(), false, {"include/luajit"})
    end)
package_end()

package("libuv")
    on_fetch(function (package, opt)
        return fetch_info(installed_tree(), {"uv", "libuv"}, package:name(), false, nil)
    end)
package_end()

package("zlib")
    on_fetch(function (package, opt)
        return fetch_info(installed_tree(), {"libz", "zlib1", "zlib"}, package:name(), false, nil)
    end)
package_end()

-- Database driver dependencies (optional, matching the Unix optionality).
package("sqlite3")
    on_fetch(function (package, opt)
        return fetch_info(installed_tree(), {"sqlite3"}, package:name(), true, nil)
    end)
package_end()

package("mysql")
    on_fetch(function (package, opt)
        return fetch_info(installed_tree(), {"libmysql", "mysqlclient"}, package:name(), true, nil)
    end)
package_end()

package("pq")
    on_fetch(function (package, opt)
        return fetch_info(installed_tree(), {"libpq"}, package:name(), true, nil)
    end)
package_end()

-- HTTP client dependency (optional).
package("curl")
    on_fetch(function (package, opt)
        return fetch_info(installed_tree(), {"libcurl"}, package:name(), true, nil)
    end)
package_end()

-- Crypto extension dependency (optional): same tree the cargo crate's
-- build.rs links against, so the LuaJIT FFI module and the Rust cdylib
-- share one libsodium.dll at runtime.
package("libsodium")
    on_fetch(function (package, opt)
        return fetch_info(installed_tree(), {"sodium", "libsodium"}, package:name(), true, nil)
    end)
package_end()

-- Register the project-local packages as system requirements. This makes
-- xmake invoke the on_fetch hooks above instead of trying a repository
-- package or silently producing a requirement without compiler flags.
add_requires("luajit", {alias = "luajit", system = true})
add_requires("libuv", {alias = "libuv", system = true})
add_requires("zlib", {alias = "zlib", system = true})
add_requires("sqlite3", {alias = "sqlite3", optional = true, system = true})
add_requires("mysql", {alias = "mysql", optional = true, system = true})
add_requires("pq", {alias = "pq", optional = true, system = true})
add_requires("curl", {alias = "curl", optional = true, system = true})
add_requires("libsodium", {alias = "libsodium", optional = true, system = true})
