--- A client of the shared plugin host (`lvim-plugin host`): the lvim tools (the Neovim picker, the commander) ask the plugins — git, remote,
--- devices, open, preview — through ONE process each, the way the terminal tools do. A client is made for a TOOL name (the plugins list the
--- tools they serve) and may carry that tool's own per-plugin settings, merged over the shared ones by the host.
---
--- ```lua
--- local host = require("lvim-utils.pluginhost").new({ tool = "lvim-fuzzy-picker", plugins = { ["lvim-fuzzy-plugin-preview"] = {…} } })
--- host.call("lvim-fuzzy-plugin-preview", "preview", { path = p }, function(ins, err) … end)
--- ```
---@module "lvim-utils.pluginhost"

local M = {}

---@class LvimUtilsPluginHost
---@field call fun(plugin: string, call: string, params: table?, cb: fun(ins: table?, err: string?, all: table[]?))
---@field raw fun(method: string, fields: table, cb: fun(result: any, err: string?))
---@field available fun(): boolean
---@field stop fun()

--- The programs found, remembered for a few seconds (every request would otherwise look for the program again).
local found = {} ---@type table<string, { path: string, at: integer, search: string }>

--- A program of the lvim tools: on PATH, else where their installers put it (`$XDG_BIN_HOME` or `~/.local/bin`, which a Neovim started from a
--- desktop launcher may not have on its PATH).
---@param name string
---@return string?
function M.which(name)
    local f = found[name]
    local now = vim.uv.now()
    -- what was found a moment ago stands while the places searched (`$PATH`, the bin dirs) are the same
    local search = (vim.env.PATH or "") .. "|" .. (vim.env.XDG_BIN_HOME or "")
    if f and f.search == search and now - f.at < 5000 then
        return f.path
    end
    local path
    local p = vim.fn.exepath(name)
    if p ~= "" then
        path = p
    else
        for _, dir in ipairs({ vim.env.XDG_BIN_HOME or "", vim.fn.expand("~/.local/bin") }) do
            if dir ~= "" and vim.fn.executable(dir .. "/" .. name) == 1 then
                path = dir .. "/" .. name
                break
            end
        end
    end
    -- only what was found is remembered: a program installed a moment ago is seen at once
    found[name] = path and { path = path, at = now, search = search } or nil
    return path
end

--- Make a client.
---@param opts { tool: string, plugins?: table }
---@return LvimUtilsPluginHost
function M.new(opts)
    local client = require("lvim-utils.jsonl").new({
        argv = function()
            local exe = M.which("lvim-plugin")
            if not exe then
                return nil
            end
            local argv = { exe, "host", "--tool", opts.tool }
            if type(opts.plugins) == "table" and next(opts.plugins) ~= nil then
                vim.list_extend(argv, { "--plugins", vim.json.encode(opts.plugins) })
            end
            return argv
        end,
        missing = "no plugin host (`lvim-plugin` is not on PATH)",
        stopped = "the plugin host stopped",
        -- what the host says on its standard error (a broken plugin manifest, a broken override file) is shown once
        on_stderr = function(line)
            vim.notify("lvim-plugin: " .. line, vim.log.levels.WARN)
        end,
    })

    local host = {}

    function host.available()
        return M.which("lvim-plugin") ~= nil
    end

    function host.raw(method, fields, cb)
        client.request(vim.tbl_extend("force", { method = method }, fields), cb)
    end

    function host.call(plugin, call, params, cb)
        host.raw("call", { plugin = plugin, call = call, params = vim.tbl_extend("force", { call = call }, params or {}) }, function(result, err)
            -- the first instruction, and (third) all of them: a plugin may answer a message and then a `cd`
            cb(type(result) == "table" and result[1] or nil, err, type(result) == "table" and result or nil)
        end)
    end

    function host.stop()
        client.stop()
    end

    return host
end

return M
