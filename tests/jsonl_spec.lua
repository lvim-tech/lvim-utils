-- The JSON-lines client: a request is answered by its id, an event goes to `on_event`, and a process that ends fails only its own calls.
--
-- The program is a shell loop that answers every request with its own text.

local jsonl = require("lvim-utils.jsonl")

local script = [[
while IFS= read -r line; do
  case "$line" in *'"method":"quit"'*) exit 0 ;; esac
  id=$(printf '%s' "$line" | sed 's/.*"id":\([0-9]*\).*/\1/')
  case "$line" in
    *'"method":"die"'*) exit 0 ;;
    *'"method":"event"'*) printf '{"event":"tick","n":1}\n{"id":%s,"result":"after-event"}\n' "$id" ;;
    *'"method":"fail"'*) printf '{"id":%s,"error":"it broke"}\n' "$id" ;;
    *'"method":"wait"'*) printf '{"id":%s,"keepalive":5}\n' "$id" ;;
    *) printf '{"id":%s,"result":"echo"}\n' "$id" ;;
  esac
done
]]

local function make(extra)
    return jsonl.new(vim.tbl_extend("force", {
        argv = function()
            return { "sh", "-c", script }
        end,
        missing = "no helper here",
        stopped = "stopped here",
    }, extra or {}))
end

local function wait_for(cond)
    vim.wait(3000, cond)
end

describe("lvim-utils.jsonl")

it("answers a request by its id, an error as an error, and sends the other lines to on_event", function()
    local events = {}
    local c = make({
        on_event = function(m)
            events[#events + 1] = m
        end,
    })
    local a, b, e
    c.request({ method = "x" }, function(r)
        a = r
    end)
    wait_for(function()
        return a ~= nil
    end)
    eq("echo", a)
    c.request({ method = "fail" }, function(_, err)
        b = err
    end)
    wait_for(function()
        return b ~= nil
    end)
    eq("it broke", b)
    c.request({ method = "event" }, function(r)
        e = r
    end)
    wait_for(function()
        return e ~= nil
    end)
    eq("after-event", e)
    eq("tick", events[1] and events[1].event, "the line with no id of a waiting call went to on_event")
    truthy(c.running(), "one process for all of them")
    c.stop()
    truthy(not c.running(), "stopped")
end)

it("tells the callback when the program is missing", function()
    local c = jsonl.new({
        argv = function()
            return nil
        end,
        missing = "nothing to run",
    })
    local err
    c.request({ method = "x" }, function(_, e)
        err = e
    end)
    wait_for(function()
        return err ~= nil
    end)
    eq("nothing to run", err)
end)

it("fails the calls of a process that ended, and only those", function()
    local c = make()
    local first, second
    c.request({ method = "die" }, function(_, err)
        first = err
    end)
    wait_for(function()
        return first ~= nil
    end)
    eq("stopped here", first)
    -- the next request starts the program again
    c.request({ method = "x" }, function(r)
        second = r
    end)
    wait_for(function()
        return second ~= nil
    end)
    eq("echo", second)
    c.stop()
end)

it("does not take a keepalive for the answer", function()
    local c = make()
    local got
    c.request({ method = "wait" }, function(r)
        got = r
    end)
    vim.wait(300)
    eq(nil, got, "a keepalive is no answer")
    c.stop()
end)

it("a half line of the process that was stopped does not spoil the answers of the new one", function()
    -- the first start prints half a line after `quit` and only then leaves; the restart must still be answered
    local first = true
    local c = jsonl.new({
        argv = function()
            if first then
                first = false
                return { "sh", "-c", [[read l; sleep 0.2; printf '{"id":1,"res']] }
            end
            return { "sh", "-c", script }
        end,
        stopped = "stopped here",
    })
    c.request({ method = "x" }, function() end)
    c.stop()
    local got
    c.request({ method = "x" }, function(r)
        got = r
    end)
    wait_for(function()
        return got ~= nil
    end)
    eq("echo", got)
    c.stop()
end)
