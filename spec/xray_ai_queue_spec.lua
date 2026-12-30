require("spec/spec_helper")

describe("Waiting line of AI requests", function()
    local AIHelper, done, started, original, dir, files

    local function answer(file, value)
        local f = io.open(file, "w")
        f:write('ERROR\ngemini\nanswer ' .. value) -- comes back as it is, unlike a stale one
        f:close()
    end
    local function file(name)
        local path = dir .. "xray_queue_" .. name .. ".json"
        files[path] = true
        return path
    end

    before_each(function()
        AIHelper = require("xray_aihelper")
        dir, files, done, started = (os.getenv("TEMP") or "/tmp"):gsub("\\", "/") .. "/", {}, {}, 0
        original = { ffi = package.loaded["ffi/util"], off = _G.XRAY_DISABLE_AI_PARSE_SUBPROCESS, time = os.time }
        _G.XRAY_DISABLE_AI_PARSE_SUBPROCESS = true
        package.loaded["ffi/util"] = {
            runInSubProcess = function() started = started + 1; return 100 + started end,
            isSubProcessDone = function(pid) return done[pid] == true end,
        }
        AIHelper._async_child_pid, AIHelper._async_result_file, AIHelper._async_parse = nil, nil, nil
        AIHelper._async_line, AIHelper._async_tickets, AIHelper._async_unread = nil, nil, nil
    end)
    after_each(function()
        package.loaded["ffi/util"], _G.XRAY_DISABLE_AI_PARSE_SUBPROCESS, os.time = original.ffi, original.off, original.time
        AIHelper._async_child_pid, AIHelper._async_result_file = nil, nil
        AIHelper._async_line, AIHelper._async_tickets, AIHelper._async_unread = nil, nil, nil
        for path in pairs(files) do os.remove(path) end
    end)

    it("does not throw away an answer because the next request started first", function()
        local a, b = file("a"), file("b")
        local first = AIHelper:makeRequestAsync({ {} }, a)
        answer(a, 1)
        done[first] = true
        local second = AIHelper:makeRequestAsync({ {} }, b)
        assert.are.equal(102, second)
        assert.are.equal("answer 1", (select(3, AIHelper:checkAsyncResult(a, first))))
        assert.are.equal(102, AIHelper._async_child_pid)
        answer(b, 2)
        done[second] = true
        assert.are.equal("answer 2", (select(3, AIHelper:checkAsyncResult(b, second))))
        local data, code = AIHelper:checkAsyncResult(a, first)
        assert.is_false(data)
        assert.are.equal("error_stale", code)
    end)

    it("lets requests that ask for it wait their turn, in order", function()
        local a, b, c = file("a"), file("b"), file("c")
        local first = AIHelper:makeRequestAsync({ {} }, a)
        local _, busy = AIHelper:makeRequestAsync({ {} }, b)
        assert.are.equal("error_busy", busy)
        local second = AIHelper:makeRequestAsync({ {} }, b, { wait = true })
        local third = AIHelper:makeRequestAsync({ {} }, c, { wait = true })
        assert.is_true(AIHelper:isRequestWaiting(second))
        assert.is_nil(AIHelper:checkAsyncResult(b, second))
        assert.are.equal(1, started)
        answer(a, 1)
        done[first] = true
        assert.is_nil(AIHelper:checkAsyncResult(c, third)) -- not before the second one
        assert.are.equal(1, started)
        assert.is_nil(AIHelper:checkAsyncResult(b, second))
        assert.are.equal(2, started)
        assert.is_false(AIHelper:isRequestWaiting(second))
        assert.are.equal("answer 1", (select(3, AIHelper:checkAsyncResult(a, first))))
        answer(b, 2)
        done[102] = true
        assert.are.equal("answer 2", (select(3, AIHelper:checkAsyncResult(b, second))))
        assert.is_nil(AIHelper:checkAsyncResult(c, third))
        assert.are.equal(3, started)
    end)

    it("forgets a waiting request that was cancelled or abandoned", function()
        local a, b, c = file("a"), file("b"), file("c")
        AIHelper:makeRequestAsync({ {} }, a)
        local second = AIHelper:makeRequestAsync({ {} }, b, { wait = true })
        assert.is_true(AIHelper:cancelAsyncChild(second))
        assert.is_false((AIHelper:checkAsyncResult(b, second)))
        AIHelper:makeRequestAsync({ {} }, b, { wait = true })
        local now = os.time()
        os.time = function() return now + 60 end
        local third = AIHelper:makeRequestAsync({ {} }, c, { wait = true })
        done[101] = true
        AIHelper:checkAsyncResult(c, third)
        assert.are.equal(2, started) -- nobody asks about the one before it any more
    end)
end)
