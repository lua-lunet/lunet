#!/usr/bin/env -S luajit
-- Thin documentation validator entry point; typed logic lives in tooling/lib.

local source = debug.getinfo(1, "S").source:sub(2)
local here = source:match("^(.*)/[^/]*$") or "."
dofile(here .. "/../tooling/bootstrap.lua")

local check_docs_links = require("lib.check_docs_links")
check_docs_links.run(arg)
