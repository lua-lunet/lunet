-- Fail-closed release asset staging and remote verification.
-- Run from the repository root under LuaJIT.

local function fail(message)
    io.stderr:write("release-assets: " .. message .. "\n")
    os.exit(1)
end

local function quote(value)
    return "'" .. tostring(value):gsub("'", "'\\''") .. "'"
end

local function read_file(path)
    local file, err = io.open(path, "rb")
    if not file then fail("cannot read " .. path .. ": " .. tostring(err)) end
    local data = file:read("*a")
    file:close()
    return data
end

local function write_file(path, data)
    local file, err = io.open(path, "wb")
    if not file then fail("cannot write " .. path .. ": " .. tostring(err)) end
    file:write(data)
    file:close()
end

local function set_output(name, value)
    local path = os.getenv("GITHUB_OUTPUT")
    if path and path ~= "" then
        local file = assert(io.open(path, "ab"))
        file:write(name .. "=" .. tostring(value) .. "\n")
        file:close()
    end
end

local function run_result(command)
    local temp = ".tmp/release-assets-cmd." .. tostring(os.time()) .. "." .. tostring(math.random(100000, 999999))
    if os.getenv("RELEASE_ASSETS_DEBUG") then io.stderr:write("run: " .. command .. "\n") end
    local status = os.execute("{ " .. command .. "; } > " .. quote(temp) .. " 2>&1")
    local output = read_file(temp)
    os.remove(temp)
    return status, output
end

local function run(command)
    local status, output = run_result(command)
    if status ~= 0 then
        fail("command failed (" .. tostring(status) .. "): " .. command .. "\n" .. output)
    end
    return output
end

local function trim(value)
    return (value:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function lines(value)
    local result = {}
    for line in value:gmatch("[^\r\n]+") do
        result[#result + 1] = line
    end
    return result
end

local unix_artifacts = {
    { dir = "release-linux-amd64", name = "lunet-linux-amd64.tar.gz" },
    { dir = "release-linux-arm64", name = "lunet-linux-arm64.tar.gz" },
    { dir = "release-macos", name = "lunet-macos.tar.gz" },
    { dir = "release-sdk-linux-amd64", name = "lunet-linux-amd64-sdk.tar.gz" },
    { dir = "release-sdk-linux-arm64", name = "lunet-linux-arm64-sdk.tar.gz" },
    { dir = "release-sdk-macos", name = "lunet-macos-sdk.tar.gz" },
}

local windows_artifacts = {
    { dir = "release-windows", name = "lunet-windows-amd64.zip" },
    { dir = "release-sdk-windows", name = "lunet-windows-amd64-sdk.zip" },
}

local function path_kind(path)
    return trim(run("if [ -f " .. quote(path) .. " ] && [ ! -L " .. quote(path) .. " ]; then printf f; elif [ -L " .. quote(path) .. " ]; then printf l; else printf d; fi"))
end

local function file_size(path)
    return tonumber(trim(run("wc -c < " .. quote(path))))
end

local function validate_artifact(root, artifact)
    local dir = root .. "/" .. artifact.dir
    local entries = lines(run("find " .. quote(dir) .. " -mindepth 1 -maxdepth 1 -print | sort"))
    if #entries ~= 1 then
        fail(artifact.dir .. " must contain exactly one entry, found " .. #entries)
    end
    local path = entries[1]
    local name = path:match("([^/]+)$")
    if path_kind(path) ~= "f" or name ~= artifact.name then
        fail(artifact.dir .. " must contain only regular file " .. artifact.name)
    end
    local size = file_size(path)
    if size == 0 then fail("zero-length asset: " .. path) end
    return path, size
end

local function sha256(path)
    local output = trim(run("sha256sum " .. quote(path)))
    local digest = output:match("^(%x+)")
    if not digest or #digest ~= 64 then fail("invalid sha256 output for " .. path) end
    return digest
end

local function stage(mode, artifacts_root, stage_dir, checksum_dir, tag, repo_root)
    if not artifacts_root or not stage_dir or not checksum_dir or not tag or not repo_root then
        fail("usage: release_assets.lua stage-unix|stage-windows <artifacts> <stage> <checksums> <tag> <repo>")
    end
    local artifacts = mode == "stage-unix" and unix_artifacts or windows_artifacts
    if mode ~= "stage-unix" and mode ~= "stage-windows" then fail("unknown stage mode: " .. mode) end

    run("test ! -e " .. quote(stage_dir) .. " || test -z \"$(ls -A " .. quote(stage_dir) .. ")\"")
    run("mkdir -p " .. quote(stage_dir) .. " " .. quote(checksum_dir))

    local manifest = {}
    for _, artifact in ipairs(artifacts) do
        local source, size = validate_artifact(artifacts_root, artifact)
        local destination = stage_dir .. "/" .. artifact.name
        run("cp -- " .. quote(source) .. " " .. quote(destination))
        manifest[#manifest + 1] = { name = artifact.name, size = size, digest = sha256(destination) }
    end

    if mode == "stage-unix" then
        local template = read_file(repo_root .. "/bin/lunet_fetch_release.lua")
        local rendered = template:gsub("@RELEASE_TAG@", tag)
        if rendered:find("@RELEASE_TAG@", 1, true) then fail("fetch helper still contains placeholder") end
        local helper = stage_dir .. "/lunet_fetch_release_" .. tag .. ".lua"
        write_file(helper, rendered)
        local size = file_size(helper)
        manifest[#manifest + 1] = { name = "lunet_fetch_release_" .. tag .. ".lua", size = size, digest = sha256(helper) }
    end

    local expected = mode == "stage-unix" and 7 or 2
    if #manifest ~= expected then fail("internal manifest count mismatch") end

    local manifest_path = checksum_dir .. "/SHA256SUMS"
    local output = {}
    for _, entry in ipairs(manifest) do
        output[#output + 1] = entry.digest .. "  " .. entry.name
    end
    write_file(manifest_path, table.concat(output, "\n") .. "\n")
    local sizes = {}
    for _, entry in ipairs(manifest) do
        sizes[#sizes + 1] = tostring(entry.size) .. "  " .. entry.name
    end
    write_file(checksum_dir .. "/SIZES", table.concat(sizes, "\n") .. "\n")
    local checksum_abs = trim(run("realpath " .. quote(manifest_path)))
    run("cd " .. quote(stage_dir) .. " && sha256sum --check --strict " .. quote(checksum_abs))
    print(string.format("release-assets: staged %d %s assets", #manifest, mode:gsub("^stage%-", "")))
end

local function load_manifest(path, stage_dir)
    local sizes = {}
    local sizes_path = path:gsub("/SHA256SUMS$", "/SIZES")
    local sizes_file = io.open(sizes_path, "rb")
    local has_sizes = sizes_file ~= nil
    if sizes_file then
        for _, line in ipairs(lines(sizes_file:read("*a"))) do
            local size, name = line:match("^(%d+)  (.+)$")
            if not size or not name then fail("malformed size line: " .. line) end
            if sizes[name] then fail("duplicate size entry: " .. name) end
            sizes[name] = tonumber(size)
        end
        sizes_file:close()
    end
    if stage_dir then
        local manifest_abs = trim(run("realpath " .. quote(path)))
        run("cd " .. quote(stage_dir) .. " && sha256sum --check --strict " .. quote(manifest_abs))
    elseif not has_sizes then
        fail("manifest verification requires a stage directory or SIZES sidecar")
    end
    local result = {}
    for _, line in ipairs(lines(read_file(path))) do
        local digest, name = line:match("^(%x+)  (.+)$")
        if not digest or #digest ~= 64 or not name then fail("malformed manifest line: " .. line) end
        if result[name] then fail("duplicate manifest entry: " .. name) end
        local size = sizes[name] or (stage_dir and file_size(stage_dir .. "/" .. name))
        if not size then fail("missing size for asset: " .. name) end
        result[name] = { digest = digest, size = size }
    end
    return result
end

local function remote_assets(repo, tag)
    local command = "gh api " .. quote("repos/" .. repo .. "/releases/tags/" .. tag)
    local status, release = run_result(command .. " --jq " .. quote("[\\.draft,\\.name,\\.published_at] | @tsv"))
    if status ~= 0 then return nil, release end
    local fields = lines(release)
    if #fields ~= 1 then fail("invalid release metadata") end
    local draft, name, published_at = fields[1]:match("^(%S+)%s+(%S+)%s+(%S+)$")
    if draft ~= "false" or name ~= tag or published_at == "null" or published_at == "" then
        fail("release is draft, misnamed, or unpublished")
    end
    local output = run(command .. " --jq " .. quote(".assets[] | [.name,.state,.digest,.size] | @tsv"))
    local assets = {}
    for _, line in ipairs(lines(output)) do
        local asset_name, state, digest, size = line:match("^(%S+)%s+(%S+)%s+(%S+)%s+(%d+)$")
        if not asset_name then fail("malformed asset row: " .. line) end
        if assets[asset_name] then fail("duplicate remote asset: " .. asset_name) end
        assets[asset_name] = { state = state, digest = digest, size = tonumber(size) }
    end
    return assets
end

local function verify_remote(mode, repo, tag, unix_manifest, unix_stage, windows_manifest, windows_stage)
    if not repo or not tag or not unix_manifest then
        fail("usage: release_assets.lua remote-unix-pre|remote-unix-post|remote-windows-pre|remote-final <repo> <tag> <unix-manifest> [unix-stage] [windows-manifest windows-stage]")
    end
    if (mode == "remote-unix-pre" or mode == "remote-unix-post") and not unix_stage then
        fail(mode .. " requires the Unix stage directory")
    end
    if mode == "remote-final" and (not windows_manifest or not windows_stage) then
        fail("remote-final requires Windows manifest and stage directories")
    end
    if unix_stage == "" then unix_stage = nil end
    if windows_stage == "" then windows_stage = nil end
    local expected = {}
    for name, entry in pairs(load_manifest(unix_manifest, unix_stage)) do expected[name] = entry end
    if mode == "remote-final" then
        for name, entry in pairs(load_manifest(windows_manifest, windows_stage)) do expected[name] = entry end
    end
    local expected_count = mode == "remote-final" and 9 or 7

    local assets, remote_error = remote_assets(repo, tag)
    if not assets then
        if mode == "remote-unix-pre" and tostring(remote_error):find("404", 1, true) then
            set_output("release_present", "false")
            print("release-assets: release absent before stage one")
            return
        end
        fail(tostring(remote_error))
    end

    local count = 0
    for _ in pairs(assets) do count = count + 1 end
    if count ~= expected_count then fail(string.format("remote asset count %d, expected %d", count, expected_count)) end
    for name, entry in pairs(expected) do
        local remote = assets[name]
        if not remote then fail("missing remote asset: " .. name) end
        if remote.state ~= "uploaded" then fail("remote asset not uploaded: " .. name) end
        if remote.digest ~= "sha256:" .. entry.digest then fail("remote digest mismatch: " .. name) end
        if remote.size ~= entry.size then fail("remote size mismatch: " .. name) end
    end
    if mode == "remote-unix-pre" then set_output("release_present", "true") end
    print(string.format("release-assets: verified %d remote assets (%s)", count, mode))
end

local function identity(repo_root, sha, tag)
    if not repo_root or not sha or not tag then
        fail("usage: release_assets.lua identity <repo> <sha> <tag>")
    end
    local head = trim(run("git -C " .. quote(repo_root) .. " rev-parse HEAD"))
    local local_status, local_output = run_result("git -C " .. quote(repo_root) .. " rev-parse " .. quote("refs/tags/" .. tag .. "^{commit}"))
    local local_tag = local_status == 0 and trim(local_output) or ""
    local remote_status, remote_output = run_result("timeout 30 git -C " .. quote(repo_root) .. " ls-remote origin " .. quote("refs/tags/" .. tag .. "^{}"))
    local remote = remote_status == 0 and trim(remote_output) or ""
    local remote_sha = remote:match("^(%x+)")
    if head ~= sha or local_tag ~= sha or remote_sha ~= sha then
        fail(string.format("identity mismatch: HEAD=%s local=%s remote=%s expected=%s", head, local_tag, tostring(remote_sha), sha))
    end
    print("release-assets: identity verified for " .. tag .. " at " .. sha)
end

local mode = arg[1]
if not mode then fail("usage: release_assets.lua <mode> ...") end

if mode == "stage-unix" or mode == "stage-windows" then
    stage(mode, arg[2], arg[3], arg[4], arg[5], arg[6])
elseif mode == "remote-unix-pre" or mode == "remote-unix-post" or mode == "remote-windows-pre" or mode == "remote-final" then
    verify_remote(mode, arg[2], arg[3], arg[4], arg[5], arg[6], arg[7])
elseif mode == "identity" then
    identity(arg[2], arg[3], arg[4])
else
    fail("unknown mode: " .. mode)
end
