describe("workflow cache policy", function()
  local function read_workflow(name)
    local path = ".github/workflows/" .. name
    local handle = assert(io.open(path, "r"), "cannot open " .. path)
    local body = handle:read("*a")
    handle:close()
    return body
  end

  local function key_lines(body, marker)
    local keys = {}
    for line in body:gmatch("[^\r\n]+") do
      if line:find(marker, 1, true) and line:match("^%s*key:") then
        table.insert(keys, line)
      end
    end
    assert.is_true(#keys > 0, "cache key not found: " .. marker)
    return keys
  end

  it("does not use run-vcpkg's internal cache", function()
    local body = read_workflow("build.yml")
    assert.is_truthy(body:match("uses: lukka/run%-vcpkg@v11.-doNotCache: true"))
  end)

  it("keys the vcpkg binary cache by baseline, triplet, and dependency script", function()
    local keys = key_lines(read_workflow("build.yml"), "windows-x64-vcpkg-bin-")
    assert.is_true(#keys == 1)
    local key = keys[1]
    assert.is_truthy(key:find("env.VCPKG_COMMIT", 1, true))
    assert.is_truthy(key:find("x64-windows", 1, true))
    assert.is_truthy(key:find("hashFiles('contributing/deps/windows.ps1')", 1, true))
    assert.is_nil(key:find("xmake.lua", 1, true))
    assert.is_nil(key:find("outputs.image", 1, true))
  end)

  it("keeps image identity out of pure installation caches", function()
    for _, workflow in ipairs({ "build.yml", "pages.yml" }) do
      local body = read_workflow(workflow)
      local markers = workflow == "pages.yml" and { "release-tools-v1-" } or {
        "xmake-install-v1-",
        "luals-3.15.0-v1",
        "release-tools-v1-",
        "lua51-qa-v1-",
      }
      for _, marker in ipairs(markers) do
        for _, key in ipairs(key_lines(body, marker)) do
          assert.is_nil(key:find("outputs.image", 1, true), marker)
          assert.is_nil(key:find("env.VCPKG_COMMIT", 1, true), marker)
        end
      end
    end
  end)

  it("requires an exact warm vcpkg cache on tag pushes and explicit validation", function()
    local body = read_workflow("build.yml")
    local requirement = body:match("VCPKG_REQUIRE_WARM:[^\n]+") or ""
    assert.is_truthy(body:find("VCPKG_REQUIRE_WARM:", 1, true))
    assert.is_truthy(requirement:find("inputs.require_vcpkg_cache_hit", 1, true))
    assert.is_truthy(requirement:find("startsWith(github.ref, 'refs/tags/v')", 1, true))
    assert.is_nil(requirement:find("refs/heads/main", 1, true))
    assert.is_truthy(body:find("-ValidateOnly -RequireWarmBinaryCache", 1, true))
  end)
end)
