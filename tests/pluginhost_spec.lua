-- The client of the plugin host: a restart does not lose the process that replaced the old one.
--
-- A stand-in `lvim-plugin` (a shell script that answers every request with one instruction) is put first on the PATH.

local pluginhost = require("lvim-utils.pluginhost")

local dir = vim.fn.tempname()
vim.fn.mkdir(dir, "p")
local script = dir .. "/lvim-plugin"
local f = assert(io.open(script, "w"))
f:write([[#!/bin/sh
while IFS= read -r line; do
  case "$line" in *'"method":"quit"'*) exit 0 ;; esac
  id=$(printf '%s' "$line" | sed 's/.*"id":\([0-9]*\).*/\1/')
  printf '{"id":%s,"result":[{"op":"done"}]}\n' "$id"
done
]])
f:close()
vim.fn.system({ "chmod", "+x", script })
vim.env.PATH = dir .. ":" .. vim.env.PATH

describe("lvim-utils.pluginhost: stop() and a new request at once")

it("answers the new request and does not report the new process as stopped", function()
    local host = pluginhost.new({ tool = "test" })
    local first, second
    host.call("p", "x", {}, function(ins, err)
        first = { ins = ins, err = err }
    end)
    vim.wait(3000, function()
        return first ~= nil
    end)
    eq("done", first and first.ins and first.ins.op, "the first call is answered")
    -- stop, and ask again at once: the old process's exit arrives after the new one has started
    host.stop()
    host.call("p", "y", {}, function(ins, err)
        second = { ins = ins, err = err }
    end)
    vim.wait(3000, function()
        return second ~= nil
    end)
    eq(nil, second and second.err, "no `stopped` error for the new request")
    eq("done", second and second.ins and second.ins.op, "the new request is answered")
    -- and the new process is still the live one
    local third
    host.call("p", "z", {}, function(ins)
        third = ins
    end)
    vim.wait(3000, function()
        return third ~= nil
    end)
    eq("done", third and third.op, "the process after the restart still works")
    host.stop()
end)
