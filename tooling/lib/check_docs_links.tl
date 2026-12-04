-- Validate generated mdBook output, discovery artifacts, and deployment containment.

local record CheckResult
   errors: {string}
   pages: integer
   stylesheets: integer
   edit_links: integer
end

local record M
   resolve_local: function(string, string): string, string
   check: function(string, string): CheckResult
   run: function({string})
end

local BASE_URL = "https://lua-lunet.github.io/lunet/"
local REQUIRED_ARTIFACTS: {string} = {
   "index.html", "index-CN.html", "HTTP.html", "HTTP-CN.html",
   "print.html", "llms.txt", "llms-en.txt", "llms-zh-CN.txt",
   "plain.txt", "plain-en.txt", "plain-zh-CN.txt", "robots.txt",
   "sitemap.xml",
}

local function quote(value: string): string
   return "'" .. value:gsub("'", "'\\''") .. "'"
end

local function read_file(path: string): string, string
   local file, err = io.open(path, "rb")
   if not file then return "", tostring(err) end
   local contents = file:read("*a")
   file:close()
   return contents, ""
end

local function file_exists(path: string): boolean
   local file = io.open(path, "rb")
   if not file then return false end
   file:close()
   return true
end

local function list_files(root: string, pattern: string): {string}
   local command = "find " .. quote(root) .. " -type f -name " .. quote(pattern)
   local pipe = assert(io.popen(command, "r"))
   local files: {string} = {}
   local prefix = root:gsub("/+$", "") .. "/"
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

local function normalize(path: string): string, boolean
   local parts: {string} = {}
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

local function dirname(path: string): string
   return path:match("^(.*)/[^/]+$") or ""
end

local function decode_percent(value: string): string
   return (value:gsub("%%(%x%x)", function(hex: string): string
      return string.char(tonumber(hex, 16))
   end))
end

local function decode_entities(value: string): string
   local entities: {string:string} = {
      amp = "&", apos = "'", gt = ">", lt = "<", quot = '"', nbsp = " ",
   }
   return (value:gsub("&(#x?%x+);", function(entity: string): string
      local number: integer
      if entity:sub(1, 2) == "#x" then
         number = math.floor(assert(tonumber(entity:sub(3), 16)))
      else
         number = math.floor(assert(tonumber(entity:sub(2), 10)))
      end
      if number >= 0 and number <= 255 then return string.char(number) end
      return "?"
   end):gsub("&([%a]+);", function(entity: string): string
      return entities[entity] or ("&" .. entity .. ";")
   end))
end

local function split_url(value: string): string, string
   local hash_at = value:find("#", 1, true)
   local path: string
   local fragment: string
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

local function is_external(value: string): boolean
   return value:sub(1, 2) == "//" or value:match("^[%a][%w+.-]*:") ~= nil
end

function M.resolve_local(page: string, path: string): string, string
   if path == "" then return page, "" end
   if path:sub(1, 1) == "/" then
      return "", "root-relative URL is not portable to the Pages subpath"
   end
   if path:find("\\", 1, true) then
      return "", "backslash in URL path is not portable"
   end
   local base = dirname(page)
   if base ~= "" then path = base .. "/" .. path end
   local resolved, escaped = normalize(path)
   if escaped then return "", "target escapes the deployed output root" end
   return resolved, ""
end

local function resolve_deployed(path: string): string, string
   if path:find("\\", 1, true) then
      return "", "backslash in deployed URL path is not portable"
   end
   if path == "" then return "index.html", "" end
   local resolved, escaped = normalize(path)
   if escaped then return "", "target escapes the deployed output root" end
   return resolved, ""
end

local function target_path(root: string, resolved: string): string
   if resolved:sub(-1) == "/" then resolved = resolved .. "index.html" end
   if file_exists(root .. "/" .. resolved) then return resolved end
   local directory_index = resolved .. "/index.html"
   if file_exists(root .. "/" .. directory_index) then return directory_index end
   return ""
end

local function page_ids(root: string, page: string, result: CheckResult, cache: {string:{string:boolean}}): {string:boolean}
   if cache[page] then return cache[page] end
   local html, err = read_file(root .. "/" .. page)
   if html == "" and err ~= "" then
      result.errors[#result.errors + 1] = page .. ": cannot read target page: " .. err
      cache[page] = {}
      return cache[page]
   end
   local ids: {string:boolean} = {}
   for value in html:gmatch("%sid%s*=%s*[\"']([^\"']+)[\"']") do
      ids[decode_entities(value)] = true
   end
   for value in html:gmatch("%sid%s*=%s*([^%s>]+)") do
      ids[decode_entities(value)] = true
   end
   for value in html:gmatch("%sname%s*=%s*[\"']([^\"']+)[\"']") do
      ids[decode_entities(value)] = true
   end
   cache[page] = ids
   return ids
end

local function check_url(root: string, page: string, value: string, result: CheckResult, cache: {string:{string:boolean}})
   value = decode_entities(value)
   if value == "" then return end
   local path: string
   local fragment: string
   if value:sub(1, #BASE_URL) == BASE_URL then
      local deployed = value:sub(#BASE_URL + 1)
      path, fragment = split_url(deployed)
      local resolved, err = resolve_deployed(path)
      if resolved == "" and err ~= "" then
         result.errors[#result.errors + 1] = page .. " -> " .. value .. " (" .. err .. ")"
         return
      end
      path = resolved
   elseif is_external(value) then
      return
   else
      local raw_path: string
      local err: string
      raw_path, fragment = split_url(value)
      path, err = M.resolve_local(page, raw_path)
      if path == "" and err ~= "" then
         result.errors[#result.errors + 1] = page .. " -> " .. value .. " (" .. err .. ")"
         return
      end
   end
   local target = target_path(root, path)
   if target == "" then
      result.errors[#result.errors + 1] = page .. " -> " .. value .. " (missing target)"
      return
   end
   if fragment ~= "" then
      if not target:match("%.html$") then
         result.errors[#result.errors + 1] = page .. " -> " .. value .. " (fragment target is not HTML)"
      elseif not page_ids(root, target, result, cache)[fragment] then
         result.errors[#result.errors + 1] = page .. " -> " .. value .. " (no such heading)"
      end
   end
end

local function first_heading_id(html: string): string
   return html:match('<h1[^>]*id="([^"]+)"') or ""
end

local function check_metadata(page: string, html: string, result: CheckResult)
   if page == "404.html" then
      if not html:find('<base href="' .. BASE_URL .. '">', 1, true) then
         result.errors[#result.errors + 1] = page .. ": 404 base href is not the deployed subpath"
      end
      return
   end
   if page == "toc.html" then return end
   local canonical = html:match('<link[^>]-rel="canonical"[^>]-href="([^"]+)"') or ""
   if canonical ~= BASE_URL .. page then
      result.errors[#result.errors + 1] = page .. ": canonical is missing or incorrect"
   end
   local canonical_count = 0
   for _ in html:gmatch('rel="canonical"') do canonical_count = canonical_count + 1 end
   if canonical_count ~= 1 then
      result.errors[#result.errors + 1] = page .. ": expected exactly one canonical link"
   end
   local description = html:match('<meta name="description" content="([^"]*)">') or ""
   if description == "" then result.errors[#result.errors + 1] = page .. ": missing meta description" end
   local title = decode_entities(html:match("<title>(.-)</title>") or "")
   if title == "" then
      result.errors[#result.errors + 1] = page .. ": missing title"
   else
      local og_title = html:match('<meta property="og:title" content="([^"]*)">') or ""
      if decode_entities(og_title) ~= title then
         result.errors[#result.errors + 1] = page .. ": og:title does not match the page title"
      end
   end
   local og_type = (page == "index.html" or page == "index-CN.html") and "website" or "article"
   if (html:match('<meta property="og:type" content="([^"]*)">') or "") ~= og_type then
      result.errors[#result.errors + 1] = page .. ": incorrect og:type"
   end
   if (html:match('<meta property="og:url" content="([^"]*)">') or "") ~= BASE_URL .. page then
      result.errors[#result.errors + 1] = page .. ": incorrect og:url"
   end
   local og_description = html:match('<meta property="og:description" content="([^"]*)">') or ""
   if og_description == "" or og_description ~= description then
      result.errors[#result.errors + 1] = page .. ": missing or inconsistent og:description"
   end
   if page:match("%-CN%.html$") and not html:find('<html lang="zh-Hans"', 1, true) then
      result.errors[#result.errors + 1] = page .. ": html lang is not zh-Hans"
   end
   if page == "print.html" and html:find('content="noindex"', 1, true) then
      result.errors[#result.errors + 1] = page .. ": print page is marked noindex"
   end
   if page == "PAXE.html" or page == "PAXE-CN.html" then
      if not html:find("<!--lunet-math:", 1, true) then
         result.errors[#result.errors + 1] = page .. ": missing math placeholder"
      end
      if not html:find("<noscript>", 1, true) or not html:find("<pre>", 1, true) then
         result.errors[#result.errors + 1] = page .. ": missing no-JS math fallback"
      end
      if not html:find("\\begin{aligned}", 1, true) or not html:find("\\\\", 1, true) then
         result.errors[#result.errors + 1] = page .. ": raw TeX fallback is missing or mangled"
      end
   end
end

local function check_html(root: string, repo_root: string, page: string, result: CheckResult, cache: {string:{string:boolean}}): integer
   local html, err = read_file(root .. "/" .. page)
   if html == "" and err ~= "" then
      result.errors[#result.errors + 1] = page .. ": cannot read page: " .. err
      return 0
   end
   result.pages = result.pages + 1
   cache[page] = page_ids(root, page, result, cache)
   local edit_prefix = "https://github.com/lua-lunet/lunet/edit/main/"
   local page_edit_count = 0
   for name, value in html:gmatch("([%a_]+)%s*=%s*[\"']([^\"']*)[\"']") do
      name = name:lower()
      if name == "href" or name == "src" then
         check_url(root, page, value, result, cache)
         if value:sub(1, #edit_prefix) == edit_prefix then
            page_edit_count = page_edit_count + 1
            local source = decode_percent(value:sub(#edit_prefix + 1))
            source = source:match("^([^#?]*)") or source
            local normalized, escaped = normalize(source)
            if escaped or not file_exists(repo_root .. "/" .. normalized) then
               result.errors[#result.errors + 1] = page .. " -> " .. value .. " (edit target does not exist)"
            end
         end
      end
   end
   if page ~= "404.html" and page ~= "print.html" and page ~= "toc.html" and page_edit_count == 0 then
      result.errors[#result.errors + 1] = page .. ": missing edit link"
   end
   check_metadata(page, html, result)
   return page_edit_count
end

local function check_css(root: string, page: string, result: CheckResult, cache: {string:{string:boolean}})
   local css, err = read_file(root .. "/" .. page)
   if css == "" and err ~= "" then
      result.errors[#result.errors + 1] = page .. ": cannot read stylesheet: " .. err
      return
   end
   result.stylesheets = result.stylesheets + 1
   for value in css:gmatch("url%(([^)]+)%)") do
      value = value:gsub("^%s*", ""):gsub("%s*$", "")
      value = value:gsub("^[\"']", ""):gsub("[\"']$", "")
      check_url(root, page, value, result, cache)
   end
end

local function check_markdown_links(root: string, page: string, text: string, result: CheckResult, cache: {string:{string:boolean}})
   for link in text:gmatch("%]%(([^%)]+)%)") do
      check_url(root, page, link, result, cache)
   end
end

local function check_plain(path: string, required: {string}, result: CheckResult)
   local text, err = read_file(path)
   if text == "" and err ~= "" then
      result.errors[#result.errors + 1] = path .. ": cannot read plain text: " .. err
      return
   end
   for _, marker in ipairs(required) do
      if not text:find(marker, 1, true) then
         result.errors[#result.errors + 1] = path .. ": missing marker " .. marker
      end
   end
   for run in text:gmatch("[A-Za-z0-9+/]+") do
      if #run >= 160 then
         result.errors[#result.errors + 1] = path .. ": base64 blob leaked into plain text"
         break
      end
   end
   if text:find("lunet-math", 1, true) or text:find("<!--", 1, true)
      or text:find("<main", 1, true) or text:find("</main>", 1, true)
      or text:find("<html", 1, true) or text:find("</html>", 1, true)
      or text:find('<div class="', 1, true) then
      result.errors[#result.errors + 1] = path .. ": HTML or math placeholder leaked into plain text"
   end
end

local function summary_pages(repo_root: string): {string}
   local summary, err = read_file(repo_root .. "/docs/SUMMARY.md")
   if summary == "" and err ~= "" then return {} end
   local pages: {string} = {}
   local seen: {string:boolean} = {}
   for target in summary:gmatch("%]%(([^)]+)%)") do
      local source = target:gsub("^%./", ""):gsub("^/", ""):match("^([^#?]*)") or target
      if source:sub(-3) == ".md" then
         local page = source:sub(1, -4) .. ".html"
         if not seen[page] then
            pages[#pages + 1] = page
            seen[page] = true
         end
      end
   end
   return pages
end

local function check_generated(root: string, repo_root: string, result: CheckResult, cache: {string:{string:boolean}})
   for _, required in ipairs(REQUIRED_ARTIFACTS) do
      if not file_exists(root .. "/" .. required) then
         result.errors[#result.errors + 1] = "missing generated artifact: " .. required
      end
   end
   for _, pattern in ipairs({ "searchindex-*.js", "searcher-*.js", "*.css", "*.js" }) do
      if #list_files(root, pattern) == 0 then
         result.errors[#result.errors + 1] = "missing generated asset: " .. pattern
      end
   end

   local robots, robots_err = read_file(root .. "/robots.txt")
   if robots == "" and robots_err ~= "" then
      result.errors[#result.errors + 1] = "robots.txt: " .. robots_err
   else
      if not robots:find("User-agent: *\n", 1, true) then
         result.errors[#result.errors + 1] = "robots.txt: missing wildcard user agent"
      end
      if not robots:find("Allow: /lunet/\n", 1, true) then
         result.errors[#result.errors + 1] = "robots.txt: Allow must be scoped to /lunet/"
      end
      if not robots:find("Sitemap: " .. BASE_URL .. "sitemap.xml", 1, true) then
         result.errors[#result.errors + 1] = "robots.txt: sitemap URL is missing or incorrect"
      end
   end

   local sitemap, sitemap_err = read_file(root .. "/sitemap.xml")
   if sitemap == "" and sitemap_err ~= "" then
      result.errors[#result.errors + 1] = "sitemap.xml: " .. sitemap_err
   else
      local locations: {string} = {}
      for location in sitemap:gmatch("<loc>(.-)</loc>") do
         locations[#locations + 1] = decode_entities(location)
         check_url(root, "sitemap.xml", location, result, cache)
      end
      if locations[#locations] ~= BASE_URL .. "print.html" then
         result.errors[#result.errors + 1] = "sitemap.xml: print.html must be the last URL"
      end
      for href in sitemap:gmatch('<xhtml:link[^>]-href="([^"]+)"') do
         check_url(root, "sitemap.xml", href, result, cache)
      end
      local listed: {string:boolean} = {}
      for _, location in ipairs(locations) do
         if location:sub(1, #BASE_URL) == BASE_URL then
            listed[location:sub(#BASE_URL + 1)] = true
         end
      end
      for _, page in ipairs(list_files(root, "*.html")) do
         if page ~= "404.html" and page ~= "toc.html" and not listed[page] then
            result.errors[#result.errors + 1] = "sitemap.xml: missing page " .. page
         end
      end
   end

   for _, manifest in ipairs({ "llms.txt", "llms-en.txt", "llms-zh-CN.txt" }) do
      local text, err = read_file(root .. "/" .. manifest)
      if text == "" and err ~= "" then
         result.errors[#result.errors + 1] = manifest .. ": " .. err
      else
         local first = text:match("^%s*(.-)\n")
         local second = text:match("^%s*#.-\n%s*(>.-)\n")
         if not first or first:sub(1, 2) ~= "# " then
            result.errors[#result.errors + 1] = manifest .. ": llmstxt.org v2 H1 is missing"
         end
         if not second then
            result.errors[#result.errors + 1] = manifest .. ": llmstxt.org v2 summary is missing"
         end
         check_markdown_links(root, manifest, text, result, cache)
      end
   end

   check_plain(root .. "/plain.txt", { "Lunet Documentation", "Lunet 文档", "\\begin{aligned}" }, result)
   check_plain(root .. "/plain-en.txt", { "Lunet Documentation", "\\begin{aligned}" }, result)
   check_plain(root .. "/plain-zh-CN.txt", { "Lunet 文档", "\\begin{aligned}" }, result)

   local math_scripts = list_files(root, "tex-mj3*.js")
   if #math_scripts == 0 then
      result.errors[#result.errors + 1] = "missing generated MathJax script"
   end
   for _, script in ipairs(math_scripts) do
      local math_js, math_err = read_file(root .. "/" .. script)
      if math_js == "" and math_err ~= "" then
         result.errors[#result.errors + 1] = script .. ": " .. math_err
      else
         for _, marker in ipairs({ "mathjax@3", "tex-mml-svg.js", "tex2svg", "lunet-math:" }) do
            if not math_js:find(marker, 1, true) then
               result.errors[#result.errors + 1] = script .. ": missing marker " .. marker
            end
         end
      end
   end

   local print_html, print_err = read_file(root .. "/print.html")
   if print_html == "" and print_err ~= "" then
      result.errors[#result.errors + 1] = "print.html: " .. print_err
   else
      if not print_html:find("<main>", 1, true) then
         result.errors[#result.errors + 1] = "print.html: missing <main>"
      end
      for _, page in ipairs(list_files(root, "*.html")) do
         if page ~= "print.html" and page ~= "404.html" and page ~= "toc.html" then
            local chapter, chapter_err = read_file(root .. "/" .. page)
            if chapter ~= "" or chapter_err == "" then
               local id = first_heading_id(chapter)
               if id ~= "" and not print_html:find('id="' .. id .. '"', 1, true) then
                  result.errors[#result.errors + 1] = "print.html: missing chapter heading from " .. page
               end
            end
         end
      end
   end

   local expected = summary_pages(repo_root)
   for index, page in ipairs(expected) do
      if not file_exists(root .. "/" .. page) then
         result.errors[#result.errors + 1] = "missing summary page: " .. page
      end
      local other = page:match("^(.-)%-CN%.html$")
      if other then other = other .. ".html" else other = page:gsub("%.html$", "-CN.html") end
      if not file_exists(root .. "/" .. other) then
         result.errors[#result.errors + 1] = "missing language counterpart: " .. other
      end
      sitemap, sitemap_err = read_file(root .. "/sitemap.xml")
      if sitemap ~= "" or sitemap_err == "" then
         local location = sitemap:match("<loc>(.-)</loc>")
         local position = 0
         for candidate in sitemap:gmatch("<loc>(.-)</loc>") do
            position = position + 1
            if position == index then
               location = candidate
               break
            end
         end
         if decode_entities(location) ~= BASE_URL .. page then
            result.errors[#result.errors + 1] = "sitemap.xml: summary order mismatch at " .. page
         end
      end
   end

   local ignore, ignore_err = read_file(repo_root .. "/.gitignore")
   if ignore == "" and ignore_err ~= "" then
      result.errors[#result.errors + 1] = ".gitignore: " .. ignore_err
   elseif not ignore:find("_book/", 1, true) then
      result.errors[#result.errors + 1] = ".gitignore: generated _book output is not ignored"
   end
end

function M.check(root: string, repo_root: string): CheckResult
   root = root:gsub("/+$", "")
   repo_root = repo_root:gsub("/+$", "")
   local result: CheckResult = { errors = {}, pages = 0, stylesheets = 0, edit_links = 0 }
   local cache: {string:{string:boolean}} = {}
   for _, page in ipairs(list_files(root, "*.html")) do
      result.edit_links = result.edit_links + check_html(root, repo_root, page, result, cache)
   end
   for _, page in ipairs(list_files(root, "*.css")) do
      check_css(root, page, result, cache)
   end
   check_generated(root, repo_root, result, cache)
   if result.edit_links == 0 then
      result.errors[#result.errors + 1] = "no edit links were generated"
   end
   for _, maintainer_page in ipairs({
      "CONTRIBUTING-INTERNALS.html", "CONTRIBUTING-INTERNALS-CN.html",
      "EASY_MEMORY_REPORT.html", "EASY_MEMORY_REPORT-CN.html",
      "WORKFLOW.html", "WORKFLOW-CN.html",
   }) do
      if file_exists(root .. "/" .. maintainer_page) then
         result.errors[#result.errors + 1] = "maintainer-only page was published: " .. maintainer_page
      end
   end
   return result
end

function M.run(argv: {string})
   local root = argv[1] or "_book"
   local repo_root = argv[2] or "."
   local result = M.check(root, repo_root)
   if #result.errors > 0 then
      for _, message in ipairs(result.errors) do
         io.stderr:write("documentation check failed: " .. message .. "\n")
      end
      os.exit(1)
   end
   print(("Checked %d HTML pages, %d stylesheets, %d edit links, and generated LLM/SEO artifacts.")
      :format(result.pages, result.stylesheets, result.edit_links))
end

return M
