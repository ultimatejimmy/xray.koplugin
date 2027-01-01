require("spec/spec_helper")

describe("what a book keeps from earlier volumes", function()
    local Copies = require("xray_prior_copies")
    local CacheManager = require("xray_cachemanager")
    local lfs = require("lfs")
    local UIManager = require("ui/uimanager")
    local book, cache_file = "/tmp/prior_book.epub", "/tmp/prior_book.epub.sdr/xray_cache.lua"
    local manager, data, files, removed, original

    local function people(count)
        local list = {}
        for i = 1, count do
            local copy = i % 5 ~= 0
            list[i] = { name = "Person " .. i, aliases = { "P" .. i }, description = "A long enough description of person number " .. i,
                source = copy and "series_prior" or nil, source_book = copy and 1 or nil }
        end
        return list
    end
    local function names(list)
        local out = {}
        for i, entry in ipairs(list) do out[i] = entry.name end
        return table.concat(out, ",")
    end
    local function read(path)
        local f = io.open(path, "r")
        if not f then return nil end
        local text = f:read("*a")
        f:close()
        return text
    end

    before_each(function()
        os.execute("rm -rf /tmp/prior_book.epub.sdr")
        os.execute("mkdir -p /tmp/prior_book.epub.sdr")
        manager = CacheManager:new()
        data = { characters = people(100), terms = {}, series_prior_stamps = { ["1"] = "5:5" } }
        original = { dir = lfs.dir, attributes = lfs.attributes, remove = os.remove, scheduleIn = UIManager.scheduleIn }
        files, removed = {}, {}
        lfs.attributes = function(path, ...)
            local f = io.open(path, "r")
            if f then f:close() return { mode = "file", modification = 1, size = 1 } end
            return original.attributes(path, ...)
        end
        lfs.dir = function()
            local i = 0
            return function() i = i + 1 return files[i] end
        end
    end)
    after_each(function()
        lfs.dir, lfs.attributes, UIManager.scheduleIn = original.dir, original.attributes, original.scheduleIn
        os.execute("rm -rf /tmp/prior_book.epub.sdr")
    end)
    local function prior_file()
        local _, _, signature = Copies.split(data)
        return Copies.fileFor(cache_file, signature)
    end

    it("goes to a file of its own and comes back at the same places", function()
        local before = names(data.characters)
        assert.is_true(manager:saveCache(book, data))
        assert.are.equal(before, names(data.characters)) -- the open book is left as it is
        assert.is_nil(read(cache_file):find("Person 1\"", 1, true))
        assert.truthy(read(prior_file()):find("Person 1\"", 1, true))
        local loaded = CacheManager:new():readCache(book)
        assert.are.equal(before, names(loaded.characters))
        assert.are.equal("series_prior", loaded.characters[1].source)
        assert.is_nil(loaded.prior_copies)
    end)

    it("is not written again while it stays the same", function()
        manager:saveCache(book, data)
        local path = prior_file()
        local f = io.open(path, "a") f:write("-- untouched") f:close()
        data.characters[5].description = "The reader changed an entry of this very book"
        manager:saveCache(book, data)
        assert.truthy(read(path):find("untouched", 1, true))
        data.characters[1].lat = 48.5 -- a copy changed: another file, and the old one goes
        files = { ".", "..", "xray_cache.lua", path:match("[^/]+$"), "metadata.epub.lua" }
        manager:saveCache(book, data)
        assert.are_not.equal(path, prior_file())
        assert.is_nil(read(path))
        assert.are.equal(48.5, CacheManager:new():readCache(book).characters[1].lat)
    end)

    it("does the same when saving in the background", function()
        local tasks = {}
        UIManager.scheduleIn = function(_, _, fn) table.insert(tasks, fn) end
        local done
        manager:asyncSaveCache(book, data, function(ok) done = ok end)
        for _ = 1, 500 do local task = table.remove(tasks, 1) if not task then break end task() end
        assert.is_true(done)
        assert.is_nil(read(cache_file):find("Person 1\"", 1, true))
        assert.are.equal(names(data.characters), names(CacheManager:new():readCache(book).characters))
    end)

    it("is copied afresh when its file is lost", function()
        manager:saveCache(book, data)
        os.remove(prior_file())
        local loaded = CacheManager:new():readCache(book)
        assert.are.equal(20, #loaded.characters) -- nothing of this book is lost
        assert.is_nil(loaded.series_prior_stamps) -- what makes the plugin read the earlier volumes again
    end)

    it("stays in one file when there is little of it", function()
        data.characters = people(20)
        assert.is_nil(Copies.split(data))
        manager:saveCache(book, data)
        assert.truthy(read(cache_file):find("Person 1\"", 1, true))
    end)

    it("has a signature that sees every field, and no order", function()
        local function signature() return (select(3, Copies.split(data))) end
        local first = signature()
        local entry, again = data.characters[1], {}
        local keys = {}
        for key in pairs(entry) do table.insert(keys, 1, key) end
        for _, key in ipairs(keys) do again[key] = entry[key] end
        data.characters[1] = again
        assert.are.equal(first, signature())
        again.aliases = { "P1", "Another" }
        assert.are_not.equal(first, signature())
    end)
end)
