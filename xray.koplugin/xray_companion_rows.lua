--[[
    xray_companion_rows.lua
    Sends the rows of the library to the website, beside the package: docs/sync-rows.md.

    The server says what it holds; only what comes after is sent. The first time that is everything, in
    parts, which the server writes together once it has them all. A failure here changes nothing else.
]]

local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
local Library = require(plugin_path .. "xray_library")
local Schema = require(plugin_path .. "xray_store_schema")
local json = require("json")

local M = {}

M.ROWS_FORMAT = 1
M.ROWS_IN_A_PART = 1000

local CURRENT = { "series", "book", "story", "chapter", "reading", "kin_word" }
-- Made from the text of the name, and may be made again: see current_keys in xray_library.lua
local NOT_SENT = { name = { key = true } }

local function quoted(name) return '"' .. name .. '"' end
-- Text, numbers and nothing else: a part is written in a few hundredths of a second, where the general
-- library of KOReader would hold the screen.
local ESCAPED = { ['"'] = '\\"', ["\\"] = "\\\\", ["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t" }
local function escaped(c) return ESCAPED[c] or string.format("\\u%04x", c:byte()) end
local function encoded(value)
    if value == nil then return "null" end
    if type(value) == "boolean" then return tostring(value) end
    if type(value) == "number" then return value == math.floor(value) and string.format("%d", value) or string.format("%.17g", value) end
    return '"' .. tostring(value):gsub('[%z\1-\31"\\]', escaped) .. '"'
end
local function list(items)
    local out = {}
    for i, item in ipairs(items) do out[i] = encoded(item) end
    return "[" .. table.concat(out, ",") .. "]"
end
-- The values of `texts` are JSON already
local function object(texts)
    local keys, out = {}, {}
    for key in pairs(texts) do keys[#keys + 1] = key end
    table.sort(keys)
    for i, key in ipairs(keys) do out[i] = encoded(key) .. ":" .. texts[key] end
    return "{" .. table.concat(out, ",") .. "}"
end
local function numbers(map)
    local out = {}
    for key, value in pairs(map) do out[key] = encoded(value) end
    return object(out)
end

local function decoded(text)
    local ok, value = pcall(json.decode, text or "")
    return ok and type(value) == "table" and value or nil
end

local function columns_of(tbl)
    local out = {}
    for _, name in ipairs(tbl.names) do
        if not (NOT_SENT[tbl.name] and NOT_SENT[tbl.name][name]) then out[#out + 1] = name end
    end
    return out
end

local function packed(columns, rows)
    local out = {}
    for i, row in ipairs(rows) do
        local values = {}
        for c, column in ipairs(columns) do values[c] = encoded(row[column]) end
        out[i] = "[" .. table.concat(values, ",") .. "]"
    end
    return '{"columns":' .. list(columns) .. ',"rows":[' .. table.concat(out, ",") .. "]}"
end

-- made_at of a row, whatever its table. Nil when there is no such row.
local function made_at(store, id)
    for _, tbl in ipairs(Schema.tables) do
        if tbl.rows == "added" then
            local row = store:query({ "made_at" }, "SELECT made_at FROM " .. quoted(tbl.name) .. " WHERE id=?", id)[1]
            if row then return row.made_at end
        end
    end
end

-- What has to go, given what the server holds: { from, after, upto, restart, rows = how many of each device, count }
-- own: the name of the website as a device. Its rows never go back there.
function M.rowsPlan(store, held, own)
    local plan = { from = store.device, after = {}, upto = {}, restart = {}, rows = {}, count = 0 }
    local there = {}
    for _, one in ipairs(held or {}) do there[tostring(one.device)] = one end
    for _, tbl in ipairs(Schema.tables) do
        if tbl.rows == "added" then
            for _, row in ipairs(store:query({ "device", "last" }, "SELECT made_on, MAX(number) FROM " .. quoted(tbl.name) .. " GROUP BY made_on")) do
                if row.device ~= own then plan.upto[row.device] = math.max(plan.upto[row.device] or 0, row.last) end
            end
        end
    end
    for device in pairs(plan.upto) do
        local one = there[device]
        plan.after[device] = one and tonumber(one.number) or 0
        -- Another row under that number, or none: an old copy was put back here
        if plan.after[device] > 0 and made_at(store, device .. ":" .. string.format("%d", plan.after[device])) ~= tonumber(one.made_at) then
            plan.restart[#plan.restart + 1] = device
            plan.after[device] = 0
        end
        plan.rows[device] = 0
        for _, tbl in ipairs(Schema.tables) do
            if tbl.rows == "added" then
                plan.rows[device] = plan.rows[device] + store:query({ "n" }, "SELECT COUNT(*) FROM " .. quoted(tbl.name)
                    .. " WHERE made_on=? AND number>? AND number<=?", device, plan.after[device], plan.upto[device])[1].n
            end
        end
        plan.count = plan.count + plan.rows[device]
    end
    -- Rows of a device this library has never heard of: it was made again, under a new name
    for device in pairs(there) do if not plan.upto[device] and device ~= own then plan.restart[#plan.restart + 1] = device end end
    table.sort(plan.restart)
    return plan
end

-- The tables of the present state, as JSON. Of housekeeping, only the numbers of the people and who is named in
-- each chapter: the rest holds
-- paths of files and what was put aside.
function M.rowsCurrent(store)
    local out = {}
    for _, name in ipairs(CURRENT) do
        local columns = columns_of(Schema.by_name[name])
        out[name] = packed(columns, store:find(name))
    end
    out.housekeeping = packed(columns_of(Schema.by_name.housekeeping), (function()
        local rows = store:find("housekeeping", { key = "person" })
        for _, row in ipairs(store:find("housekeeping", { key = "named" })) do rows[#rows + 1] = row end
        return rows
    end)())
    return object(out)
end

-- The next rows from `cursor`, as JSON, and where to go on from. The cursor is nil when all are given.
-- Read again from the file at each part: rows never change, so nothing is held in memory meanwhile.
function M.rowsPart(store, plan, cursor, most)
    cursor = cursor or { tbl = 1, device = 1, number = nil }
    most = most or M.ROWS_IN_A_PART
    local devices = {}
    for device in pairs(plan.upto) do devices[#devices + 1] = device end
    table.sort(devices)
    local out, count = {}, 0
    for t = cursor.tbl, #Schema.tables do
        local tbl = Schema.tables[t]
        if tbl.rows == "added" then
            local columns = columns_of(tbl)
            local names = {}
            for i, name in ipairs(columns) do names[i] = quoted(name) end
            local found = {}
            for d = (t == cursor.tbl and cursor.device or 1), #devices do
                local device = devices[d]
                local from = t == cursor.tbl and d == cursor.device and cursor.number or plan.after[device]
                local rows = store:query(columns, "SELECT " .. table.concat(names, ",") .. " FROM " .. quoted(tbl.name)
                    .. " WHERE made_on=? AND number>? AND number<=? ORDER BY number LIMIT ?", device, from, plan.upto[device], most - count)
                for _, row in ipairs(rows) do found[#found + 1] = row end
                count = count + #rows
                if count >= most then
                    if #found > 0 then out[tbl.name] = packed(columns, found) end
                    return object(out), { tbl = t, device = d, number = rows[#rows].number }, count
                end
            end
            if #found > 0 then out[tbl.name] = packed(columns, found) end
        end
    end
    return object(out), nil, count
end

-- What the tablet holds: { { device, number, made_at }, ... }, the form the server uses too
function M.rowsHeld(store)
    local out, list = {}, {}
    for _, tbl in ipairs(Schema.tables) do
        if tbl.rows == "added" then
            for _, row in ipairs(store:query({ "device", "last" }, "SELECT made_on, MAX(number) FROM " .. quoted(tbl.name) .. " GROUP BY made_on")) do
                out[row.device] = math.max(out[row.device] or 0, row.last)
            end
        end
    end
    for device, number in pairs(out) do
        list[#list + 1] = { device = device, number = number, made_at = made_at(store, device .. ":" .. string.format("%d", number)) }
    end
    table.sort(list, function(a, b) return a.device < b.device end)
    return list
end

-- { fact = { columns, rows } } as { fact = { row, ... } }, and how many of each device
function M.rowsOf(tables)
    local out, count = {}, {}
    for name, tbl in pairs(type(tables) == "table" and tables or {}) do
        out[name] = {}
        for i, values in ipairs(tbl.rows or {}) do
            local row = {}
            for c, column in ipairs(tbl.columns or {}) do
                local value = values[c]
                if type(value) == "string" or type(value) == "number" then row[column] = value end -- null is a value of the JSON library
            end
            out[name][i] = row
            count[row.made_on or "?"] = (count[row.made_on or "?"] or 0) + 1
        end
    end
    return out, count
end

-- Rows made on the website, before those of the tablet go there. on_done(ok, how many or the reason, the name
-- of the website when it has taken another one: its file was an old copy, and what it lost is held here)
function M:takeCompanionRows(url, token, own, on_done)
    local held, from
    Library.with(function(store) held, from = M.rowsHeld(store), store.device end)
    if not held then return on_done(false, "library") end
    local list = {}
    for i, one in ipairs(held) do list[i] = object({ device = encoded(one.device), number = encoded(one.number), made_at = encoded(one.made_at) }) end
    local body = object({ format = encoded(M.ROWS_FORMAT), schema = encoded(Schema.VERSION), from = encoded(from), held = "[" .. table.concat(list, ",") .. "]" })
    self:httpRequestAsync("POST", url .. "/news", body, token, function(code, response)
        if self.destroyed then return on_done(false, "destroyed") end
        local said = code == 200 and decoded(response)
        if not said then return on_done(false, code or "no answer") end
        if tonumber(said.format) ~= M.ROWS_FORMAT or tonumber(said.schema) ~= Schema.VERSION then return on_done(false, "another version") end
        if type(said.own) == "string" and said.own ~= own then return on_done(true, 0, said.own) end
        local rows, got = M.rowsOf(said.rows)
        local total = 0
        for device, count in pairs(type(said.count) == "table" and said.count or {}) do
            if got[device] ~= tonumber(count) and not (tonumber(count) == 0 and not got[device]) then return on_done(false, "incomplete") end
            total = total + count
        end
        for device in pairs(got) do if not (said.count or {})[device] then return on_done(false, "incomplete") end end
        if total == 0 then return on_done(true, 0) end
        -- What is on the screen and not written yet goes first
        if self.cache_manager and self.cache_manager.flushAsyncSaves then self.cache_manager:flushAsyncSaves() end
        local count = Library.take(rows)
        if not count then return on_done(false, "not written") end
        return on_done(true, count)
    end)
end

-- The screens after rows came from outside
function M:showTakenRows()
    local path = self.ui and self.ui.document and self.ui.document.file
    if not path or not self.book_data or not self.readEntriesAgain or not self:readEntriesAgain(path) then return end
    self._series_graph = nil
    local slug = self.book_data.series_slug
    if slug and slug ~= "" and self.getSeriesGraphStore then
        pcall(function() self._series_graph = self:getSeriesGraphStore():load(slug) end)
    end
    if self.afterEntriesChanged then pcall(self.afterEntriesChanged, self, "characters") end
    if self.refreshSeriesGraphUI then pcall(self.refreshSeriesGraphUI, self) end
end

-- One transfer at a time. on_done(ok, reason or number of rows)
function M:sendCompanionRows(on_done, again)
    local function finish(ok, what)
        self._companion_rows_busy = false
        if ok then self._companion_rows_told = true end
        if not ok then self:log("XRayPlugin: rows for the website not sent: " .. tostring(what)) end
        if on_done then on_done(ok, what) end
    end
    if self._companion_rows_busy then if on_done then on_done(false, "busy") end return end
    -- A server without this address: not asked again before the next start
    if self._companion_rows_unknown then if on_done then on_done(false, "unknown") end return end
    if not Library.available() or not self:companionConfigured() then if on_done then on_done(false, "not_configured") end return end
    self._companion_rows_busy = true
    local cfg = self:companionSettings()
    local url = cfg.url:gsub("/+$", "") .. "/api/live/rows"

    self:httpRequestAsync("GET", url, nil, cfg.token, function(code, response)
        if self.destroyed then return finish(false, "destroyed") end
        if code == 404 then
            self._companion_rows_unknown = true
            return finish(false, "unknown")
        end
        local there = code == 200 and decoded(response)
        if not there then return finish(false, code or "no answer") end
        if tonumber(there.format) ~= M.ROWS_FORMAT or tonumber(there.schema) ~= Schema.VERSION then
            return finish(false, "another version")
        end
        local own = type(there.own) == "string" and there.own or nil
        self:noteRowsOnly(there.package == false)
        local function give()
            local plan, current, has
            Library.with(function(store)
                plan, current, has = M.rowsPlan(store, there.held, own), M.rowsCurrent(store), {}
                for _, one in ipairs(own and M.rowsHeld(store) or {}) do if one.device == own then has[own] = one.number end end
            end)
            if not plan then return finish(false, "library") end

            local transfer, part, cursor = os.time() .. "-" .. math.random(1000, 9999), 0, nil
            local function next_part()
                local rows, following
                Library.with(function(store) rows, following = M.rowsPart(store, plan, cursor) end)
                if not rows then return finish(false, "library") end
                part, cursor = part + 1, following
                local fields = {
                    format = encoded(M.ROWS_FORMAT), schema = encoded(Schema.VERSION), transfer = encoded(transfer), part = encoded(part),
                    last = encoded(following == nil), restart = list(plan.restart), after = numbers(plan.after), upto = numbers(plan.upto),
                    from = encoded(plan.from), count = numbers(plan.rows),
                    current = part == 1 and current or nil, rows = rows,
                    has = part == 1 and own and numbers(has) or nil,
                }
                current = nil
                self:httpRequestAsync("POST", url, object(fields), cfg.token, function(status, answer)
                    if self.destroyed then return finish(false, "destroyed") end
                    local said = status == 200 and decoded(answer)
                    if not said or said.ok ~= true then return finish(false, status or "no answer") end
                    if following == nil then
                        self:log(("XRayPlugin: rows for the website: %d sent in %d parts"):format(plan.count, part))
                        return finish(true, plan.count)
                    end
                    -- The next one is read later: a page may be turned between two parts
                    require("ui/uimanager"):scheduleIn(0.1, next_part)
                end)
            end
            next_part()
        end
        -- First take, then give. A website without a name of its own makes no rows yet.
        if not own then return give() end
        self:takeCompanionRows(url, cfg.token, own, function(ok, what, renamed)
            if not ok then return finish(false, "news: " .. tostring(what)) end
            if renamed then
                if again then return finish(false, "the website changes its name each time") end
                self._companion_rows_busy = false
                return self:sendCompanionRows(on_done, true)
            end
            if what > 0 then self:showTakenRows() end
            give()
        end)
    end)
end

-- The website answered a page turn. A book opened without any change sends no package, so what an earlier
-- session could not send would wait for the next chapter: looked at once, and later again if it failed.
-- At once when the website says that rows of its own wait.
M.ROWS_RETRY = 600
function M:companionRowsOnContact(response)
    local waiting = type(response) == "string" and response:find('"rows_waiting"%s*:%s*true') ~= nil
    if waiting and self._companion_rows_told then
        self._companion_rows_told, self._companion_rows_tried = nil, nil
    end
    if self._companion_rows_told or os.time() - (self._companion_rows_tried or 0) < M.ROWS_RETRY then return end
    self._companion_rows_tried = os.time()
    self:sendCompanionRows()
end

-- The website says "package": false when it no longer needs the family tree and the sheets as files. Kept from one
-- session to the next, and taken back as soon as it says otherwise: an older website put back gets its package.
function M:companionTakesRowsOnly()
    if self._companion_rows_only == nil then
        local state = self.loadLiveSyncState and self:loadLiveSyncState() or {}
        self._companion_rows_only = state.rows_only == true
    end
    return self._companion_rows_only
end

function M:noteRowsOnly(only)
    if self:companionTakesRowsOnly() == only then return end
    self._companion_rows_only = only
    if not self.loadLiveSyncState or not self.saveLiveSyncState then return end
    local state = self:loadLiveSyncState()
    state.rows_only = only or nil
    self:saveLiveSyncState(state)
    self:log("XRayPlugin: the website " .. (only and "lives on the rows alone: no package any more" or "needs the package"))
end

-- In place of the package: who is named in the chapters reached, then the rows. finish(ok, reason)
function M:sendRowsForPackage(finish)
    local tries = 0
    self:runInSteps(function(pause)
        local ctx = self.getSeriesGraphContext and self:getSeriesGraphContext() or {}
        local data_sig = self:companionDataSignature()
        pause()
        local met = self:companionPeopleMet(ctx)
        pause()
        local path = self.ui and self.ui.document and self.ui.document.file
        local named
        if path and self.peopleNamedByChapter then
            local ok, err = pcall(function()
                local store = self:getSeriesGraphStore()
                local graph = ctx.slug and store:load(ctx.slug)
                pause()
                local people = graph and store:snapshotAt(graph, ctx).people
                pause()
                local by_chapter = people and self:peopleNamedByChapter(people, ctx)
                if not by_chapter then return end
                pause()
                local places, kept = self:placesNamedByChapter(Library.placesAt(path, ctx.chapter_index, ctx.chapter_pct), ctx) or {}, {}
                for chapter, list in pairs(by_chapter) do kept[chapter] = { people = list, places = places[chapter] } end
                for chapter, list in pairs(places) do kept[chapter] = kept[chapter] or { places = list } end
                Library.keepNamed(path, kept)
                named = true
            end)
            if not ok then self:log("XRayPlugin: people named in the chapters: " .. tostring(err)) end
        end
        pause()
        self:noteSyncStep("send", { chapter = ctx.chapter_index, book = ctx.book_index })
        local function send()
            if self.destroyed then return finish(false, "destroyed") end
            self:sendCompanionRows(function(ok, reason)
                if not ok and reason == "busy" and tries < 20 then
                    tries = tries + 1
                    require("ui/uimanager"):scheduleIn(1, send)
                    return
                end
                if not ok then
                    if reason == "unknown" then self:noteRowsOnly(false) end -- a website without rows is back
                    self._companion_snapshot_retry_at = os.time() + 45
                    return finish(false, tostring(reason))
                end
                self._companion_snapshot_retry_at = nil
                self._companion_last_sync, self._companion_last_chapter = os.time(), ctx.chapter_index
                self._companion_has_snapshot, self._companion_snapshot_pending_flag = true, false
                ctx.met, ctx.named = met, named and self.NAMED_LISTS or nil
                self._companion_last = { book_index = ctx.book_index, chapter_index = ctx.chapter_index, page = ctx.page, data_sig = data_sig }
                self._companion_snapshot_at = { book_index = ctx.book_index, chapter_index = ctx.chapter_index, met = met, named = ctx.named }
                self:rememberCompanionPublish(ctx, data_sig)
                finish(true, "rows")
                -- The reader may have gone on meanwhile
                self:syncCompanionPosition()
            end)
        end
        send()
    end, function(reason) finish(false, tostring(reason)) end)
end

return M
