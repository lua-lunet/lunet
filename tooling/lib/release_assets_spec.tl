-- Busted injects these callbacks at runtime; describe only the assertion
-- subset used by this spec instead of modelling the entire assertion library.
local record AssertionSet
   equal: function(any, ...:any)
end

local record Check
   are: AssertionSet
   are_not: AssertionSet
   is_true: function(any)
end

local record Busted
   describe: function(string, function())
   it: function(string, function())
   assert: Check
end

local record ArtifactFixture
   dir: string
   names: {string}
end

local record M
   run: function(Busted)
end

function M.run(busted: Busted)
   local describe = busted.describe
   local it = busted.it
   local check = busted.assert

   if package.config:sub(1, 1) ~= "\\" then
      local function command_exists(command: string): boolean
         local handle = assert(io.popen("command -v " .. command .. " 2>/dev/null"))
         local found = handle:read("*a")
         handle:close()
         return found ~= ""
      end

      if command_exists("luajit") and command_exists("sha256sum") and command_exists("realpath") then
         describe("release asset verifier", function()
            local pwd = assert(io.popen("pwd"))
            local repo_root = pwd:read("*a"):gsub("%s+$", "")
            pwd:close()
            local root = repo_root .. "/.tmp/release-assets-spec"

            local function quote(value: string): string
               return "'" .. tostring(value):gsub("'", "'\\''") .. "'"
            end

            local function command_ok(status: any): boolean
               return status == 0 or status == true
            end

            local function write_file(path: string, data: string)
               local file = assert(io.open(path, "wb"))
               file:write(data)
               file:close()
            end

            local function read_file(path: string): string
               local file = assert(io.open(path, "rb"))
               local data = file:read("*a")
               file:close()
               return data
            end

            local function run(arguments: {string}, env: {string:string}): integer, string
               local log = root .. "/command.log"
               local prefix = ""
               for name, value in pairs(env) do
                  prefix = prefix .. name .. "=" .. quote(value) .. " "
               end
               local quoted: {string} = {}
               for index, value in ipairs(arguments) do quoted[index] = quote(value) end
               local command = "cd " .. quote(root) .. " && " .. prefix ..
                  "luajit bin/verify_release_assets.lua " .. table.concat(quoted, " ") ..
                  " > " .. quote(log) .. " 2>&1"
               local status: any = os.execute(command)
               if status == true then status = 0 end
               local code = math.floor(tonumber(status) or 1)
               return code, read_file(log)
            end

            local function fixture(): string
               root = repo_root .. "/.tmp/release-assets-spec." .. tostring(os.time()) ..
                  "." .. tostring(math.random(100000, 999999))
               assert(command_ok((os.execute("mkdir -p " .. quote(root .. "/bin") .. " " .. quote(root .. "/.tmp")))))
               assert(command_ok((os.execute("mkdir -p " .. quote(root .. "/tooling/lib")))))
               local copy = "cp bin/verify_release_assets.lua bin/lunet_fetch_release.lua " .. quote(root .. "/bin")
               assert(command_ok((os.execute(copy))))
               assert(command_ok((os.execute("cp tooling/bootstrap.lua " .. quote(root .. "/tooling")))))
               assert(command_ok((os.execute("cp tooling/lib/release_assets.tl " .. quote(root .. "/tooling/lib")))))
               local artifacts: {ArtifactFixture} = {
                  { dir = "release-linux-amd64", names = { "lunet-linux-amd64.tar.gz", "lunet-linux-amd64-sdk.tar.gz" } },
                  { dir = "release-linux-arm64", names = { "lunet-linux-arm64.tar.gz", "lunet-linux-arm64-sdk.tar.gz" } },
                  { dir = "release-macos", names = { "lunet-macos.tar.gz", "lunet-macos-sdk.tar.gz" } },
                  { dir = "release-windows", names = { "lunet-windows-amd64.zip", "lunet-windows-amd64-sdk.zip" } },
               }
               for _, artifact in ipairs(artifacts) do
                  local dir = root .. "/artifacts/" .. artifact.dir
                  assert(command_ok((os.execute("mkdir -p " .. quote(dir)))))
                  for _, name in ipairs(artifact.names) do
                     write_file(dir .. "/" .. name, name .. "\n")
                  end
               end
               return root .. "/artifacts"
            end

            local function stage_unix(artifacts: string): integer, string
               return run({ "stage-unix", artifacts, root .. "/staged", root .. "/checksums", "v0.20.0", root }, {})
            end

            local function verify_remote(mode: string, env: {string:string}, unix_manifest: string, unix_stage: string, windows_manifest: string, windows_stage: string): integer, string
               local arguments: {string} = { mode, "lua-lunet/lunet", "v0.20.0", unix_manifest }
               if unix_stage ~= "" then arguments[#arguments + 1] = unix_stage end
               if windows_manifest ~= "" then
                  if unix_stage == "" then arguments[#arguments + 1] = "" end
                  arguments[#arguments + 1] = windows_manifest
                  arguments[#arguments + 1] = windows_stage
               end
               return run(arguments, env)
            end

            local function manifest_rows(path: string): {string}
               local rows: {string} = {}
               for line in read_file(path):gmatch("[^\r\n]+") do rows[#rows + 1] = line end
               return rows
            end

            local function fake_gh(unix_manifest: string, windows_manifest: string): {string:string}
               local fakebin = root .. "/fakebin"
               assert(command_ok((os.execute("mkdir -p " .. quote(fakebin)))))
               write_file(root .. "/release.tsv", "false\tv0.20.0\t2026-12-03T00:00:00Z\n")
               write_file(root .. "/jq-expressions.log", "")

               local function asset_rows(manifest_path: string, stage_dir: string): {string}
                  local rows: {string} = {}
                  for _, line in ipairs(manifest_rows(manifest_path)) do
                     local digest, name = line:match("^(%x+)  (.+)$")
                     if not digest or not name then error("invalid manifest row") end
                     local size_command = "wc -c < " .. quote(stage_dir .. "/" .. name)
                     local handle = assert(io.popen(size_command))
                     local size = tonumber(handle:read("*a"))
                     handle:close()
                     if not size then error("invalid asset size") end
                     rows[#rows + 1] = name .. "\tuploaded\tsha256:" .. digest .. "\t" .. tostring(size)
                  end
                  return rows
               end

               local rows = asset_rows(unix_manifest, root .. "/staged")
               if windows_manifest ~= "" then
                  for _, row in ipairs(asset_rows(windows_manifest, root .. "/staged-windows")) do
                     rows[#rows + 1] = row
                  end
               end
               write_file(root .. "/assets.tsv", table.concat(rows, "\n") .. "\n")
               write_file(fakebin .. "/gh", table.concat({
                  "#!/usr/bin/env bash",
                  "set -euo pipefail",
                  "if [[ \"${FAKE_NOT_FOUND:-0}\" == \"1\" ]]; then echo 'HTTP 404' >&2; exit 22; fi",
                  "args=\"$*\"",
                  "while (( $# )); do",
                  "  if [[ \"$1\" == \"--jq\" ]]; then",
                  "    shift",
                  "    printf '%s\\n' \"$1\" >> " .. quote(root .. "/jq-expressions.log"),
                  "    if [[ \"$1\" == *\\\\* ]]; then echo 'invalid jq expression: literal backslash' >&2; exit 2; fi",
                  "  fi",
                  "  shift",
                  "done",
                  "case \"$args\" in",
                  "  *\".assets[]\"*) cat " .. quote(root .. "/assets.tsv") .. " ;;",
                  "  *) cat " .. quote(root .. "/release.tsv") .. " ;;",
                  "esac",
                  "",
               }, "\n"))
               assert(command_ok((os.execute("chmod +x " .. quote(fakebin .. "/gh")))))
               return { PATH = fakebin .. ":" .. (os.getenv("PATH") or "") }
            end

            it("stages exactly seven Unix assets and verifies the manifest", function()
               local artifacts = fixture()
               local status, output = stage_unix(artifacts)
               check.are.equal(0, status, output)
               check.are.equal(7, #manifest_rows(root .. "/checksums/SHA256SUMS"))
               check.is_true(read_file(root .. "/staged/lunet_fetch_release_v0.20.0.lua"):find("v0.20.0", 1, true) ~= nil)
            end)

            it("stages exactly two Windows assets", function()
               local artifacts = fixture()
               local status, output = run({
                  "stage-windows", artifacts, root .. "/staged-windows",
                  root .. "/checksums-windows", "v0.20.0", root,
               }, {})
               check.are.equal(0, status, output)
               check.are.equal(2, #manifest_rows(root .. "/checksums-windows/SHA256SUMS"))
            end)

            it("rejects an extra artifact", function()
               local artifacts = fixture()
               write_file(artifacts .. "/release-linux-amd64/extra.bin", "extra\n")
               local status, output = stage_unix(artifacts)
               check.are_not.equal(0, status)
               check.is_true(output:find("exactly 2 entries", 1, true) ~= nil)
            end)

            it("rejects a zero-length artifact", function()
               local artifacts = fixture()
               write_file(artifacts .. "/release-linux-amd64/lunet-linux-amd64.tar.gz", "")
               local status, output = stage_unix(artifacts)
               check.are_not.equal(0, status)
               check.is_true(output:find("zero-length asset", 1, true) ~= nil)
            end)

            it("passes valid jq expressions to gh", function()
               local artifacts = fixture()
               local status, output = stage_unix(artifacts)
               check.are.equal(0, status, output)
               local env = fake_gh(root .. "/checksums/SHA256SUMS", "")
               status, output = verify_remote("remote-unix-post", env,
                  root .. "/checksums/SHA256SUMS", root .. "/staged", "", "")
               check.are.equal(0, status, output)
               local expressions = read_file(root .. "/jq-expressions.log")
               check.is_true(expressions:find("[.draft,.name,.published_at]", 1, true) ~= nil)
               check.is_true(expressions:find("\\.", 1, true) == nil)
            end)

            it("verifies seven remote assets after stage one", function()
               local artifacts = fixture()
               local status, output = stage_unix(artifacts)
               check.are.equal(0, status, output)
               local env = fake_gh(root .. "/checksums/SHA256SUMS", "")
               status, output = verify_remote("remote-unix-post", env,
                  root .. "/checksums/SHA256SUMS", root .. "/staged", "", "")
               check.are.equal(0, status, output)
            end)

            it("marks an exact existing Unix release as present", function()
               local artifacts = fixture()
               local status, output = stage_unix(artifacts)
               check.are.equal(0, status, output)
               local env = fake_gh(root .. "/checksums/SHA256SUMS", "")
               env.GITHUB_OUTPUT = root .. "/github-output"
               status, output = verify_remote("remote-unix-pre", env,
                  root .. "/checksums/SHA256SUMS", root .. "/staged", "", "")
               check.are.equal(0, status, output)
               check.is_true(read_file(root .. "/github-output"):find("release_present=true", 1, true) ~= nil)
            end)

            it("verifies the Unix pre-state from checksum sidecars alone", function()
               local artifacts = fixture()
               local status, output = stage_unix(artifacts)
               check.are.equal(0, status, output)
               local env = fake_gh(root .. "/checksums/SHA256SUMS", "")
               status, output = verify_remote("remote-windows-pre", env,
                  root .. "/checksums/SHA256SUMS", "", "", "")
               check.are.equal(0, status, output)
            end)

            it("verifies nine remote assets after stage two", function()
               local artifacts = fixture()
               local status, output = stage_unix(artifacts)
               check.are.equal(0, status, output)
               status, output = run({
                  "stage-windows", artifacts, root .. "/staged-windows",
                  root .. "/checksums-windows", "v0.20.0", root,
               }, {})
               check.are.equal(0, status, output)
               local env = fake_gh(root .. "/checksums/SHA256SUMS", root .. "/checksums-windows/SHA256SUMS")
               status, output = verify_remote("remote-final", env,
                  root .. "/checksums/SHA256SUMS", "",
                  root .. "/checksums-windows/SHA256SUMS", root .. "/staged-windows")
               check.are.equal(0, status, output)
            end)

            it("accepts an absent release only before stage one", function()
               local artifacts = fixture()
               local status, output = stage_unix(artifacts)
               check.are.equal(0, status, output)
               local env = fake_gh(root .. "/checksums/SHA256SUMS", "")
               env.FAKE_NOT_FOUND = "1"
               status, output = verify_remote("remote-unix-pre", env,
                  root .. "/checksums/SHA256SUMS", root .. "/staged", "", "")
               check.are.equal(0, status, output)
            end)

            it("rejects a remote digest mismatch", function()
               local artifacts = fixture()
               local status, output = stage_unix(artifacts)
               check.are.equal(0, status, output)
               local env = fake_gh(root .. "/checksums/SHA256SUMS", "")
               local rows = manifest_rows(root .. "/assets.tsv")
               rows[1] = rows[1]:gsub("sha256:%x+", "sha256:" .. string.rep("0", 64))
               write_file(root .. "/assets.tsv", table.concat(rows, "\n") .. "\n")
               status, output = verify_remote("remote-unix-post", env,
                  root .. "/checksums/SHA256SUMS", root .. "/staged", "", "")
               check.are_not.equal(0, status)
               check.is_true(output:find("digest mismatch", 1, true) ~= nil)
            end)

            it("rejects a draft release", function()
               local artifacts = fixture()
               local status, output = stage_unix(artifacts)
               check.are.equal(0, status, output)
               local env = fake_gh(root .. "/checksums/SHA256SUMS", "")
               write_file(root .. "/release.tsv", "true\tv0.20.0\t2026-12-03T00:00:00Z\n")
               status, output = verify_remote("remote-unix-post", env,
                  root .. "/checksums/SHA256SUMS", root .. "/staged", "", "")
               check.are_not.equal(0, status)
               check.is_true(output:find("draft", 1, true) ~= nil)
            end)

            it("rejects duplicate remote asset names", function()
               local artifacts = fixture()
               local status, output = stage_unix(artifacts)
               check.are.equal(0, status, output)
               local env = fake_gh(root .. "/checksums/SHA256SUMS", "")
               local assets = read_file(root .. "/assets.tsv")
               write_file(root .. "/assets.tsv", assets .. assets:match("[^\n]+") .. "\n")
               status, output = verify_remote("remote-unix-post", env,
                  root .. "/checksums/SHA256SUMS", root .. "/staged", "", "")
               check.are_not.equal(0, status)
               check.is_true(output:find("duplicate remote asset", 1, true) ~= nil)
            end)

            it("rejects a mismatched tag identity", function()
               fixture()
               local handle = assert(io.popen("git rev-parse HEAD"))
               local head = handle:read("*a"):gsub("%s+$", "")
               handle:close()
               local status, output = run({ "identity", repo_root, head, "definitely-not-a-release-tag" }, {})
               check.are_not.equal(0, status)
               check.is_true(output:find("identity mismatch", 1, true) ~= nil)
            end)
         end)
      end
   end
end

return M
