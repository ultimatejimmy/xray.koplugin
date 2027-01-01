--[[
    xray_series_graph.lua
    Series-level character graph inspired by GEDCOM (INDI / FAM / ASSO).
    Runtime store is a Lua table under settings/xray/series/<slug>.graph.lua.
    .ged files are import/export snapshots of that graph.
]]

local logger = require("logger")
local DataStorage = require("datastorage")

local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
local ok_xl, XRayLogger = pcall(require, plugin_path .. "xray_logger")
if not ok_xl or type(XRayLogger) ~= "table" then
    XRayLogger = nil
end
local SeriesManager = require(plugin_path .. "xray_seriesmanager")
local RichFields = require(plugin_path .. "xray_rich_fields")
local PersonStatus = require(plugin_path .. "xray_person_status")
local ChapterEvents = require(plugin_path .. "xray_chapter_events")
local KinTerms = require(plugin_path .. "xray_kin_terms")
local RelationLabels = require(plugin_path .. "xray_relation_labels")
local RelationText = require(plugin_path .. "xray_relation_text")
local utils = require(plugin_path .. "xray_utils")
local ReferenceFacts = require(plugin_path .. "xray_reference_facts")
local Corrections = require(plugin_path .. "xray_correction_store")
local Backup = require(plugin_path .. "xray_graph_backup")
local Pins = require(plugin_path .. "xray_person_pins")

local SeriesGraph = {}

SeriesGraph.VERSION = 2
SeriesGraph.SITE_URL = "https://juansero29.github.io/gedcom_character_map_graphs/public/index.html?source=koreader"

local function trim(s)
    if type(s) ~= "string" then return "" end
    return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local ACCENT_FOLD = {
    ["à"] = "a", ["á"] = "a", ["â"] = "a", ["ã"] = "a", ["ä"] = "a", ["å"] = "a",
    ["À"] = "a", ["Á"] = "a", ["Â"] = "a", ["Ã"] = "a", ["Ä"] = "a", ["Å"] = "a",
    ["è"] = "e", ["é"] = "e", ["ê"] = "e", ["ë"] = "e",
    ["È"] = "e", ["É"] = "e", ["Ê"] = "e", ["Ë"] = "e",
    ["ì"] = "i", ["í"] = "i", ["î"] = "i", ["ï"] = "i",
    ["Ì"] = "i", ["Í"] = "i", ["Î"] = "i", ["Ï"] = "i",
    ["ò"] = "o", ["ó"] = "o", ["ô"] = "o", ["õ"] = "o", ["ö"] = "o",
    ["Ò"] = "o", ["Ó"] = "o", ["Ô"] = "o", ["Õ"] = "o", ["Ö"] = "o",
    ["ù"] = "u", ["ú"] = "u", ["û"] = "u", ["ü"] = "u",
    ["Ù"] = "u", ["Ú"] = "u", ["Û"] = "u", ["Ü"] = "u",
    ["ý"] = "y", ["ÿ"] = "y", ["Ý"] = "y",
    ["ç"] = "c", ["Ç"] = "c", ["ñ"] = "n", ["Ñ"] = "n",
    ["œ"] = "oe", ["Œ"] = "oe", ["æ"] = "ae", ["Æ"] = "ae",
}

-- Asked for the same few names thousands of times while a graph is rebuilt.
local norm_cache, norm_cached = {}, 0

local function norm(s)
    local raw = s
    if type(raw) == "string" and norm_cache[raw] then return norm_cache[raw] end
    s = trim(s)
    s = s:gsub("’", "'"):gsub("‘", "'"):gsub("`", "'"):gsub("´", "'"):gsub("ʼ", "'")
    for accent, plain in pairs(ACCENT_FOLD) do
        s = s:gsub(accent, plain)
    end
    s = s:lower()
    s = s:gsub("%s+", " ")
    if type(raw) == "string" then
        if norm_cached >= 5000 then norm_cache, norm_cached = {}, 0 end
        norm_cache[raw], norm_cached = s, norm_cached + 1
    end
    return s
end

SeriesGraph.foldName = norm

local function present(val)
    if type(val) ~= "string" then return false end
    local t = trim(val)
    return t ~= "" and t ~= "---" and t:lower() ~= "unknown" and t:lower() ~= "inconnu"
end

local function copy_list(src)
    local out = {}
    if type(src) ~= "table" then return out end
    for _, v in ipairs(src) do
        if type(v) == "string" and trim(v) ~= "" then
            table.insert(out, v)
        end
    end
    return out
end

local function add_unique(list, value)
    if not present(value) then return end
    local key = norm(value)
    for _, existing in ipairs(list) do
        if norm(existing) == key then return end
    end
    table.insert(list, value)
end

local function copy_gate(gate)
    if type(gate) ~= "table" then return nil end
    local out = {}
    for _, k in ipairs({ "book_index", "chapter_index", "page", "page_hint", "chapter_pct", "ch_start_page", "ch_end_page" }) do
        if gate[k] ~= nil then out[k] = gate[k] end
    end
    if next(out) == nil then return nil end
    return out
end

local function earlier_gate(a, b)
    if not a then return copy_gate(b) end
    if not b then return copy_gate(a) end
    local ab = tonumber(a.book_index) or 0
    local bb = tonumber(b.book_index) or 0
    if ab ~= bb then
        if ab < bb then return copy_gate(a) else return copy_gate(b) end
    end
    local ac = tonumber(a.chapter_index) or 0
    local bc = tonumber(b.chapter_index) or 0
    if ac ~= bc then
        if ac < bc then return copy_gate(a) else return copy_gate(b) end
    end
    local ap = tonumber(a.page_hint or a.page) or 0
    local bp = tonumber(b.page_hint or b.page) or 0
    if ap <= bp then return copy_gate(a) else return copy_gate(b) end
end

function SeriesGraph:new(o)
    o = o or {}
    setmetatable(o, self)
    self.__index = self
    return o
end

function SeriesGraph:getGraphPath(slug)
    if not slug or slug == "" then return nil end
    return DataStorage:getSettingsDir() .. "/xray/series/" .. slug .. ".graph.lua"
end

function SeriesGraph:getExportPath(slug)
    if not slug or slug == "" then return nil end
    return DataStorage:getSettingsDir() .. "/xray/series/" .. slug .. ".ged"
end

function SeriesGraph:ensureDirectory(path)
    if SeriesManager.ensureDirectory then
        return SeriesManager:ensureDirectory(path)
    end
    return true
end

function SeriesGraph:emptyGraph(slug, series_name)
    return {
        graph_version = self.VERSION,
        series_slug = slug or "",
        series_name = series_name or slug or "",
        next_indi = 1,
        next_fam = 1,
        people = {},
        families = {},
        associations = {},
        pair_labels = {},
        chapter_narratives = {},
        updated_at = os.time(),
    }
end

local function graphFileKey(path)
    local ok_lfs, lfs = pcall(require, "libs/libkoreader-lfs")
    if not ok_lfs or type(lfs) ~= "table" then
        ok_lfs, lfs = pcall(require, "lfs")
    end
    if ok_lfs and lfs and lfs.attributes then
        local attr = lfs.attributes(path)
        if not attr then return nil end
        return tostring(attr.modification or 0) .. ":" .. tostring(attr.size or 0)
    end
    local f = io.open(path, "r")
    if not f then return nil end
    f:close()
    return "0:0"
end

-- Runs on every load and save, so that no rebuild can bring a corrected mistake back.
function SeriesGraph:applyReferenceFacts(slug, graph)
    self:dropOtherNumberAliases(graph)
    Corrections.applyToGraph(Corrections.load(slug), graph, self)
    local index = ReferenceFacts.forSeries(slug)
    if not index then return end
    ReferenceFacts.apply(index, graph.people)
    ReferenceFacts.confirmNames(index, graph, self.nameKey)
    local ok, err = pcall(ReferenceFacts.applyFamily, index, graph, self)
    if not ok then logger.warn("SeriesGraph: verified family links not applied:", err) end
end

-- Older versions read the role, age and traits of the GEDCOM note back into the description,
-- once more at each import of a family tree. A text written by the reader is left alone.
function SeriesGraph:cleanDescriptions(graph)
    for _, person in pairs(graph.people) do
        if type(person) == "table" and not (type(person.pins) == "table" and person.pins.description ~= nil) then
            person.description = RichFields.descriptionOfNote(person.description)
            if person.description == "" then person.description = nil end
        end
    end
end

-- An imported family tree gives "chapter 1" to whoever has no date. What the volume itself says
-- of them, when it says something, is where the reader meets them.
function SeriesGraph:dateImportedPeople(graph)
    for _, person in pairs(graph.people) do
        local gate = type(person) == "table" and person.visible_from
        if type(gate) == "table" and not gate.page_hint and not gate.page and (tonumber(gate.chapter_index) or 0) == 1 then
            local first
            for _, state in ipairs(type(person.states) == "table" and person.states or {}) do
                if tonumber(state.book_index) == tonumber(gate.book_index) and tonumber(state.chapter_index) then
                    first = earlier_gate(first, state)
                end
            end
            if first and first.chapter_index > 1 then person.visible_from = first end
        end
    end
end

-- The library, when the links of this series are kept there. The file is then only a picture of
-- them, quicker to read: it is made again when it is missing, damaged or older.
local function library()
    local Library = require(plugin_path .. "xray_library")
    return Library.available() and Library or nil
end

function SeriesGraph:make(slug)
    local Library = library()
    local graph = Library and Library.makeTree(slug, self)
    if not graph then return nil end
    self:cleanDescriptions(graph)
    self:dateImportedPeople(graph)
    self:applyReferenceFacts(slug, graph)
    Library.keepVerified(slug, graph)
    self:ensurePairLabels(graph, { language = graph.pair_language })
    if XRayLogger then XRayLogger:log("SeriesGraph: the tree was made again from the library") end
    return graph
end

-- The way pictures are made. When it changes, those already there are made again, once.
-- 2, 3: the sheets of other volumes go to their person (Tree.joinSheets). 4: corrections become rows.
-- 5: verified dates too. 6: corrections come from the rows alone
local PICTURE = "6"

function SeriesGraph:load(slug)
    local path = self:getGraphPath(slug)
    if not path then return nil end
    local key = graphFileKey(path)
    local Library = library()
    local kept_at = Library and Library.treeStamp(slug)
    if kept_at then
        local stamp = io.open(path .. ".stamp", "r")
        local file_at = stamp and stamp:read("*l")
        local made_by = stamp and stamp:read("*l")
        if stamp then stamp:close() end
        if not key or file_at ~= kept_at or made_by ~= PICTURE then
            local graph = self:make(slug)
            if graph then
                self:writePicture(path, graph)
                return graph
            end
        end
    end
    if not key then
        if SeriesGraph._load_mem then SeriesGraph._load_mem[path] = nil end
        return self:loadBackup(slug, path)
    end
    SeriesGraph._load_mem = SeriesGraph._load_mem or {}
    local mem = SeriesGraph._load_mem[path]
    if mem and mem.key == key and type(mem.data) == "table" then
        return mem.data
    end
    local data = utils.loadLuaTableFile and utils.loadLuaTableFile(path) or nil
    if type(data) == "table" and type(data.people) == "table" then
        data.families = data.families or {}
        data.associations = data.associations or {}
        data.pair_labels = data.pair_labels or {}
        data.next_indi = tonumber(data.next_indi) or 1
        data.next_fam = tonumber(data.next_fam) or 1
        data.graph_version = tonumber(data.graph_version) or 1
        self:cleanDescriptions(data)
        self:dateImportedPeople(data)
        self:applyReferenceFacts(slug, data)
        Backup.loaded(path, data)
        SeriesGraph._load_mem[path] = { key = key, data = data }
        -- The first time: the links go to the library
        if Library and not kept_at then
            data.updated_at = tonumber(data.updated_at) or os.time()
            Library.saveTree(slug, data)
        end
        return data
    end
    SeriesGraph._load_mem[path] = nil
    logger.warn("SeriesGraph: failed to load graph:", path)
    local made = kept_at and self:make(slug)
    if made then
        self:writePicture(path, made)
        return made
    end
    return self:loadBackup(slug, path)
end

-- The graph file is missing or damaged: yesterday's copy with today's corrections, or a new
-- graph that gets the corrections back while the volumes are fed in. nil when there is neither.
function SeriesGraph:loadBackup(slug, path)
    local data = utils.loadLuaTableFile and utils.loadLuaTableFile(path .. ".prev") or nil
    if type(data) ~= "table" or type(data.people) ~= "table" then
        if not Backup.hasMine(path) then return nil end
        data = self:emptyGraph(slug)
    end
    logger.warn("SeriesGraph: using the safety copy of", path)
    data.families, data.associations = data.families or {}, data.associations or {}
    data.pair_labels = data.pair_labels or {}
    data.next_indi, data.next_fam = tonumber(data.next_indi) or 1, tonumber(data.next_fam) or 1
    self:cleanDescriptions(data)
    data.restore_mine = Backup.hasMine(path) or nil
    Backup.continueRestore(path, data, self)
    self:applyReferenceFacts(slug, data)
    return data
end

function SeriesGraph:save(slug, graph)
    if not slug or type(graph) ~= "table" then return false end
    local path = self:getGraphPath(slug)
    if not path then return false end
    if not self:ensureDirectory(path) then return false end

    Backup.continueRestore(path, graph, self, graph.restore_final)
    graph.restore_final = nil
    self:applyReferenceFacts(slug, graph)
    graph.graph_version = self.VERSION
    graph.series_slug = slug
    graph.updated_at = os.time()
    if graph.built_book ~= nil then graph.built_book = tonumber(graph.built_book) or graph.built_book end
    if graph.built_chapter ~= nil then graph.built_chapter = tonumber(graph.built_chapter) or graph.built_chapter end
    -- First the links themselves, then their picture. Without the books of the series in the library,
    -- the file stays the only copy, with its safety copies.
    local Library = library()
    local kept = Library and Library.saveTree(slug, graph)
    if not kept then Backup.beforeSave(path, graph) end
    return self:writePicture(path, graph, not kept)
end

function SeriesGraph:writePicture(path, graph, only_copy)
    local chunks = { "-- X-Ray Series Character Graph v" .. tostring(self.VERSION) .. "\nreturn " }
    local function serialize(obj, indent, seen)
        seen = seen or {}
        local t = type(obj)
        if t == "table" then
            if seen[obj] then
                table.insert(chunks, "{}")
                return
            end
            seen[obj] = true
            table.insert(chunks, "{\n")
            local child = indent .. "  "
            for k, v in pairs(obj) do
                if type(v) ~= "function" and type(v) ~= "userdata" and (type(k) ~= "string" or k:sub(1, 1) ~= "_") then
                    table.insert(chunks, child)
                    if type(k) == "string" and utils.isSafeLuaKey and utils.isSafeLuaKey(k) then
                        table.insert(chunks, k)
                        table.insert(chunks, " = ")
                    elseif type(k) == "string" then
                        table.insert(chunks, "[")
                        table.insert(chunks, string.format("%q", k))
                        table.insert(chunks, "] = ")
                    else
                        table.insert(chunks, "[")
                        table.insert(chunks, tostring(k))
                        table.insert(chunks, "] = ")
                    end
                    serialize(v, child, seen)
                    table.insert(chunks, ",\n")
                end
            end
            table.insert(chunks, indent)
            table.insert(chunks, "}")
            seen[obj] = nil -- only a table inside itself is circular, not one used twice
        elseif t == "string" then
            table.insert(chunks, string.format("%q", obj))
        elseif t == "number" or t == "boolean" then
            table.insert(chunks, tostring(obj))
        else
            table.insert(chunks, "nil")
        end
    end
    serialize(graph, "", {})
    table.insert(chunks, "\n")
    local content = table.concat(chunks)

    local function touch_saved(saved_path)
        local ok_lfs, lfs = pcall(require, "libs/libkoreader-lfs")
        if not ok_lfs or type(lfs) ~= "table" then
            ok_lfs, lfs = pcall(require, "lfs")
        end
        if ok_lfs and lfs and lfs.touch then
            pcall(lfs.touch, saved_path)
        end
        -- updated_at sits at the end of a large graph file. A stamp file keeps
        -- the next stale check from scanning that file on a page turn.
        local stamp = io.open(saved_path .. ".stamp", "w")
        if stamp then
            stamp:write(tostring(graph.updated_at or os.time()), "\n", PICTURE, "\n")
            stamp:close()
        end
    end

    if utils and utils.atomicWriteFile then
        local ok = utils:atomicWriteFile(path, content)
        if ok then
            touch_saved(path)
            if SeriesGraph._load_mem then SeriesGraph._load_mem[path] = nil end
            local kept, why = true, nil
            if only_copy then kept, why = pcall(Backup.afterSave, path, graph, self) end
            if not kept then logger.warn("SeriesGraph: corrections not backed up:", why) end
        end
        return ok and true or false
    end

    local tmp = path .. ".tmp"
    local f = io.open(tmp, "w")
    if not f then return false end
    f:write(content)
    f:close()
    pcall(os.remove, path)
    local ok = os.rename(tmp, path)
    if not ok then pcall(os.remove, tmp) end
    if ok then
        touch_saved(path)
        if SeriesGraph._load_mem then SeriesGraph._load_mem[path] = nil end
    end
    return ok and true or false
end

function SeriesGraph:nextIndiId(graph)
    local n = tonumber(graph.next_indi) or 1
    local id = string.format("I%04d", n)
    while graph.people[id] do
        n = n + 1
        id = string.format("I%04d", n)
    end
    graph.next_indi = n + 1
    return id
end

function SeriesGraph:nextFamId(graph)
    local n = tonumber(graph.next_fam) or 1
    local id = string.format("F%04d", n)
    while graph.families[id] do
        n = n + 1
        id = string.format("F%04d", n)
    end
    graph.next_fam = n + 1
    return id
end

function SeriesGraph:personNames(person)
    local names = {}
    if not person then return names end
    add_unique(names, person.name)
    for _, alias in ipairs(person.aliases or {}) do
        add_unique(names, alias)
    end
    return names
end

function SeriesGraph:findPeopleByPrimaryName(graph, name)
    local matches = {}
    if not graph or not present(name) then return matches end
    local key = norm(name)
    for _, person in pairs(graph.people or {}) do
        if present(person.name) and norm(person.name) == key then
            table.insert(matches, person)
        end
    end
    return matches
end

function SeriesGraph:findPersonByPrimaryName(graph, name)
    local matches = self:findPeopleByPrimaryName(graph, name)
    if #matches == 1 then return matches[1] end
    return nil
end

-- The id stored on a sheet can date from a time when two people shared one record. It does
-- not count when somebody else in the graph has exactly the sheet's name.
function SeriesGraph:storedIdFits(graph, sheet, person)
    local named = self:findPersonByPrimaryName(graph, sheet.name)
    return (named == nil or named == person) and not utils.isOtherNumber(sheet.name, person.name)
end

-- The people of the graph that these sheets stand for: { [number] = true }
function SeriesGraph:peopleListed(graph, sheets)
    local out = {}
    for _, sheet in ipairs(sheets or {}) do
        local person = type(sheet) == "table" and sheet.graph_id and graph.people and graph.people[sheet.graph_id]
        if person and self:storedIdFits(graph, sheet, person) then out[person.id or sheet.graph_id] = true end
    end
    return out
end

function SeriesGraph:findPersonByName(graph, name)
    if not graph or not present(name) then return nil end
    local matches = self:findPeopleByPrimaryName(graph, name)
    if #matches == 1 then return matches[1] end
    if #matches > 1 then
        local canonical = nil
        for _, person in ipairs(matches) do
            if person.books and #person.books > 0 then
                if canonical then
                    canonical = nil
                    break
                end
                canonical = person
            end
        end
        if canonical then return canonical end
        return nil
    end
    local primary = self:findPersonByPrimaryName(graph, name)
    if primary then return primary end
    local key = norm(name)
    local match, count = nil, 0
    for _, person in pairs(graph.people or {}) do
        local other = utils.isOtherNumber(name, person.name)
        for _, alias in ipairs(not other and person.aliases or {}) do
            if present(alias) and norm(alias) == key then
                match = person
                count = count + 1
                break
            end
        end
    end
    if count == 1 then return match end
    -- A person the reader renamed is still called by the old name in the books.
    local renamed = count == 0 and graph.merged_names and graph.merged_names[key]
    return renamed and graph.people[renamed] or nil
end

function SeriesGraph:resolvePersonRef(graph, ref)
    if not graph or ref == nil then return nil end
    if type(ref) == "table" then
        if ref.id and graph.people[ref.id] then return graph.people[ref.id] end
        return self:findPersonForCharacter(graph, ref)
    end
    ref = trim(tostring(ref))
    if ref == "" then return nil end
    if graph.people[ref] then return graph.people[ref] end
    return self:findPersonByName(graph, ref)
end

local function birth_year(person)
    local birth = person and (person.birth_date or type(person.birth) == "table" and person.birth.date)
    return tonumber(tostring(birth or ""):match("%d%d%d+"))
end

-- How well a sheet goes with one of several people of the same name. By what both know, never by the words of a
-- language: other names, birth, the volumes, sex.
local function likeness(character, person)
    local score, known = 0, {}
    for _, alias in ipairs(person.aliases or {}) do known[norm(alias)] = true end
    for _, alias in ipairs(character.aliases or {}) do if known[norm(alias)] then score = score + 1 end end
    local a, b = birth_year(character), birth_year(person)
    -- Estimates of two scans differ by some years; a parent and a child of one name, by a generation
    if a and b then score = score + (math.abs(a - b) <= 5 and 3 or math.abs(a - b) >= 12 and -3 or 0) end
    local sex_a, sex_b = utils.genderKey(character.sex or character.gender), utils.genderKey(person.sex or person.gender)
    if sex_a and sex_b and sex_a ~= sex_b then score = score - 3 end
    return score
end

function SeriesGraph:findPersonForCharacter(graph, character)
    if not graph or not character then return nil end
    local matches = self:findPeopleByPrimaryName(graph, character.name)
    if #matches == 1 then
        return matches[1]
    elseif #matches > 1 then
        for _, person in ipairs(matches) do
            if character.graph_id and person.id == character.graph_id then return person end
        end
        local best, best_score = nil, nil
        for _, person in ipairs(matches) do
            local score = likeness(character, person)
            if not best or score > best_score or score == best_score and tostring(person.id) < tostring(best.id) then
                best, best_score = person, score
            end
        end
        return best
    end
    if character.graph_id and graph.people[character.graph_id] then
        local by_id = graph.people[character.graph_id]
        if by_id and present(character.name) and norm(by_id.name) == norm(character.name) then
            return by_id
        end
    end
    -- A sheet may use a shorter official name, but only when that alias is unique.
    return self:findPersonByName(graph, character.name)
end

local GENERIC_NAME_TOKENS = {
    roi = true, reine = true, comte = true, comtesse = true, prince = true,
    princesse = true, madame = true, monsieur = true, monseigneur = true,
    saint = true, ["le"] = true, ["la"] = true, ["de"] = true, ["du"] = true, ["des"] = true,
}

local function distinctive_tokens(name)
    local tokens = {}
    for raw_word in norm(name):gmatch("%S+") do
        local word = raw_word:gsub("[^%w]", "")
        if #word >= 4 and not GENERIC_NAME_TOKENS[word] then
            tokens[word] = true
        end
    end
    return tokens
end

local function names_conflict(a, b)
    local left, right = distinctive_tokens(a), distinctive_tokens(b)
    local left_only, right_only = false, false
    for token in pairs(left) do
        if not right[token] then left_only = true end
    end
    for token in pairs(right) do
        if not left[token] then right_only = true end
    end
    return left_only and right_only
end

-- Record that `name` is this person, even though another volume lists that name on its
-- own. Without it, the next rebuild would split them into two people again.
function SeriesGraph:confirmSamePerson(graph, person_id, name)
    local person = graph and graph.people[person_id]
    if not person or not present(name) then return false end
    person.aliases = person.aliases or {}
    if norm(person.name) ~= norm(name) then add_unique(person.aliases, name) end
    graph.merged_names = graph.merged_names or {}
    graph.merged_names[norm(name)] = person_id
    return true
end

-- "Edric III" kept as another name of Edric V sends every later mention of
-- them, and their whole family, to him.
function SeriesGraph:dropOtherNumberAliases(graph)
    for _, person in pairs(graph and graph.people or {}) do
        local kept = {}
        for _, alias in ipairs(person.aliases or {}) do
            if not utils.isOtherNumber(alias, person.name) then table.insert(kept, alias) end
        end
        person.aliases = kept
    end
end

function SeriesGraph:splitStolenPrimaryAliases(graph, characters)
    if not graph or type(characters) ~= "table" then return 0 end
    local split = 0
    for _, character in ipairs(characters) do
        if character and present(character.name) and not self:findPersonByPrimaryName(graph, character.name) then
            local key = norm(character.name)
            for _, person in pairs(graph.people or {}) do
                local confirmed = graph.merged_names and graph.merged_names[key] == person.id
                if not confirmed and (names_conflict(character.name, person.name)
                    or utils.isOtherNumber(character.name, person.name)) then
                    local kept, stolen = {}, false
                    for _, alias in ipairs(person.aliases or {}) do
                        if norm(alias) == key then
                            stolen = true
                        else
                            table.insert(kept, alias)
                        end
                    end
                    if stolen then
                        person.aliases = kept
                        split = split + 1
                    end
                end
            end
        end
    end
    return split
end

local function is_ancestor(graph, ancestor_id, person_id, seen)
    if not ancestor_id or not person_id or ancestor_id == person_id then return false end
    seen = seen or {}
    if seen[person_id] then return false end
    seen[person_id] = true
    for _, fam in utils.sortedPairs((graph and graph.families) or {}) do
        local is_child = false
        for _, child in ipairs(fam.children or {}) do
            local cid = type(child) == "table" and child.id or child
            if cid == person_id then is_child = true end
        end
        if is_child then
            if fam.husb == ancestor_id or fam.wife == ancestor_id then return true end
            if fam.husb and is_ancestor(graph, ancestor_id, fam.husb, seen) then return true end
            if fam.wife and is_ancestor(graph, ancestor_id, fam.wife, seen) then return true end
        end
    end
    return false
end

function SeriesGraph:cleanupImpossibleKinship(graph)
    if not graph then return 0 end
    local kept, removed = {}, 0
    for _, asso in ipairs(graph.associations or {}) do
        local rela = norm(asso.rela or "")
        local drop = false
        if (rela == "grandparent" or rela == "grandmother" or rela == "grandfather")
            and (is_ancestor(graph, asso.to, asso.from) or asso.from == asso.to) then
            drop = true
        end
        if drop then
            removed = removed + 1
        else
            table.insert(kept, asso)
        end
    end
    graph.associations = kept
    return removed
end

local function person_is_empty_stub(person)
    if not person then return false end
    local no_books = not person.books or #person.books == 0
    local no_aliases = not person.aliases or #person.aliases == 0
    return no_books and no_aliases
end

local function rewrite_child_id(child, from_id, to_id)
    if type(child) == "table" then
        if child.id == from_id then child.id = to_id end
        return child
    end
    if child == from_id then return to_id end
    return child
end

function SeriesGraph:rewirePersonId(graph, from_id, to_id)
    if not graph or not from_id or not to_id or from_id == to_id then return end
    for _, fam in utils.sortedPairs(graph.families or {}) do
        if fam.husb == from_id then fam.husb = to_id end
        if fam.wife == from_id then fam.wife = to_id end
        for i, child in ipairs(fam.children or {}) do
            fam.children[i] = rewrite_child_id(child, from_id, to_id)
        end
    end
    for _, asso in ipairs(graph.associations or {}) do
        if asso.from == from_id then asso.from = to_id end
        if asso.to == from_id then asso.to = to_id end
    end
end

function SeriesGraph:dedupeFamilyChildren(graph)
    if not graph then return 0 end
    local removed = 0
    for _, fam in utils.sortedPairs(graph.families or {}) do
        local kept, seen = {}, {}
        for _, child in ipairs(fam.children or {}) do
            local cid = self:childId(child)
            if cid and graph.people[cid] and cid ~= fam.husb and cid ~= fam.wife and not seen[cid] then
                seen[cid] = true
                table.insert(kept, child)
            else
                removed = removed + 1
            end
        end
        fam.children = kept
    end
    local kept_asso, seen_asso = {}, {}
    for _, asso in ipairs(graph.associations or {}) do
        local key = tostring(asso.from) .. ">" .. tostring(asso.to) .. ">" .. norm(asso.rela or "")
        if asso.from and asso.to and asso.from ~= asso.to and graph.people[asso.from] and graph.people[asso.to] and not seen_asso[key] then
            seen_asso[key] = true
            table.insert(kept_asso, asso)
        else
            removed = removed + 1
        end
    end
    graph.associations = kept_asso
    return removed
end

function SeriesGraph:mergePersonInto(graph, keep_id, drop_id)
    if not graph or not keep_id or not drop_id or keep_id == drop_id then return false end
    local keep = graph.people[keep_id]
    local drop = graph.people[drop_id]
    if not keep or not drop then return false end
    for _, alias in ipairs(drop.aliases or {}) do
        if present(alias) and norm(alias) ~= norm(keep.name) then
            keep.aliases = keep.aliases or {}
            local seen = false
            for _, existing in ipairs(keep.aliases) do
                if norm(existing) == norm(alias) then seen = true; break end
            end
            if not seen then table.insert(keep.aliases, alias) end
        end
    end
    PersonStatus.join(keep, drop)
    for _, book in ipairs(drop.books or {}) do
        keep.books = keep.books or {}
        local seen = false
        for _, existing in ipairs(keep.books) do
            if tonumber(existing) == tonumber(book) then seen = true; break end
        end
        if not seen then table.insert(keep.books, book) end
    end
    if present(drop.description) and (not present(keep.description) or #drop.description > #keep.description) then
        keep.description = drop.description
    end
    self:rewirePersonId(graph, drop_id, keep_id)
    graph.people[drop_id] = nil
    return true
end

function SeriesGraph:mergeEmptyNameStubs(graph)
    if not graph then return 0 end
    local by_name = {}
    for id, person in pairs(graph.people or {}) do
        if present(person.name) then
            local key = norm(person.name)
            by_name[key] = by_name[key] or {}
            table.insert(by_name[key], id)
        end
    end
    local merged = 0
    for _, ids in utils.sortedPairs(by_name) do
        local canonical, stub_ids = nil, {}
        local canonical_count = 0
        for _, id in ipairs(ids) do
            local person = graph.people[id]
            if person and person.books and #person.books > 0 then
                canonical = id
                canonical_count = canonical_count + 1
            elseif person_is_empty_stub(person) then
                table.insert(stub_ids, id)
            end
        end
        if canonical_count == 1 and canonical then
            table.sort(stub_ids)
            for _, stub_id in ipairs(stub_ids) do
                if self:mergePersonInto(graph, canonical, stub_id) then
                    merged = merged + 1
                end
            end
        end
    end
    if merged > 0 then self:dedupeFamilyChildren(graph) end
    return merged
end

local function spouse_ids(graph, person_id)
    local spouses = {}
    for _, fam in utils.sortedPairs((graph and graph.families) or {}) do
        if fam.husb == person_id and fam.wife then spouses[fam.wife] = true end
        if fam.wife == person_id and fam.husb then spouses[fam.husb] = true end
    end
    return spouses
end

function SeriesGraph:mergeDuplicateSpouseRecords(graph)
    if not graph then return 0 end
    local ids = {}
    for id in pairs(graph.people or {}) do table.insert(ids, id) end
    table.sort(ids)
    local merged = 0
    local absorbed = {}
    for i = 1, #ids do
        local keep_id = ids[i]
        local keep = graph.people[keep_id]
        if keep and not absorbed[keep_id] and present(keep.description) then
            local keep_spouses = spouse_ids(graph, keep_id)
            for j = i + 1, #ids do
                local drop_id = ids[j]
                local drop = graph.people[drop_id]
                if drop and not absorbed[drop_id]
                    and present(drop.name) and norm(drop.name) == norm(keep.name)
                    and present(drop.description) and drop.description == keep.description then
                    local drop_spouses = spouse_ids(graph, drop_id)
                    local shared = false
                    for spouse in utils.sortedPairs(keep_spouses) do
                        if drop_spouses[spouse] then shared = true; break end
                    end
                    if shared and self:mergePersonInto(graph, keep_id, drop_id) then
                        absorbed[drop_id] = true
                        merged = merged + 1
                        keep_spouses = spouse_ids(graph, keep_id)
                    end
                end
            end
        end
    end
    if merged > 0 then self:dedupeFamilyChildren(graph) end
    return merged
end

-- Identity of a family that only records siblings: its set of children.
function SeriesGraph:siblingGroupKey(fam)
    if not fam or fam.husb or fam.wife then return nil end
    local ids = {}
    for _, child in ipairs(fam.children or {}) do
        local cid = self:childId(child)
        if cid then add_unique(ids, tostring(cid)) end
    end
    if #ids < 2 then return nil end
    table.sort(ids)
    return table.concat(ids, ",")
end

function SeriesGraph:collapseDuplicateFamilies(graph)
    if not graph then return 0 end
    local groups = {}
    for id, fam in utils.sortedPairs(graph.families or {}) do
        if fam.husb or fam.wife then
            local key = tostring(fam.husb or "") .. "|" .. tostring(fam.wife or "")
            groups[key] = groups[key] or {}
            table.insert(groups[key], id)
        else
            local key = self:siblingGroupKey(fam)
            if key then
                key = "siblings:" .. key
                groups[key] = groups[key] or {}
                table.insert(groups[key], id)
            end
        end
    end
    local collapsed = 0
    for _, fam_ids in utils.sortedPairs(groups) do
        if #fam_ids > 1 then
            table.sort(fam_ids)
            local keep = graph.families[fam_ids[1]]
            for i = 2, #fam_ids do
                local extra = graph.families[fam_ids[i]]
                if extra then
                    if self:siblingGroupKey(keep) then
                        -- Same siblings recorded again: keep the earliest point each was revealed.
                        keep.visible_from = earlier_gate(keep.visible_from, extra.visible_from)
                        local gates = {}
                        for _, child in ipairs(extra.children or {}) do
                            if type(child) == "table" and child.id then gates[child.id] = child.visible_from end
                        end
                        for _, child in ipairs(keep.children or {}) do
                            if type(child) == "table" and gates[child.id] then
                                child.visible_from = earlier_gate(child.visible_from, gates[child.id])
                            end
                        end
                    end
                    for _, child in ipairs(extra.children or {}) do
                        table.insert(keep.children, child)
                    end
                    if not present(keep.quote) and present(extra.quote) then keep.quote = extra.quote end
                    if not present(keep.note) and present(extra.note) then keep.note = extra.note end
                    graph.families[fam_ids[i]] = nil
                    collapsed = collapsed + 1
                end
            end
        end
    end
    -- A sibling-only record adds nothing when a larger one already links the same people.
    local sibling_groups = {}
    for id, fam in utils.sortedPairs(graph.families or {}) do
        if self:siblingGroupKey(fam) then table.insert(sibling_groups, { id = id, fam = fam }) end
    end
    table.sort(sibling_groups, function(a, b)
        if #a.fam.children ~= #b.fam.children then return #a.fam.children < #b.fam.children end
        return tostring(a.id) < tostring(b.id)
    end)
    for i, small in ipairs(sibling_groups) do
        for k = i + 1, #sibling_groups do
            local members, covered = {}, true
            for _, child in ipairs(sibling_groups[k].fam.children) do members[self:childId(child)] = true end
            for _, child in ipairs(small.fam.children) do
                if not members[self:childId(child)] then covered = false break end
            end
            if covered and #sibling_groups[k].fam.children > #small.fam.children then
                -- Keep it when it reveals the link earlier in the story.
                local early = earlier_gate(small.fam.visible_from, sibling_groups[k].fam.visible_from)
                local big = copy_gate(sibling_groups[k].fam.visible_from)
                if early and big and early.book_index == big.book_index and early.chapter_index == big.chapter_index then
                    graph.families[small.id] = nil
                    collapsed = collapsed + 1
                    break
                end
            end
        end
    end
    if collapsed > 0 then self:dedupeFamilyChildren(graph) end
    return collapsed
end

local function fam_has_child(fam, person_id)
    for _, child in ipairs((fam and fam.children) or {}) do
        local cid = type(child) == "table" and child.id or child
        if cid == person_id then return true end
    end
    return false
end

local function parents_of_person(graph, person_id)
    local parents = {}
    for _, fam in utils.sortedPairs((graph and graph.families) or {}) do
        if fam_has_child(fam, person_id) then
            if fam.husb then parents[fam.husb] = true end
            if fam.wife then parents[fam.wife] = true end
        end
    end
    return parents
end

local function remove_child_from_parents(graph, parent_id, child_id)
    local removed = 0
    for _, fam in utils.sortedPairs((graph and graph.families) or {}) do
        if (fam.husb == parent_id or fam.wife == parent_id) and fam_has_child(fam, child_id) then
            local kept = {}
            for _, child in ipairs(fam.children or {}) do
                local cid = type(child) == "table" and child.id or child
                if cid == child_id then
                    removed = removed + 1
                else
                    table.insert(kept, child)
                end
            end
            fam.children = kept
        end
    end
    return removed
end

local function older_by_marriage(graph, older_id, younger_id)
    local younger_parents = parents_of_person(graph, younger_id)
    for spouse in utils.sortedPairs(spouse_ids(graph, older_id)) do
        if younger_parents[spouse] then
            local same_bad_family = false
            for _, fam in utils.sortedPairs(graph.families or {}) do
                if (fam.husb == younger_id or fam.wife == younger_id) and fam_has_child(fam, older_id)
                    and (fam.husb == spouse or fam.wife == spouse) then
                    same_bad_family = true
                end
            end
            if not same_bad_family then return true end
        end
    end
    return false
end

-- Each parent of the other: birth says who is the child, or else who is married to a parent. Never the words of a
-- sheet, which are in the language of the book.
function SeriesGraph:breakImpossibleParentLinks(graph)
    if not graph then return 0 end
    local removed = self:dedupeFamilyChildren(graph)
    local ids = {}
    for id in pairs(graph.people or {}) do table.insert(ids, id) end
    table.sort(ids)
    for _, a_id in ipairs(ids) do
        local a_parents = parents_of_person(graph, a_id)
        for b_id in utils.sortedPairs(a_parents) do
            if a_id < b_id then
                local b_parents = parents_of_person(graph, b_id)
                if b_parents[a_id] then
                    local a = graph.people[a_id]
                    local b = graph.people[b_id]
                    local drop_b_as_child_of_a = false
                    local drop_a_as_child_of_b = false
                    local born_a, born_b = birth_year(a), birth_year(b)
                    if born_a and born_b and born_a - born_b >= 12 then
                        drop_b_as_child_of_a = true -- the younger one is the child
                    elseif born_a and born_b and born_b - born_a >= 12 then
                        drop_a_as_child_of_b = true
                    else
                        if older_by_marriage(graph, b_id, a_id) then drop_b_as_child_of_a = true end
                        if older_by_marriage(graph, a_id, b_id) then drop_a_as_child_of_b = true end
                    end
                    if drop_b_as_child_of_a then
                        removed = removed + remove_child_from_parents(graph, a_id, b_id)
                    end
                    if drop_a_as_child_of_b then
                        removed = removed + remove_child_from_parents(graph, b_id, a_id)
                    end
                end
            end
        end
    end
    for _, fam in utils.sortedPairs(graph.families or {}) do
        if not fam.husb and not fam.wife then
            local kept = {}
            for _, child in ipairs(fam.children or {}) do
                local cid = self:childId(child)
                local is_parent_of_sibling = false
                for _, other in ipairs(fam.children or {}) do
                    local oid = self:childId(other)
                    if cid and oid and cid ~= oid then
                        local parents = parents_of_person(graph, oid)
                        if parents[cid] then is_parent_of_sibling = true end
                    end
                end
                if is_parent_of_sibling then
                    removed = removed + 1
                else
                    table.insert(kept, child)
                end
            end
            fam.children = kept
        end
    end
    for _, fam in utils.sortedPairs(graph.families or {}) do
        local kept = {}
        for _, child in ipairs(fam.children or {}) do
            local cid = self:childId(child)
            local drop = false
            if cid and fam.husb and is_ancestor(graph, cid, fam.husb) then drop = true end
            if cid and fam.wife and is_ancestor(graph, cid, fam.wife) then drop = true end
            if drop then
                removed = removed + 1
            else
                table.insert(kept, child)
            end
        end
        fam.children = kept
    end
    return removed
end

-- Kept under the old name so existing rebuilds heal duplicated generations
-- instead of cloning the same person again.
function SeriesGraph:splitMergedGenerations(graph)
    if not graph then return 0 end
    local changed = 0
    changed = changed + self:mergeEmptyNameStubs(graph)
    changed = changed + self:mergeDuplicateSpouseRecords(graph)
    changed = changed + self:collapseDuplicateFamilies(graph)
    changed = changed + self:breakImpossibleParentLinks(graph)
    return changed
end

function SeriesGraph:sanitizePersonAliases(graph)
    if not graph then return end
    local primary = {}
    for id, person in pairs(graph.people or {}) do
        if present(person.name) then primary[norm(person.name)] = id end
    end
    local holders = {}
    for id, person in pairs(graph.people or {}) do
        local kept = {}
        for _, alias in ipairs(person.aliases or {}) do
            local owner = present(alias) and primary[norm(alias)] or nil
            if present(alias) and (not owner or owner == id) then
                table.insert(kept, alias)
                local key = norm(alias)
                holders[key] = holders[key] or {}
                holders[key][id] = true
            end
        end
        person.aliases = kept
    end
    for key, ids in utils.sortedPairs(holders) do
        local count = 0
        for _ in pairs(ids) do count = count + 1 end
        if count > 1 then
            local last = key:match("(%S+)$")
            local winners = {}
            if last and #last >= 3 then
                for id in pairs(ids) do
                    local primary_tokens = distinctive_tokens(graph.people[id].name)
                    if primary_tokens[last] or norm(graph.people[id].name):find(last, 1, true) then
                        table.insert(winners, id)
                    end
                end
                if #winners ~= 1 then
                    winners = {}
                    for id in pairs(ids) do
                        for _, alias in ipairs(graph.people[id].aliases or {}) do
                            if norm(alias) ~= key and norm(alias):find(last, 1, true) then
                                table.insert(winners, id)
                                break
                            end
                        end
                    end
                end
            end
            local winner = (#winners == 1) and winners[1] or nil
            for id in pairs(ids) do
                if id ~= winner then
                    local kept = {}
                    for _, alias in ipairs(graph.people[id].aliases or {}) do
                        if norm(alias) ~= key then table.insert(kept, alias) end
                    end
                    graph.people[id].aliases = kept
                end
            end
        end
    end
end

local function mapSex(gender)
    if not present(gender) then return nil end
    local g = norm(gender)
    -- Check female first: "female" contains "male".
    if g == "f" or g == "female" or g == "woman" or g == "femme" or g == "féminin"
        or g == "feminin" or g == "femenino" or g:find("female", 1, true)
        or g:find("femme", 1, true) or g:find("fém", 1, true) or g:find("femin", 1, true) then
        return "F"
    end
    if g == "m" or g == "male" or g == "man" or g == "homme" or g == "masculin"
        or g == "masculino" or g:find("male", 1, true) or g:find("homme", 1, true)
        or g:find("mascul", 1, true) then
        return "M"
    end
    return nil
end

SeriesGraph.mapSex = mapSex
SeriesGraph.nameKey = norm

local function mergeField(person, field, value)
    if present(value) and (not present(person[field]) or person[field] == "---") then
        person[field] = trim(value)
        return true
    end
    if present(value) and person[field] ~= trim(value) and field == "description" then
        -- Keep the longer spoiler-safe description already stored; callers pass T-resolved text.
        if #trim(value) > #(person[field] or "") then
            person[field] = trim(value)
            return true
        end
    end
    return false
end

function SeriesGraph:upsertCharacter(graph, character, ctx)
    ctx = ctx or {}
    if not graph or not character or not present(character.name) then return nil, false end

    local person = self:findPersonForCharacter(graph, character)
    local created = false
    if not person then
        local id = self:nextIndiId(graph)
        person = {
            id = id,
            name = trim(character.name),
            aliases = {},
            books = {},
        }
        graph.people[id] = person
        created = true
    end

    -- A name folded in by a confirmed merge stays an alias, however long it is.
    local merged_name = graph.merged_names and graph.merged_names[norm(character.name)] == person.id
    if not merged_name and #trim(character.name) > #(person.name or "") then
        add_unique(person.aliases, person.name)
        person.name = trim(character.name)
    elseif present(character.name) and norm(character.name) ~= norm(person.name) then
        add_unique(person.aliases, character.name)
    end

    for _, alias in ipairs(character.aliases or {}) do
        if present(alias) and norm(alias) ~= norm(person.name) and not utils.isOtherNumber(alias, person.name) then
            local owner = self:findPersonByPrimaryName(graph, alias)
            if not owner or owner.id == person.id then
                add_unique(person.aliases, alias)
            end
        end
    end

    mergeField(person, "role", character.role)
    mergeField(person, "status", character.status)
    PersonStatus.note(person, character, ctx.book_index)
    mergeField(person, "gender", character.gender)
    mergeField(person, "occupation", character.occupation)
    mergeField(person, "description", character.description or character.biography)
    for _, from in pairs(type(character.rich_from) == "table" and character.rich_from or {}) do
        from.book_index = from.book_index or ctx.book_index
    end
    RichFields.mergeCharacterRichFields(person, character)
    local sex = mapSex(character.gender or person.gender)
    if sex then person.sex = sex end

    if type(character.states) == "table" and #character.states > 0 then
        person.states = person.states or {}
        -- Keep a compact copy of chapter-gated states for later T resolution.
        if #person.states == 0 then
            for _, st in ipairs(character.states) do
                if type(st) == "table" then
                    table.insert(person.states, {
                        chapter_index = st.chapter_index,
                        page_hint = st.page_hint or st.page,
                        chapter_pct = st.chapter_pct,
                        role = st.role,
                        status = st.status,
                        description = st.description or st.biography,
                        book_index = ctx.book_index,
                    })
                end
            end
        end
    end

    local gate = copy_gate(character.visible_from) or {}
    if ctx.book_index then gate.book_index = gate.book_index or ctx.book_index end
    if ctx.chapter_index and not gate.chapter_index then gate.chapter_index = ctx.chapter_index end
    if next(gate) ~= nil then
        person.visible_from = earlier_gate(person.visible_from, gate)
    elseif ctx.book_index and not person.visible_from then
        person.visible_from = { book_index = ctx.book_index }
    end

    if ctx.book_index then
        person.books = person.books or {}
        local seen = false
        for _, b in ipairs(person.books) do
            if tonumber(b) == tonumber(ctx.book_index) then seen = true; break end
        end
        if not seen then table.insert(person.books, ctx.book_index) end
    end

    Pins.apply(person)
    character.graph_id = person.id
    return person, created
end

function SeriesGraph:feedFromBook(graph, book_data, ctx)
    ctx = ctx or {}
    graph = graph or self:emptyGraph(ctx.slug, ctx.series_name)
    if type(book_data) ~= "table" then return graph, 0 end
    local added = 0
    if self.splitStolenPrimaryAliases then
        self:splitStolenPrimaryAliases(graph, book_data.characters or {})
    end
    for _, character in ipairs(book_data.characters or {}) do
        local _, created = self:upsertCharacter(graph, character, ctx)
        if created then added = added + 1 end
    end
    if self.sanitizePersonAliases then
        self:sanitizePersonAliases(graph)
    end
    if self.splitMergedGenerations then
        self:splitMergedGenerations(graph)
    end
    return graph, added
end

function SeriesGraph:feedChapterNarratives(graph, cache, ctx)
    ctx = ctx or {}
    graph = graph or self:emptyGraph(ctx.slug, ctx.series_name)
    graph.chapter_narratives = graph.chapter_narratives or {}
    -- A missing KOReader series_index used to default to tome 1, which copied
    -- the current volume's opening chapters over Le Roi de fer.
    local book_index = tonumber(cache and cache.series_index) or tonumber(ctx.book_index) or 0
    for key, narrative in utils.sortedPairs((cache and cache.chapter_narratives) or {}) do
        if type(narrative) == "table" then
            local narrative_book = tonumber(narrative.book_index)
            if narrative_book and book_index > 0 and narrative_book ~= book_index then
                -- Keep another volume's chapter out of this book's frieze.
            else
            local stored = {}
            for k, v in pairs(narrative) do stored[k] = v end
            stored.book_index = book_index > 0 and book_index or stored.book_index
            if type(stored.moments) == "table" then
                local moments = {}
                for _, moment in ipairs(stored.moments) do
                    if type(moment) == "table" then
                        local chars = {}
                        for _, name in ipairs(moment.characters or {}) do
                            table.insert(chars, name)
                        end
                        table.insert(moments, {
                            at = moment.at,
                            label = moment.label,
                            summary = moment.summary,
                            place = moment.place or moment.location,
                            characters = chars,
                        })
                    end
                end
                stored.moments = moments
            end
            if type(stored.travels) ~= "table" then stored.travels = narrative.travels end
            local id = tostring(book_index) .. ":" .. tostring(stored.chapter_index or key)
            graph.chapter_narratives[id] = stored
            end
        end
    end
    -- Lift chapter timeline rows into friezes. Older caches often have only
    -- chapter + summary text, without date, place, or moments.
    for _, ev in ipairs((cache and cache.timeline) or {}) do
        local chapter_title = tostring(ev and ev.chapter or "")
        local is_series_recap = chapter_title:match("^%[Book %d+:") ~= nil
        local source_book = tonumber(ev and ev.source_book)
        if type(ev) == "table" and ev.chapter_index and not is_series_recap
            and (not source_book or source_book == book_index)
            and (ev.date or ev.moments or ev.place or (ev.event and ev.event ~= "")) then
            local id = ev.chapter_index and (tostring(book_index) .. ":" .. tostring(ev.chapter_index)) or nil
            local existing = id and graph.chapter_narratives[id] or nil
            if not existing and ev.chapter then
                for nid, narrative in utils.sortedPairs(graph.chapter_narratives) do
                    if type(narrative) == "table"
                        and tonumber(narrative.book_index) == book_index
                        and narrative.chapter_title == ev.chapter then
                        existing = narrative
                        id = nid
                        break
                    end
                end
            end
            if not existing and ev.chapter_index then
                existing = {}
                id = tostring(book_index) .. ":" .. tostring(ev.chapter_index)
            end
            if existing and id then
                existing.book_index = book_index
                existing.chapter_index = existing.chapter_index or ev.chapter_index
                existing.chapter_title = existing.chapter_title or ev.chapter
                existing.date = existing.date or ev.date
                existing.date_label = existing.date_label or ev.date_label
                existing.place = existing.place or ev.place
                existing.start = existing.start or ev.start
                existing["end"] = existing["end"] or ev["end"]
                existing.span_label = existing.span_label or ev.span_label
                existing.source_quote = existing.source_quote or ev.source_quote
                existing.event = existing.event or ev.event
                if (not existing.moments or #existing.moments == 0) and type(ev.moments) == "table" then
                    local moments = {}
                    for _, moment in ipairs(ev.moments) do
                        if type(moment) == "table" then
                            local chars = {}
                            for _, name in ipairs(moment.characters or {}) do
                                table.insert(chars, name)
                            end
                            table.insert(moments, {
                                at = moment.at,
                                label = moment.label,
                                summary = moment.summary,
                                place = moment.place or moment.location,
                                characters = chars,
                            })
                        end
                    end
                    existing.moments = moments
                end
                if ev.event and ev.event ~= "" then
                    existing.moments = existing.moments or {}
                    local rich_moments = #existing.moments > 0 and not existing._timeline_frieze
                    if not rich_moments then
                        local already = false
                        for _, moment in ipairs(existing.moments) do
                            if moment.summary == ev.event then
                                already = true
                                break
                            end
                        end
                        if not already then
                            table.insert(existing.moments, {
                                at = ev.date or ev.date_label or "",
                                label = ev.chapter or "",
                                summary = ev.event,
                                characters = {},
                            })
                            existing._timeline_frieze = true
                        end
                    end
                end
                graph.chapter_narratives[id] = existing
            end
        end
    end
    return graph
end

function SeriesGraph:missingTimelineFriezes(graph, cache, book_index, ctx)
    graph = graph or {}
    cache = cache or {}
    ctx = ctx or {}
    book_index = tonumber(book_index) or 0
    local current_book = tonumber(ctx.book_index)
    local current_chapter = tonumber(ctx.chapter_index) or 1
    local previous = not current_book or book_index < current_book
    local narratives = graph.chapter_narratives or {}
    for _, ev in ipairs(cache.timeline or {}) do
        local title = tostring(ev and ev.chapter or "")
        local chapter = tonumber(ev and ev.chapter_index)
        local recap = title:match("^%[Book %d+:") ~= nil
        if type(ev) == "table" and chapter and not recap and ev.event and ev.event ~= "" then
            if previous or chapter <= current_chapter then
                local narrative = narratives[tostring(book_index) .. ":" .. tostring(chapter)]
                if not narrative then
                    for _, candidate in utils.sortedPairs(narratives) do
                        if type(candidate) == "table"
                            and tonumber(candidate.book_index) == book_index
                            and tonumber(candidate.chapter_index) == chapter then
                            narrative = candidate
                            break
                        end
                    end
                end
                if not narrative or not narrative.moments or #narrative.moments == 0 then
                    return true
                end
            end
        end
    end
    return false
end

local function log(...)
    if XRayLogger then
        XRayLogger:log("harvestCacheKinship:", ...)
    end
end

function SeriesGraph:relationsFromChapterDelta(delta)
    if type(delta) ~= "table" then return {} end
    if type(delta.relations) == "table" then return delta.relations end
    return {}
end

function SeriesGraph:stampChapterRelationGates(relations, gate)
    local stamped = {}
    gate = copy_gate(gate)
    for _, item in ipairs(relations or {}) do
        if type(item) == "table" then
            local copy = {}
            for k, v in pairs(item) do copy[k] = v end
            if gate then copy.visible_from = copy_gate(gate) end
            -- The text of the chapter says where: see xray_told.lua
            if gate and tonumber(item.told_at) and gate.chapter_index then
                copy.visible_from = { book_index = gate.book_index, chapter_index = gate.chapter_index, chapter_pct = tonumber(item.told_at) }
            end
            table.insert(stamped, copy)
        end
    end
    return stamped
end

function SeriesGraph:isGateVisible(gate, ctx)
    ctx = ctx or {}
    if ctx.full_book then return true end
    if type(gate) ~= "table" then return true end

    local g_book = tonumber(gate.book_index)
    local c_book = tonumber(ctx.book_index)
    if g_book and c_book then
        if c_book < g_book then return false end
        if c_book > g_book then return true end
    end

    if ctx.is_gate_unlocked then
        return ctx.is_gate_unlocked(gate) and true or false
    end

    local g_chap = tonumber(gate.chapter_index)
    local c_chap = tonumber(ctx.chapter_index)
    if g_chap and c_chap then
        if c_chap < g_chap then return false end
        if c_chap > g_chap then return true end
    end

    local p_hint = tonumber(gate.page_hint or gate.page)
    local c_page = tonumber(ctx.page)
    if p_hint and c_page then
        return c_page >= p_hint
    end
    return true
end

function SeriesGraph:isPersonVisible(person, ctx)
    if not person then return false end
    return self:isGateVisible(person.visible_from, ctx)
end

function SeriesGraph:resolvePersonAt(person, ctx)
    if not person then return nil end
    local view = {
        id = person.id,
        name = person.name,
        aliases = copy_list(person.aliases),
        sex = person.sex,
        gender = person.gender,
        occupation = person.occupation,
        role = person.role,
        status = person.status,
        description = person.description,
        visible_from = person.visible_from,
    }
    RichFields.copyPersonRichFields(view, person)
    if type(person.states) == "table" then
        for _, st in ipairs(person.states) do
            local gate = {
                book_index = st.book_index or (person.visible_from and person.visible_from.book_index),
                chapter_index = st.chapter_index,
                page_hint = st.page_hint,
                chapter_pct = st.chapter_pct,
                ch_start_page = st.ch_start_page,
                ch_end_page = st.ch_end_page,
            }
            if self:isGateVisible(gate, ctx) then
                if present(st.role) then view.role = st.role end
                if present(st.status) then view.status = st.status end
                if present(st.description) then view.description = st.description end
            end
        end
    end
    PersonStatus.applyTo(view, person, function(gate) return self:isGateVisible(gate, ctx) end, ctx.full_book)
    if not ctx.full_book then
        RichFields.dropUnreached(view, { rich_from = person.rich_from }, function(gate) return self:isGateVisible(gate, ctx) end)
    end
    return Pins.applyToView(view, person, function(gate) return self:isGateVisible(gate, ctx) end)
end

local function familyHasSpouse(fam, id)
    return fam and (fam.husb == id or fam.wife == id)
end

local function familyHasChild(fam, id)
    if not fam or type(fam.children) ~= "table" then return false end
    for _, child in ipairs(fam.children) do
        local cid = type(child) == "table" and child.id or child
        if cid == id then return true end
    end
    return false
end

function SeriesGraph:childId(child)
    if type(child) == "table" then return child.id end
    return child
end

function SeriesGraph:findFamilyForCouple(graph, a, b)
    for id, fam in utils.sortedPairs(graph.families or {}) do
        if (fam.husb == a and fam.wife == b) or (fam.husb == b and fam.wife == a) then
            return fam, id
        end
        if (fam.husb == a and not fam.wife and (b == nil)) or (fam.wife == a and not fam.husb and (b == nil)) then
            return fam, id
        end
    end
    return nil
end

function SeriesGraph:addSpouse(graph, a_id, b_id, ctx)
    if not graph or not a_id or not b_id or a_id == b_id then return nil end
    if not graph.people[a_id] or not graph.people[b_id] then return nil end
    local existing = self:findFamilyForCouple(graph, a_id, b_id)
    if existing then
        if ctx and present(ctx.quote) and not present(existing.quote) then existing.quote = trim(ctx.quote) end
        if ctx and present(ctx.note) and not present(existing.note) then existing.note = trim(ctx.note) end
        return existing
    end

    local a, b = graph.people[a_id], graph.people[b_id]
    local husb, wife = a_id, b_id
    if a.sex == "F" and b.sex ~= "F" then
        husb, wife = b_id, a_id
    elseif b.sex == "M" and a.sex ~= "M" then
        husb, wife = b_id, a_id
    end

    local id = self:nextFamId(graph)
    local fam = {
        id = id,
        husb = husb,
        wife = wife,
        children = {},
        visible_from = ctx and copy_gate(ctx.visible_from) or (ctx and ctx.book_index and { book_index = ctx.book_index, chapter_index = ctx.chapter_index }) or nil,
        quote = ctx and present(ctx.quote) and trim(ctx.quote) or nil,
        note = ctx and present(ctx.note) and trim(ctx.note) or nil,
    }
    graph.families[id] = fam
    return fam
end

function SeriesGraph:addParentChild(graph, parent_id, child_id, ctx)
    if not graph or not parent_id or not child_id or parent_id == child_id then return nil end
    local parent = graph.people[parent_id]
    local child = graph.people[child_id]
    if not parent or not child then return nil end
    if is_ancestor(graph, child_id, parent_id) then return nil end
    if not ReferenceFacts.generationPossible(parent, child) then return nil end

    -- The text names one parent. The other one is only known when these two are already
    -- the child's parents, or when the child's other parent is married to this one:
    -- a spouse is not a parent just by being married to one.
    local fam, alone, couple, single
    for _, candidate in utils.sortedPairs(graph.families or {}) do
        if familyHasSpouse(candidate, parent_id) then
            if familyHasChild(candidate, child_id) then
                fam = candidate
                break
            end
            if not (candidate.husb and candidate.wife) then alone = alone or candidate end
        end
    end
    if not fam then
        for _, candidate in utils.sortedPairs(graph.families or {}) do
            local other = candidate.husb or candidate.wife
            if other and not (candidate.husb and candidate.wife) and other ~= parent_id
                and familyHasChild(candidate, child_id) then
                for _, married in utils.sortedPairs(graph.families) do
                    if familyHasSpouse(married, other) and familyHasSpouse(married, parent_id) then
                        couple, single = married, candidate
                    end
                end
            end
        end
        if couple then
            local kept = {}
            for _, entry in ipairs(single.children) do
                if self:childId(entry) == child_id then
                    couple.children = couple.children or {}
                    table.insert(couple.children, entry)
                else
                    table.insert(kept, entry)
                end
            end
            single.children = kept
            if #kept == 0 then
                for id, candidate in utils.sortedPairs(graph.families) do
                    if candidate == single then graph.families[id] = nil break end
                end
            end
        end
        fam = couple or alone
    end
    if not fam then
        local id = self:nextFamId(graph)
        fam = {
            id = id,
            children = {},
            visible_from = ctx and (copy_gate(ctx.visible_from) or (ctx.book_index and { book_index = ctx.book_index, chapter_index = ctx.chapter_index })) or nil,
        }
        graph.families[id] = fam
    end

    if parent.sex == "F" then
        fam.wife = fam.wife or parent_id
        if fam.wife ~= parent_id and not fam.husb then fam.husb = parent_id end
    else
        fam.husb = fam.husb or parent_id
        if fam.husb ~= parent_id and not fam.wife then fam.wife = parent_id end
    end

    if not familyHasChild(fam, child_id) then
        table.insert(fam.children, {
            id = child_id,
            visible_from = ctx and (copy_gate(ctx.visible_from) or (ctx.book_index and { book_index = ctx.book_index, chapter_index = ctx.chapter_index })) or nil,
            quote = ctx and present(ctx.quote) and trim(ctx.quote) or nil,
            note = ctx and present(ctx.note) and trim(ctx.note) or nil,
        })
    end
    if ctx and present(ctx.quote) and not present(fam.quote) then fam.quote = trim(ctx.quote) end
    return fam
end

function SeriesGraph:addSibling(graph, a_id, b_id, ctx)
    if not graph or not a_id or not b_id or a_id == b_id then return nil end
    if not graph.people[a_id] or not graph.people[b_id] then return nil end

    for _, candidate in utils.sortedPairs(graph.families or {}) do
        if (familyHasSpouse(candidate, a_id) and familyHasChild(candidate, b_id))
            or (familyHasSpouse(candidate, b_id) and familyHasChild(candidate, a_id)) then
            return nil
        end
    end

    for _, candidate in utils.sortedPairs(graph.families or {}) do
        if familyHasChild(candidate, a_id) and familyHasChild(candidate, b_id) then return candidate end
    end
    -- "A is B's sister" links these two and nobody else. Adding A to the family B already
    -- belongs to would also give A that family's parents and every other sibling, so one
    -- mix-up between two people of the same name would merge two families.
    local gate = ctx and (copy_gate(ctx.visible_from) or (ctx.book_index and { book_index = ctx.book_index, chapter_index = ctx.chapter_index })) or nil
    local quote = ctx and present(ctx.quote) and trim(ctx.quote) or nil
    local id = self:nextFamId(graph)
    local fam = {
        id = id,
        children = {
            { id = a_id, visible_from = gate, quote = quote },
            { id = b_id, visible_from = copy_gate(gate), quote = quote },
        },
        visible_from = copy_gate(gate),
        quote = quote,
    }
    graph.families[id] = fam
    return fam
end

local function pair_key(a, b)
    a, b = tostring(a or ""), tostring(b or "")
    if a > b then return b .. "|" .. a end
    return a .. "|" .. b
end

local function same_word(a, b)
    local left, right = norm(a), norm(b)
    return left == right or left .. "e" == right or right .. "e" == left or left .. "s" == right or right .. "s" == left
        or RelationLabels.sameRole(a, b)
end

local function is_later(gate, than)
    if type(gate) ~= "table" or type(than) ~= "table" then return false end
    local first = earlier_gate(gate, than)
    for _, field in ipairs({ "book_index", "chapter_index" }) do
        if tonumber(first[field]) ~= tonumber(gate[field]) then return true end
    end
    return (tonumber(gate.page_hint or gate.page) or 0) > (tonumber(first.page_hint or first.page) or 0)
end

-- `rela` holds every word used for a link, "Rival / Ally". `asso.aspects` says where each of them
-- was read: { text, visible_from, unknown, kept, changes }. Without it, the words of later chapters would show
-- as soon as the first one does. `more`: words with their places, to add to what is known.
-- `changes`: where the word stopped being true, and where it was again.
-- known: a change as it was kept, with its reason and whether the reader made it
local function add_change(aspect, gate, ended, known)
    if not gate then return end
    local list, at, before = {}, 1, nil
    for i, change in ipairs(aspect.changes or {}) do
        list[i] = change
        if not is_later(change.gate, gate) then at, before = i + 1, change end
    end
    if before and (before.ended or false) == ended or not before and not ended then return end
    -- Said again in the very chapter that ends it: it has ended
    if before and not ended and not is_later(gate, before.gate) then return end
    -- The reader ended it here: what a scan says of this same chapter does not bring it back
    if before and not ended and before.reader and before.gate.book_index == gate.book_index and before.gate.chapter_index == gate.chapter_index then return end
    known = known or {}
    table.insert(list, at, { gate = copy_gate(gate), ended = ended, note = known.note, quote = known.quote, reader = known.reader })
    -- Two that say the same one after the other: the first is enough
    for i = #list, 2, -1 do if list[i].ended == list[i - 1].ended then table.remove(list, i) end end
    aspect.changes = list
end

local function date_aspects(graph, asso, more)
    local parts = RelationText.parts(asso.rela)
    if #parts < 2 and not more and not (asso.aspects and asso.aspects[1] and asso.aspects[1].changes) then
        local only = asso.aspects and asso.aspects[1]
        asso.aspects = only and only.kept and { { text = asso.rela, kept = true } } or nil
        return
    end
    local pair = graph.pair_labels and graph.pair_labels[pair_key(asso.from, asso.to)]
    local out = {}
    local written = {}
    for _, text in ipairs(parts) do written[norm(text)] = true end
    -- "rival" and "enemy" say the same, yet one may take the place of the other
    local function is_about(aspect, text)
        if written[norm(aspect.text)] then return norm(aspect.text) == norm(text) end
        return same_word(aspect.text, text)
    end
    for index, text in ipairs(parts) do
        local entry
        local changes, said = {}, {}
        for _, source in ipairs({ asso.aspects or {}, more or {} }) do
            for _, aspect in ipairs(source) do
                if is_about(aspect, text) then
                    for _, change in ipairs(aspect.changes or {}) do changes[#changes + 1] = change end
                    if not aspect.unknown and not aspect.kept then said[#said + 1] = aspect.visible_from end
                    if not entry then
                        entry = { text = text, visible_from = copy_gate(aspect.visible_from), unknown = aspect.unknown, kept = aspect.kept,
                            note = aspect.note, quote = aspect.quote, reader = aspect.reader }
                    elseif aspect.kept then
                        entry.kept, entry.unknown = true, nil
                    elseif not aspect.unknown then
                        entry.visible_from = entry.unknown and copy_gate(aspect.visible_from) or earlier_gate(entry.visible_from, aspect.visible_from)
                        entry.unknown = nil
                    end
                end
            end
        end
        if not entry and not asso.aspects then
            -- Joined by an older version, which kept the first place only. The text of the pair
            -- often still knows where each word comes from.
            for _, aspect in ipairs(pair and pair.aspects or {}) do
                if same_word(aspect.text, text) and aspect.visible_from then
                    entry = { text = text, visible_from = copy_gate(aspect.visible_from) }
                    break
                end
            end
        end
        if not entry then
            entry = { text = text, visible_from = copy_gate(asso.visible_from), unknown = index > 1 or nil }
        end
        if #changes > 0 then
            for _, ended in ipairs({ true, false }) do
                for _, change in ipairs(changes) do if (change.ended or false) == ended then add_change(entry, change.gate, ended, change) end end
            end
            for _, gate in ipairs(said) do add_change(entry, gate, false) end
        end
        out[#out + 1] = entry
    end
    asso.aspects = out
end

local function words_of(asso)
    if asso.aspects then return asso.aspects end
    local out = {}
    for index, text in ipairs(RelationText.parts(asso.rela)) do
        out[index] = { text = text, visible_from = asso.visible_from }
    end
    return out
end

local function of_pair(asso, a, b) return asso.from == a and asso.to == b or asso.from == b and asso.to == a end

-- Is this one of the words of the pair that are no longer true here?
local function has_ended(graph, a, b, text, reached)
    if not present(text) then return false end
    local ended = false
    for _, asso in ipairs(graph and graph.associations or {}) do
        if of_pair(asso, a, b) then
            for _, aspect in ipairs(asso.aspects or {}) do
                if same_word(aspect.text, text) then
                    if not RelationText.holds(aspect, reached) then ended = true
                    -- Another word for the same, still true
                    elseif aspect.kept or not aspect.visible_from or reached(aspect.visible_from) then return false end
                end
            end
        end
    end
    return ended
end

-- What the chapter at `gate` ends between these two: `ends`, words as the notes give them. Never what the
-- reader wrote, nor a family tie. word_of(from, to): what they are now, said on each side that lost a word.
function SeriesGraph:endWords(graph, a, b, ends, gate, word_of)
    if type(ends) ~= "table" then ends = { ends } end
    local wanted, left, count = {}, {}, 0
    for _, text in ipairs(ends) do
        for _, part in ipairs(type(text) == "string" and RelationText.parts(text) or {}) do
            if not (same_word(part, word_of(a, b) or "") or same_word(part, word_of(b, a) or "")) then wanted[#wanted + 1] = part end
        end
    end
    if #wanted == 0 or not gate then return 0 end
    local function is_wanted(text)
        local meaning = RelationText.meaning(text)
        for _, part in ipairs(wanted) do
            if same_word(part, text) or meaning and meaning == RelationText.meaning(part) then return true end
        end
        return false
    end
    for _, asso in ipairs(graph.associations or {}) do
        if of_pair(asso, a, b) then
            local words, touched = {}, false
            -- The word for the two together is often the only one: it becomes a word of the link, which can end
            local both = asso.between_label
            if present(both) and is_wanted(both) and not RelationLabels.isKinship(both) then
                local there = false
                for _, aspect in ipairs(words_of(asso)) do if same_word(aspect.text, both) then there = true end end
                if not there then
                    local more = words_of(asso)
                    more[#more + 1] = { text = both, visible_from = copy_gate(asso.visible_from) }
                    asso.rela, asso.aspects = asso.rela .. " / " .. both, more
                end
            end
            for i, aspect in ipairs(words_of(asso)) do
                local kin = RelationLabels.isKinship(aspect.text)
                words[i] = aspect
                -- "former ally" holds the word "ally": what they are now does not end
                local is_new = same_word(aspect.text, word_of(asso.from, asso.to) or "")
                if not aspect.kept and not kin and not is_new and not is_later(aspect.visible_from, gate) and is_wanted(aspect.text) then
                    add_change(aspect, gate, true)
                    touched, count = true, count + 1
                end
            end
            if touched then asso.aspects, left[#left + 1] = words, asso end
        end
    end
    for _, asso in ipairs(left) do
        local word = word_of(asso.from, asso.to)
        if word then self:addAssociation(graph, asso.from, asso.to, word, nil, { visible_from = gate }) end
    end
    return count
end

-- The words of a link that hold at this place, all of them, for the notes the AI is given
function SeriesGraph:standingWords(asso, ctx)
    local out = {}
    for _, aspect in ipairs(words_of(asso)) do
        if RelationText.holds(aspect, function(gate) return self:isGateVisible(gate, ctx) end) then out[#out + 1] = aspect.text end
    end
    local both, there = asso.between_label, not present(asso.between_label)
    for _, aspect in ipairs(words_of(asso)) do if same_word(aspect.text, both) then there = true end end
    if not there then out[#out + 1] = both end
    return #out > 0 and table.concat(out, " / ") or nil
end

-- What the reader sees of a link here: its text, and what the other person is in return. Nil when all of it has ended.
function SeriesGraph:linkText(graph, asso, ctx)
    local function reached(gate) return self:isGateVisible(gate, ctx or {}) end
    local function text_of(link)
        local words = words_of(link)
        local label = RelationText.short(words, { reached = reached, holder = graph.people and graph.people[link.from] })
        if label then return label end
        for _, aspect in ipairs(words) do if RelationText.holds(aspect, reached) then return aspect.text end end
        if #words == 0 then return link.rela end
    end
    local back
    if present(asso.to_role) then
        for _, other in ipairs(graph.associations or {}) do
            if other.from == asso.to and other.to == asso.from and reached(other.visible_from) then
                back = text_of(other)
                break
            end
        end
        if not back and has_ended(graph, asso.from, asso.to, asso.to_role, reached) then back = text_of(asso) end
        back = back or RelationText.short({ { text = asso.to_role } }, { holder = graph.people and graph.people[asso.to] }) or asso.to_role
    end
    return text_of(asso), back
end

-- Whether `text`, as shown on a screen, stands for this link. A screen shows some of its words only.
function SeriesGraph:linkSays(asso, text)
    if not present(text) then return false end
    if norm(asso.rela) == norm(text) then return true end
    local all = " " .. norm(asso.rela):gsub("[/,;]", " ") .. " "
    for _, part in ipairs(RelationText.parts(text)) do
        if not all:find(" " .. norm(part) .. " ", 1, true) then return false end
    end
    return true
end

function SeriesGraph:addAssociation(graph, from_id, to_id, rela, note, ctx)
    if not graph or not from_id or not to_id or from_id == to_id then return nil end
    if not graph.people[from_id] or not graph.people[to_id] then return nil end
    local lang = self:relationLanguage(graph, ctx)
    local from_person = graph.people[from_id]
    rela = present(rela) and trim(rela) or (lang and RelationLabels.associatedLabel(lang) or "Associated")
    if lang then
        rela = RelationLabels.localize(rela, lang, from_person and from_person.sex) or rela
    end
    local label = ctx and present(ctx.label) and trim(ctx.label) or nil
    if label and lang then
        label = RelationLabels.localize(label, lang, from_person and from_person.sex) or label
    end
    graph.associations = graph.associations or {}
    local gate = ctx and (copy_gate(ctx.visible_from) or (ctx.book_index and { book_index = ctx.book_index, chapter_index = ctx.chapter_index })) or nil
    local by_reader = graph.edited_pairs ~= nil and graph.edited_pairs.open == pair_key(from_id, to_id)
    for _, asso in ipairs(graph.associations) do
        if asso.from == from_id and asso.to == to_id and (norm(asso.rela) == norm(rela) or RelationLabels.sameRole(asso.rela, rela)) then
            -- The note of a later chapter would tell it to someone who has only read the first one
            if present(note) and (by_reader or not present(asso.note) or not is_later(gate, asso.visible_from)) then asso.note = trim(note) end
            if by_reader then
                asso.aspects, asso.own_words = { { text = asso.rela, kept = true } }, nil
            elseif asso.aspects and gate then
                local said = {}
                for _, text in ipairs(RelationText.parts(rela)) do said[#said + 1] = { text = text, visible_from = gate } end
                date_aspects(graph, asso, said)
            end
            if present(label) then asso.label = label end
            if lang and RelationLabels.needsLanguage(asso.rela, lang) then asso.rela = rela end
            return asso
        end
    end
    local asso = {
        from = from_id,
        to = to_id,
        rela = rela,
        label = label,
        note = present(note) and trim(note) or nil,
        aspects = by_reader and { { text = rela, kept = true } }
            or ctx and ctx.undated and { { text = rela, visible_from = copy_gate(gate), unknown = true } } or nil,
        visible_from = gate,
        quote = ctx and present(ctx.quote) and trim(ctx.quote) or nil,
    }
    table.insert(graph.associations, asso)
    return asso
end

local function relation_ctx(base_ctx, item)
    local ctx = {}
    if type(base_ctx) == "table" then
        for k, v in pairs(base_ctx) do ctx[k] = v end
    end
    if type(item) == "table" then
        if type(item.visible_from) == "table" then
            ctx.visible_from = copy_gate(item.visible_from)
            if ctx.visible_from and not tonumber(ctx.visible_from.book_index) and tonumber(base_ctx and base_ctx.book_index) then
                ctx.visible_from.book_index = tonumber(base_ctx.book_index)
            end
        elseif item.book_index or item.chapter_index then
            ctx.visible_from = copy_gate({
                book_index = item.book_index,
                chapter_index = item.chapter_index,
                page_hint = item.page_hint or item.page,
            })
        end
        ctx.undated = item.undated
        if present(item.quote) then ctx.quote = trim(item.quote) end
        if present(item.note) then ctx.note = trim(item.note) end
        if present(item.label) then ctx.label = trim(item.label) end
    end
    return ctx
end

-- The reader decided how these two are linked, here or on the website. The books are fed
-- into the graph again and again: what they say up to this chapter no longer changes the
-- pair, and the label made from the old links goes. Later chapters still can.
function SeriesGraph:markPairEdited(graph, a, b, keep_label)
    local key = pair_key(a, b)
    graph.edited_pairs = graph.edited_pairs or {}
    graph.edited_pairs[key] = {
        book_index = tonumber(graph.built_book), chapter_index = tonumber(graph.built_chapter),
    }
    if graph.pair_labels and not keep_label then graph.pair_labels[key] = nil end
end

local function pair_settled(graph, a, b, item, ctx)
    local edit = graph.edited_pairs and graph.edited_pairs[pair_key(a, b)]
    if not edit or graph.edited_pairs.open == pair_key(a, b) or ctx.reader_request then return false end
    local gate = type(item.visible_from) == "table" and item.visible_from or item
    local book, chapter = tonumber(gate.book_index) or tonumber(ctx.book_index), tonumber(gate.chapter_index)
    if book and edit.book_index and book ~= edit.book_index then return book < edit.book_index end
    return not (chapter and edit.chapter_index and chapter > edit.chapter_index)
end

local function split_pair_label(label)
    local parts = {}
    for part in tostring(label or ""):gmatch("[^/]+") do
        local text = trim(part)
        if text ~= "" then table.insert(parts, text) end
    end
    return parts
end

function SeriesGraph:mergePairLabel(graph, a_id, b_id, label, ctx, is_between)
    if not graph or not a_id or not b_id or a_id == b_id then return nil end
    local parts = split_pair_label(label)
    if #parts == 0 then return nil end
    graph.pair_labels = graph.pair_labels or {}
    local key = pair_key(a_id, b_id)
    local left, right = a_id, b_id
    if tostring(left) > tostring(right) then left, right = right, left end
    local entry = graph.pair_labels[key]
    if not entry then
        entry = { a = left, b = right, aspects = {} }
        graph.pair_labels[key] = entry
    end
    entry.aspects = entry.aspects or {}
    if is_between and present(label) then
        entry.between = trim(label)
    end
    local gate = nil
    if type(ctx) == "table" then
        gate = copy_gate(ctx.visible_from)
        if not gate and ctx.book_index then
            gate = { book_index = ctx.book_index, chapter_index = ctx.chapter_index }
        end
    end
    local lang = (ctx and ctx.language) or graph.pair_language
    for _, text in ipairs(parts) do
        if lang then text = RelationLabels.localize(text, lang) or text end
        local found = nil
        for _, aspect in ipairs(entry.aspects) do
            if norm(aspect.text) == norm(text) or RelationLabels.sameRole(aspect.text, text) then
                found = aspect
                break
            end
        end
        if found then
            if not (type(ctx) == "table" and ctx.made) then found.made = nil end
            if gate then
                found.visible_from = earlier_gate(found.visible_from, gate) or found.visible_from or copy_gate(gate)
            end
        else
            table.insert(entry.aspects, {
                text = text,
                visible_from = gate and copy_gate(gate) or nil,
                made = type(ctx) == "table" and ctx.made or nil, -- worked out from the links: never stored
            })
        end
    end
    return entry
end

function SeriesGraph:pairLabelAt(entry, ctx, graph)
    if type(entry) ~= "table" then return nil end
    local function reached(gate) return self:isGateVisible(gate, ctx or {}) end
    local aspects = {}
    for _, aspect in ipairs(entry.aspects or {}) do
        if not has_ended(graph, entry.a, entry.b, aspect.text, reached) then aspects[#aspects + 1] = aspect end
    end
    return RelationText.short(aspects, { pair = true, reached = reached })
end

-- The word that unites the two, unless the story has ended it: then the one that took its place, if any
function SeriesGraph:betweenAt(graph, asso, ctx)
    local between = asso and asso.between_label
    if not present(between) then return nil end
    if not has_ended(graph, asso.from, asso.to, between, function(gate) return self:isGateVisible(gate, ctx or {}) end) then return between end
    return self:pairLabelAt(graph.pair_labels and graph.pair_labels[pair_key(asso.from, asso.to)], ctx, graph)
end

local function fam_type(raw)
    raw = norm(raw or "")
    if raw == "spouse" or raw == "marriage" or raw == "married" or raw == "wife" or raw == "husband"
        or raw == "epoux" or raw == "épouse" or raw == "epouse" or raw == "conjoint"
        or raw == "married" or raw == "mari" or raw == "femme" or raw == "esposo" or raw == "esposa"
        or raw == "marido" or raw == "marito" or raw == "moglie" or raw == "ehemann" or raw == "ehefrau" then
        return "spouse"
    end
    if raw == "parent" or raw == "father" or raw == "mother" or raw == "père" or raw == "pere"
        or raw == "mère" or raw == "mere" then
        return "parent"
    end
    if raw == "child" or raw == "son" or raw == "daughter" or raw == "fils" or raw == "fille" then
        return "child"
    end
    if raw == "sibling" or raw == "brother" or raw == "sister" or raw == "frère" or raw == "frere"
        or raw == "soeur" or raw == "sœur" then
        return "sibling"
    end
    if raw == "grandparent" or raw == "grandmother" or raw == "grandfather"
        or raw == "grand-mere" or raw == "grand mere" or raw == "grand-pere" or raw == "grand pere"
        or raw == "grandmere" or raw == "grandpere" or raw == "grand-parent" or raw == "grand parent" then
        return "grandparent"
    end
    if raw == "grandchild" or raw == "granddaughter" or raw == "grandson"
        or raw == "petite-fille" or raw == "petit-fils" or raw == "petite fille" or raw == "petit fils"
        or raw == "petit-enfant" or raw == "petit enfant" then
        return "grandchild"
    end
    if raw == "uncle" or raw == "oncle" then return "uncle" end
    if raw == "aunt" or raw == "tante" then return "aunt" end
    if raw == "niece" or raw == "nièce" then return "niece" end
    if raw == "nephew" or raw == "neveu" then return "nephew" end
    if raw == "cousin" or raw == "cousine" then return "cousin" end
    return nil
end

local KINSHIP_ASSO = {
    grandparent = "Grandparent",
    grandchild = "Grandchild",
    uncle = "Uncle",
    aunt = "Aunt",
    niece = "Niece",
    nephew = "Nephew",
    cousin = "Cousin",
}

local function kinship_asso_role(raw)
    local kind = fam_type(raw)
    if kind and KINSHIP_ASSO[kind] then return kind end
    return nil
end

local KINSHIP_INVERSE = {
    grandparent = "grandchild",
    grandchild = "grandparent",
    uncle = "niece",
    aunt = "niece",
    niece = "uncle",
    nephew = "uncle",
    cousin = "cousin",
}

-- Identity of one recorded link, used in graph.deleted_relationships so that a
-- link the reader removed is not brought back by the next rebuild.
-- parent: a is the parent. Other family kinds read the same from both sides.
local function family_link_key(kind, a, b)
    a, b = tostring(a), tostring(b)
    if kind ~= "parent" and b < a then a, b = b, a end
    return a .. "|" .. b .. "|" .. kind
end

local function association_link_key(from_id, to_id, rela)
    local kinship = kinship_asso_role(rela)
    if not kinship then
        return tostring(from_id) .. "|" .. tostring(to_id) .. "|asso:" .. norm(rela or "")
    end
    if kinship == "cousin" then return family_link_key("cousin", from_id, to_id) end
    -- Always written from the elder's side: a's niece b and b's uncle a are one link.
    if kinship == "grandchild" or kinship == "niece" or kinship == "nephew" then
        kinship, from_id, to_id = KINSHIP_INVERSE[kinship], to_id, from_id
    end
    if kinship == "aunt" then kinship = "uncle" end
    return tostring(from_id) .. "|" .. tostring(to_id) .. "|" .. kinship
end

local function link_removed(graph, key)
    return graph.deleted_relationships ~= nil and graph.deleted_relationships[key] == true
end

local GENERIC_KINSHIP_NAMES = {
    ["la reine"] = true, ["le roi"] = true, ["the queen"] = true, ["the king"] = true,
    ["la reine mere"] = true, ["the queen mother"] = true, ["madame"] = true,
}

local KINSHIP_ALIAS_BLOCK = {
    fils = true, fille = true, pere = true, mere = true, epouse = true, epoux = true,
    frere = true, soeur = true, oncle = true, niece = true, neveu = true, veuve = true,
}

-- Drop a stored parent link when the child's own sheet names a different parent.
-- Book caches often store a chapter gate without the volume number.
-- A chapter 14 gate must not be compared with chapter 3 of a later volume.
function SeriesGraph:repairRelationBookGates(graph)
    if not graph or type(graph.people) ~= "table" then return 0 end
    local fixed = 0
    local function book_of(id)
        local person = id and graph.people[id]
        return person and person.visible_from and tonumber(person.visible_from.book_index)
    end
    local function stamp(gate, ids)
        if type(gate) ~= "table" or tonumber(gate.book_index) then return end
        local book
        for _, id in ipairs(ids or {}) do
            local known = book_of(id)
            if known and (not book or known < book) then book = known end
        end
        if book then
            gate.book_index = book
            fixed = fixed + 1
        end
    end
    for _, asso in ipairs(graph.associations or {}) do
        stamp(asso.visible_from, { asso.from, asso.to })
    end
    for _, fam in utils.sortedPairs(graph.families or {}) do
        local ids = {}
        if fam.husb then table.insert(ids, fam.husb) end
        if fam.wife then table.insert(ids, fam.wife) end
        for _, child in ipairs(fam.children or {}) do
            local cid = self:childId(child)
            if cid then table.insert(ids, cid) end
        end
        stamp(fam.visible_from, ids)
        for _, child in ipairs(fam.children or {}) do
            if type(child) == "table" then stamp(child.visible_from, ids) end
        end
    end
    return fixed
end

local function roles_same(a, b)
    local left, right = norm(a), norm(b)
    if left == right then return true end
    if left == "" or right == "" then return false end
    if RelationLabels.sameRole(a, b) then return true end
    if left .. "e" == right or right .. "e" == left then return true end
    if left .. "s" == right or right .. "s" == left then return true end
    return false
end

local function split_role_pair(text)
    text = trim(text or "")
    local left, right = text:match("^(.-)%s+et%s+(.+)$")
    if not left then left, right = text:match("^(.-)%s+and%s+(.+)$") end
    if not left or not right then return nil end
    left, right = trim(left), trim(right)
    if left == "" or right == "" or roles_same(left, right) then return nil end
    local function short(part)
        local words = 0
        for _ in part:gmatch("%S+") do words = words + 1 end
        return #part <= 28 and words <= 3
    end
    if not short(left) or not short(right) then return nil end
    return left, right
end

local function person_role_text(person)
    if not person then return "" end
    return norm(table.concat({
        person.occupation or "",
        person.role or "",
        person.name or "",
    }, " "))
end

local function role_mentioned(person, role)
    local needle = norm(role)
    if needle == "" then return false end
    return person_role_text(person):find(needle, 1, true) ~= nil
end

local function copy_association(asso)
    local copy = {}
    for key, value in pairs(asso or {}) do copy[key] = value end
    return copy
end

local function split_role_aspects(rela)
    local parts = {}
    for part in tostring(rela or ""):gmatch("[^/]+") do
        local text = trim(part)
        if text ~= "" then table.insert(parts, text) end
    end
    return parts
end

local function join_role_aspects(parts)
    local seen, out = {}, {}
    for _, part in ipairs(parts or {}) do
        local key = norm(part)
        if key ~= "" and not seen[key] then
            seen[key] = true
            table.insert(out, part)
        end
    end
    return table.concat(out, " / ")
end

local function collapse_gendered_aspects(parts)
    local used, out = {}, {}
    for index, part in ipairs(parts or {}) do
        if not used[index] then
            local mate = nil
            for other = index + 1, #parts do
                if not used[other] and roles_same(part, parts[other]) and norm(part) ~= norm(parts[other]) then
                    mate = other
                    break
                end
            end
            used[index] = true
            if mate then
                used[mate] = true
                local shorter = #norm(parts[mate]) < #norm(part) and parts[mate] or part
                if not norm(shorter):match("s$") then shorter = shorter .. "s" end
                table.insert(out, shorter)
            else
                table.insert(out, part)
            end
        end
    end
    return join_role_aspects(out)
end

local function family_pair_phrase(kind, left, right, lang)
    local fr = lang == "fr"
    local a = left and (left.sex or mapSex(left.gender)) or nil
    local b = right and (right.sex or mapSex(right.gender)) or nil
    if kind == "sibling" then
        if a == "M" and b == "M" then return fr and "frères" or "brothers" end
        if a == "F" and b == "F" then return fr and "sœurs" or "sisters" end
        return fr and "frère et sœur" or "siblings"
    end
    if kind == "spouse" then
        if a and b and a ~= b then return fr and "mari et femme" or "husband and wife" end
        if a == "F" and b == "F" then return fr and "épouses" or "wives" end
        return fr and "époux" or "spouses"
    end
    if kind == "parent" then
        if a == "M" and b == "M" then return fr and "père et fils" or "father and son" end
        if a == "M" and b == "F" then return fr and "père et fille" or "father and daughter" end
        if a == "F" and b == "M" then return fr and "mère et fils" or "mother and son" end
        if a == "F" and b == "F" then return fr and "mère et fille" or "mother and daughter" end
        return fr and "parent et enfant" or "parent and child"
    end
    return nil
end

function SeriesGraph:relationLanguage(graph, ctx)
    ctx = ctx or {}
    local lang = ctx.language or (graph and graph.pair_language)
    if type(lang) ~= "string" or lang == "" then return nil end
    return RelationLabels.normalizeLang(lang)
end

function SeriesGraph:relocalizeRelationLabels(graph, lang)
    if not graph then return 0 end
    lang = lang or graph.pair_language
    if type(lang) ~= "string" or lang == "" then return 0 end
    lang = RelationLabels.normalizeLang(lang)
    graph.pair_language = lang
    local changed = 0
    local function rewrite(text, sex)
        if not present(text) then return text, false end
        local next_text = RelationLabels.localize(text, lang, sex)
        if next_text ~= text then return next_text, true end
        return text, false
    end
    for _, asso in ipairs(graph.associations or {}) do
        local from_person = graph.people and graph.people[asso.from]
        local to_person = graph.people and graph.people[asso.to]
        local next_rela, rela_changed = rewrite(asso.rela, from_person and from_person.sex)
        if rela_changed then
            asso.rela = next_rela
            changed = changed + 1
        end
        local next_label, label_changed = rewrite(asso.label, from_person and from_person.sex)
        if label_changed then
            asso.label = next_label
            changed = changed + 1
        end
        local next_reciprocal, reciprocal_changed = rewrite(asso.reciprocal, to_person and to_person.sex)
        if reciprocal_changed then
            asso.reciprocal = next_reciprocal
            changed = changed + 1
        end
    end
    local links_of = {}
    for _, asso in ipairs(graph.associations or {}) do
        local key = pair_key(asso.from, asso.to)
        links_of[key] = links_of[key] or {}
        table.insert(links_of[key], asso)
    end
    for _, entry in utils.sortedPairs(graph.pair_labels or {}) do
        local sex = nil
        for _, asso in ipairs(entry.a and entry.b and links_of[pair_key(entry.a, entry.b)] or {}) do
            local holder = graph.people and graph.people[asso.from]
            if holder and holder.sex then sex = holder.sex end
            if kinship_asso_role(asso.rela) then break end
        end
        local kept, seen = {}, {}
        for _, aspect in ipairs(entry.aspects or {}) do
            local next_text, aspect_changed = rewrite(aspect.text, sex)
            if aspect_changed then
                aspect.text = next_text
                changed = changed + 1
            end
            local stamp = norm(aspect.text)
            if stamp ~= "" and not seen[stamp] then
                seen[stamp] = true
                table.insert(kept, aspect)
            elseif stamp ~= "" then
                changed = changed + 1
            end
        end
        entry.aspects = kept
    end
    return changed
end

-- Labels made here from the families. Never stored: see xray_tree.lua.
SeriesGraph.FAMILY_PHRASES = {
        "frères", "sœurs", "frère et sœur", "brothers", "sisters", "siblings",
        "mari et femme", "husband and wife", "épouses", "wives", "époux", "spouses",
        "père et fils", "père et fille", "mère et fils", "mère et fille", "parent et enfant",
        "father and son", "father and daughter", "mother and son", "mother and daughter", "parent and child",
}

function SeriesGraph.isFamilyPhrase(text)
    for _, phrase in ipairs(SeriesGraph.FAMILY_PHRASES) do if norm(phrase) == norm(text) then return true end end
    return false
end

function SeriesGraph:ensurePairLabels(graph, ctx)
    if not graph then return 0 end
    ctx = ctx or {}
    local lang = ctx.language or graph.pair_language or "fr"
    if ctx.language then
        graph.pair_language = ctx.language
    end
    if graph.pair_language then
        self:relocalizeRelationLabels(graph, graph.pair_language)
    end
    local added = 0
    local function remember(a_id, b_id, label, gate)
        if not a_id or not b_id or not present(label) then return end
        local key = pair_key(a_id, b_id)
        local before = graph.pair_labels and graph.pair_labels[key]
        self:mergePairLabel(graph, a_id, b_id, label, { visible_from = gate, made = true })
        if not before then added = added + 1 end
    end
    local family_phrases = {}
    for _, phrase in ipairs(SeriesGraph.FAMILY_PHRASES) do
        family_phrases[norm(phrase)] = true
    end
    for _, entry in utils.sortedPairs(graph.pair_labels or {}) do
        local kept_aspects = {}
        for _, aspect in ipairs(entry.aspects or {}) do
            if not family_phrases[norm(aspect.text)] then
                table.insert(kept_aspects, aspect)
            end
        end
        entry.aspects = kept_aspects
    end
    local family_choice = {}
    local function note_family(a_id, b_id, kind, phrase, gate)
        if not a_id or not b_id or not present(phrase) then return end
        local key = pair_key(a_id, b_id)
        local current = family_choice[key]
        local rank = ({ sibling = 3, spouse = 2, parent = 1 })[kind] or 0
        if not current or rank > current.rank then
            family_choice[key] = { a = a_id, b = b_id, phrase = phrase, gate = gate, rank = rank }
        elseif current and rank == current.rank then
            current.gate = earlier_gate(current.gate, gate) or current.gate or gate
        end
    end
    for _, fam in utils.sortedPairs(graph.families or {}) do
        if fam.husb and fam.wife then
            note_family(fam.husb, fam.wife, "spouse", family_pair_phrase("spouse", graph.people[fam.husb], graph.people[fam.wife], lang), fam.visible_from)
        end
        local children = {}
        for _, child in ipairs(fam.children or {}) do
            local cid = self:childId(child)
            if cid then
                table.insert(children, { id = cid, gate = type(child) == "table" and child.visible_from or fam.visible_from })
                if fam.husb then
                    note_family(fam.husb, cid, "parent", family_pair_phrase("parent", graph.people[fam.husb], graph.people[cid], lang), children[#children].gate)
                end
                if fam.wife then
                    note_family(fam.wife, cid, "parent", family_pair_phrase("parent", graph.people[fam.wife], graph.people[cid], lang), children[#children].gate)
                end
            end
        end
        for i = 1, #children do
            for j = i + 1, #children do
                note_family(children[i].id, children[j].id, "sibling", family_pair_phrase("sibling", graph.people[children[i].id], graph.people[children[j].id], lang), earlier_gate(children[i].gate, children[j].gate) or children[i].gate or children[j].gate)
            end
        end
    end
    for _, choice in utils.sortedPairs(family_choice) do
        remember(choice.a, choice.b, choice.phrase, choice.gate)
    end
    local by_pair = {}
    for _, asso in ipairs(graph.associations or {}) do
        local key = pair_key(asso.from, asso.to)
        by_pair[key] = by_pair[key] or {}
        table.insert(by_pair[key], asso)
    end
    for _, group in utils.sortedPairs(by_pair) do
        local directed = false
        for i = 1, #group do
            for j = i + 1, #group do
                local same_way = group[i].from == group[j].from and group[i].to == group[j].to
                if not same_way and not roles_same(group[i].rela, group[j].rela) then directed = true end
            end
        end
        if not directed and group[1] then
            local key = pair_key(group[1].from, group[1].to)
            local existing = graph.pair_labels and graph.pair_labels[key]
            local existing_label = existing and self:pairLabelAt(existing, { full_book = true }) or nil
            local family_only = existing_label and family_phrases[norm(existing_label)]
            if not existing_label or family_only then
                local aspects = {}
                local gate = nil
                for _, asso in ipairs(group) do
                    for _, part in ipairs(split_role_aspects(asso.rela)) do table.insert(aspects, part) end
                    gate = earlier_gate(gate, asso.visible_from) or gate or asso.visible_from
                end
                local label = collapse_gendered_aspects(aspects)
                if present(label) then
                    remember(group[1].from, group[1].to, label, gate)
                end
            end
        end
    end
    return added
end

-- One stored link when both directions name the same relation.
-- Two directed links only when each person has a different role.
function SeriesGraph:normalizeAssociations(graph)
    if not graph or type(graph.associations) ~= "table" then return 0 end
    local rewritten = {}
    for _, asso in ipairs(graph.associations) do
        local reciprocal = present(asso.reciprocal) and trim(asso.reciprocal) or nil
        local left, right = split_role_pair(asso.rela)
        if left and right and not reciprocal then
            local from_person = graph.people[asso.from]
            local to_person = graph.people[asso.to]
            local from_role, to_role = left, right
            if role_mentioned(from_person, right) or role_mentioned(to_person, left) then
                from_role, to_role = right, left
            end
            if role_mentioned(from_person, from_role) or role_mentioned(to_person, to_role) then
                local forward = copy_association(asso)
                forward.rela = from_role
                forward.reciprocal = nil
                local reverse = copy_association(asso)
                reverse.from, reverse.to = asso.to, asso.from
                reverse.rela = to_role
                reverse.reciprocal = nil
                table.insert(rewritten, forward)
                table.insert(rewritten, reverse)
            else
                local joined = copy_association(asso)
                joined.rela = left .. " / " .. right
                joined.reciprocal = nil
                table.insert(rewritten, joined)
                self:mergePairLabel(graph, asso.from, asso.to, joined.rela, {
                    visible_from = asso.visible_from,
                    quote = asso.quote,
                })
            end
        else
            local forward = copy_association(asso)
            forward.reciprocal = nil
            table.insert(rewritten, forward)
            if reciprocal and not roles_same(asso.rela, reciprocal) then
                local reverse = copy_association(asso)
                reverse.from, reverse.to = asso.to, asso.from
                reverse.rela = reciprocal
                reverse.reciprocal = nil
                table.insert(rewritten, reverse)
            end
        end
    end

    local by_pair = {}
    for _, asso in ipairs(rewritten) do
        if asso.from and asso.to and asso.from ~= asso.to and graph.people[asso.from] and graph.people[asso.to] then
            local key = pair_key(asso.from, asso.to)
            by_pair[key] = by_pair[key] or {}
            table.insert(by_pair[key], asso)
        end
    end
    local kept = {}
    local changed = 0
    for _, group in utils.sortedPairs(by_pair) do
        local by_way = {}
        for _, asso in ipairs(group) do
            local way = tostring(asso.from) .. ">" .. tostring(asso.to)
            local bucket = by_way[way]
            if not bucket then
                bucket = copy_association(asso)
                bucket.rela = join_role_aspects(split_role_aspects(asso.rela))
                if not bucket.aspects and #split_role_aspects(bucket.rela) > 1 then date_aspects(graph, bucket) end
                by_way[way] = bucket
            else
                local said = words_of(bucket)
                for _, aspect in ipairs(words_of(asso)) do table.insert(said, aspect) end
                bucket.rela = join_role_aspects(split_role_aspects(bucket.rela .. " / " .. tostring(asso.rela or "")))
                bucket.aspects = {}
                date_aspects(graph, bucket, said)
                if present(bucket.from_role) then bucket.from_role = bucket.rela end
                if present(asso.label) and not present(bucket.label) then bucket.label = asso.label end
                if asso.visible_from then
                    bucket.visible_from = earlier_gate(bucket.visible_from, asso.visible_from) or bucket.visible_from
                end
                changed = changed + 1
            end
        end
        local ways = {}
        for _, asso in utils.sortedPairs(by_way) do table.insert(ways, asso) end
        local directed = false
        if #ways >= 2 and not roles_same(ways[1].rela, ways[2].rela) then
            directed = true
        end
        if directed then
            for _, asso in ipairs(ways) do table.insert(kept, asso) end
        else
            local best = ways[1]
            for i = 2, #ways do
                if present(ways[i].label) and not present(best.label) then best = ways[i] end
            end
            if best then
                local aspects, said = {}, {}
                for _, asso in ipairs(ways) do
                    for _, part in ipairs(split_role_aspects(asso.rela)) do
                        table.insert(aspects, part)
                    end
                    for _, aspect in ipairs(words_of(asso)) do table.insert(said, aspect) end
                end
                best.rela = collapse_gendered_aspects(aspects)
                if #ways > 1 then best.aspects, best.own_words = {}, nil end
                date_aspects(graph, best, #ways > 1 and said or nil)
                table.insert(kept, best)
                changed = changed + (#ways - 1)
            end
        end
    end
    if #kept ~= #(graph.associations or {}) then changed = math.max(changed, 1) end
    graph.associations = kept
    self:ensurePairLabels(graph)
    return changed
end

-- Merge AI- or user-supplied relations among people already in the graph.
-- Unknown names are skipped; existing FAM/ASSO links are left unchanged.
local function are_siblings(graph, a, b)
    for _, fam in utils.sortedPairs(graph.families or {}) do
        if familyHasChild(fam, a) and familyHasChild(fam, b) then return true end
    end
    return false
end

-- True when a link given as blood only exists through a marriage already on record:
-- people often call a mother-in-law "mother" or a brother-in-law "brother".
local function blood_claim_is_by_marriage(graph, kind, from_id, to_id)
    local function parent_of_spouse(parent_id, child_id)
        if parents_of_person(graph, child_id)[parent_id] then return false end
        for spouse in utils.sortedPairs(spouse_ids(graph, child_id)) do
            if parents_of_person(graph, spouse)[parent_id] then return true end
        end
        return false
    end
    if kind == "parent" then return parent_of_spouse(from_id, to_id) end
    if kind == "child" then return parent_of_spouse(to_id, from_id) end
    if kind ~= "sibling" or are_siblings(graph, from_id, to_id) then return false end
    for _, pair in ipairs({ { from_id, to_id }, { to_id, from_id } }) do
        for spouse in utils.sortedPairs(spouse_ids(graph, pair[1])) do
            if spouse ~= pair[2] and are_siblings(graph, spouse, pair[2]) then return true end
        end
    end
    return false
end

-- Relatives by marriage are not blood: store them as an association with a role each
-- way. Returns the rewritten item, or nil when `item` is something else.
function SeriesGraph:inLawItem(graph, from_p, to_p, item, ctx)
    local inverse = { parent = "child", child = "parent", sibling = "sibling" }
    local from_kind = RelationLabels.inLawKind(item.type) or RelationLabels.inLawKind(item.rela)
        or RelationLabels.inLawKind(item.from_role)
    if not from_kind then
        local back = RelationLabels.inLawKind(item.to_role) or RelationLabels.inLawKind(item.reciprocal)
        from_kind = back and inverse[back]
    end
    if not from_kind and (RelationLabels.inLawKind(item.between) or RelationLabels.inLawKind(item.label)) == "sibling" then
        from_kind = "sibling"
    end
    if not from_kind then
        local blood = fam_type(item.type or item.role or item.rela)
        if blood and blood_claim_is_by_marriage(graph, blood, from_p.id, to_p.id) then from_kind = blood end
    end
    if not from_kind then return nil end
    local lang = self:relationLanguage(graph, ctx) or "en"
    local copy = {}
    for k, v in pairs(item) do copy[k] = v end
    copy.kind, copy.type, copy.rela, copy.role = "ASSO", "asso", nil, nil
    copy.reciprocal, copy.to_rela, copy.between, copy.label = nil, nil, nil, nil
    local function role(text, kind, person)
        if RelationLabels.inLawKind(text) == kind and not tostring(text):find("_", 1, true) then return text end
        return RelationLabels.inLawLabel(kind, lang, person.sex)
    end
    copy.from_role = role(item.from_role or item.rela or item.type, from_kind, from_p)
    copy.to_role = role(item.to_role or item.reciprocal, inverse[from_kind], to_p)
    return copy
end

-- Spouses are never siblings: drop sibling-only records that say otherwise.
function SeriesGraph:separateSpousesFromSiblings(graph)
    for _, fam in ipairs(self:familyList(graph)) do
        if fam.husb and fam.wife then
            self:unlinkSiblings(graph, fam.husb, fam.wife)
        end
    end
end

function SeriesGraph:mergeAnalyzedRelations(graph, payload, ctx)
    local stats = { added = 0, skipped = 0, duplicates = 0 }
    if not graph or type(payload) ~= "table" then return stats end
    ctx = ctx or {}
    self:relocalizeRelationLabels(graph, self:relationLanguage(graph, ctx))

    local items = payload.relations or payload
    if payload.families or payload.associations then
        items = {}
        for _, fam in ipairs(payload.families or {}) do
            if type(fam) == "table" then
                if fam.husb and fam.wife then
                    table.insert(items, {
                        kind = "FAM", type = "spouse", from = fam.husb, to = fam.wife,
                        quote = fam.quote, note = fam.note, visible_from = fam.visible_from,
                    })
                end
                local parent = fam.husb or fam.wife
                for _, child in ipairs(fam.children or {}) do
                    local cid = type(child) == "table" and (child.id or child.name) or child
                    if parent and cid then
                        table.insert(items, {
                            kind = "FAM", type = "parent", from = parent, to = cid,
                            quote = (type(child) == "table" and child.quote) or fam.quote,
                            visible_from = (type(child) == "table" and child.visible_from) or fam.visible_from,
                        })
                    end
                    if fam.husb and fam.wife and fam.wife ~= parent and cid then
                        table.insert(items, {
                            kind = "FAM", type = "parent", from = fam.wife, to = cid,
                            quote = (type(child) == "table" and child.quote) or fam.quote,
                            visible_from = (type(child) == "table" and child.visible_from) or fam.visible_from,
                        })
                    end
                end
            end
        end
        for _, asso in ipairs(payload.associations or {}) do
            if type(asso) == "table" then
                table.insert(items, {
                    kind = "ASSO", type = "asso", from = asso.from, to = asso.to,
                    rela = asso.rela, note = asso.note, quote = asso.quote,
                    visible_from = asso.visible_from,
                })
            end
        end
    end
    if type(items) ~= "table" then return stats end

    local before_fam = 0
    for _ in utils.sortedPairs(graph.families or {}) do before_fam = before_fam + 1 end
    local before_asso = #(graph.associations or {})

    for _, item in ipairs(items) do
        if type(item) ~= "table" then
            stats.skipped = stats.skipped + 1
        else
            local from_p = self:resolvePersonRef(graph, item.from_id or item.from or item.a or item.husb or item.source)
            local to_p = self:resolvePersonRef(graph, item.to_id or item.to or item.b or item.wife or item.target)
            local hidden = ctx.require_visible and (
                (from_p and not self:isPersonVisible(from_p, ctx))
                or (to_p and not self:isPersonVisible(to_p, ctx))
            )
            if not from_p or not to_p or from_p.id == to_p.id or hidden
                or pair_settled(graph, from_p.id, to_p.id, item, ctx) then
                stats.skipped = stats.skipped + 1
            else
                item = self:inLawItem(graph, from_p, to_p, item, ctx) or item
                local stated_kind = tostring(item.kind or ""):upper() == "ASSO" and "other"
                    or fam_type(item.type or item.role or item.rela) or "other"
                if Corrections.blocks(graph.series_slug, stated_kind, from_p.name, to_p.name, item.from_role or item.rela) then
                    stats.skipped = stats.skipped + 1
                    item = nil
                end
            end
            if item and from_p and to_p and from_p.id ~= to_p.id and not hidden
                and not pair_settled(graph, from_p.id, to_p.id, item, ctx) then
                local kind = tostring(item.kind or item.rel_kind or ""):upper()
                local blood = fam_type(item.type or item.role or item.rela) or kinship_asso_role(item.rela)
                    or fam_type(item.rela)
                local stated = present(item.type) or present(item.rela) or present(item.from_role)
                    or present(item.between) or present(item.label)
                if blood == "sibling" and spouse_ids(graph, from_p.id)[to_p.id] then
                    stats.skipped = stats.skipped + 1
                elseif blood or ((kind == "FAM" or kind == "BLOOD") and not stated) then
                    -- A family type we do not know is kept as an association, never as a marriage.
                    local rel = blood or "spouse"
                    local rel_ctx = relation_ctx(ctx, item)
                    local existed = false
                    local link_key
                    if rel == "child" then
                        link_key = family_link_key("parent", to_p.id, from_p.id)
                    elseif rel == "spouse" or rel == "parent" or rel == "sibling" then
                        link_key = family_link_key(rel, from_p.id, to_p.id)
                    else
                        link_key = association_link_key(from_p.id, to_p.id, rel)
                    end
                    if link_removed(graph, link_key) then
                        rel = nil
                        stats.skipped = stats.skipped + 1
                    elseif rel == "spouse" then
                        existed = self:findFamilyForCouple(graph, from_p.id, to_p.id) ~= nil
                        self:addSpouse(graph, from_p.id, to_p.id, rel_ctx)
                    elseif rel == "parent" then
                        for _, fam in utils.sortedPairs(graph.families or {}) do
                            if familyHasSpouse(fam, from_p.id) and familyHasChild(fam, to_p.id) then
                                existed = true
                                break
                            end
                        end
                        self:addParentChild(graph, from_p.id, to_p.id, rel_ctx)
                    elseif rel == "child" then
                        for _, fam in utils.sortedPairs(graph.families or {}) do
                            if familyHasSpouse(fam, to_p.id) and familyHasChild(fam, from_p.id) then
                                existed = true
                                break
                            end
                        end
                        self:addParentChild(graph, to_p.id, from_p.id, rel_ctx)
                    elseif rel == "sibling" then
                        for _, fam in utils.sortedPairs(graph.families or {}) do
                            if familyHasChild(fam, from_p.id) and familyHasChild(fam, to_p.id) then
                                existed = true
                                break
                            end
                        end
                        self:addSibling(graph, from_p.id, to_p.id, rel_ctx)
                    elseif KINSHIP_ASSO[rel] then
                        local from_id, to_id = from_p.id, to_p.id
                        local lang = self:relationLanguage(graph, ctx)
                        if rel == "grandchild" then
                            from_id, to_id = to_p.id, from_p.id
                        elseif rel == "niece" or rel == "nephew" then
                            from_id, to_id = to_p.id, from_p.id
                        end
                        local holder = graph.people[from_id]
                        local holder_kind = rel
                        if rel == "grandchild" then
                            holder_kind = "grandparent"
                        elseif rel == "niece" or rel == "nephew" or rel == "aunt" then
                            holder_kind = "uncle"
                        end
                        local rela = (lang and RelationLabels.kinshipLabel(holder_kind, lang, holder and holder.sex))
                            or KINSHIP_ASSO[holder_kind] or KINSHIP_ASSO[rel]
                        for _, asso in ipairs(graph.associations or {}) do
                            if ((asso.from == from_id and asso.to == to_id) or (asso.from == to_id and asso.to == from_id))
                                and kinship_asso_role(asso.rela) then
                                existed = true
                                break
                            end
                        end
                        self:addAssociation(graph, from_id, to_id, rela, item.note, rel_ctx)
                    else
                        stats.skipped = stats.skipped + 1
                    end
                    if rel == "spouse" or rel == "parent" or rel == "child" or rel == "sibling" or (rel and KINSHIP_ASSO[rel]) then
                        if existed then
                            stats.duplicates = stats.duplicates + 1
                        else
                            stats.added = stats.added + 1
                        end
                    end
                else
                    local lang = self:relationLanguage(graph, ctx)
                    local between = present(item.between) and trim(item.between) or nil
                    local from_role = present(item.from_role) and trim(item.from_role) or nil
                    local to_role = present(item.to_role) and trim(item.to_role) or nil
                    -- Backward compat: fall back to rela/reciprocal/label if new fields absent
                    if not between and not from_role and not to_role then
                        between = present(item.label) and trim(item.label) or nil
                        from_role = present(item.rela) and trim(item.rela) or (present(item.type) and trim(item.type) or nil)
                        to_role = present(item.reciprocal) and trim(item.reciprocal) or (present(item.to_rela) and trim(item.to_rela) or nil)
                    end
                    local rela = from_role or (present(item.rela) and trim(item.rela) or (present(item.type) and trim(item.type) or (lang and RelationLabels.associatedLabel(lang) or "Associated")))
                    if lang then
                        rela = RelationLabels.localize(rela, lang, from_p.sex) or rela
                    end
                    local already = false
                    local removed = link_removed(graph, association_link_key(from_p.id, to_p.id, rela))
                    for _, asso in ipairs(removed and {} or graph.associations or {}) do
                        if ((asso.from == from_p.id and asso.to == to_p.id) or (asso.from == to_p.id and asso.to == from_p.id))
                            and (norm(asso.rela) == norm(rela) or RelationLabels.sameRole(asso.rela, rela)) then
                            already = true
                            if lang and RelationLabels.needsLanguage(asso.rela, lang) then
                                asso.rela = rela
                            end
                            if between then asso.between_label = between end
                            if from_role then asso.from_role = from_role end
                            if to_role and not present(asso.to_role) then asso.to_role = to_role end
                            break
                        end
                    end
                    local rel_ctx = relation_ctx(ctx, item)
                    rel_ctx.language = lang
                    if not removed then
                        local asso = self:addAssociation(graph, from_p.id, to_p.id, rela, item.note, rel_ctx)
                        if between then asso.between_label = between end
                        if from_role then asso.from_role = from_role end
                        if to_role and not (already and present(asso.to_role)) then asso.to_role = to_role end
                    end
                    -- Reverse direction for asymmetric relationships
                    local reverse_role = to_role or present(item.reciprocal) and trim(item.reciprocal) or (present(item.to_rela) and trim(item.to_rela) or nil)
                    if reverse_role and not between and not roles_same(rela, reverse_role) then
                        if lang then
                            reverse_role = RelationLabels.localize(reverse_role, lang, to_p.sex) or reverse_role
                        end
                        local rev_ctx = relation_ctx(ctx, item)
                        rev_ctx.language = lang
                        local rev_asso = not link_removed(graph, association_link_key(to_p.id, from_p.id, reverse_role))
                            and self:addAssociation(graph, to_p.id, from_p.id, reverse_role, item.note, rev_ctx)
                        if rev_asso then
                            rev_asso.from_role = to_role
                            rev_asso.to_role = from_role
                            rev_asso.between_label = between
                        end
                    end
                    if removed then
                        stats.skipped = stats.skipped + 1
                    elseif already then
                        stats.duplicates = stats.duplicates + 1
                    else
                        stats.added = stats.added + 1
                    end
                end
                if item.ends then
                    local now, now_back = item.from_role, item.to_role
                    if not present(now) then now = item.between end
                    if not present(now_back) then now_back = item.between end
                    local is_tie = kind == "ASSO" and not blood
                    self:endWords(graph, from_p.id, to_p.id, item.ends, relation_ctx(ctx, item).visible_from, function(from)
                        local word = from == from_p.id and now or from ~= from_p.id and now_back
                        return is_tie and present(word) and trim(word) or nil
                    end)
                end
                -- Merge pair label from `between` field (mutual/symmetric)
                if present(item.between) then
                    local label_ctx = relation_ctx(ctx, item)
                    label_ctx.language = self:relationLanguage(graph, ctx)
                    local label = item.between
                    if label_ctx.language then
                        label = RelationLabels.localize(item.between, label_ctx.language, from_p.sex) or item.between
                    end
                    self:mergePairLabel(graph, from_p.id, to_p.id, label, label_ctx, true)
                elseif present(item.label) then
                    local label_ctx = relation_ctx(ctx, item)
                    label_ctx.language = self:relationLanguage(graph, ctx)
                    local label = item.label
                    if label_ctx.language then
                        label = RelationLabels.localize(item.label, label_ctx.language, from_p.sex) or item.label
                    end
                    self:mergePairLabel(graph, from_p.id, to_p.id, label, label_ctx)
                end
            end
        end
    end

    local after_fam = 0
    for _ in utils.sortedPairs(graph.families or {}) do after_fam = after_fam + 1 end
    stats.families = after_fam - before_fam
    stats.associations = #(graph.associations or {}) - before_asso
    self:separateSpousesFromSiblings(graph)
    if self.repairRelationBookGates then self:repairRelationBookGates(graph) end
    self:normalizeAssociations(graph)
    return stats
end

local function relation_deleted(graph, a, b)
    if not graph or not graph.deleted_relationships then return false end
    local key = tostring(a) .. "|" .. tostring(b)
    local flip = tostring(b) .. "|" .. tostring(a)
    return graph.deleted_relationships[key] == true or graph.deleted_relationships[flip] == true
end

local BLOOD_RANK = {}
for i, role in ipairs({
    "parent", "sibling", "child", "spouse", "half_sibling",
    "grandparent", "grandchild", "uncle", "niece", "cousin",
    "great_grandparent", "great_grandchild", "great_uncle", "great_niece",
    "distant_cousin", "ancestor", "descendant", "distant_relative",
}) do
    BLOOD_RANK[role] = i * 10
end

-- How far the family tree is walked: generations up, generations down, and both together.
local KIN_MAX_UP, KIN_MAX_DOWN, KIN_MAX_STEPS = 5, 5, 8

-- Role of a relative reached by going `up` generations and then `down` again.
local function kin_role(up, down)
    if down == 0 then
        return ({ "parent", "grandparent", "great_grandparent" })[up] or "ancestor"
    end
    if up == 0 then
        return ({ "child", "grandchild", "great_grandchild" })[down] or "descendant"
    end
    if up == 1 then
        return ({ "sibling", "niece", "great_niece" })[down] or "distant_relative"
    end
    if down == 1 then
        return ({ [2] = "uncle", [3] = "great_uncle" })[up] or "distant_relative"
    end
    return (up == 2 and down == 2) and "cousin" or "distant_cousin"
end

-- Parent, child, sibling and spouse links the reader may already know.
-- Each map is id -> { other_id -> fam_id }. Many families only record siblings,
-- without parents, so sibling links are kept as steps of their own.
function SeriesGraph:buildKinIndex(graph, ctx)
    local index = { parents = {}, children = {}, siblings = {}, spouses = {}, sibling_records = {} }
    local function link(map, a, b, fam_id)
        map[a] = map[a] or {}
        map[a][b] = map[a][b] or fam_id
    end
    local function known(id)
        local p = id and graph.people[id]
        return p and self:isPersonVisible(p, ctx)
    end
    for key, fam in utils.sortedPairs(graph.families or {}) do
        if self:isGateVisible(fam.visible_from, ctx) then
            local fam_id = fam.id or key
            local parents, kids = {}, {}
            if known(fam.husb) then table.insert(parents, fam.husb) end
            if known(fam.wife) then table.insert(parents, fam.wife) end
            for _, child in ipairs(fam.children or {}) do
                local cid = self:childId(child)
                local gate = type(child) == "table" and child.visible_from or nil
                if known(cid) and self:isGateVisible(gate, ctx) then table.insert(kids, cid) end
            end
            if #parents == 2 and not link_removed(graph, family_link_key("spouse", parents[1], parents[2])) then
                link(index.spouses, parents[1], parents[2], fam_id)
                link(index.spouses, parents[2], parents[1], fam_id)
            end
            for i, kid in ipairs(kids) do
                for _, parent in ipairs(parents) do
                    if parent ~= kid and not relation_deleted(graph, parent, kid)
                        and not link_removed(graph, family_link_key("parent", parent, kid)) then
                        link(index.parents, kid, parent, fam_id)
                        link(index.children, parent, kid, fam_id)
                    end
                end
                for j = i + 1, #kids do
                    if kids[j] ~= kid and not relation_deleted(graph, kid, kids[j])
                        and not link_removed(graph, family_link_key("sibling", kid, kids[j])) then
                        if #parents == 0 and not fam.husb and not fam.wife then
                            link(index.sibling_records, kid, kids[j], fam_id)
                            link(index.sibling_records, kids[j], kid, fam_id)
                        end
                        link(index.siblings, kid, kids[j], fam_id)
                        link(index.siblings, kids[j], kid, fam_id)
                    end
                end
            end
        end
    end
    return index
end

local function sex_of(person)
    local raw = tostring(person and (person.sex or person.gender) or ""):lower()
    if raw == "m" or raw == "male" or raw == "homme" or raw:find("masc", 1, true) then return "m" end
    if raw == "f" or raw == "female" or raw == "femme" or raw:find("fém", 1, true) or raw:find("fem", 1, true) then return "f" end
    return nil
end

-- What KinTerms.describe needs to know about the people of the tree
function SeriesGraph:kinAbout(graph, index, lang)
    return { lang = lang or "en", sexOf = function(id) return sex_of(graph.people[id]) end,
        parentCount = function(id) return KinTerms.parentCount(index, id) end }
end

-- How many parents two people share, and whether that makes them half-siblings: one
-- shared parent while each has another, different parent on record. With an unknown
-- parent on either side, they stay plain siblings.
local function shared_parents(index, a, b)
    local parents_a, parents_b = index.parents[a] or {}, index.parents[b] or {}
    local count_a, count_b, shared = 0, 0, 0
    for id in pairs(parents_a) do
        count_a = count_a + 1
        if parents_b[id] then shared = shared + 1 end
    end
    for _ in pairs(parents_b) do count_b = count_b + 1 end
    return shared, shared == 1 and count_a >= 2 and count_b >= 2
end

-- Every blood relative in range, as other_id -> { role, fam_id, derived }.
-- `derived` marks a link deduced from the tree rather than stored between the two people.
function SeriesGraph:bloodRelatives(index, person_id)
    local best = {}
    local function consider(id, up, down)
        if id == person_id then return end
        local known = best[id]
        if not known or up + down < known.up + known.down then
            best[id] = { up = up, down = down }
        end
    end
    -- Breadth-first, so each branch member is met at its shortest distance.
    local function descend(from_id, up, down)
        local seen, level = { [from_id] = true }, { from_id }
        while #level > 0 do
            local next_level = {}
            for _, id in ipairs(level) do
                consider(id, up, down)
                if down < KIN_MAX_DOWN and up + down < KIN_MAX_STEPS then
                    for child_id in pairs(index.children[id] or {}) do
                        if not seen[child_id] then
                            seen[child_id] = true
                            table.insert(next_level, child_id)
                        end
                    end
                end
            end
            level, down = next_level, down + 1
        end
    end

    local seen, level = { [person_id] = true }, { person_id }
    for up = 0, KIN_MAX_UP do
        local next_level = {}
        for _, id in ipairs(level) do
            descend(id, up, 0)
            if up < KIN_MAX_UP then
                for sibling_id in pairs(index.siblings[id] or {}) do
                    descend(sibling_id, up + 1, 1)
                end
                for parent_id in pairs(index.parents[id] or {}) do
                    if not seen[parent_id] then
                        seen[parent_id] = true
                        table.insert(next_level, parent_id)
                    end
                end
            end
        end
        level = next_level
    end

    local stored = { parent = index.parents, child = index.children, sibling = index.sibling_records }
    local relatives = {}
    for id, pos in pairs(best) do
        local role = kin_role(pos.up, pos.down)
        local fam_id = stored[role] and stored[role][person_id] and stored[role][person_id][id]
        if role == "sibling" then
            local shared, half = shared_parents(index, person_id, id)
            if half then role = "half_sibling" end
            -- With a parent in common, being siblings follows from the parent links.
            if shared > 0 then fam_id = nil end
        end
        relatives[id] = { role = role, fam_id = fam_id, derived = not fam_id }
    end
    return relatives
end

-- Build relationship rows purely from stored graph data (families, associations,
-- pair_labels), keyed by person id. Respects graph.deleted_relationships so a
-- relationship the user removed never comes back on the next rebuild. This is
-- the same data model the companion website reads from its .ged snapshot.
function SeriesGraph:buildStoredRelationRows(graph, person_id, ctx)
    local rows = {}
    if not graph or not person_id or not graph.people[person_id] then return rows end
    ctx = ctx or {}

    local function visible_person(id)
        local p = graph.people[id]
        return p and self:isPersonVisible(p, ctx)
    end

    local function emit(row)
        if not row or not row.other_id then return end
        if not visible_person(row.other_id) then return end
        if relation_deleted(graph, person_id, row.other_id) then return end
        table.insert(rows, row)
    end

    -- One row per blood relative. A link recorded by hand replaces the deduced one, so
    -- that it can be edited; it only gets a row of its own next to a parent, child or
    -- sibling record it contradicts.
    local blood_rows = {}
    local function emit_blood(row)
        row.kind = "blood"
        blood_rows[row.other_id] = blood_rows[row.other_id] or row
        emit(row)
    end
    local function emit_stated(role, other_id, asso)
        local known = blood_rows[other_id]
        if known and known.derived then
            known.role, known.note, known.asso, known.derived, known.fam_id = role, asso.note, asso, false, nil
        elseif not known or known.role ~= role then
            emit_blood({ role = role, other_id = other_id, note = asso.note, asso = asso, derived = false })
        end
    end

    local index = self:buildKinIndex(graph, ctx)
    local ways, about = KinTerms.waysFrom(index, person_id), self:kinAbout(graph, index, ctx.language)
    for other_id, fam_id in pairs(index.spouses[person_id] or {}) do
        emit({ kind = "blood", role = "spouse", other_id = other_id, fam_id = fam_id })
    end
    for other_id, kin in pairs(self:bloodRelatives(index, person_id)) do
        emit_blood({ role = kin.role, other_id = other_id, fam_id = kin.fam_id, derived = kin.derived })
    end

    -- Relatives by marriage follow from the tree too. `term` is what this person is to the other,
    -- `term_back` what the other is to this person.
    local by_marriage = {}
    for other_id, known in pairs(blood_rows) do
        local way = ways[other_id]
        if known.derived and way and not KinTerms.hasMarriage(way) then
            known.term, known.term_back = KinTerms.describe(way, about), KinTerms.describe(KinTerms.reverse(way), about)
        end
    end
    for other_id, way in pairs(ways) do
        if KinTerms.hasMarriage(way) and #way.steps > 1 then
            local term = KinTerms.describe(way, about)
            local term_back = KinTerms.describe(KinTerms.reverse(way), about)
            local known = blood_rows[other_id]
            if known then
                -- Nearer through a marriage than by blood: both are said
                if term.kind ~= "distant" and term.kind ~= "compound" then
                    known.also, known.also_back, known.way = term, term_back, way
                end
            elseif term.kind ~= "distant" then
                local row = { kind = "marriage", role = term_back.text, other_id = other_id, derived = true,
                    term = term, term_back = term_back, way = way }
                by_marriage[other_id] = row
                emit(row)
            end
        end
    end

    -- Associations — same model as the website .ged ASSO blocks.
    local reverse_map = {}
    for _, a in ipairs(graph.associations or {}) do
        if self:isGateVisible(a.visible_from, ctx) then
            local key = tostring(a.from) .. "|" .. tostring(a.to)
            if not reverse_map[key] then reverse_map[key] = a end
        end
    end

    local mutual_pairs = {}
    for _, asso in ipairs(graph.associations or {}) do
        if self:isGateVisible(asso.visible_from, ctx)
            and not link_removed(graph, association_link_key(asso.from, asso.to, asso.rela)) then
            local kinship = kinship_asso_role(asso.rela)
            local shown_text, shown_back
            if asso.from == person_id or asso.to == person_id then shown_text, shown_back = self:linkText(graph, asso, ctx) end
            local between = shown_text and self:betweenAt(graph, asso, ctx)
            if not shown_text then -- somebody else's, or ended with nothing in its place
            elseif asso.from == person_id and visible_person(asso.to) then
                if kinship then
                    -- "from" is the uncle/cousin/… of "to", so the other person holds the inverse role.
                    emit_stated(KINSHIP_INVERSE[kinship], asso.to, asso)
                else
                    local reverse = reverse_map[tostring(asso.to) .. "|" .. tostring(asso.from)]
                    local mutual = between or (reverse and self:betweenAt(graph, reverse, ctx))
                    local pair_label = nil
                    if mutual then
                        local entry = graph.pair_labels and graph.pair_labels[pair_key(asso.from, asso.to)]
                        pair_label = entry and self:pairLabelAt(entry, ctx, graph) or between or shown_text
                    end
                    emit({
                        kind = "asso",
                        role = shown_text or "Associated",
                        other_id = asso.to,
                        asso = asso,
                        note = self:noteAt(asso, ctx),
                        outgoing = true,
                        mutual = mutual,
                        pair_label = pair_label,
                        from_role = asso.from_role and shown_text,
                        to_role = shown_back,
                        between_label = between,
                    })
                    if mutual then mutual_pairs[tostring(asso.from) .. "|" .. tostring(asso.to)] = true end
                end
            elseif asso.to == person_id and visible_person(asso.from) then
                if kinship then
                    emit_stated(KINSHIP_INVERSE[KINSHIP_INVERSE[kinship]], asso.from, asso)
                else
                    local reverse = reverse_map[tostring(asso.to) .. "|" .. tostring(asso.from)]
                    local mutual = between or (reverse and self:betweenAt(graph, reverse, ctx))
                    local pair_key_str = tostring(asso.from) .. "|" .. tostring(asso.to)
                    local already_mutual = mutual_pairs[pair_key_str] or false
                    if mutual then
                        for _, row in ipairs(rows) do
                            if row.kind == "asso" and row.other_id == asso.from and row.mutual then
                                already_mutual = true
                                break
                            end
                        end
                    end
                    if not already_mutual then
                        local pair_label = nil
                        if mutual then
                            local entry = graph.pair_labels and graph.pair_labels[pair_key(asso.from, asso.to)]
                            pair_label = entry and self:pairLabelAt(entry, ctx, graph) or between or shown_text
                        end
                        emit({
                            kind = "asso",
                            role = shown_text or "Associated",
                            other_id = asso.from,
                            asso = asso,
                            note = self:noteAt(asso, ctx),
                            outgoing = false,
                            mutual = mutual,
                            pair_label = pair_label,
                            from_role = asso.from_role and shown_text,
                            to_role = shown_back,
                            between_label = between,
                        })
                        if mutual then mutual_pairs[pair_key_str] = true end
                    end
                end
            end
        end
    end

    -- "Rival / Brother-in-law": the tree says the second part, so the link keeps the first. A
    -- link with nothing left goes, and its evidence stays with the deduced one. What the tree does
    -- not prove stays as it was written.
    for i = #rows, 1, -1 do
        local row = rows[i]
        local known = row.kind == "asso" and (by_marriage[row.other_id] or blood_rows[row.other_id])
        if known and known.term and known.term_back then
            local own, other = known.term, known.term_back
            if not row.outgoing then own, other = other, own end
            local from_role = KinTerms.without(row.from_role or row.role, own)
            local between = KinTerms.without(row.between_label, own)
            if from_role ~= (row.from_role or row.role) or between ~= row.between_label then
                known.note = known.note or row.note
                if from_role or between then
                    row.role, row.from_role = from_role or between, from_role or between
                    row.to_role = KinTerms.without(row.to_role, other)
                    row.between_label = between
                    row.pair_label = KinTerms.without(row.pair_label, own)
                else
                    table.remove(rows, i)
                end
            end
        end
    end

    -- Sheet order: parents, siblings, children, spouses, then wider blood degrees, then relatives
    -- by marriage from the nearest to the farthest, then other links.
    local function relation_rank(row)
        if row.kind == "asso" then return 1000 end
        if row.kind == "marriage" then return 600 + #row.way.steps * 10 + (row.term.kind == "compound" and 5 or 0) end
        return BLOOD_RANK[row.role] or 500
    end
    local function other_name(row)
        local other = graph.people[row.other_id]
        return tostring(other and other.name or row.other_id):lower()
    end
    table.sort(rows, function(a, b)
        local rank_a, rank_b = relation_rank(a), relation_rank(b)
        if rank_a ~= rank_b then return rank_a < rank_b end
        local name_a, name_b = other_name(a), other_name(b)
        if name_a ~= name_b then return name_a < name_b end
        return tostring(a.role) < tostring(b.role)
    end)
    return rows
end

function SeriesGraph:listRelations(graph, person_id, ctx)
    return self:buildStoredRelationRows(graph, person_id, ctx)
end

-- The shortest way from one person to another by the links the reader knows, as a list of ids; nil without one.
function SeriesGraph:linkPath(graph, from_id, to_id, ctx)
    ctx = ctx or {}
    local index = self:buildKinIndex(graph, ctx)
    local function known(id) return graph.people[id] and self:isPersonVisible(graph.people[id], ctx) end
    if not known(from_id) or not known(to_id) then return nil end
    local ties = {}
    local function tie(a, b, asso)
        ties[a] = ties[a] or {}
        ties[a][b] = ties[a][b] or {}
        table.insert(ties[a][b], asso)
    end
    for _, asso in ipairs(graph.associations or {}) do
        if self:isGateVisible(asso.visible_from, ctx) and not relation_deleted(graph, asso.from, asso.to)
            and not link_removed(graph, association_link_key(asso.from, asso.to, asso.rela)) then
            tie(asso.from, asso.to, asso)
            tie(asso.to, asso.from, asso)
        end
    end
    local function stands(list)
        for _, asso in ipairs(list) do if (self:linkText(graph, asso, ctx)) then return true end end
        return false
    end
    local before, level = { [from_id] = from_id }, { from_id }
    while #level > 0 and not before[to_id] do
        local next_level = {}
        for _, id in ipairs(level) do
            local function reach(other)
                if not before[other] and known(other) then
                    before[other] = id
                    table.insert(next_level, other)
                end
            end
            -- The family first: between two ways as short, it is the one that is easier to follow
            for _, map in ipairs({ index.parents, index.children, index.spouses, index.siblings }) do
                for other in utils.sortedPairs(map[id]) do
                    if not relation_deleted(graph, id, other) then reach(other) end
                end
            end
            for other, list in utils.sortedPairs(ties[id]) do
                if not before[other] and stands(list) then reach(other) end
            end
        end
        level = next_level
    end
    if not before[to_id] then return nil end
    local path, id = { to_id }, to_id
    while id ~= from_id do
        id = before[id]
        table.insert(path, 1, id)
    end
    return path
end

-- Take `child_id` out of the families where `parent_id` is a parent, keeping the other parent.
local function unlink_parent(self, graph, parent_id, child_id)
    local removed = false
    for _, fam in ipairs(self:familyList(graph)) do
        if familyHasSpouse(fam, parent_id) and familyHasChild(fam, child_id) then
            local kept, entry = {}, nil
            for _, child in ipairs(fam.children) do
                if self:childId(child) == child_id then entry = child else table.insert(kept, child) end
            end
            fam.children = kept
            removed = true
            local other = (fam.husb == parent_id) and fam.wife or fam.husb
            if other and other ~= parent_id then
                self:addFamilyLike(graph, fam, fam.husb == other and other or nil, fam.wife == other and other or nil, { entry })
            end
            if #kept == 0 and not (fam.husb and fam.wife) then graph.families[fam.id] = nil end
        end
    end
    return removed
end

local function unlink_spouses(self, graph, a, b)
    local removed = false
    for _, fam in ipairs(self:familyList(graph)) do
        if fam.husb ~= fam.wife and familyHasSpouse(fam, a) and familyHasSpouse(fam, b) then
            removed = true
            if #(fam.children or {}) > 0 then
                -- Each of them stays a parent of the children.
                self:addFamilyLike(graph, fam, nil, fam.wife, fam.children)
                fam.wife = nil
            else
                graph.families[fam.id] = nil
            end
        end
    end
    return removed
end

-- Sibling-only records link everyone in the group. Part these two and keep the other links.
local function unlink_siblings(self, graph, a, b)
    local removed = false
    for _, fam in ipairs(self:familyList(graph)) do
        if not fam.husb and not fam.wife and familyHasChild(fam, a) and familyHasChild(fam, b) then
            removed = true
            local without_a, without_b = {}, {}
            for _, child in ipairs(fam.children) do
                local id = self:childId(child)
                if id ~= a then table.insert(without_a, child) end
                if id ~= b then table.insert(without_b, child) end
            end
            if #without_a > 1 then
                fam.children = without_b
                self:addFamilyLike(graph, fam, nil, nil, without_a)
            else
                graph.families[fam.id] = nil
            end
        end
    end
    return removed
end

function SeriesGraph:isPairEdited(graph, a, b)
    return graph.edited_pairs ~= nil and graph.edited_pairs[pair_key(a, b)] ~= nil
end

-- Every link recorded between two people: { link, from, to, rela, quote, visible_from }.
-- `link` is "parent" (from is the parent), "spouse", "sibling" or "other".
function SeriesGraph:linksBetween(graph, a, b)
    local links = {}
    local function add(link, from, to, record, rela)
        table.insert(links, { link = link, from = from, to = to, rela = rela,
            quote = record.quote, visible_from = record.visible_from })
    end
    for _, fam in ipairs(self:familyList(graph)) do
        if familyHasSpouse(fam, a) and familyHasSpouse(fam, b) then add("spouse", a, b, fam) end
        local child_a, child_b
        for _, child in ipairs(fam.children or {}) do
            local id = self:childId(child)
            local record = type(child) == "table" and child or fam
            if id == a then child_a = record elseif id == b then child_b = record end
        end
        if child_b and familyHasSpouse(fam, a) then add("parent", a, b, child_b) end
        if child_a and familyHasSpouse(fam, b) then add("parent", b, a, child_a) end
        if child_a and child_b and not fam.husb and not fam.wife then add("sibling", a, b, child_a) end
    end
    for _, asso in ipairs(graph.associations or {}) do
        if (asso.from == a and asso.to == b) or (asso.from == b and asso.to == a) then
            add("other", asso.from, asso.to, asso, asso.rela)
        end
    end
    return links
end

-- Take one kind of link between two people out. Without `rela`, "other" means all of them.
function SeriesGraph:dropLink(graph, link, from, to, rela)
    local removed = false
    if link == "parent" then removed = unlink_parent(self, graph, from, to)
    elseif link == "spouse" then removed = unlink_spouses(self, graph, from, to)
    elseif link == "sibling" then removed = unlink_siblings(self, graph, from, to)
    elseif link == "other" then
        local kept, others = {}, { [norm(rela or "")] = true }
        local function of_pair(asso)
            return (asso.from == from and asso.to == to) or (asso.from == to and asso.to == from)
        end
        -- The same link told from the other side goes with it.
        for _, asso in ipairs(graph.associations or {}) do
            if of_pair(asso) and present(rela) and norm(asso.rela) == norm(rela) and present(asso.to_role) then
                others[norm(asso.to_role)] = true
            end
        end
        for _, asso in ipairs(graph.associations or {}) do
            if of_pair(asso) and (not present(rela) or others[norm(asso.rela)]
                or norm(asso.between_label) == norm(rela) or RelationLabels.sameRole(asso.rela, rela)) then
                removed = true
            else
                table.insert(kept, asso)
            end
        end
        graph.associations = kept
    end
    -- The short text for the pair was made from the links: it is written again from what is left.
    if removed and graph.pair_labels then graph.pair_labels[pair_key(from, to)] = nil end
    return removed
end

function SeriesGraph:unlinkSiblings(graph, a, b)
    return unlink_siblings(self, graph, a, b)
end

-- Take one person out of the graph. Their relatives keep their other links.
function SeriesGraph:removePerson(graph, person_id)
    if not graph or not graph.people or not graph.people[person_id] then return false end
    graph.people[person_id] = nil
    for id, fam in utils.sortedPairs(graph.families or {}) do
        local touched = false
        if fam.husb == person_id then fam.husb = nil touched = true end
        if fam.wife == person_id then fam.wife = nil touched = true end
        local kept = {}
        for _, child in ipairs(fam.children or {}) do
            if self:childId(child) == person_id then touched = true else table.insert(kept, child) end
        end
        fam.children = kept
        -- One name left on a record links nobody.
        local members = #kept + (fam.husb and 1 or 0) + (fam.wife and 1 or 0)
        if touched and members < 2 then graph.families[id] = nil end
    end
    local associations = {}
    for _, asso in ipairs(graph.associations or {}) do
        if asso.from ~= person_id and asso.to ~= person_id then table.insert(associations, asso) end
    end
    graph.associations = associations
    return true
end

function SeriesGraph:familyList(graph)
    local list = {}
    for id, fam in utils.sortedPairs(graph.families or {}) do
        fam.id = fam.id or id
        table.insert(list, fam)
    end
    return list
end

-- A new family recorded at the same point and from the same passage as `source`.
function SeriesGraph:addFamilyLike(graph, source, husb, wife, children)
    local copies = {}
    for _, child in ipairs(children or {}) do
        if type(child) == "table" then
            local copy = {}
            for k, v in pairs(child) do copy[k] = v end
            copy.visible_from = copy_gate(child.visible_from)
            child = copy
        end
        table.insert(copies, child)
    end
    local id = self:nextFamId(graph)
    graph.families[id] = {
        id = id, husb = husb, wife = wife, children = copies,
        quote = source.quote, note = source.note, visible_from = copy_gate(source.visible_from),
    }
    return graph.families[id]
end

-- Remove the one link a recorded row stands for, and remember it so rebuilds do not
-- bring it back. Deduced rows have no record: their parent and sibling links do.
-- Returns whether something was removed, and the keys that were remembered.
function SeriesGraph:removeRelation(graph, person_id, row)
    if not graph or not person_id or not row or row.derived then return false, {} end
    local other_id = row.other_id
    local removed, keys = false, {}
    if row.asso then
        local drop = { [association_link_key(row.asso.from, row.asso.to, row.asso.rela)] = true }
        if row.mutual then
            -- A mutual link is shown once but may be stored in both directions.
            for _, asso in ipairs(graph.associations or {}) do
                if asso.from == row.asso.to and asso.to == row.asso.from and not kinship_asso_role(asso.rela)
                    and (present(row.asso.between_label) or present(asso.between_label)) then
                    drop[association_link_key(asso.from, asso.to, asso.rela)] = true
                end
            end
        end
        local kept = {}
        for _, asso in ipairs(graph.associations or {}) do
            local key = association_link_key(asso.from, asso.to, asso.rela)
            if drop[key] then removed = true else table.insert(kept, asso) end
        end
        graph.associations = kept
        for key in pairs(drop) do table.insert(keys, key) end
        -- "Rival / Cousin" was put together from two links the books state one by one.
        local aspects = split_role_aspects(row.asso.rela)
        if #aspects > 1 then
            for _, aspect in ipairs(aspects) do
                table.insert(keys, association_link_key(row.asso.from, row.asso.to, aspect))
            end
        end
    elseif row.role == "spouse" then
        removed = unlink_spouses(self, graph, person_id, other_id)
        keys = { family_link_key("spouse", person_id, other_id) }
    elseif row.role == "parent" then
        removed = unlink_parent(self, graph, other_id, person_id)
        keys = { family_link_key("parent", other_id, person_id) }
    elseif row.role == "child" then
        removed = unlink_parent(self, graph, person_id, other_id)
        keys = { family_link_key("parent", person_id, other_id) }
    elseif row.role == "sibling" then
        removed = unlink_siblings(self, graph, person_id, other_id)
        keys = { family_link_key("sibling", person_id, other_id) }
    end
    if removed then
        graph.deleted_relationships = graph.deleted_relationships or {}
        for _, key in ipairs(keys) do graph.deleted_relationships[key] = true end
        self:markPairEdited(graph, person_id, other_id)
    end
    return removed, keys
end

-- The reader changed one text of an association. Keeps the two texts for its role, and
-- the same link as recorded on the other person, in step.
function SeriesGraph:editAssociation(graph, asso, field, value)
    local old_key = association_link_key(asso.from, asso.to, asso.rela)
    local back
    for _, other in ipairs(graph.associations or {}) do
        if other.from == asso.to and other.to == asso.from
            and (not present(asso.to_role) or norm(other.rela) == norm(asso.to_role)) then
            back = other
        end
    end
    value = present(value) and trim(value) or nil
    if (field == "rela" or field == "from_role") and value then
        asso.rela, asso.aspects, asso.own_words = value, { { text = value, kept = true } }, nil
        if field == "from_role" or present(asso.from_role) then asso.from_role = value end
        if back and present(back.to_role) then back.to_role = value end
    elseif field ~= "rela" then
        asso[field] = value
        if back and field == "to_role" and value then
            back.rela, back.from_role, back.aspects, back.own_words = value, value, { { text = value, kept = true } }, nil
        elseif back and (field == "note" or field == "quote" or field == "between_label") then
            back[field] = value
        end
    end
    local new_key = association_link_key(asso.from, asso.to, asso.rela)
    if new_key ~= old_key then
        graph.deleted_relationships = graph.deleted_relationships or {}
        graph.deleted_relationships[old_key] = true
        graph.deleted_relationships[new_key] = nil
    end
    self:markPairEdited(graph, asso.from, asso.to)
end

-- Where the reader is, measured as the places read from the library are (Context:gate in xray_tree.lua)
local function gate_here(ctx)
    local book, chapter = tonumber(ctx and ctx.book_index), tonumber(ctx and ctx.chapter_index)
    if not book or not chapter then return nil end
    -- Not 0, which means that nobody knows the page
    local share = math.max(0.0004, math.min(1, tonumber(ctx.chapter_pct) or 0))
    local function page(at) return math.floor(100 * (chapter + 1) + 99 * at + 0.5) end
    return { book_index = book, chapter_index = chapter, chapter_pct = share, page_hint = page(share), ch_start_page = page(0), ch_end_page = page(1) }
end

-- The link `field` of this one is about: "to_role" is the word of the other direction
local function side_of(self, graph, asso, field, ctx)
    if field ~= "to_role" then return asso end
    for _, other in ipairs(graph.associations or {}) do
        if other.from == asso.to and other.to == asso.from and self:isGateVisible(other.visible_from, ctx) then return other end
    end
end

-- The link of the other direction, where it has one of its own here
function SeriesGraph:otherSide(graph, asso, ctx) return side_of(self, graph, asso, "to_role", ctx) end

-- May this word be changed "from here on"? Not when it was first said in this very chapter, nor when it says
-- nothing but a family tie: that one has no end.
function SeriesGraph:mayChangeFrom(graph, asso, field, ctx)
    if field == "between_label" then
        return self:mayChangeFrom(graph, asso, "rela", ctx)
            and (not side_of(self, graph, asso, "to_role", ctx) and not present(asso.to_role) or self:mayChangeFrom(graph, asso, "to_role", ctx))
    end
    if field ~= "rela" and field ~= "from_role" and field ~= "to_role" then return false end
    local here, side = gate_here(ctx), side_of(self, graph, asso, field, ctx)
    if not here then return false end
    local words, kin, others = side and words_of(side) or { { text = asso.to_role } }, false, false
    for _, aspect in ipairs(words) do
        for _, text in ipairs(RelationText.parts(aspect.text)) do
            if aspect.kept or RelationText.holds(aspect, function(gate) return self:isGateVisible(gate, ctx) end) then
                if RelationLabels.isKinship(text) then kin = true else others = true end
            end
        end
    end
    if kin and not others then return false end
    local first = (side or asso).visible_from
    if type(first) ~= "table" or not tonumber(first.chapter_index) then return true end
    if (tonumber(first.book_index) or here.book_index) ~= here.book_index then return tonumber(first.book_index) < here.book_index end
    return tonumber(first.chapter_index) < here.chapter_index
end

--[[
    The story changed a link: what it was stays before this place, and `value` holds from here on. The website writes
    the same rows (docs/sync-rows.md). False when nothing of it is new: then it is a correction, editAssociation.
]]
function SeriesGraph:changeWordFrom(graph, asso, field, value, ctx)
    local here = gate_here(ctx)
    local wanted = RelationText.parts(value)
    if not here or #wanted == 0 then return false end
    if field == "between_label" then
        -- One word for the two: what each was to the other is over too
        local one = self:changeWordFrom(graph, asso, "rela", value, ctx)
        local two = self:changeWordFrom(graph, asso, "to_role", value, ctx)
        if not one and not two then return false end
        graph.pair_labels = graph.pair_labels or {}
        local key = pair_key(asso.from, asso.to)
        local entry = graph.pair_labels[key] or { a = key:match("^[^|]+"), b = key:match("[^|]+$"), aspects = {} }
        graph.pair_labels[key] = entry
        for _, text in ipairs(wanted) do table.insert(entry.aspects, { text = text, visible_from = copy_gate(here) }) end
        return true
    end
    local function reached(gate) return self:isGateVisible(gate, ctx) end
    local function is_wanted(text)
        for _, one in ipairs(wanted) do if norm(one) == norm(text) then return true end end
        return false
    end
    local side, back = side_of(self, graph, asso, field, ctx), side_of(self, graph, asso, "to_role", ctx)
    -- What the other one is may be said by this link alone: a link of its own, as only one of the two changes
    local made
    if not back and present(asso.to_role) then
        made = { from = asso.to, to = asso.from, rela = asso.to_role, to_role = RelationText.parts(asso.rela)[1], visible_from = copy_gate(asso.visible_from), quote = asso.quote, note = asso.note,
            aspects = {} }
        for i, text in ipairs(RelationText.parts(asso.to_role)) do made.aspects[i] = { text = text, visible_from = copy_gate(asso.visible_from) } end
        side = side or made
    end
    if not side then
        -- Nobody said yet what this one is to the other: a link that begins here
        table.insert(graph.associations, { from = asso.to, to = asso.from, rela = table.concat(wanted, " / "), visible_from = here })
        self:markPairEdited(graph, asso.from, asso.to, true)
        return true
    end
    local words, touched, ended = {}, false, {}
    for _, aspect in ipairs(words_of(side)) do
        for _, text in ipairs(RelationText.parts(aspect.text)) do
            local word = {}
            for key, one in pairs(aspect) do word[key] = one end
            word.text, word.changes = text, nil
            for i, change in ipairs(aspect.changes or {}) do word.changes = word.changes or {} word.changes[i] = change end
            words[#words + 1] = word
        end
    end
    -- From here it is `over` or not: what was to change later goes
    local function set(word, over, by_reader)
        local list = {}
        for _, change in ipairs(word.changes or {}) do
            if reached(change.gate) and is_later(here, change.gate) then list[#list + 1] = change end
        end
        local before = list[#list]
        if (before and before.ended or false) ~= over then list[#list + 1] = { gate = copy_gate(here), ended = over, reader = by_reader } end
        word.changes = #list > 0 and list or nil
    end
    local function stands(word) return (word.kept or not word.visible_from or reached(word.visible_from)) and RelationText.holds(word, reached) end
    local kept = {}
    for _, word in ipairs(words) do
        if is_wanted(word.text) then
            word.found = true
            kept[#kept + 1] = word
            for _, text in ipairs(word.reader and wanted or {}) do -- the reader's own word, written better
                if norm(text) == norm(word.text) and text ~= word.text then word.text, touched = text, true end
            end
            if not stands(word) then
                if word.visible_from and not reached(word.visible_from) then word.visible_from, word.changes = copy_gate(here), nil
                else set(word, false, true) end
                touched = true
            end
        elseif stands(word) and RelationLabels.isKinship(word.text) then
            kept[#kept + 1] = word -- a cousin who becomes an enemy is still a cousin
        elseif stands(word) then
            touched = true
            ended[#ended + 1] = word.text
            -- Written in this chapter and changed again: a slip of the hand
            if not (word.reader and not is_later(here, word.visible_from)) then
                if word.kept then word.kept, word.visible_from = nil, word.visible_from or copy_gate(side.visible_from) end
                set(word, true, true)
                kept[#kept + 1] = word
            end
        else kept[#kept + 1] = word end
    end
    for _, text in ipairs(wanted) do
        local there = false
        for _, word in ipairs(words) do if word.found and norm(word.text) == norm(text) then there = true end end
        if not there then
            kept[#kept + 1] = { text = text, visible_from = copy_gate(here), reader = true }
            touched = true
        end
    end
    if not touched then return false end
    for _, word in ipairs(kept) do word.found = nil end
    if made then table.insert(graph.associations, made) end
    side.aspects = kept

    -- The word for the two together goes with the last word it came from
    local standing = false
    for _, one in ipairs(graph.associations) do
        if of_pair(one, asso.from, asso.to) and reached(one.visible_from) then
            for _, word in ipairs(words_of(one)) do if stands(word) and not is_wanted(word.text) and not RelationLabels.isKinship(word.text) then standing = true end end
        end
    end
    local shared = {}
    for _, one in ipairs(graph.associations) do
        if of_pair(one, asso.from, asso.to) and present(one.between_label) then shared[#shared + 1] = { text = one.between_label, visible_from = one.visible_from } end
    end
    local entry = graph.pair_labels and graph.pair_labels[pair_key(asso.from, asso.to)]
    for _, aspect in ipairs(entry and entry.aspects or {}) do if not aspect.made then shared[#shared + 1] = aspect end end
    for _, aspect in ipairs(shared) do
        local over = not standing
        for _, text in ipairs(ended) do
            local meaning = RelationText.meaning(text)
            over = over or same_word(text, aspect.text) or meaning ~= nil and meaning == RelationText.meaning(aspect.text)
        end
        local there = is_wanted(aspect.text)
        for _, word in ipairs(kept) do there = there or norm(word.text) == norm(aspect.text) end
        if over and not there and not RelationLabels.isKinship(aspect.text) and (not aspect.visible_from or reached(aspect.visible_from)) then
            local word = { text = aspect.text, visible_from = copy_gate(aspect.visible_from) or copy_gate(side.visible_from) }
            set(word, true, true)
            kept[#kept + 1] = word
        end
    end

    local row = RelationText.ownWords(side)
    side.rela = row -- without a word written by mistake a moment ago
    for _, word in ipairs(kept) do
        local there = false
        for _, text in ipairs(RelationText.parts(side.rela)) do there = there or norm(text) == norm(word.text) end
        if not there then side.rela = side.rela .. " / " .. word.text end
    end
    side.own_words = side.rela ~= row and #RelationText.parts(row) or nil
    self:markPairEdited(graph, asso.from, asso.to, true)
    return true
end

-- Why it is so, here: the reason given with the last change, or that of the link
local function reason_at(self, asso, field, ctx)
    local function reached(gate) return self:isGateVisible(gate, ctx or {}) end
    local said, place
    for _, aspect in ipairs(asso.aspects or {}) do
        if present(aspect[field]) and aspect.visible_from and reached(aspect.visible_from) and RelationText.holds(aspect, reached)
            and (not place or is_later(aspect.visible_from, place)) then said, place = aspect[field], aspect.visible_from end
    end
    return said or asso[field]
end
function SeriesGraph:noteAt(asso, ctx) return reason_at(self, asso, "note", ctx) end
function SeriesGraph:quoteAt(asso, ctx) return reason_at(self, asso, "quote", ctx) end

-- field: "note" or "quote". Of a link the reader changed from a place on, it is the reason of that change, on both
-- sides: the chapters before keep theirs. False when there is no such change: editAssociation.
function SeriesGraph:setReason(graph, asso, field, value, ctx)
    local function reached(gate) return self:isGateVisible(gate, ctx or {}) end
    local done = false
    for _, one in ipairs(graph.associations or {}) do
        local last
        for _, aspect in ipairs(of_pair(one, asso.from, asso.to) and one.aspects or {}) do
            if aspect.reader and aspect.visible_from and reached(aspect.visible_from) and RelationText.holds(aspect, reached)
                and (not last or not is_later(last.visible_from, aspect.visible_from)) then last = aspect end
        end
        if last then last[field], done = present(value) and trim(value) or nil, true end
    end
    if done then self:markPairEdited(graph, asso.from, asso.to, true) end
    return done
end

-- Take every link the reader removed out of the graph again. Imports write families
-- directly, so an older GEDCOM file or the website could otherwise put them back.
function SeriesGraph:applyRemovals(graph)
    if not graph or type(graph.deleted_relationships) ~= "table" or next(graph.deleted_relationships) == nil then return end
    for key, removed in pairs(graph.deleted_relationships) do
        local a, b, kind = tostring(key):match("^([^|]*)|([^|]*)|?(.*)$")
        if removed == true and a and graph.people[a] and graph.people[b] then
            -- Older versions remembered only the pair, meaning every link between them.
            local all = kind == ""
            if all or kind == "parent" then unlink_parent(self, graph, a, b) end
            if all then unlink_parent(self, graph, b, a) end
            if all or kind == "spouse" then unlink_spouses(self, graph, a, b) end
            if all or kind == "sibling" then unlink_siblings(self, graph, a, b) end
        end
    end
    local kept = {}
    for _, asso in ipairs(graph.associations or {}) do
        if not relation_deleted(graph, asso.from, asso.to)
            and not link_removed(graph, association_link_key(asso.from, asso.to, asso.rela)) then
            table.insert(kept, asso)
        end
    end
    graph.associations = kept
end

-- The reader is stating a link between these two: forget earlier removals between them.
function SeriesGraph:forgetRemovals(graph, a, b)
    for key in pairs(graph.deleted_relationships or {}) do
        local x, y = tostring(key):match("^([^|]*)|([^|]*)")
        if (x == a and y == b) or (x == b and y == a) then graph.deleted_relationships[key] = nil end
    end
end

-- Record a link between two people with `add`, in place of `row` when one is given.
-- When `add` returns nothing, the graph is left as it was.
function SeriesGraph:stateRelation(graph, person_id, other_id, row, add)
    local function copy_table(value)
        if type(value) ~= "table" then return value end
        local out = {}
        for k, v in pairs(value) do out[k] = copy_table(v) end
        return out
    end
    local families, associations = copy_table(graph.families), copy_table(graph.associations)
    local deleted, next_fam = copy_table(graph.deleted_relationships), graph.next_fam
    local labels, edited = copy_table(graph.pair_labels), copy_table(graph.edited_pairs)
    local keys = {}
    -- Links between these two that were removed before stay removed, except the one stated now.
    local earlier = {}
    for key, was_removed in pairs(graph.deleted_relationships or {}) do
        local a, b, kind = tostring(key):match("^([^|]*)|([^|]*)|(.+)$")
        if was_removed == true and kind
            and ((a == person_id and b == other_id) or (a == other_id and b == person_id)) then
            table.insert(earlier, key)
        end
    end
    if row then
        local removed
        removed, keys = self:removeRelation(graph, person_id, row)
        if not removed then keys = {} end
    end
    self:forgetRemovals(graph, person_id, other_id)
    graph.edited_pairs = graph.edited_pairs or {}
    graph.edited_pairs.open = pair_key(person_id, other_id)
    local ok, added = pcall(add)
    graph.edited_pairs.open = nil
    if not ok or not added then
        graph.pair_labels, graph.edited_pairs = labels, edited
        graph.families, graph.associations = families, associations
        graph.deleted_relationships, graph.next_fam = deleted, next_fam
        return false
    end
    local present_keys = {}
    for _, asso in ipairs(graph.associations or {}) do
        present_keys[association_link_key(asso.from, asso.to, asso.rela)] = true
    end
    local index = self:buildKinIndex(graph, { full_book = true })
    for _, pair in ipairs({ { person_id, other_id }, { other_id, person_id } }) do
        local a, b = pair[1], pair[2]
        if (index.children[a] or {})[b] then present_keys[family_link_key("parent", a, b)] = true end
        if (index.spouses[a] or {})[b] then present_keys[family_link_key("spouse", a, b)] = true end
        if (index.sibling_records[a] or {})[b] then present_keys[family_link_key("sibling", a, b)] = true end
    end
    local shown_siblings = (index.siblings[person_id] or {})[other_id] ~= nil
    for _, key in ipairs(earlier) do
        if not (shown_siblings and key == family_link_key("sibling", person_id, other_id)) then table.insert(keys, key) end
    end
    self:markPairEdited(graph, person_id, other_id)
    for _, key in ipairs(keys) do
        if not present_keys[key] then
            graph.deleted_relationships = graph.deleted_relationships or {}
            graph.deleted_relationships[key] = true
        end
    end
    return true
end

function SeriesGraph:snapshotAt(graph, ctx)
    ctx = ctx or {}
    self:applyRemovals(graph)
    if ctx.language then graph.pair_language = ctx.language end
    self:relocalizeRelationLabels(graph, self:relationLanguage(graph, ctx))
    self:normalizeAssociations(graph)
    self:ensurePairLabels(graph, ctx)
    local snap = self:emptyGraph(graph.series_slug, graph.series_name)
    snap.next_indi = graph.next_indi
    snap.next_fam = graph.next_fam

    for id, person in pairs(graph.people or {}) do
        if self:isPersonVisible(person, ctx) then
            snap.people[id] = self:resolvePersonAt(person, ctx)
        end
    end

    for id, fam in utils.sortedPairs(graph.families or {}) do
        if self:isGateVisible(fam.visible_from, ctx) then
            local copy = {
                id = fam.id or id,
                husb = (fam.husb and snap.people[fam.husb]) and fam.husb or nil,
                wife = (fam.wife and snap.people[fam.wife]) and fam.wife or nil,
                children = {},
                note = fam.note,
                quote = fam.quote,
                visible_from = fam.visible_from,
            }
            for _, child in ipairs(fam.children or {}) do
                local cid = self:childId(child)
                local child_gate = type(child) == "table" and child.visible_from or fam.visible_from
                if cid and snap.people[cid] and self:isGateVisible(child_gate, ctx) then
                    table.insert(copy.children, type(child) == "table" and {
                        id = cid,
                        note = child.note,
                        quote = child.quote,
                    } or cid)
                end
            end
            if copy.husb or copy.wife or #copy.children > 0 then
                snap.families[id] = copy
            end
        end
    end

    for _, asso in ipairs(graph.associations or {}) do
        if self:isGateVisible(asso.visible_from, ctx) and snap.people[asso.from] and snap.people[asso.to] then
            local rela, back = self:linkText(graph, asso, ctx)
            if rela then table.insert(snap.associations, {
                from = asso.from,
                to = asso.to,
                rela = rela,
                from_role = asso.from_role and rela,
                to_role = back,
                between_label = self:betweenAt(graph, asso, ctx),
                label = asso.label,
                note = asso.note,
                quote = asso.quote,
                visible_from = asso.visible_from,
            }) end
        end
    end
    snap.deleted_relationships = graph.deleted_relationships
    snap.pair_labels = {}
    for _, entry in utils.sortedPairs(graph.pair_labels or {}) do
        if type(entry) == "table" and snap.people[entry.a] and snap.people[entry.b] then
            local label = self:pairLabelAt(entry, ctx, graph)
            if label then
                table.insert(snap.pair_labels, {
                    a = entry.a,
                    b = entry.b,
                    label = label,
                })
            end
        end
    end
    snap.chapter_narratives = {}
    for id, narrative in utils.sortedPairs(graph.chapter_narratives or {}) do
        local gate = {
            book_index = narrative.book_index,
            chapter_index = narrative.chapter_index,
            page_hint = narrative.page,
        }
        if self:isGateVisible(gate, ctx) then
            snap.chapter_narratives[id] = ChapterEvents.asReached(narrative, graph.people, snap.people, ctx)
        end
    end
    return snap
end

-- How much of the open chapter's events the reader has reached: it grows while reading
function SeriesGraph:eventsReached(graph, ctx)
    local met, now = {}, {}
    for id, person in pairs(graph.people or {}) do
        if self:isPersonVisible(person, ctx) then met[id] = person end
    end
    for id, narrative in pairs(graph.chapter_narratives or {}) do
        if tonumber(narrative.book_index) == tonumber(ctx.book_index) and tonumber(narrative.chapter_index) == tonumber(ctx.chapter_index) then
            now[id] = ChapterEvents.asReached(narrative, graph.people, met, ctx)
        end
    end
    return ChapterEvents.count(now)
end

function SeriesGraph:visiblePeople(graph, ctx)
    local list = {}
    for _, person in pairs(graph.people or {}) do
        if self:isPersonVisible(person, ctx) then
            table.insert(list, self:resolvePersonAt(person, ctx))
        end
    end
    table.sort(list, function(a, b) return norm(a.name) < norm(b.name) end)
    return list
end

local function token_count(s)
    local n = 0
    for _ in tostring(s or ""):gmatch("%S+") do n = n + 1 end
    return n
end

local function last_token(s)
    return tostring(s or ""):match("(%S+)$")
end

local DISTINGUISHING_EXTRA = {
    pere = true, ["père"] = true, mere = true, ["mère"] = true,
    vieux = true, jeune = true, fils = true, fille = true,
}

local function extra_tokens_distinguish(longer, shorter)
    if longer:sub(1, #shorter + 1) ~= (shorter .. " ") then return true end
    local extra = longer:sub(#shorter + 2)
    for token in extra:gmatch("%S+") do
        if DISTINGUISHING_EXTRA[token] then return true end
    end
    return false
end

local function names_match_loose(a, b)
    a, b = norm(a), norm(b)
    if a == "" or b == "" then return false end
    if a == b then return true end
    -- Require two tokens on the shorter name so aliases like "Jeanne" or "Jean"
    -- cannot absorb a different person who merely shares a given name.
    local shorter, longer = a, b
    if #b < #a then shorter, longer = b, a end
    if token_count(shorter) >= 2 and #shorter >= 6 then
        if longer:sub(1, #shorter + 1) == (shorter .. " ") and not extra_tokens_distinguish(longer, shorter) then
            return true
        end
    end
    return false
end

local function person_claimed(person, claimed, gedcom_id)
    if not person then return true end
    if claimed and claimed[person.id] and claimed[person.id] ~= gedcom_id then return true end
    if person.gedcom_id and gedcom_id and person.gedcom_id ~= gedcom_id then return true end
    return false
end

function SeriesGraph:findPersonForGedcom(graph, ged_person, claimed)
    if not graph or not ged_person then return nil end
    if ged_person.id then
        for _, person in pairs(graph.people or {}) do
            if person.gedcom_id and person.gedcom_id == ged_person.id then
                return person
            end
        end
    end

    local names = {}
    if present(ged_person.name) then table.insert(names, ged_person.name) end
    for _, alias in ipairs(ged_person.aliases or {}) do
        if present(alias) then table.insert(names, alias) end
    end

    for _, name in ipairs(names) do
        local exact = self:findPersonByName(graph, name)
        if exact and not person_claimed(exact, claimed, ged_person.id) then
            return exact
        end
    end

    local candidates = {}
    for _, name in ipairs(names) do
        for _, person in pairs(graph.people or {}) do
            if not person_claimed(person, claimed, ged_person.id) then
                for _, existing in ipairs(self:personNames(person)) do
                    if names_match_loose(existing, name) then
                        candidates[person.id] = person
                    end
                end
            end
        end
    end
    local only, count = nil, 0
    for _, person in pairs(candidates) do
        count = count + 1
        only = person
    end
    if count == 1 then return only end

    -- Unique surname / single-token match, e.g. GEDCOM "Fiennes" → "Jean de Fiennes".
    if present(ged_person.name) and token_count(norm(ged_person.name)) == 1 and #norm(ged_person.name) >= 6 then
        local needle = norm(ged_person.name)
        local hits, hit = 0, nil
        for _, person in pairs(graph.people or {}) do
            if not person_claimed(person, claimed, ged_person.id) then
                local matched = false
                for _, existing in ipairs(self:personNames(person)) do
                    local folded = norm(existing)
                    if folded == needle or last_token(folded) == needle then
                        matched = true
                        break
                    end
                end
                if matched then
                    hits = hits + 1
                    hit = person
                end
            end
        end
        if hits == 1 then return hit end
    end
    return nil
end

local function gate_from_ctx(ctx, chapter_index)
    ctx = ctx or {}
    local gate = copy_gate(ctx.visible_from) or {}
    if ctx.book_index then gate.book_index = gate.book_index or ctx.book_index end
    if chapter_index then
        gate.chapter_index = chapter_index
    elseif ctx.chapter_index and not gate.chapter_index then
        gate.chapter_index = ctx.chapter_index
    end
    if next(gate) == nil then return nil end
    return gate
end

function SeriesGraph:importParsedGedcom(graph, parsed, ctx)
    ctx = ctx or {}
    graph = graph or self:emptyGraph(ctx.slug, ctx.series_name)
    local stats = {
        people_created = 0,
        people_matched = 0,
        people_enriched = 0,
        families = 0,
        associations = 0,
        skipped = 0,
    }
    if type(parsed) ~= "table" or type(parsed.people) ~= "table" then
        return graph, stats, "invalid GEDCOM data"
    end

    local id_map = {}
    local default_chapter = ctx.import_chapter or parsed.chapter_index or ctx.chapter_index
    local first_seen = ctx.first_seen or {}

    local indi_ids = {}
    for id in pairs(parsed.people) do table.insert(indi_ids, id) end
    table.sort(indi_ids)

    -- Exact matches first so a later namesake cannot steal an already identified person.
    local claimed = {}
    local pending = {}
    for _, gid in ipairs(indi_ids) do
        local src = parsed.people[gid]
        if present(src.name) then
            local names = { src.name }
            for _, alias in ipairs(src.aliases or {}) do table.insert(names, alias) end
            local exact
            for _, name in ipairs(names) do
                exact = self:findPersonByName(graph, name)
                if exact and not person_claimed(exact, claimed, gid) then break end
                exact = nil
            end
            if exact then
                claimed[exact.id] = gid
                pending[gid] = exact
            end
        end
    end

    for _, gid in ipairs(indi_ids) do
        local src = parsed.people[gid]
        if present(src.name) then
            local chapter = (first_seen.people and first_seen.people[gid]) or default_chapter
            local gate = gate_from_ctx(ctx, chapter)
            local person = pending[gid] or self:findPersonForGedcom(graph, src, claimed)
            local created = false
            if not person then
                person = select(1, self:upsertCharacter(graph, {
                    name = src.name,
                    aliases = src.aliases,
                    gender = src.gender,
                    occupation = src.occupation,
                    role = src.role,
                    description = src.description,
                    physical_traits = src.physical_traits,
                    mental_traits = src.mental_traits,
                    opinions = src.opinions or src.political_opinions or src.opinions_politiques,
                    decisive_actions = src.decisive_actions,
                    first_mention = src.first_mention,
                    quotes = src.quotes,
                    events = src.events,
                    birth_date = src.birth_date,
                    birth_place = src.birth_place,
                    death_date = src.death_date,
                    death_place = src.death_place,
                    visible_from = gate,
                }, { book_index = ctx.book_index, chapter_index = chapter }))
                created = person ~= nil
                if created then stats.people_created = stats.people_created + 1 end
            else
                stats.people_matched = stats.people_matched + 1
                local enriched = false
                if present(src.name) and norm(src.name) ~= norm(person.name) then
                    add_unique(person.aliases, src.name)
                end
                for _, alias in ipairs(src.aliases or {}) do
                    if present(alias) and norm(alias) ~= norm(person.name) then
                        add_unique(person.aliases, alias)
                    end
                end
                if mergeField(person, "occupation", src.occupation) then enriched = true end
                if mergeField(person, "role", src.role) then enriched = true end
                if mergeField(person, "gender", src.gender) then enriched = true end
                if mergeField(person, "description", src.description) then enriched = true end
                if RichFields.mergeCharacterRichFields(person, src) then enriched = true end
                local sex = mapSex(src.gender or src.sex or person.gender)
                if sex and person.sex ~= sex then person.sex = sex; enriched = true end
                if gate then
                    person.visible_from = earlier_gate(person.visible_from, gate)
                end
                if ctx.book_index then
                    person.books = person.books or {}
                    local seen = false
                    for _, b in ipairs(person.books) do
                        if tonumber(b) == tonumber(ctx.book_index) then seen = true; break end
                    end
                    if not seen then table.insert(person.books, ctx.book_index) end
                end
                if enriched then stats.people_enriched = stats.people_enriched + 1 end
            end
            if person then
                person.gedcom_id = gid
                claimed[person.id] = gid
                id_map[gid] = person.id
            end
        else
            stats.skipped = stats.skipped + 1
        end
    end

    local fam_ids = {}
    for id in pairs(parsed.families or {}) do table.insert(fam_ids, id) end
    table.sort(fam_ids)
    for _, fid in ipairs(fam_ids) do
        local src = parsed.families[fid]
        local husb = src.husb and id_map[src.husb] or nil
        local wife = src.wife and id_map[src.wife] or nil
        local children = {}
        for _, child in ipairs(src.children or {}) do
            local cid = child.id and id_map[child.id]
            if cid then
                table.insert(children, {
                    id = cid,
                    note = child.note,
                    quote = child.quote,
                    visible_from = gate_from_ctx(ctx, (first_seen.families and first_seen.families[fid]) or default_chapter),
                })
            end
        end
        if husb or wife or #children > 0 then
            local chapter = (first_seen.families and first_seen.families[fid]) or default_chapter
            local gate = gate_from_ctx(ctx, chapter)
            local existing
            local sibling_key = self:siblingGroupKey({ husb = husb, wife = wife, children = children })
            for _, fam in utils.sortedPairs(graph.families or {}) do
                if fam.gedcom_id == fid then existing = fam; break end
                if sibling_key and self:siblingGroupKey(fam) == sibling_key then existing = fam; break end
                if (husb or wife) and ((fam.husb == husb and fam.wife == wife) or (fam.husb == wife and fam.wife == husb)) then
                    existing = fam
                    break
                end
            end
            if not existing then
                local id = self:nextFamId(graph)
                existing = { id = id, children = {} }
                graph.families[id] = existing
            end
            existing.gedcom_id = fid
            existing.husb = husb or existing.husb
            existing.wife = wife or existing.wife
            existing.note = present(src.note) and trim(src.note) or existing.note
            existing.quote = present(src.quote) and trim(src.quote) or existing.quote
            existing.visible_from = earlier_gate(existing.visible_from, gate)
            for _, child in ipairs(children) do
                if not familyHasChild(existing, child.id) then
                    table.insert(existing.children, child)
                end
            end
            stats.families = stats.families + 1
        else
            stats.skipped = stats.skipped + 1
        end
    end

    for _, pair in ipairs(parsed.pair_labels or {}) do
        local from_id = pair.a and id_map[pair.a]
        local to_id = pair.b and id_map[pair.b]
        if from_id and to_id then
            local gate_ctx = { visible_from = gate_from_ctx(ctx, default_chapter) }
            if present(pair.between) then
                self:mergePairLabel(graph, from_id, to_id, pair.between, gate_ctx, true)
            end
            if present(pair.label) then
                self:mergePairLabel(graph, from_id, to_id, pair.label, gate_ctx)
            end
        end
    end

    for _, asso in ipairs(parsed.associations or {}) do
        local from_id = asso.from and id_map[asso.from]
        local to_id = asso.to and id_map[asso.to]
        if from_id and to_id then
            local key = asso.from .. ">" .. asso.to .. ">" .. tostring(asso.rela or "")
            local chapter = (first_seen.associations and first_seen.associations[key]) or default_chapter
            local before = #(graph.associations or {})
            local new_asso = self:addAssociation(graph, from_id, to_id, asso.rela, asso.note, {
                book_index = ctx.book_index,
                chapter_index = chapter,
                visible_from = gate_from_ctx(ctx, chapter),
                quote = asso.quote,
                note = asso.note,
                label = asso.label,
            })
            if present(asso.from_role) then new_asso.from_role = asso.from_role end
            if present(asso.to_role) then new_asso.to_role = asso.to_role end
            if present(asso.between_label) then new_asso.between_label = asso.between_label end
            if present(asso.label) then
                self:mergePairLabel(graph, from_id, to_id, asso.label, {
                    visible_from = gate_from_ctx(ctx, chapter),
                })
            end
            if #(graph.associations or {}) > before then
                stats.associations = stats.associations + 1
            end
        else
            stats.skipped = stats.skipped + 1
        end
    end

    self:normalizeAssociations(graph)
    graph.imported_gedcom = parsed.path or graph.imported_gedcom
    self:applyRemovals(graph)
    return graph, stats
end

function SeriesGraph:firstSeenFromSnapshots(parsed_list)
    local first = { people = {}, families = {}, associations = {} }
    for _, parsed in ipairs(parsed_list or {}) do
        local chapter = parsed.chapter_index or 1
        for id in pairs(parsed.people or {}) do
            if not first.people[id] then first.people[id] = chapter end
        end
        for id in pairs(parsed.families or {}) do
            if not first.families[id] then first.families[id] = chapter end
        end
        for _, asso in ipairs(parsed.associations or {}) do
            local key = tostring(asso.from) .. ">" .. tostring(asso.to) .. ">" .. tostring(asso.rela or "")
            if not first.associations[key] then first.associations[key] = chapter end
        end
    end
    return first
end

return SeriesGraph
