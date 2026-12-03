-- Validate the generated mdBook output without requiring third-party Lua modules.
-- Usage: lua bin/check_docs_links.lua [_book] [repository-root]

local root = (arg[1] or "_book"):gsub("/+$", "")
local repo_root = (arg[2] or "."):gsub("/+$", "")
local errors = {}
local pages = {}
local page_cache = {}

local function fail(message)
    errors[#errors + 1] = message
end

local function read_file(path)
    local file, err = io.open(path, "rb")
    if not file then
        return nil, err
    end
    local contents = file:read("*a")
    file:close()
    return contents, err
end

local function file_exists(path)
    local file = io.open(path, "rb")
    if not file then
        return false
    end
    local size = file:seek("end")
    file:close()
    return size ~= nil
end

local function shell_quote(value)
    return "'" .. value:gsub("'", "'\\''") .. "'"
end

local function list_files(pattern)
    local command = "find " .. shell_quote(root) .. " -type f -name " .. shell_quote(pattern)
    local pipe = assert(io.popen(command, "r"))
    local files = {}
    local prefix = root .. "/"
    for path in pipe:lines() do
        if path:sub(1, #prefix) == prefix then
            files[#files + 1] = path:sub(#prefix + 1)
        else
            files[#files + 1] = path
        end
    end
    pipe:close()
    table.sort(files)
    return files
end

local function normalize(path)
    local parts = {}
    local escaped = false
    for part in path:gmatch("[^/]+") do
        if part == ".." then
            if #parts > 0 and parts[#parts] ~= ".." then
                table.remove(parts)
            else
                parts[#parts + 1] = part
                escaped = true
            end
        elseif part ~= "." and part ~= "" then
            parts[#parts + 1] = part
        end
    end
    return table.concat(parts, "/"), escaped
end

local function dirname(path)
    return path:match("^(.*)/[^/]+$") or ""
end

local function decode_percent(value)
    return (value:gsub("%%(%x%x)", function(hex)
        return string.char(tonumber(hex, 16))
    end))
end

local function decode_entities(value)
    local entities = {
        amp = "&",
        apos = "'",
        gt = ">",
        lt = "<",
        quot = '"',
    }
    return (value:gsub("&(#x?%x+);", function(entity)
        local number
        if entity:sub(1, 2) == "#x" then
            number = tonumber(entity:sub(3), 16)
        elseif entity:sub(1, 1) == "#" then
            number = tonumber(entity:sub(2), 10)
        end
        if number then
            return string.char(number)
        end
        return entities[entity] or ("&" .. entity .. ";")
    end))
end

local function split_url(value)
    local hash_at = value:find("#", 1, true)
    local path, fragment
    if hash_at then
        path = value:sub(1, hash_at - 1)
        fragment = value:sub(hash_at + 1)
    else
        path = value
        fragment = ""
    end
    path = path:match("^([^?]*)") or ""
    return decode_percent(path), decode_percent(fragment)
end

local function is_external(value)
    return value:sub(1, 2) == "//" or value:match("^[%a][%w+.-]*:") ~= nil
end

local function resolve_local(page, path)
    if path == "" then
        return page
    end
    if path:sub(1, 1) == "/" then
        return nil, "root-relative URL is not portable to the Pages subpath"
    end
    local base = dirname(page)
    if base ~= "" then
        path = base .. "/" .. path
    end
    local resolved, escaped = normalize(path)
    if escaped then
        return nil, "target escapes the deployed output root"
    end
    return resolved
end

local function target_path(resolved)
    if resolved:sub(-1) == "/" then
        resolved = resolved .. "index.html"
    end
    if file_exists(root .. "/" .. resolved) then
        return resolved
    end
    local directory_index = resolved .. "/index.html"
    if file_exists(root .. "/" .. directory_index) then
        return directory_index
    end
    return nil
end

local function page_ids(page)
    if page_cache[page] then
        return page_cache[page]
    end
    local html, err = read_file(root .. "/" .. page)
    if not html then
        fail(page .. ": cannot read target page: " .. tostring(err))
        page_cache[page] = {}
        return page_cache[page]
    end
    local ids = {}
    for value in html:gmatch("%sid%s*=%s*[\"']([^\"']+)[\"']") do
        ids[decode_entities(value)] = true
    end
    for value in html:gmatch("%sid%s*=%s*([^%s>]+)") do
        ids[decode_entities(value)] = true
    end
    for value in html:gmatch("%sname%s*=%s*[\"']([^\"']+)[\"']") do
        ids[decode_entities(value)] = true
    end
    page_cache[page] = ids
    return ids
end

local function check_url(page, value)
    value = decode_entities(value)
    if value == "" or is_external(value) then
        return
    end
    local path, fragment = split_url(value)
    local resolved, err = resolve_local(page, path)
    if not resolved then
        fail(page .. " -> " .. value .. " (" .. err .. ")")
        return
    end
    local target = target_path(resolved)
    if not target then
        fail(page .. " -> " .. value .. " (missing target)")
        return
    end
    if fragment ~= "" then
        if not target:match("%.html$") then
            fail(page .. " -> " .. value .. " (fragment target is not HTML)")
        elseif not page_ids(target)[fragment] then
            fail(page .. " -> " .. value .. " (no such heading)")
        end
    end
end

local edit_prefix = "https://github.com/lua-lunet/lunet/edit/main/"
local edit_count = 0

local function check_edit_url(page, value)
    if value:sub(1, #edit_prefix) ~= edit_prefix then
        return
    end
    edit_count = edit_count + 1
    local source = decode_percent(value:sub(#edit_prefix + 1))
    source = source:match("^([^#?]*)") or source
    local normalized, escaped = normalize(source)
    if escaped or not file_exists(repo_root .. "/" .. normalized) then
        fail(page .. " -> " .. value .. " (edit target does not exist)")
    end
end

local function check_html(page)
    local html, err = read_file(root .. "/" .. page)
    if not html then
        fail(page .. ": cannot read page: " .. tostring(err))
        return
    end
    pages[#pages + 1] = page
    page_cache[page] = page_ids(page)
    local page_edit_count = 0
    for name, value in html:gmatch("([%a_]+)%s*=%s*[\"']([^\"']*)[\"']") do
        name = name:lower()
        if name == "href" or name == "src" then
            check_url(page, value)
            if value:sub(1, #edit_prefix) == edit_prefix then
                page_edit_count = page_edit_count + 1
                check_edit_url(page, value)
            end
        end
    end
    if page ~= "404.html" and page ~= "print.html" and page ~= "toc.html" and page_edit_count == 0 then
        fail(page .. ": missing edit link")
    end
end

local function check_css(page)
    local css, err = read_file(root .. "/" .. page)
    if not css then
        fail(page .. ": cannot read stylesheet: " .. tostring(err))
        return
    end
    for value in css:gmatch("url%(([^)]+)%)") do
        value = value:gsub("^%s*", ""):gsub("%s*$", "")
        value = value:gsub("^[\"']", ""):gsub("[\"']$", "")
        check_url(page, value)
    end
end

for _, page in ipairs(list_files("*.html")) do
    check_html(page)
end
for _, page in ipairs(list_files("*.css")) do
    check_css(page)
end

for _, required in ipairs({ "index.html", "index-CN.html", "HTTP.html", "HTTP-CN.html" }) do
    if not file_exists(root .. "/" .. required) then
        fail("missing required page: " .. required)
    end
end

for _, pattern in ipairs({ "searchindex-*.js", "searcher-*.js", "*.css", "*.js" }) do
    if #list_files(pattern) == 0 then
        fail("missing generated asset: " .. pattern)
    end
end

for _, maintainer_page in ipairs({
    "CONTRIBUTING-INTERNALS.html",
    "CONTRIBUTING-INTERNALS-CN.html",
    "EASY_MEMORY_REPORT.html",
    "EASY_MEMORY_REPORT-CN.html",
    "WORKFLOW.html",
    "WORKFLOW-CN.html",
}) do
    if file_exists(root .. "/" .. maintainer_page) then
        fail("maintainer-only page was published: " .. maintainer_page)
    end
end

if edit_count == 0 then
    fail("no edit links were generated")
end

if #errors > 0 then
    for _, message in ipairs(errors) do
        io.stderr:write("documentation check failed: " .. message .. "\n")
    end
    os.exit(1)
end

print(("Checked %d HTML pages, %d stylesheets, and %d edit links."):format(#pages, #list_files("*.css"), edit_count))
