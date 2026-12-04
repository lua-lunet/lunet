#!/usr/bin/env -S luajit
-- Thin mdBook preprocessor entry point; typed logic lives in tooling/lib.

local source = debug.getinfo(1, "S").source:sub(2)
local here = source:match("^(.*)/[^/]*$") or "."
dofile(here .. "/../tooling/bootstrap.lua")

local mathblock = require("lib.mdbook_mathblock")
mathblock.run(arg)
