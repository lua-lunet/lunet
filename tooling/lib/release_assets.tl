-- Fail-closed release asset staging and remote verification.

local record Artifact
   dir: string
   names: {string}
end

local record ManifestEntry
   name: string
   size: integer
   digest: string
end

local record RemoteAsset
   state: string
   digest: string
   size: integer
end

local record M
   run: function({string})
end

local unix_artifacts: {Artifact} = {
   { dir = "release-linux-amd64", names = { "lunet-linux-amd64.tar.gz", "lunet-linux-amd64-sdk.tar.gz" } },
   { dir = "release-linux-arm64", names = { "lunet-linux-arm64.tar.gz", "lunet-linux-arm64-sdk.tar.gz" } },
   { dir = "release-macos", names = { "lunet-macos.tar.gz", "lunet-macos-sdk.tar.gz" } },
}

local windows_artifacts: {Artifact} = {
   { dir = "release-windows", names = { "lunet-windows-amd64.zip", "lunet-windows-amd64-sdk.zip" } },
}

local module_source = debug.getinfo(1, "S").source:sub(2)
local module_dir = module_source:match("^(.*)/[^/]*$") or "."
local scratch_dir = module_dir .. "/../.." .. "/.tmp"

local function fail(message: string): any
   io.stderr:write("release-assets: " .. message .. "\n")
   os.exit(1)
end

local function quote(value: string): string
   return "'" .. tostring(value):gsub("'", "'\\''") .. "'"
end

local function read_file(path: string): string
   local file = assert(io.open(path, "rb"))
   local data = file:read("*a")
   file:close()
   return data
end

local function write_file(path: string, data: string)
   local file = assert(io.open(path, "wb"))
   file:write(data)
   file:close()
end

local function set_output(name: string, value: string)
   local path = os.getenv("GITHUB_OUTPUT") or ""
   if path ~= "" then
      local file = assert(io.open(path, "ab"))
      file:write(name .. "=" .. value .. "\n")
      file:close()
   end
end

local function run_result(command: string): integer, string
   os.execute("mkdir -p " .. quote(scratch_dir))
   local temp = scratch_dir .. "/release-assets-cmd." .. tostring(os.time()) .. "." .. tostring(math.random(100000, 999999))
   if os.getenv("RELEASE_ASSETS_DEBUG") then io.stderr:write("run: " .. command .. "\n") end
   local status: any = os.execute("{ " .. command .. "; } > " .. quote(temp) .. " 2>&1")
   if status == true then status = 0 end
   if type(status) ~= "number" then status = 1 end
   local code = math.floor(tonumber(status) or 1)
   local output = read_file(temp)
   os.remove(temp)
   return code, output
end

local function run(command: string): string
   local status, output = run_result(command)
   if status ~= 0 then
      fail("command failed (" .. tostring(status) .. "): " .. command .. "\n" .. output)
      return ""
   end
   return output
end

local function trim(value: string): string
   return (value:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function lines(value: string): {string}
   local result: {string} = {}
   for line in value:gmatch("[^\r\n]+") do
      result[#result + 1] = line
   end
   return result
end

local function path_kind(path: string): string
   return trim(run("if [ -f " .. quote(path) .. " ] && [ ! -L " .. quote(path) .. " ]; then printf f; elif [ -L " .. quote(path) .. " ]; then printf l; else printf d; fi"))
end

local function file_size(path: string): integer
   local size = tonumber(trim(run("wc -c < " .. quote(path))))
   if not size then
      fail("invalid file size for " .. path)
      return 0
   end
   return math.floor(size)
end

local function validate_artifacts(root: string, artifact: Artifact): {string}, {integer}
   local dir = root .. "/" .. artifact.dir
   local entries = lines(run("find " .. quote(dir) .. " -mindepth 1 -maxdepth 1 -print | sort"))
   if #entries ~= #artifact.names then
      fail(artifact.dir .. " must contain exactly " .. tostring(#artifact.names) .. " entries, found " .. tostring(#entries))
      return {}, {}
   end
   local expected: {string:boolean} = {}
   for _, name in ipairs(artifact.names) do expected[name] = true end
   local paths: {string} = {}
   local sizes: {integer} = {}
   for _, path in ipairs(entries) do
      local name = path:match("([^/]+)$") or ""
      if not expected[name] then
         fail(artifact.dir .. " contains unexpected entry " .. name)
         return {}, {}
      end
      if path_kind(path) ~= "f" then
         fail(artifact.dir .. " contains non-regular entry " .. name)
         return {}, {}
      end
      local size = file_size(path)
      if size == 0 then
         fail("zero-length asset: " .. path)
         return {}, {}
      end
      paths[#paths + 1] = path
      sizes[#sizes + 1] = size
   end
   return paths, sizes
end

local function sha256(path: string): string
   local output = trim(run("sha256sum " .. quote(path)))
   local digest = output:match("^(%x+)") or ""
   if #digest ~= 64 then
      fail("invalid sha256 output for " .. path)
      return ""
   end
   return digest
end

local function stage(mode: string, artifacts_root: string, stage_dir: string, checksum_dir: string, tag: string, repo_root: string)
   if artifacts_root == "" or stage_dir == "" or checksum_dir == "" or tag == "" or repo_root == "" then
      fail("usage: verify_release_assets.lua stage-unix|stage-windows <artifacts> <stage> <checksums> <tag> <repo>")
   end
   local artifacts = mode == "stage-unix" and unix_artifacts or windows_artifacts
   if mode ~= "stage-unix" and mode ~= "stage-windows" then fail("unknown stage mode: " .. mode) end

   run("test ! -e " .. quote(stage_dir) .. " || test -z \"$(ls -A " .. quote(stage_dir) .. ")\"")
   run("mkdir -p " .. quote(stage_dir) .. " " .. quote(checksum_dir))

   local manifest: {ManifestEntry} = {}
   for _, artifact in ipairs(artifacts) do
      local sources, sizes = validate_artifacts(artifacts_root, artifact)
      for index, source in ipairs(sources) do
         local name = source:match("([^/]+)$") or ""
         local destination = stage_dir .. "/" .. name
         run("cp -- " .. quote(source) .. " " .. quote(destination))
         manifest[#manifest + 1] = { name = name, size = sizes[index], digest = sha256(destination) }
      end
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
   local output: {string} = {}
   for _, entry in ipairs(manifest) do
      output[#output + 1] = entry.digest .. "  " .. entry.name
   end
   write_file(manifest_path, table.concat(output, "\n") .. "\n")
   local sizes: {string} = {}
   for _, entry in ipairs(manifest) do
      sizes[#sizes + 1] = tostring(entry.size) .. "  " .. entry.name
   end
   write_file(checksum_dir .. "/SIZES", table.concat(sizes, "\n") .. "\n")
   local checksum_abs = trim(run("realpath " .. quote(manifest_path)))
   run("cd " .. quote(stage_dir) .. " && sha256sum --check --strict " .. quote(checksum_abs))
   local label = mode:gsub("^stage%-", "")
   print(string.format("release-assets: staged %d %s assets", #manifest, label))
end

local function load_manifest(path: string, stage_dir: string): {string:ManifestEntry}
   local sizes: {string:integer} = {}
   local sizes_path = path:gsub("/SHA256SUMS$", "/SIZES")
   local sizes_file = io.open(sizes_path, "rb")
   local has_sizes = sizes_file ~= nil
   if sizes_file then
      for _, line in ipairs(lines(sizes_file:read("*a"))) do
         local size, name = line:match("^(%d+)  (.+)$")
         if not size or not name then
            fail("malformed size line: " .. line)
            return {}
         end
         if sizes[name] then
            fail("duplicate size entry: " .. name)
            return {}
         end
         sizes[name] = math.floor(assert(tonumber(size)))
      end
      sizes_file:close()
   end
   if stage_dir ~= "" then
      local manifest_abs = trim(run("realpath " .. quote(path)))
      run("cd " .. quote(stage_dir) .. " && sha256sum --check --strict " .. quote(manifest_abs))
   elseif not has_sizes then
      fail("manifest verification requires a stage directory or SIZES sidecar")
   end
   local result: {string:ManifestEntry} = {}
   for _, line in ipairs(lines(read_file(path))) do
      local digest, name = line:match("^(%x+)  (.+)$")
      if not digest or #digest ~= 64 or not name then
         fail("malformed manifest line: " .. line)
         return {}
      end
      if result[name] then
         fail("duplicate manifest entry: " .. name)
         return {}
      end
      local size = sizes[name] or (stage_dir ~= "" and file_size(stage_dir .. "/" .. name) or 0)
      if size == 0 then
         fail("missing size for asset: " .. name)
         return {}
      end
      result[name] = { digest = digest, size = size }
   end
   return result
end

local function remote_assets(repo: string, tag: string): {string:RemoteAsset}, string
   local command = "gh api " .. quote("repos/" .. repo .. "/releases/tags/" .. tag)
   local status, release = run_result(command .. " --jq " .. quote("[.draft,.name,.published_at] | @tsv"))
   if status ~= 0 then return {}, release end
   local fields = lines(release)
   if #fields ~= 1 then
      fail("invalid release metadata")
      return {}, ""
   end
   local draft, name, published_at = fields[1]:match("^(%S+)%s+(%S+)%s+(%S+)$")
   if draft ~= "false" or name ~= tag or published_at == "null" or published_at == "" then
      fail("release is draft, misnamed, or unpublished")
      return {}, ""
   end
   local output = run(command .. " --jq " .. quote(".assets[] | [.name,.state,.digest,.size] | @tsv"))
   local assets: {string:RemoteAsset} = {}
   for _, line in ipairs(lines(output)) do
      local asset_name, state, digest, size = line:match("^(%S+)%s+(%S+)%s+(%S+)%s+(%d+)$")
      if not asset_name or not state or not digest or not size then
         fail("malformed asset row: " .. line)
         return {}, ""
      end
      if assets[asset_name] then
         fail("duplicate remote asset: " .. asset_name)
         return {}, ""
      end
      assets[asset_name] = { state = state, digest = digest, size = math.floor(assert(tonumber(size))) }
   end
   return assets, ""
end

local function verify_remote(mode: string, repo: string, tag: string, unix_manifest: string, unix_stage: string, windows_manifest: string, windows_stage: string)
   if repo == "" or tag == "" or unix_manifest == "" then
      fail("usage: verify_release_assets.lua remote-unix-pre|remote-unix-post|remote-windows-pre|remote-final <repo> <tag> <unix-manifest> [unix-stage] [windows-manifest windows-stage]")
   end
   if (mode == "remote-unix-pre" or mode == "remote-unix-post") and unix_stage == "" then
      fail(mode .. " requires the Unix stage directory")
   end
   if mode == "remote-final" and (windows_manifest == "" or windows_stage == "") then
      fail("remote-final requires Windows manifest and stage directories")
   end
   local expected: {string:ManifestEntry} = {}
   for name, entry in pairs(load_manifest(unix_manifest, unix_stage)) do expected[name] = entry end
   if mode == "remote-final" then
      for name, entry in pairs(load_manifest(windows_manifest, windows_stage)) do expected[name] = entry end
   end
   local expected_count = mode == "remote-final" and 9 or 7

   local assets, remote_error = remote_assets(repo, tag)
   if remote_error ~= "" then
      if mode == "remote-unix-pre" and remote_error:find("404", 1, true) then
         set_output("release_present", "false")
         print("release-assets: release absent before stage one")
         return
      end
      fail(remote_error)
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

local function identity(repo_root: string, sha: string, tag: string)
   if repo_root == "" or sha == "" or tag == "" then
      fail("usage: verify_release_assets.lua identity <repo> <sha> <tag>")
   end
   local head = trim(run("git -C " .. quote(repo_root) .. " rev-parse HEAD"))
   local local_status, local_output = run_result("git -C " .. quote(repo_root) .. " rev-parse " .. quote("refs/tags/" .. tag .. "^{commit}"))
   local local_tag = local_status == 0 and trim(local_output) or ""
   local remote_status, remote_output = run_result("timeout 30 git -C " .. quote(repo_root) .. " ls-remote origin " .. quote("refs/tags/" .. tag .. "^{}"))
   local remote = remote_status == 0 and trim(remote_output) or ""
   local remote_sha = remote:match("^(%x+)") or ""
   if head ~= sha or local_tag ~= sha or remote_sha ~= sha then
      fail(string.format("identity mismatch: HEAD=%s local=%s remote=%s expected=%s", head, local_tag, remote_sha, sha))
   end
   print("release-assets: identity verified for " .. tag .. " at " .. sha)
end

function M.run(argv: {string})
   local mode = argv[1] or ""
   if mode == "" then fail("usage: verify_release_assets.lua <mode> ...") end

   if mode == "stage-unix" or mode == "stage-windows" then
      stage(mode, argv[2] or "", argv[3] or "", argv[4] or "", argv[5] or "", argv[6] or "")
   elseif mode == "remote-unix-pre" or mode == "remote-unix-post" or mode == "remote-windows-pre" or mode == "remote-final" then
      verify_remote(mode, argv[2] or "", argv[3] or "", argv[4] or "", argv[5] or "", argv[6] or "", argv[7] or "")
   elseif mode == "identity" then
      identity(argv[2] or "", argv[3] or "", argv[4] or "")
   else
      fail("unknown mode: " .. mode)
   end
end

return M
