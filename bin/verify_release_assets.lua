#!/usr/bin/env -S luajit
-- Thin CLI entry point; typed logic lives in tooling/lib/release_assets.tl.

local source = debug.getinfo(1, "S").source:sub(2)
local here = source:match("^(.*)/[^/]*$") or "."
dofile(here .. "/../tooling/bootstrap.lua")

local release_assets = require("lib.release_assets")
release_assets.run(arg)
