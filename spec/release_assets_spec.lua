-- Thin busted wrapper; typed release-asset spec logic lives in tooling/lib.

local source = debug.getinfo(1, "S").source:sub(2)
local here = source:match("^(.*)/[^/]*$") or "."
dofile(here .. "/../tooling/bootstrap.lua")

local release_assets_spec = require("lib.release_assets_spec")
release_assets_spec.run({ describe = describe, it = it, assert = assert })
