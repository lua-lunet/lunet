#!/usr/bin/env -S luajit
-- Thin post-build entry point; typed logic lives in tooling/lib.

local source = debug.getinfo(1, "S").source:sub(2)
local here = source:match("^(.*)/[^/]*$") or "."
dofile(here .. "/../tooling/bootstrap.lua")

local docs_artifacts = require("lib.docs_artifacts")
docs_artifacts.run(arg)
