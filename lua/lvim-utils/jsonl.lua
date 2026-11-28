--- A client of a program that talks JSON lines on its standard input and output: one process, started when the first request is made, a
--- request per line with an `id`, the answer found by that `id`, and the lines that are no answer (an event) given to `on_event`.
--- The plugin host client (`lvim-utils.pluginhost`) and the commander's helper client (`lvim-commander.host`) are thin wrappers of it.
---
--- ```lua
--- local c = require("lvim-utils.jsonl").new({
---     argv = function() return { "lvim-plugin", "host" } end,   -- nil / false: the program is not there
---     missing = "no plugin host",                                 -- what the callback gets then
---     stopped = "the plugin host stopped",                        -- what a waiting callback gets when the process ends
---     on_event = function(msg) end,                               -- a line without an answer's `id`
---     on_stderr = function(line) end,                             -- a new line on the standard error (told once for the same line)
--- })
--- c.request({ method = "list" }, function(result, err) end)
--- ```
---@module "lvim-utils.jsonl"

local M = {}

---@class LvimUtilsJsonl
---@field request fun(fields: table, cb: fun(result: any, err: string?)?)
---@field stop fun()
---@field running fun(): boolean

---@param opts { argv: fun(): string[]|false|nil, missing: string?, stopped: string?, on_event: fun(msg: table)?, on_stderr: fun(line: string)? }
---@return LvimUtilsJsonl
function M.new(opts)
    local job ---@type integer?
    local next_id = 0
    --- the calls waiting for an answer: the table of the process that is running (a process that ends fails ONLY its own)
    local pending = {} ---@type table<integer, fun(result: any, err: string?)>
    local last_err

    ---@param line string
    ---@param mine table<integer, fun(result: any, err: string?)>  the calls of the process this line came from
    local function handle(line, mine)
        if line == "" then
            return
        end
        local ok, msg = pcall(vim.json.decode, line)
        if not ok or type(msg) ~= "table" then
            return
        end
        -- an answer has a result or an error; `{"id":N,"keepalive":S}` (a call waiting for a person) is none
        if msg.id and mine[msg.id] and (msg.result ~= nil or msg.error ~= nil) then
            local cb = mine[msg.id]
            mine[msg.id] = nil
            cb(msg.result, msg.error)
        elseif opts.on_event then
            pcall(opts.on_event, msg)
        end
    end

    ---@return boolean
    local function ensure()
        if job then
            return true
        end
        local argv = opts.argv()
        if not argv then
            return false
        end
        -- this start has its own table of waiting calls: when it ends it fails ONLY its own calls and forgets ONLY itself (a `stop()` followed
        -- at once by a new request must not lose the new process when the old one's exit arrives)
        local mine = {}
        pending = mine
        -- (the unfinished last line of THIS process: an older one that is still writing has its own)
        local carry = ""
        local this
        this = vim.fn.jobstart(argv, {
            on_stdout = function(_, data)
                for i, chunk in ipairs(data) do
                    if i == 1 then
                        chunk = carry .. chunk
                        carry = ""
                    end
                    if i == #data then
                        carry = chunk -- the last piece has no newline yet
                    else
                        vim.schedule_wrap(handle)(chunk, mine)
                    end
                end
            end,
            on_stderr = opts.on_stderr and function(_, data)
                for _, l in ipairs(data) do
                    if l ~= "" and l ~= last_err then
                        last_err = l
                        vim.schedule(function()
                            opts.on_stderr(l)
                        end)
                    end
                end
            end or nil,
            on_exit = function()
                if job == this then
                    job = nil
                end
                for id, cb in pairs(mine) do
                    mine[id] = nil
                    pcall(cb, nil, opts.stopped or "the helper stopped")
                end
            end,
        })
        if this <= 0 then
            return false
        end
        job = this
        return true
    end

    local self = {}

    --- Send a request; `fields` is the JSON object (the `id` is added). `cb` runs on the main loop.
    function self.request(fields, cb)
        if not ensure() then
            if cb then
                vim.schedule(function()
                    cb(nil, opts.missing or "no helper")
                end)
            end
            return
        end
        next_id = next_id + 1
        pending[next_id] = cb or function() end
        local sent = pcall(vim.fn.chansend, job, vim.json.encode(vim.tbl_extend("force", { id = next_id }, fields)) .. "\n")
        if not sent then
            -- the channel is dead (the process just ended): the call is answered with that, not lost
            local cb2 = pending[next_id]
            pending[next_id] = nil
            if cb2 then
                vim.schedule(function()
                    cb2(nil, opts.stopped or "the helper stopped")
                end)
            end
        end
    end

    --- Stop the process (the next request starts it again).
    function self.stop()
        if job then
            pcall(vim.fn.chansend, job, vim.json.encode({ method = "quit" }) .. "\n")
            job = nil
        end
    end

    function self.running()
        return job ~= nil
    end

    return self
end

return M
