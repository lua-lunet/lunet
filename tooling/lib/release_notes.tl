-- Generate release notes from curated notes, tags, and commit subjects.

local record Tag
   name: string
   x: integer
   y: integer
   z: integer
end

local record M
   run: function()
end

local module_source = debug.getinfo(1, "S").source:sub(2)
local module_dir = module_source:match("^(.*)/[^/]*$") or "."
local scratch_dir = module_dir .. "/../.." .. "/.tmp"

local function fail(message: string): any
   io.stderr:write("release-notes: " .. message .. "\n")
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

local function file_exists(path: string): boolean
   local file = io.open(path, "rb")
   if file then
      file:close()
      return true
   end
   return false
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

local function run_result(command: string): integer, string
   os.execute("mkdir -p " .. quote(scratch_dir))
   local temp = scratch_dir .. "/release-notes-cmd." .. tostring(os.time()) .. "." .. tostring(math.random(100000, 999999))
   local status: any = os.execute("{ " .. command .. "; } > " .. quote(temp) .. " 2>&1")
   if status == true then status = 0 end
   if type(status) ~= "number" then status = 1 end
   local code = math.floor(tonumber(status) or 1)
   local output = read_file(temp)
   os.remove(temp)
   return code, output
end

local function capture(command: string): string
   local status, output = run_result(command)
   if status ~= 0 then return "" end
   return trim(output)
end

local function capture_or_die(command: string): string
   local output = capture(command)
   if output == "" then fail("command failed: " .. command) end
   return output
end

local function parse_version(tag: string): integer, integer, integer
   local x, y, z = tag:match("^v?(%d+)%.(%d+)%.(%d+)")
   if not x then return -1, -1, -1 end
   return math.floor(assert(tonumber(x))), math.floor(assert(tonumber(y))), math.floor(assert(tonumber(z)))
end

local function sorted_tags(): {Tag}
   local tags: {Tag} = {}
   for tag in capture_or_die("git tag -l"):gmatch("[^\r\n]+") do
      if tag:match("^v%d+%.%d+%.%d+$") then
         local x, y, z = parse_version(tag)
         tags[#tags + 1] = {name = tag, x = x, y = y, z = z}
      end
   end
   table.sort(tags, function(a: Tag, b: Tag): boolean
      if a.x ~= b.x then return a.x < b.x end
      if a.y ~= b.y then return a.y < b.y end
      return a.z < b.z
   end)
   return tags
end

local function range_end(tag: string): string
   if capture("git rev-parse --verify --quiet " .. quote(tag)) ~= "" then
      return tag
   end
   io.stderr:write("[release-notes] tag " .. tag .. " not found locally; using HEAD\n")
   return "HEAD"
end

local function previous_line_tag(tags: {Tag}, x: integer, y: integer): string
   local previous = ""
   for _, tag in ipairs(tags) do
      if tag.x == x and tag.y == y then break end
      previous = tag.name
   end
   return previous
end

local function log_subjects(range: string): {string}
   local output = capture_or_die("git log --no-merges --format=%s " .. quote(range))
   return lines(output)
end

local function bullets_from_subjects(subjects: {string}, prefix: string): {string}
   local bullets: {string} = {}
   for _, subject in ipairs(subjects) do
      local body = subject:match("^" .. prefix .. "[%(:!].-%)?:%s*(.+)$") or subject:match("^" .. prefix .. ":%s*(.+)$")
      if body then bullets[#bullets + 1] = "- " .. body end
   end
   return bullets
end

local function extract_highlights(body: string): string
   local section = body:match("##%s*Highlights%s*(.-)\n##%s")
   if not section then section = body:match("##%s*Highlights%s*(.-)$") end
   if not section then return "" end
   return trim(section)
end

local function fetch_line_highlights(x: integer, y: integer, z: integer): string, string
   local minor_tag = string.format("v%d.%d.0", x, y)
   local curated = "docs/release-notes/" .. minor_tag .. ".md"
   if file_exists(curated) then
      return trim(read_file(curated)), curated
   end

   local body = capture("gh release view " .. quote(minor_tag) .. " --json body --jq .body")
   if body ~= "" then
      local highlights = extract_highlights(body)
      if highlights ~= "" then return highlights, minor_tag end
   end
   for patch = 1, z do
      local tag = string.format("v%d.%d.%d", x, y, patch)
      body = capture("gh release view " .. quote(tag) .. " --json body --jq .body")
      if body ~= "" then
         local highlights = extract_highlights(body)
         if highlights ~= "" then return highlights, tag end
      end
   end
   return "", ""
end

local function compute_highlights(tag: string, x: integer, y: integer, z: integer): string
   local curated = "docs/release-notes/" .. tag .. ".md"
   if file_exists(curated) then
      io.stderr:write("[release-notes] using curated " .. curated .. "\n")
      return trim(read_file(curated))
   end

   local finish = range_end(tag)
   if z == 0 then
      local previous = previous_line_tag(sorted_tags(), x, y)
      local range = previous ~= "" and (previous .. ".." .. finish) or finish
      local bullets = bullets_from_subjects(log_subjects(range), "feat")
      if #bullets == 0 then
         bullets = {"- Maintenance release " .. tag .. " (no feat:-prefixed commits in range " .. range .. ")"}
      end
      io.stderr:write("[release-notes] computed minor highlights from " .. range .. "\n")
      return table.concat(bullets, "\n")
   end

   local line_highlights, source_tag = fetch_line_highlights(x, y, z)
   local previous = string.format("v%d.%d.%d", x, y, z - 1)
   local fixes: {string} = {}
   if capture("git rev-parse --verify --quiet " .. quote(previous)) ~= "" then
      fixes = bullets_from_subjects(log_subjects(previous .. ".." .. finish), "fix")
   else
      io.stderr:write("[release-notes] " .. previous .. " not found locally; omitting the fixes list\n")
   end

   local header = string.format("_Bugfix release on the %d.%d line; highlights carried over from %s._", x, y, source_tag ~= "" and source_tag or "the line")
   local parts: {string} = {header, ""}
   if line_highlights ~= "" then
      parts[#parts + 1] = line_highlights
      parts[#parts + 1] = ""
   else
      parts[#parts + 1] = "- (could not fetch the line highlights; see the changelog)"
      parts[#parts + 1] = ""
   end
   if #fixes > 0 then
      parts[#parts + 1] = "### Fixes in " .. tag
      parts[#parts + 1] = ""
      parts[#parts + 1] = table.concat(fixes, "\n")
   end
   io.stderr:write("[release-notes] reused line highlights from " .. (source_tag ~= "" and source_tag or "the line") .. "\n")
   return table.concat(parts, "\n")
end

function M.run()
   local tag = os.getenv("LUNET_RELEASE_TAG") or os.getenv("GITHUB_REF_NAME") or ""
   if tag == "" then fail("usage: LUNET_RELEASE_TAG=<tag> luajit bin/generate_release_notes.lua") end
   local x, y, z = parse_version(tag)
   if x < 0 then fail("tag does not look like vX.Y.Z: " .. tag) end

   local highlights = compute_highlights(tag, x, y, z)
   local static_body = read_file(".github/release-template.md"):gsub("@RELEASE_TAG@", tag)
   local notes = table.concat({"## Highlights", "", highlights, "", static_body}, "\n")
   local out_path = os.getenv("LUNET_RELEASE_NOTES_OUT") or ".tmp/release-notes.md"
   if out_path == ".tmp/release-notes.md" then os.execute("mkdir -p .tmp") end
   write_file(out_path, notes)
   io.stderr:write("[release-notes] wrote " .. out_path .. "\n")
   io.stdout:write(notes, "\n")
end

return M
