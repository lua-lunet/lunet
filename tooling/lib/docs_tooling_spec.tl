-- Fixture-backed tests for the mdBook math and documentation artifact tooling.

local record AssertionSet
   equal: function(any, ...: any)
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

local record Mathblock
   stash: function(string): string
   transform: function(string): string
   extract_book: function(string): string
end

local record DocsArtifacts
   render_plain: function(string): string
   generate: function(string, string): string
end

local record CheckerResult
   errors: {string}
   pages: integer
   stylesheets: integer
   edit_links: integer
end

local record Checker
   resolve_local: function(string, string): string, string
   check: function(string, string): CheckerResult
end

local record M
   run: function(Busted)
end

local function load_module(name: string): any
   return require(name)
end

local function quote(value: string): string
   return "'" .. value:gsub("'", "'\\''") .. "'"
end

local function write_file(path: string, contents: string)
   local file = assert(io.open(path, "wb"))
   file:write(contents)
   file:close()
end

local function read_file(path: string): string
   local file = assert(io.open(path, "rb"))
   local contents = file:read("*a")
   file:close()
   return contents
end

local function command_ok(status: any): boolean
   return status == 0 or status == true
end

function M.run(busted: Busted)
   local describe = busted.describe
   local it = busted.it
   local check = busted.assert
   local mathblock = load_module("lib.mdbook_mathblock") as Mathblock
   local docs_artifacts = load_module("lib.docs_artifacts") as DocsArtifacts
   local checker = load_module("lib.check_docs_links") as Checker

   describe("documentation artifact tooling", function()
      it("extracts the book object and preserves display math with a no-JS fallback", function()
         local protocol = '[{"root":"x","config":{"content":{"nested":true}}},{"items":[{"Chapter":{"content":"# T\\n\\n$$x$$","name":"n"}}]}]'
         local book = mathblock.extract_book(protocol)
         check.are.equal('{"items"', book:sub(1, 8))
         local transformed = mathblock.transform(book)
         check.is_true(transformed:find("<!--lunet-math:", 1, true) ~= nil)
         check.is_true(transformed:find("<noscript>", 1, true) ~= nil)
         check.is_true(transformed:find("$$x$$", 1, true) ~= nil)
         check.is_true(mathblock.stash("$$x$$"):find("<!--lunet-math:JCR4JCQ=-->", 1, true) ~= nil)

         local tex = "$$\n\\begin{aligned}\na &= b \\\\\nc &= d\n\\end{aligned}\n$$"
         local stashed = mathblock.stash(tex)
         check.is_true(stashed:find("\\begin{aligned}", 1, true) ~= nil)
         check.is_true(stashed:find("\\\\", 1, true) ~= nil)
         check.is_true(stashed:find("&amp;=", 1, true) ~= nil)
      end)

      it("renders only main content and keeps code, tables, and math text", function()
         local html = table.concat({
            "<html><body><nav>site chrome</nav><main>",
            '<h1 id="title">Title</h1><p>Hello <code>world</code>.</p>',
            "<pre><code>line one\nline two</code></pre>",
            "<table><tr><th>A</th><th>B</th></tr><tr><td>1</td><td>2</td></tr></table>",
            "<noscript><pre>$$x &lt; y$$</pre></noscript>",
            "<script>hiddenScript()</script></main></body></html>",
         }, "\n")
         local plain = docs_artifacts.render_plain(html)
         check.is_true(plain:find("Title\n====", 1, true) ~= nil)
         check.is_true(plain:find("Hello world.", 1, true) ~= nil)
         check.is_true(plain:find("line one\nline two", 1, true) ~= nil)
         check.is_true(plain:find("A B", 1, true) ~= nil)
         check.is_true(plain:find("$$x < y$$", 1, true) ~= nil)
         check.is_true(plain:find("site chrome", 1, true) == nil)
         check.is_true(plain:find("hiddenScript", 1, true) == nil)
      end)

      it("rejects root-relative and escaping deployment paths", function()
         local path, err = checker.resolve_local("guide/index.html", "/elsewhere.html")
         check.are.equal("", path)
         check.is_true(err:find("subpath", 1, true) ~= nil)
         path, err = checker.resolve_local("guide/index.html", "../../outside.html")
         check.are.equal("", path)
         check.is_true(err:find("escapes", 1, true) ~= nil)
         path, err = checker.resolve_local("guide/index.html", "..\\outside.html")
         check.are.equal("", path)
         check.is_true(err:find("backslash", 1, true) ~= nil)
      end)

      it("generates and validates a bilingual fixture book idempotently", function()
         local pwd = assert(io.popen("pwd"))
         local repo_root = pwd:read("*a"):gsub("%s+$", "")
         pwd:close()
         local repo = repo_root .. "/.tmp/docs-tooling-spec." .. tostring(os.time())
            .. "." .. tostring(math.random(100000, 999999))
         assert(command_ok((os.execute("mkdir -p " .. quote(repo .. "/docs") .. " " .. quote(repo .. "/_book")))))

         write_file(repo .. "/.gitignore", "_book/\n")
         write_file(repo .. "/book.toml", table.concat({
            "[book]",
            'title = "Lunet"',
            'description = "Fixture documentation."',
            "",
         }, "\n"))
         write_file(repo .. "/docs/SUMMARY.md", table.concat({
            "# Summary",
            "",
            "- [English](index.md)",
            "  - [HTTP](HTTP.md)",
            "  - [PAXE](PAXE.md)",
            "- [简体中文](index-CN.md)",
            "  - [HTTP](HTTP-CN.md)",
            "  - [PAXE](PAXE-CN.md)",
            "",
         }, "\n"))
         write_file(repo .. "/docs/index.md", "# Lunet Documentation\n\nEnglish fixture description.\n")
         write_file(repo .. "/docs/index-CN.md", "# Lunet 文档\n\n中文夹具说明。\n")
         write_file(repo .. "/docs/HTTP.md", "# HTTP\n\nEnglish HTTP fixture.\n")
         write_file(repo .. "/docs/HTTP-CN.md", "# HTTP\n\n中文 HTTP 夹具。\n")
         write_file(repo .. "/docs/PAXE.md", "# PAXE\n\n$$\n\\begin{aligned}\nx &= y \\\\\n&= z\n\\end{aligned}\n$$\n")
         write_file(repo .. "/docs/PAXE-CN.md", "# PAXE\n\n$$\n\\begin{aligned}\nx &= y \\\\\n&= z\n\\end{aligned}\n$$\n")

         local function page(title: string, id: string, body: string, source: string, lang: string): string
            return table.concat({
               '<!DOCTYPE HTML><html lang="' .. lang .. '"><head><meta charset="UTF-8">',
               "<title>" .. title .. "</title>",
               '<meta name="description" content="old">',
               "</head><body>",
               '<a href="https://github.com/lua-lunet/lunet/edit/main/docs/' .. source .. '">edit</a>',
               '<main><h1 id="' .. id .. '">' .. title .. "</h1>" .. body .. "</main>",
               "</body></html>",
            }, "\n")
         end

         local math_body = "<!--lunet-math:fixture-->\n<noscript><pre>$$\n\\begin{aligned}\nx &amp;= y \\\\\n&amp;= z\n\\end{aligned}\n$$</pre></noscript>"
         write_file(repo .. "/_book/index.html", page("English", "english", "<p>English body.</p>", "index.md", "en"))
         write_file(repo .. "/_book/index-CN.html", page("简体中文", "chinese", "<p>中文正文。</p>", "index-CN.md", "en"))
         write_file(repo .. "/_book/HTTP.html", page("HTTP", "http", "<p>HTTP body.</p>", "HTTP.md", "en"))
         write_file(repo .. "/_book/HTTP-CN.html", page("HTTP", "http-cn", "<p>HTTP 正文。</p>", "HTTP-CN.md", "en"))
         write_file(repo .. "/_book/PAXE.html", page("PAXE", "paxe", math_body, "PAXE.md", "en"))
         write_file(repo .. "/_book/PAXE-CN.html", page("PAXE", "paxe-cn", math_body, "PAXE-CN.md", "en"))
         local print_html = page("Lunet", "print", table.concat({
            '<h1 id="english">Lunet Documentation</h1>',
            '<h1 id="chinese">Lunet 文档</h1>',
            '<h1 id="http">HTTP</h1>',
            '<h1 id="http-cn">HTTP</h1>',
            '<h1 id="paxe">PAXE</h1>',
            '<h1 id="paxe-cn">PAXE</h1>',
            math_body,
         }, "\n"), "", "en")
         print_html = print_html:gsub('<a href="https://github.com/lua-lunet/lunet/edit/main/docs/">edit</a>', "")
         write_file(repo .. "/_book/print.html", print_html)
         write_file(repo .. "/_book/404.html", '<!DOCTYPE HTML><html><head><base href="/"></head><body></body></html>')
         write_file(repo .. "/_book/toc.html", "<html><body></body></html>")
         write_file(repo .. "/_book/style.css", "body { color: black; }\n")
         write_file(repo .. "/_book/searchindex-fixture.js", "// fixture\n")
         write_file(repo .. "/_book/searcher-fixture.js", "// fixture\n")
         write_file(repo .. "/_book/tex-mj3.js", "mathjax@3 tex-mml-svg.js tex2svg lunet-math:\n")

         local message = docs_artifacts.generate(repo .. "/_book", repo)
         check.is_true(message:find("bilingual", 1, true) ~= nil)
         check.is_true(read_file(repo .. "/_book/llms.txt"):find("llms-en.txt", 1, true) ~= nil)
         check.is_true(read_file(repo .. "/_book/robots.txt"):find("Allow: /lunet/", 1, true) ~= nil)
         check.is_true(read_file(repo .. "/_book/plain.txt"):find("\\begin{aligned}", 1, true) ~= nil)
         check.is_true(read_file(repo .. "/_book/index-CN.html"):find('<html lang="zh-Hans"', 1, true) ~= nil)
         check.is_true(read_file(repo .. "/_book/404.html"):find('href="https://lua-lunet.github.io/lunet/"', 1, true) ~= nil)

         docs_artifacts.generate(repo .. "/_book", repo)
         local index_html = read_file(repo .. "/_book/index.html")
         local canonical_count = 0
         for _ in index_html:gmatch('rel="canonical"') do canonical_count = canonical_count + 1 end
         check.are.equal(1, canonical_count)

         local result = checker.check(repo .. "/_book", repo)
         check.are.equal(0, #result.errors, table.concat(result.errors, "\n"))
      end)
   end)
end

return M
