-- Thin busted wrapper; typed documentation-tooling spec logic lives in tooling/lib.

local source = debug.getinfo(1, "S").source:sub(2)
local here = source:match("^(.*)/[^/]*$") or "."
dofile(here .. "/../tooling/bootstrap.lua")

local docs_tooling_spec = require("lib.docs_tooling_spec")
docs_tooling_spec.run({ describe = describe, it = it, assert = assert })
