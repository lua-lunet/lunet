-- Generate LLM, crawler, and plain-text artifacts from a built mdBook.

local record SummaryEntry
   label: string
   source: string
   page: string
   depth: integer
   language: string
end

local record BookMeta
   title: string
   description: string
end

local record Renderer
   lines: {string}
   para: {string}
   in_main: boolean
   main_done: boolean
   skip_stack: {string}
   pre_active: boolean
   pre_lines: {string}
   heading_active: boolean
   heading_tag: string
   heading_text: string
   list_stack: {string}
   list_counters: {integer}
   li_open: boolean
   in_quote: boolean
end

local record M
   render_plain: function(string): string
   generate: function(string, string): string
   run: function({string})
end

local BASE_URL = "https://lua-lunet.github.io/lunet/"
local BLOCK_TAGS: {string:boolean} = {
   address = true, blockquote = true, dd = true, div = true, dl = true,
   dt = true, figure = true, figcaption = true, footer = true, h1 = true,
   h2 = true, h3 = true, h4 = true, h5 = true, h6 = true, header = true,
   hr = true, li = true, main = true, noscript = true, ol = true, p = true,
   pre = true, section = true, summary = true, table = true, tbody = true,
   thead = true, tfoot = true, tr = true, ul = true,
}
local HEADING_TAGS: {string:boolean} = {
   h1 = true, h2 = true, h3 = true, h4 = true, h5 = true, h6 = true,
}
local HEADING_RULE: {string:string} = { h1 = "=", h2 = "-" }
local DROP_TAGS: {string:boolean} = {
   script = true, style = true, svg = true, template = true,
}

local function quote(value: string): string
   return "'" .. value:gsub("'", "'\\''") .. "'"
end

local function read_file(path: string): string
   local file = assert(io.open(path, "rb"))
   local contents = file:read("*a")
   file:close()
   return contents
end

local function write_file(path: string, contents: string)
   local file = assert(io.open(path, "wb"))
   file:write(contents)
   file:close()
end

local function file_exists(path: string): boolean
   local file = io.open(path, "rb")
   if not file then return false end
   file:close()
   return true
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

local function decode_entities(value: string): string
   local named: {string:string} = {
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
      return named[entity] or ("&" .. entity .. ";")
   end))
end

local function attribute(attrs: string, name: string): string
   local value = attrs:match(name .. "%s*=%s*\"([^\"]*)\"")
      or attrs:match(name .. "%s*=%s*'([^']*)'")
      or ""
   return decode_entities(value)
end

local function parse_tag(token: string): string, string, boolean
   local closing = token:sub(1, 1) == "/"
   local name, attrs = token:match("^/?([%a][%w%-]*)(.*)$")
   if not name then return "", "", closing end
   return name:lower(), attrs, closing
end

local function renderer_new(): Renderer
   return {
      lines = {}, para = {}, in_main = false, main_done = false,
      skip_stack = {}, pre_active = false, pre_lines = {},
      heading_active = false, heading_tag = "", heading_text = "",
      list_stack = {}, list_counters = {}, li_open = false, in_quote = false,
   }
end

local function renderer_flush(self: Renderer, gap: boolean)
   local line = trim(table.concat(self.para))
   self.para = {}
   if line ~= "" then
      if self.in_quote then line = "> " .. line end
      self.lines[#self.lines + 1] = line
   end
   if gap and #self.lines > 0 and self.lines[#self.lines] ~= "" then
      self.lines[#self.lines + 1] = ""
   end
end

local function renderer_text(self: Renderer, chunk: string)
   self.para[#self.para + 1] = (chunk:gsub("%s+", " "))
end

local function renderer_start(self: Renderer, tag: string, attrs: string)
   if tag == "main" then
      if not self.main_done then self.in_main = true end
      return
   end
   if self.main_done or not self.in_main then return end
   if #self.skip_stack > 0 or self.pre_active then return end
   if DROP_TAGS[tag] then
      self.skip_stack[#self.skip_stack + 1] = tag
      return
   end
   if tag == "pre" then
      local classes = attribute(attrs, "class")
      if classes:find("mermaid", 1, true) then
         self.skip_stack[#self.skip_stack + 1] = "pre"
         return
      end
      renderer_flush(self, false)
      self.pre_active = true
      self.pre_lines = {}
      return
   end
   if tag == "input" then
      if self.li_open and attribute(attrs, "type") == "checkbox" then
         renderer_text(self, "[ ] ")
      end
      return
   end
   if tag == "img" then return end
   if tag == "br" then
      renderer_flush(self, false)
      return
   end
   if HEADING_TAGS[tag] then
      renderer_flush(self, false)
      self.heading_active = true
      self.heading_tag = tag
      self.heading_text = ""
      return
   end
   if tag == "th" or tag == "td" then
      if #self.para > 0 then renderer_text(self, "   ") end
      return
   end
   if tag == "ul" or tag == "ol" then
      self.list_stack[#self.list_stack + 1] = tag
      self.list_counters[#self.list_counters + 1] = 0
      return
   end
   if tag == "li" then
      renderer_flush(self, false)
      if #self.list_stack > 0 then
         self.list_counters[#self.list_counters] = self.list_counters[#self.list_counters] + 1
         local indent = string.rep("    ", #self.list_stack - 1)
         if self.list_stack[#self.list_stack] == "ol" then
            self.para[#self.para + 1] = indent .. tostring(self.list_counters[#self.list_counters]) .. ". "
         else
            self.para[#self.para + 1] = indent .. "- "
         end
         self.li_open = true
      end
      return
   end
   if tag == "blockquote" then
      renderer_flush(self, false)
      self.in_quote = true
      return
   end
   if BLOCK_TAGS[tag] then renderer_flush(self, false) end
end

local function renderer_end(self: Renderer, tag: string)
   if tag == "main" then
      if self.in_main and not self.main_done then
         renderer_flush(self, false)
         self.in_main = false
         self.main_done = true
      end
      return
   end
   if self.main_done or not self.in_main then return end
   if self.pre_active then
      if tag == "pre" then
         local block = table.concat(self.pre_lines)
         self.pre_active = false
         self.pre_lines = {}
         local rows: {string} = {}
         for row in (block .. "\n"):gmatch("(.-)\n") do
            rows[#rows + 1] = (row:gsub("%s+$", ""))
         end
         while #rows > 0 and rows[1]:match("^%s*$") do table.remove(rows, 1) end
         while #rows > 0 and rows[#rows]:match("^%s*$") do table.remove(rows) end
         for _, row in ipairs(rows) do self.lines[#self.lines + 1] = row end
         renderer_flush(self, true)
      end
      return
   end
   if #self.skip_stack > 0 then
      if tag == self.skip_stack[#self.skip_stack] then table.remove(self.skip_stack) end
      return
   end
   if HEADING_TAGS[tag] and self.heading_active then
      local title = trim(self.heading_text)
      self.heading_active = false
      self.heading_text = ""
      if #self.lines > 0 and self.lines[#self.lines] ~= "" then
         self.lines[#self.lines + 1] = ""
      end
      self.lines[#self.lines + 1] = title
      local rule = HEADING_RULE[tag]
      if rule then self.lines[#self.lines + 1] = string.rep(rule, math.max(#title, 3)) end
      self.lines[#self.lines + 1] = ""
      return
   end
   if tag == "tr" then
      renderer_flush(self, false)
      return
   end
   if tag == "table" then
      renderer_flush(self, true)
      return
   end
   if tag == "ul" or tag == "ol" then
      if #self.list_stack > 0 then
         table.remove(self.list_stack)
         table.remove(self.list_counters)
      end
      renderer_flush(self, true)
      return
   end
   if tag == "li" then
      renderer_flush(self, false)
      self.li_open = false
      return
   end
   if tag == "blockquote" then
      self.in_quote = false
      renderer_flush(self, true)
      return
   end
   if BLOCK_TAGS[tag] then renderer_flush(self, tag == "p") end
end

local function renderer_data(self: Renderer, data: string)
   if self.main_done or not self.in_main or #self.skip_stack > 0 then return end
   local decoded = decode_entities(data)
   if self.heading_active then
      self.heading_text = self.heading_text .. decoded
   elseif self.pre_active then
      self.pre_lines[#self.pre_lines + 1] = decoded
   else
      renderer_text(self, decoded)
   end
end

local function validate_plain(text: string)
   if text:find("lunet-math", 1, true) or text:find("<!--", 1, true) then
      error("plain text contains a math placeholder or HTML comment")
   end
   for run in text:gmatch("[A-Za-z0-9+/]+") do
      if #run >= 160 then error("plain text contains a base64 blob") end
   end
   local markup = text:find("<main", 1, true) or text:find("</main>", 1, true)
      or text:find("<html", 1, true) or text:find("</html>", 1, true)
      or text:find('<div class="', 1, true)
   if markup then
      local start = math.max(1, markup - 40)
      error("plain text contains HTML markup near: " .. text:sub(start, markup + 80))
   end
end

function M.render_plain(html: string): string
   local renderer = renderer_new()
   local cursor = 1
   while true do
      local open = html:find("<", cursor, true)
      if not open then
         renderer_data(renderer, html:sub(cursor))
         break
      end
      renderer_data(renderer, html:sub(cursor, open - 1))
      if html:sub(open, open + 3) == "<!--" then
         local close = html:find("-->", open + 4, true)
         if not close then break end
         cursor = close + 3
      elseif html:sub(open, open + 8) == "<![CDATA[" then
         local close = html:find("]]>", open + 9, true)
         if not close then break end
         renderer_data(renderer, html:sub(open + 9, close - 1))
         cursor = close + 3
      else
         local close = html:find(">", open + 1, true)
         if not close then
            renderer_data(renderer, html:sub(open))
            break
         end
         local token = html:sub(open + 1, close - 1)
         if token:sub(1, 1) ~= "!" then
            local tag, attrs, closing = parse_tag(token)
            local lower_html = html:lower()
            if not closing and (tag == "script" or tag == "style" or tag == "svg") then
               local end_open = lower_html:find("</" .. tag, close + 1, true)
               if end_open then
                  local end_close = html:find(">", end_open + 2, true)
                  if end_close then
                     renderer_start(renderer, tag, attrs)
                     renderer_end(renderer, tag)
                     cursor = end_close + 1
                  else
                     cursor = close + 1
                  end
               else
                  cursor = close + 1
               end
            elseif closing then
               renderer_end(renderer, tag)
               cursor = close + 1
            else
               renderer_start(renderer, tag, attrs)
               cursor = close + 1
            end
         else
            cursor = close + 1
         end
      end
   end
   if not renderer.main_done then error("print page never closed <main>") end
   local text = table.concat(renderer.lines, "\n"):gsub("\n\n+", "\n\n")
   text = trim(text) .. "\n"
   validate_plain(text)
   return text
end

local function normalize_source(path: string): string
   local normalized = path:gsub("^%./", ""):gsub("^/", "")
   normalized = normalized:match("^([^#?]*)") or normalized
   return normalized
end

local function page_from_source(path: string): string
   local normalized = normalize_source(path)
   if normalized:sub(-3) == ".md" then normalized = normalized:sub(1, -4) .. ".html" end
   return normalized
end

local function parse_summary(repo_root: string): {SummaryEntry}, {string:string}, {string:string}
   local entries: {SummaryEntry} = {}
   local titles: {string:string} = {}
   local descriptions: {string:string} = {}
   local language = "en"
   for _, line in ipairs(lines(read_file(repo_root .. "/docs/SUMMARY.md"))) do
      local indent, label, target = line:match("^(%s*)%- %[(.-)%]%(([^)]+)%)$")
      if label and target then
         local depth = math.floor(#indent / 2)
         if depth == 0 then
            language = target == "index-CN.md" and "zh-Hans" or "en"
         end
         local source = normalize_source(target)
         entries[#entries + 1] = {
            label = label, source = source, page = page_from_source(source),
            depth = depth, language = language,
         }
      end
   end
   for _, entry in ipairs(entries) do
      if entry.depth == 0 then
         local source_text = read_file(repo_root .. "/docs/" .. entry.source)
         titles[entry.language] = source_text:match("^#%s+([^\r\n]+)") or entry.label
         for _, source_line in ipairs(lines(source_text)) do
            local candidate = trim(source_line)
            if candidate ~= "" and candidate:sub(1, 1) ~= "#" then
               descriptions[entry.language] = candidate
               break
            end
         end
      end
   end
   return entries, titles, descriptions
end

local function parse_book_meta(repo_root: string): BookMeta
   local toml = read_file(repo_root .. "/book.toml")
   local title = "Lunet"
   local description = ""
   for _, line in ipairs(lines(toml)) do
      title = line:match('^title%s*=%s*"([^"]*)"') or title
      description = line:match('^description%s*=%s*"([^"]*)"') or description
   end
   return { title = title, description = description }
end

local function xml_escape(value: string): string
   return (value:gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;")
      :gsub('"', "&quot;"):gsub("'", "&apos;"))
end

local function attr_escape(value: string): string
   return (value:gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;")
      :gsub('"', "&quot;"):gsub("'", "&#39;"))
end

local function counterpart(page: string, built: {string:boolean}): string
   local base = page:match("^(.-)%-CN%.html$")
   if base then
      local english = base .. ".html"
      if built[english] then return english end
   else
      local chinese = page:gsub("%.html$", "-CN.html")
      if built[chinese] then return chinese end
   end
   return ""
end

local function language_of(page: string): string
   if page:match("%-CN%.html$") then return "zh-Hans" end
   return "en"
end

local function page_title(html: string, fallback: string): string
   return decode_entities(html:match("<title>(.-)</title>") or fallback)
end

local function alternate_tags(page: string, built: {string:boolean}): {string}
   local other = counterpart(page, built)
   if other == "" or page == "print.html" then return {} end
   local english = language_of(page) == "en" and page or other
   local chinese = english:gsub("%.html$", "-CN.html")
   return {
      '<link rel="alternate" hreflang="en" href="' .. BASE_URL .. english .. '">',
      '<link rel="alternate" hreflang="zh-Hans" href="' .. BASE_URL .. chinese .. '">',
      '<link rel="alternate" hreflang="x-default" href="' .. BASE_URL .. english .. '">',
   }
end

local function inject_metadata(root: string, built: {string:boolean}, meta: BookMeta, descriptions: {string:string}): integer
   local injected = 0
   for _, page in ipairs(list_files(root, "*.html")) do
      local path = root .. "/" .. page
      local html = read_file(path)
      if page == "404.html" then
         html = html:gsub('<base href="[^"]*">', '<base href="' .. BASE_URL .. '">')
         write_file(path, html)
      elseif page ~= "toc.html" then
         html = html:gsub("<!%-%- lunet%-docs:meta:start %-%-%>.-<!%-%- lunet%-docs:meta:end %-%-%>%s*", "")
         html = html:gsub('<meta%s+name="description"%s+content="[^"]*"%s*/?>', "")
         html = html:gsub("<meta%s+name='description'%s+content='[^']*'%s*/?>", "")
         if page:match("%-CN%.html$") then
            html = html:gsub('<html lang="en"', '<html lang="zh-Hans"', 1)
         end
         if page == "print.html" then
            html = html:gsub('%s*<meta name="robots" content="noindex"%s*/?>', "")
         end
         local title = page_title(html, (page:gsub("%.html$", "")))
         local description = descriptions[language_of(page)] or meta.description
         local og_type = (page == "index.html" or page == "index-CN.html") and "website" or "article"
         local locale = language_of(page) == "zh-Hans" and "zh_CN" or "en_US"
         local tags: {string} = {
            "<!-- lunet-docs:meta:start -->",
            '<link rel="canonical" href="' .. BASE_URL .. page .. '">',
            '<meta name="description" content="' .. attr_escape(description) .. '">',
            '<meta property="og:title" content="' .. attr_escape(title) .. '">',
            '<meta property="og:type" content="' .. og_type .. '">',
            '<meta property="og:url" content="' .. BASE_URL .. page .. '">',
            '<meta property="og:description" content="' .. attr_escape(description) .. '">',
            '<meta property="og:site_name" content="' .. attr_escape(meta.title) .. '">',
            '<meta property="og:locale" content="' .. locale .. '">',
         }
         for _, tag in ipairs(alternate_tags(page, built)) do tags[#tags + 1] = tag end
         tags[#tags + 1] = "<!-- lunet-docs:meta:end -->"
         local head_close = html:find("</head>", 1, true)
         if not head_close then error(page .. ": missing </head>") end
         html = html:sub(1, head_close - 1) .. table.concat(tags, "\n") .. "\n" .. html:sub(head_close)
         write_file(path, html)
         injected = injected + 1
      end
   end
   return injected
end

local function ordered_pages(root: string, entries: {SummaryEntry}): {string}
   local built: {string:boolean} = {}
   for _, page in ipairs(list_files(root, "*.html")) do built[page] = true end
   local order: {string} = {}
   local seen: {string:boolean} = {}
   for _, entry in ipairs(entries) do
      if built[entry.page] and not seen[entry.page] then
         order[#order + 1] = entry.page
         seen[entry.page] = true
      end
   end
   for _, page in ipairs(list_files(root, "*.html")) do
      if page ~= "404.html" and page ~= "toc.html" and not seen[page] then
         order[#order + 1] = page
         seen[page] = true
      end
   end
   local with_print_last: {string} = {}
   for _, page in ipairs(order) do
      if page ~= "print.html" then with_print_last[#with_print_last + 1] = page end
   end
   if built["print.html"] then with_print_last[#with_print_last + 1] = "print.html" end
   return with_print_last
end

local function write_sitemap(root: string, order: {string}, built: {string:boolean})
   local output: {string} = {
      '<?xml version="1.0" encoding="UTF-8"?>',
      '<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9"',
      '        xmlns:xhtml="http://www.w3.org/1999/xhtml">',
   }
   for _, page in ipairs(order) do
      output[#output + 1] = "  <url>"
      output[#output + 1] = "    <loc>" .. xml_escape(BASE_URL .. page) .. "</loc>"
      for _, tag in ipairs(alternate_tags(page, built)) do
         local href = tag:match('href="([^"]+)"') or ""
         local lang = tag:match('hreflang="([^"]+)"') or ""
         output[#output + 1] = '    <xhtml:link rel="alternate" hreflang="' .. lang .. '" href="' .. xml_escape(href) .. '"/>'
      end
      output[#output + 1] = "  </url>"
   end
   output[#output + 1] = "</urlset>"
   write_file(root .. "/sitemap.xml", table.concat(output, "\n") .. "\n")
end

local function write_llms(root: string, meta: BookMeta, entries: {SummaryEntry}, titles: {string:string}, descriptions: {string:string})
   local root_manifest: {string} = {
      "# " .. meta.title,
      "",
      "> " .. meta.description,
      "",
      "## Documentation",
      "",
      "- [English](" .. BASE_URL .. "llms-en.txt)",
      "- [简体中文](" .. BASE_URL .. "llms-zh-CN.txt)",
      "",
      "## Whole book",
      "",
      "- [Full book, one HTML page](" .. BASE_URL .. "print.html)",
      "- [Full book, plain text](" .. BASE_URL .. "plain.txt)",
   }
   write_file(root .. "/llms.txt", table.concat(root_manifest, "\n") .. "\n")

   local languages: {{string, string, string}} = {
      { "en", "llms-en.txt", "plain-en.txt" },
      { "zh-Hans", "llms-zh-CN.txt", "plain-zh-CN.txt" },
   }
   for _, language in ipairs(languages) do
      local code, manifest_name, plain_name = language[1], language[2], language[3]
      local manifest: {string} = {
         "# " .. (titles[code] or meta.title),
         "",
         "> " .. (descriptions[code] or meta.description),
         "",
         "The whole book in one fetch:",
         "",
         "- [Full book, one HTML page](" .. BASE_URL .. "print.html)",
         "- [Full book, plain text](" .. BASE_URL .. plain_name .. ")",
         "",
         "## Chapters",
         "",
      }
      for _, entry in ipairs(entries) do
         if entry.language == code then
            manifest[#manifest + 1] = "- [" .. entry.label .. "](" .. BASE_URL .. entry.page .. ")"
         end
      end
      write_file(root .. "/" .. manifest_name, table.concat(manifest, "\n") .. "\n")
   end
end

local function write_plain(root: string, entries: {SummaryEntry}, titles: {string:string}, descriptions: {string:string})
   local print_path = root .. "/print.html"
   if not file_exists(print_path) then error("missing print.html") end
   write_file(root .. "/plain.txt", M.render_plain(read_file(print_path)))

   local languages: {{string, string}} = {
      { "en", "plain-en.txt" },
      { "zh-Hans", "plain-zh-CN.txt" },
   }
   for _, language in ipairs(languages) do
      local code, output_name = language[1], language[2]
      local chunks: {string} = {
         titles[code] or "Lunet",
         descriptions[code] or "",
      }
      for _, entry in ipairs(entries) do
         if entry.language == code then
            local path = root .. "/" .. entry.page
            if not file_exists(path) then error("missing chapter page: " .. entry.page) end
            chunks[#chunks + 1] = trim(M.render_plain(read_file(path)))
         end
      end
      write_file(root .. "/" .. output_name, table.concat(chunks, "\n\n") .. "\n")
   end
end

function M.generate(root: string, repo_root: string): string
   root = root:gsub("/+$", "")
   repo_root = repo_root:gsub("/+$", "")
   if not file_exists(root .. "/index.html") then
      error(root .. " does not contain a built book (no index.html)")
   end
   local meta = parse_book_meta(repo_root)
   if meta.description == "" then error("no description found in book.toml") end
   local entries, titles, descriptions = parse_summary(repo_root)
   local built: {string:boolean} = {}
   for _, page in ipairs(list_files(root, "*.html")) do built[page] = true end
   local order = ordered_pages(root, entries)
   write_plain(root, entries, titles, descriptions)
   write_sitemap(root, order, built)
   write_llms(root, meta, entries, titles, descriptions)
   write_file(root .. "/robots.txt", table.concat({
      "User-agent: *",
      "Allow: /lunet/",
      "",
      "Sitemap: " .. BASE_URL .. "sitemap.xml",
      "",
   }, "\n"))
   local injected = inject_metadata(root, built, meta, descriptions)
   return string.format("docs artifacts: %d sitemap URLs, %d HTML pages, bilingual llms/plain manifests", #order, injected)
end

function M.run(argv: {string})
   local root = argv[1] or "_book"
   local repo_root = argv[2] or "."
   local ok, result = pcall(M.generate, root, repo_root)
   if not ok then
      io.stderr:write("docs artifacts: " .. tostring(result) .. "\n")
      os.exit(1)
   end
   print(result)
end

return M
