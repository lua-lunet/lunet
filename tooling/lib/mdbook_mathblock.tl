-- Preserve display math through mdBook's Markdown renderer and emit a no-JS fallback.

local record M
   stash: function(string): string
   transform: function(string): string
   extract_book: function(string): string
   run: function({string})
end

local BASE64_ALPHABET = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local MATH_PATTERN = "(%$%$.-%$%$)"

local function base64_encode(value: string): string
   local output: {string} = {}
   for index = 1, #value, 3 do
      local first = value:byte(index)
      local second = value:byte(index + 1) or 0
      local third = value:byte(index + 2) or 0
      local combined = first * 65536 + second * 256 + third
      local a = math.floor(combined / 262144) % 64
      local b = math.floor(combined / 4096) % 64
      local c = math.floor(combined / 64) % 64
      local d = combined % 64
      output[#output + 1] = BASE64_ALPHABET:sub(a + 1, a + 1)
      output[#output + 1] = BASE64_ALPHABET:sub(b + 1, b + 1)
      if index + 1 > #value then
         output[#output + 1] = "="
      else
         output[#output + 1] = BASE64_ALPHABET:sub(c + 1, c + 1)
      end
      if index + 2 > #value then
         output[#output + 1] = "="
      else
         output[#output + 1] = BASE64_ALPHABET:sub(d + 1, d + 1)
      end
   end
   return table.concat(output)
end

local function html_escape(value: string): string
   return (value:gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;"))
end

local function json_escape(value: string): string
   local escaped = value:gsub("[%z\1-\31\\\"]", function(character: string): string
      if character == "\\" then return "\\\\" end
      if character == '"' then return '\\"' end
      if character == "\n" then return "\\n" end
      if character == "\r" then return "\\r" end
      if character == "\t" then return "\\t" end
      return string.format("\\u%04x", character:byte())
   end)
   return '"' .. escaped .. '"'
end

local function utf8_code_point(code: integer): string
   if code < 0x80 then
      return string.char(code)
   elseif code < 0x800 then
      return string.char(0xC0 + math.floor(code / 0x40), 0x80 + code % 0x40)
   elseif code < 0x10000 then
      return string.char(
         0xE0 + math.floor(code / 0x1000),
         0x80 + math.floor(code / 0x40) % 0x40,
         0x80 + code % 0x40
      )
   end
   return string.char(
      0xF0 + math.floor(code / 0x40000),
      0x80 + math.floor(code / 0x1000) % 0x40,
      0x80 + math.floor(code / 0x40) % 0x40,
      0x80 + code % 0x40
   )
end

local function parse_json_string(value: string, start_index: integer): string, integer
   if value:sub(start_index, start_index) ~= '"' then
      error("expected JSON string at byte " .. tostring(start_index))
   end
   local output: {string} = {}
   local index = start_index + 1
   while index <= #value do
      local character = value:sub(index, index)
      if character == '"' then
         return table.concat(output), index + 1
      elseif character == "\\" then
         local escape = value:sub(index + 1, index + 1)
         if escape == "u" then
            local hex = value:sub(index + 2, index + 5)
            local code = tonumber(hex, 16)
            if not code or #hex ~= 4 then error("invalid JSON unicode escape") end
            index = index + 6
            if code >= 0xD800 and code <= 0xDBFF and value:sub(index, index + 1) == "\\u" then
               local low_hex = value:sub(index + 2, index + 5)
               local low = tonumber(low_hex, 16)
               if low and low >= 0xDC00 and low <= 0xDFFF then
                  code = 0x10000 + (code - 0xD800) * 0x400 + (low - 0xDC00)
                  index = index + 6
               end
            end
            output[#output + 1] = utf8_code_point(code)
         else
            local replacements: {string:string} = {
               ['"'] = '"', ["\\"] = "\\", ["/"] = "/",
               b = "\b", f = "\f", n = "\n", r = "\r", t = "\t",
            }
            local replacement = replacements[escape]
            if not replacement then error("invalid JSON escape: \\" .. escape) end
            output[#output + 1] = replacement
            index = index + 2
         end
      else
         output[#output + 1] = character
         index = index + 1
      end
   end
   error("unterminated JSON string")
   return "", index
end

local function quote_is_unescaped(value: string, index: integer): boolean
   local backslashes = 0
   local cursor = index - 1
   while cursor > 0 and value:sub(cursor, cursor) == "\\" do
      backslashes = backslashes + 1
      cursor = cursor - 1
   end
   return backslashes % 2 == 0
end

local function json_value_end(value: string, start_index: integer): integer
   local depth = 0
   local in_string = false
   local escaped = false
   for index = start_index, #value do
      local character = value:sub(index, index)
      if in_string then
         if escaped then
            escaped = false
         elseif character == "\\" then
            escaped = true
         elseif character == '"' then
            in_string = false
         end
      elseif character == '"' then
         in_string = true
      elseif character == "{" or character == "[" then
         depth = depth + 1
      elseif character == "}" or character == "]" then
         depth = depth - 1
         if depth == 0 then return index end
      end
   end
   error("unterminated JSON value")
   return #value
end

local function extract_book(value: string): string
   local first = value:find("{", 1, true)
   if not first then error("mdBook input is not a [context, book] array") end
   local context_end = json_value_end(value, first)
   local book_start = value:find("{", context_end + 1, true)
   if not book_start then error("mdBook input has no book object") end
   local book_end = json_value_end(value, book_start)
   return value:sub(book_start, book_end)
end

function M.extract_book(value: string): string
   return extract_book(value)
end

function M.stash(value: string): string
   return (value:gsub(MATH_PATTERN, function(math_block: string): string
      local encoded = base64_encode(math_block)
      local fallback = "<noscript>\n<pre>" .. html_escape(math_block) .. "</pre>\n</noscript>"
      return "<!--lunet-math:" .. encoded .. "-->\n" .. fallback
   end))
end

function M.transform(value: string): string
   local output: {string} = {}
   local cursor = 1
   while true do
      local key_start, key_end = value:find('"content"%s*:', cursor)
      if not key_start then
         output[#output + 1] = value:sub(cursor)
         break
      end
      if not quote_is_unescaped(value, key_start) then
         cursor = key_end + 1
      else
         local string_start = key_end + 1
         while string_start <= #value and value:sub(string_start, string_start):match("%s") do
            string_start = string_start + 1
         end
         if value:sub(string_start, string_start) ~= '"' then
            cursor = key_end + 1
         else
            local decoded, next_index = parse_json_string(value, string_start)
            output[#output + 1] = value:sub(cursor, key_start - 1)
            output[#output + 1] = '"content":' .. json_escape(M.stash(decoded))
            cursor = next_index
         end
      end
   end
   return table.concat(output)
end

function M.run(argv: {string})
   if argv[1] == "supports" then
      return
   end
   local input = io.read("*a")
   local transformed = M.transform(extract_book(input))
   io.write(transformed)
end

return M
