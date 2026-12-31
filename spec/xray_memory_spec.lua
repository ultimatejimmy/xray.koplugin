require("spec/spec_helper")

describe("memory of big files", function()
    local Memory = require("xray_memory")
    local UIManager = require("ui/uimanager")
    local before, tasks
    before_each(function()
        tasks, before = {}, UIManager.scheduleIn
        UIManager.scheduleIn = function(_, delay, work) table.insert(tasks, { delay, work }) end
    end)
    after_each(function() UIManager.scheduleIn = before Memory._sweeping = nil end)
    local function run_all()
        for _ = 1, 2000 do
            local task = table.remove(tasks, 1)
            if not task then return end
            task[2]()
        end
    end
    local function gone(shelf, name, stamp) collectgarbage() collectgarbage() return shelf:get(name, stamp) == nil end

    it("keeps a file for a while, then lets it go when nobody uses it", function()
        local shelf = Memory.shelf()
        shelf:put("volume 1", "a", { characters = {} })
        assert.is_false(gone(shelf, "volume 1", "a"))
        assert.is_nil(shelf:get("volume 1", "b")) -- the file changed
        run_all()
        assert.is_true(gone(shelf, "volume 1", "a"))
    end)

    it("still finds what is in use elsewhere, and it is the same table", function()
        local shelf, open_book = Memory.shelf(), { title = "One" }
        shelf:put("volume 1", "a", open_book)
        run_all()
        collectgarbage()
        assert.are.equal(open_book, shelf:get("volume 1", "a"))
        shelf:forget("volume 1")
        assert.is_nil(shelf:get("volume 1", "a"))
    end)

    it("counts the time from the last file read", function()
        local shelf = Memory.shelf()
        shelf:put("volume 1", "a", {})
        shelf:put("volume 2", "a", {})
        table.remove(tasks, 1)[2]()
        assert.is_false(gone(shelf, "volume 1", "a"))
        run_all()
        assert.is_true(gone(shelf, "volume 1", "a") and gone(shelf, "volume 2", "a"))
    end)

    it("cleans up in steps, once at a time, and ends", function()
        Memory.sweepSlowly()
        Memory.sweepSlowly()
        assert.are.equal(1, #tasks)
        run_all()
        assert.are.equal(0, #tasks)
        assert.is_nil(Memory._sweeping)
    end)

    it("cleans up after a big file only", function()
        local real, count = collectgarbage, 0
        collectgarbage = function(...) count = count + 1 return real(...) end
        Memory.swept(1000)
        Memory.swept(nil)
        assert.are.equal(0, count)
        Memory.swept(900000)
        collectgarbage = real
        assert.are.equal(1, count)
    end)
end)
