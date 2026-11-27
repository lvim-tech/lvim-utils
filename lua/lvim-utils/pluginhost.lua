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

--- A program of the lvim tools: on PATH, else where their installers put it (`$XDG_BIN_HOME` or `~/.local/bin`, which a Neovim started from a
--- desktop launcher may not have on its PATH).
---@param name string
---@return string?
function M.which(name)
    local p = vim.fn.exepath(name)
    if p ~= "" then
        return p
    end
    for _, dir in ipairs({ vim.env.XDG_BIN_HOME or "", vim.fn.expand("~/.local/bin") }) do
        if dir ~= "" and vim.fn.executable(dir .. "/" .. name) == 1 then
            return dir .. "/" .. name
        end
    end
end

--- Make a client.
---@param opts { tool: string, plugins?: table }
---@return LvimUtilsPluginHost
function M.new(opts)
    local job ---@type integer?
    local next_id = 0
    local pending = {} ---@type table<integer, fun(result: any, err: string?)>
    local carry = ""

    ---@return string?
    local function engine()
        return M.which("lvim-plugin")
    end

    ---@param line string
    local function handle(line)
        if line == "" then
            return
        end
        local ok, msg = pcall(vim.json.decode, line)
        -- a message with neither a result nor an error (`{"id":N,"keepalive":S}`: a call waiting for a person) is no answer
        if ok and type(msg) == "table" and msg.id and pending[msg.id] and (msg.result ~= nil or msg.error ~= nil) then
            local cb = pending[msg.id]
            pending[msg.id] = nil
            cb(msg.result, msg.error)
        end
    end

    ---@return boolean
    local function ensure()
        if job then
            return true
        end
        local exe = engine()
        if not exe then
            return false
        end
        local argv = { exe, "host", "--tool", opts.tool }
        if type(opts.plugins) == "table" and next(opts.plugins) ~= nil then
            vim.list_extend(argv, { "--plugins", vim.json.encode(opts.plugins) })
        end
        job = vim.fn.jobstart(argv, {
            on_stdout = function(_, data)
                for i, chunk in ipairs(data) do
                    if i == 1 then
                        chunk = carry .. chunk
                        carry = ""
                    end
                    if i == #data then
                        carry = chunk
                    else
                        vim.schedule_wrap(handle)(chunk)
                    end
                end
            end,
            on_exit = function()
                job = nil
                for id, cb in pairs(pending) do
                    pending[id] = nil
                    pcall(cb, nil, "the plugin host stopped")
                end
            end,
        })
        if job <= 0 then
            job = nil
            return false
        end
        return true
    end

    local host = {}

    function host.available()
        return engine() ~= nil
    end

    function host.raw(method, fields, cb)
        if not ensure() then
            return vim.schedule(function()
                cb(nil, "no plugin host (`lvim-plugin` is not on PATH)")
            end)
        end
        next_id = next_id + 1
        pending[next_id] = cb
        vim.fn.chansend(job, vim.json.encode(vim.tbl_extend("force", { id = next_id, method = method }, fields)) .. "\n")
    end

    function host.call(plugin, call, params, cb)
        host.raw("call", { plugin = plugin, call = call, params = vim.tbl_extend("force", { call = call }, params or {}) }, function(result, err)
            -- the first instruction, and (third) all of them: a plugin may answer a message and then a `cd`
            cb(type(result) == "table" and result[1] or nil, err, type(result) == "table" and result or nil)
        end)
    end

    function host.stop()
        if job then
            pcall(vim.fn.chansend, job, vim.json.encode({ method = "quit" }) .. "\n")
            job = nil
        end
    end

    return host
end

return M
