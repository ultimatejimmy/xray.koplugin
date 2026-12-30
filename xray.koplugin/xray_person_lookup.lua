-- One person the reader asks about by selecting their name in the text.
--
-- What the model is told, and what is worked out here without it: the sentence of the first
-- mention, the dates that belong in their own fields, the death that has not happened yet at
-- this point of the story, and the entry that already describes this person.
local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
local utils = require(plugin_path .. "xray_utils")
local RichFields = require(plugin_path .. "xray_rich_fields")

local M = {}

local function trim(s)
    return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

local function text_of(value)
    return type(value) == "string" and trim(value) ~= "" and trim(value) or nil
end

-- The sentence of the passage that holds the selected words
function M.sentenceWith(passage, selected)
    if type(passage) ~= "string" or type(selected) ~= "string" or trim(selected) == "" then return nil end
    local flat = passage:gsub("%[PAGE %d+%]", " "):gsub("…", "..."):gsub("%s+", " ")
    local folded, wanted = utils.foldApostrophes(flat), utils.foldApostrophes(trim(selected):gsub("%s+", " "))
    -- Folding can shorten the text, so the sentence is cut from the folded copy itself
    local first, last = folded:lower():find(wanted:lower(), 1, true)
    if not first then return nil end
    local start, from = 1, 1
    while true do
        local _, stop = folded:find("[%.!%?]+[%s\"]+", from)
        if not stop or stop >= first then break end
        start, from = stop + 1, stop + 1
    end
    local stop = folded:find("[%.!%?]", last + 1) or #folded
    local sentence = trim(folded:sub(start, stop))
    if #sentence > 600 then return nil end
    return sentence
end

-- The passage up to the end of the sentence that holds the selection
function M.clampPassage(passage, selected)
    local _, last = passage:lower():find(selected:lower(), 1, true)
    if not last then return passage end
    local stop = passage:find("[%.!%?]", last + 1)
    if not stop or stop > last + 600 then stop = math.min(#passage, last + 200) end
    return passage:sub(1, stop)
end

local ABOUT = { ["vers"] = true, ["v."] = true, ["env."] = true, ["environ"] = true, ["c."] = true, ["ca"] = true,
    ["ca."] = true, ["circa"] = true, ["about"] = true, ["abt"] = true, ["hacia"] = true, ["um"] = true }
local BORN = { [""] = true, ["né"] = true, ["née"] = true, ["né en"] = true, ["née en"] = true, ["born"] = true, ["born in"] = true, ["nacido en"] = true, ["*"] = true }

local function read_year(words, year)
    words = trim(words):lower()
    local about = false
    for word in pairs(ABOUT) do
        if words == word or words:sub(-#word - 1) == " " .. word then
            about = true
            words = trim(words:sub(1, #words - #word))
            break
        end
    end
    return (about and "ABT " or "") .. year, words
end

-- "(vers 1280 - 1319)" -> "ABT 1280", "1319". Nil for a reign or any other pair of years.
function M.lifeSpan(inner)
    inner = inner:gsub("–", "-"):gsub("—", "-")
    local before, birth, between, death = inner:match("^([^%d]-)(%d%d%d%d?)%s*%-%s*([^%d]-)(%d%d%d%d?)%s*$")
    if not birth or tonumber(death) < tonumber(birth) or tonumber(death) - tonumber(birth) > 115 then return nil end
    local birth_date, left = read_year(before, birth)
    if not BORN[left] then return nil end
    local death_date, rest = read_year(between:gsub("†", ""), death)
    if rest ~= "" and not rest:find("^mort") and not rest:find("^d%S-c%S-d") and not rest:find("^died") then return nil end
    return birth_date, death_date
end

function M.yearOf(date)
    return tonumber(tostring(date or ""):match("(%d%d%d%d?)"))
end

local DEATH_WORDS = { "[Mm]orte? en", "[Mm]orte? vers", "[Dd]écédée? en", "[Dd]écédée? vers", "[Dd]ied in", "[Dd]ead in", "†" }

-- The text without the dates of a life. Returns it with the dates found.
function M.takeLifeDates(text, story_year)
    if type(text) ~= "string" then return text end
    local birth, death
    text = text:gsub("%s*%(([^()]*)%)", function(inner)
        local b, d = M.lifeSpan(inner)
        if not b then return nil end
        birth, death = birth or b, death or d
        return ""
    end)
    for _, words in ipairs(DEATH_WORDS) do
        for _, pattern in ipairs({ "%s*%(" .. words .. "%s*(%d%d%d%d?)%)", ",?%s*" .. words .. "%s*(%d%d%d%d?)" }) do
            text = text:gsub(pattern, function(year)
                -- A death the story has already told may stay
                if story_year and tonumber(year) <= story_year then return nil end
                death = death or year
                return ""
            end)
        end
    end
    return trim(text), birth, death
end

function M.storyYear(plugin)
    local narratives = plugin.book_data and plugin.book_data.chapter_narratives
    local reached = plugin.getCurrentChapterIndex and tonumber(plugin:getCurrentChapterIndex())
    local best
    for _, narrative in pairs(narratives or {}) do
        local chapter = tonumber(narrative.chapter_index)
        if not chapter or not reached or chapter <= reached then
            local year = M.yearOf(text_of(narrative.start) or text_of(narrative.date) or text_of(narrative.date_label))
            if year and (not best or year > best) then best = year end
        end
    end
    return best
end

-- Move what the model put in the wrong place to its own field. Returns the death to keep for
-- later, when it lies after this point of the story.
function M.tidyAnswer(item, passage, selected, story_year)
    local birth, death
    for _, field in ipairs({ "description", "biography", "role" }) do
        if type(item[field]) == "string" then
            local cleaned, b, d = M.takeLifeDates(item[field], story_year)
            item[field] = cleaned
            birth, death = birth or b, death or d
        end
    end
    birth = text_of(item.birth_date) or birth
    if birth and M.yearOf(birth) then
        local lead = birth:match("^([^%d]*)%d%d%d%d?$")
        if lead and ABOUT[trim(lead):lower()] then birth = "ABT " .. M.yearOf(birth) end
        item.birth_date = birth
        if birth:find("^ABT ") then item.birth_estimated = true end
    else
        item.birth_date = nil
    end
    -- The reader's own page decides, not what the model calls the first mention
    item.first_mention = M.sentenceWith(passage, selected) or text_of(item.first_mention)
    for _, field in ipairs({ "birth_place", "occupation", "gender" }) do item[field] = text_of(item[field]) end

    death = text_of(item.death_date) or death
    local place, year = text_of(item.death_place), M.yearOf(death)
    item.death, item.death_date, item.death_place = nil, nil, nil
    if not year then return nil end
    if story_year and year <= story_year then
        item.death_date, item.death_place = death, place
        return nil
    end
    return { death_date = death, death_place = place, year = year }
end

local PARTICLES = { de = true, du = true, des = true, d = true, la = true, le = true, les = true, l = true, of = true, the = true, von = true, van = true, di = true }

local function name_words(name)
    local words, count = {}, 0
    for word in utils:utf8Lower(utils.foldApostrophes(tostring(name or ""))):gsub("[%s%-',%.%(%)]+", " "):gmatch("%S+") do
        if not PARTICLES[word] and not words[word] then
            words[word] = true
            count = count + 1
        end
    end
    return words, count
end

-- "Jean II de Viennois" and "Jean II, dauphin de Viennois", but not "Jean de Viennois" and
-- "Jeanne de Viennois"
function M.sameName(a, b)
    local left, left_count = name_words(a)
    local right, right_count = name_words(b)
    if left_count == 0 or right_count == 0 then return false end
    if left_count > right_count then left, right = right, left end
    for word in pairs(left) do
        if not right[word] then return false end
    end
    return true
end

-- "jean ii" for "Jean II de la Tour du Pin": enough to tell two holders of one title apart
local function numbered_name(name)
    local given, number = utils:utf8Lower(utils.foldApostrophes(tostring(name or ""))):match("^(%S+)%s+([ivx]+)%f[^ivx]")
    if not given then return nil end
    local after = utils:utf8Lower(tostring(name)):sub(#given + #number + 2, #given + #number + 2)
    if after ~= "" and not after:find("[%s,%.]") then return nil end
    return given .. " " .. number
end

local function title_key(text)
    return (utils.nameKey(text):gsub("^l[ea]s? ", ""):gsub("^l'", ""):gsub("^the ", ""))
end

local function holds_title(person, title)
    if #title < 6 then return false end
    for _, field in ipairs({ "occupation", "role" }) do
        if type(person[field]) == "string" and title_key(person[field]) == title then return true end
    end
    for _, alias in ipairs(type(person.aliases) == "table" and person.aliases or {}) do
        if type(alias) == "string" and title_key(alias) == title then return true end
    end
    return false
end

-- Several entries for one numbered name and title are one person: the first one met is kept
local function earliest(self, found)
    local best, best_at
    for _, person in ipairs(found) do
        local gate = person.visible_from or {}
        local at = (tonumber(gate.chapter_index) or 0) * 10000 + (tonumber(gate.page_hint) or 0)
        if self.isEntityVisibleAtCurrentPosition and not self:isEntityVisibleAtCurrentPosition(person) then at = at + 1e8 end
        if not best or at < best_at then best, best_at = person, at end
    end
    return best
end

-- The entry that already holds this person, also when a scan of a later chapter prepared it
function M:findLookedUpPerson(item, selected, rejected)
    local key = utils.nameKey(item.name)
    local refused = {}
    for _, name in ipairs(rejected or {}) do refused[utils.nameKey(name)] = true end
    local number, titles = numbered_name(item.name), { title_key(selected), title_key(item.occupation), title_key(item.role) }
    local exact, same = nil, {}
    for _, person in ipairs(self.characters or {}) do
        if not refused[utils.nameKey(person.name)] then
            if utils.nameKey(person.name) == key then exact = person end
            local titled = false
            for _, title in ipairs(titles) do titled = titled or holds_title(person, title) end
            if number and titled and numbered_name(person.name) == number then table.insert(same, person) end
        end
    end
    self._same_person_entries = nil
    if #same > 0 then
        if #same > 1 then self._same_person_entries = same end
        return earliest(self, same)
    end
    if exact then return exact end
    local given = { [utils.nameKey(selected)] = true }
    for _, alias in ipairs(type(item.aliases) == "table" and item.aliases or {}) do
        if type(alias) == "string" then given[utils.nameKey(alias)] = true end
    end
    local found
    for _, person in ipairs(self.characters or {}) do
        local shared = given[utils.nameKey(person.name)]
        for _, alias in ipairs(type(person.aliases) == "table" and person.aliases or {}) do
            shared = shared or (type(alias) == "string" and (given[utils.nameKey(alias)] or utils.nameKey(alias) == key))
        end
        if shared and not refused[utils.nameKey(person.name)] and M.sameName(person.name, item.name) then
            -- Two candidates: nothing tells them apart
            if found then return nil end
            found = person
        end
    end
    return found
end

local ROLE_WORDS = { parent = "parent", child = "child", sibling = "brother or sister", spouse = "husband or wife" }

local function described(person, with_role)
    local names = {}
    for i, alias in ipairs(type(person.aliases) == "table" and person.aliases or {}) do
        if i > 4 then break end
        table.insert(names, tostring(alias))
    end
    local line = tostring(person.name)
    if #names > 0 then line = line .. " (also: " .. table.concat(names, ", ") .. ")" end
    if with_role and text_of(person.role) then line = line .. " - " .. trim(person.role) end
    if with_role and text_of(person.occupation) then line = line .. " - " .. trim(person.occupation) end
    return line
end

-- People of the passage with their known family, then the other names
function M:knownPeopleForLookup(passage)
    local present, others = {}, {}
    local folded = utils:utf8Lower(utils.foldApostrophes(tostring(passage or "")))
    local named = RichFields.mentionFinder(passage, self.characters)
    for _, person in ipairs(self.characters or {}) do
        if type(person.name) == "string" and (not self.isEntityVisibleAtCurrentPosition or self:isEntityVisibleAtCurrentPosition(person)) then
            local title = title_key(person.occupation)
            local titled = #title >= 8 and folded:find(utils:utf8Lower(title), 1, true) ~= nil
            if #present < 14 and (titled or named(person)) then
                table.insert(present, person)
            elseif #others < 150 then
                table.insert(others, person.name)
            end
        end
    end
    local graph, ctx, store
    pcall(function()
        store = self:getSeriesGraphStore()
        graph, ctx = self:loadOrCreateSeriesGraph()
    end)
    local lines = {}
    for _, person in ipairs(present) do
        table.insert(lines, "- " .. described(person, true))
        pcall(function()
            local node = graph and store:findPersonForCharacter(graph, person)
            for i, row in ipairs(node and store:listRelations(graph, node.id, ctx) or {}) do
                local other = graph.people[row.other_id]
                if i > 14 or not other then break end
                local role = ROLE_WORDS[row.role] or row.pair_label or row.role
                if row.kind == "blood" then
                    table.insert(lines, "    " .. tostring(role) .. ": " .. described(other, false))
                end
            end
        end)
    end
    return table.concat(lines, "\n"), table.concat(others, ", ")
end

-- `correction`: the answer keeps the shape the correction of a wrong link asks for
function M:personLookupRules(selected, passage, correction)
    local present, others = self:knownPeopleForLookup(passage)
    local kinship = self.ai_helper and self.ai_helper.kinshipRulesInstruction and self.ai_helper:kinshipRulesInstruction() or ""
    return table.concat({
        "RULES FOR A PERSON (they replace every rule above that says otherwise):",
        "- Any person, real or invented, has the type \"character\". Never answer \"historical_figure\" for somebody named in the text.",
        "- `description` and `role` say only what the text shows up to the selected words. Never write there a birth year, a death year, or anything that happens later in the story or in history.",
        "- If the person is real, you may use what you know for three things only: their full name, `birth_date` and `birth_place`, and `death_date` and `death_place`. The application hides the death until the story reaches it. Write \"ABT 1280\" for an approximate year. Leave a field empty when you are not sure.",
        "- `first_mention` is the sentence of the text that holds the selected words, copied word for word.",
        "- If the person is one of the KNOWN PEOPLE, use exactly that name. A title in the text (\"the dauphin of X\") names the known person who holds that title, even under another name: look at the titles and the families below before you create anybody.",
        "- `relations` holds every link that the sentence with the selected words states or proves, with the KNOWN PEOPLE. Never leave it empty when that sentence gives a kinship, a marriage, an alliance, or a service.",
        "- Work out the marriage behind an in-law link when KNOWN PEOPLE proves it. If the text calls X the brother-in-law of Y, and a sister of Y bears the feminine form of X's title or is known as his wife, return BOTH the in-law link between X and Y and the marriage between X and that sister. If several people fit, return only the in-law link.",
        "- One object per pair. Each needs a `quote` copied from the text.",
        "The `item` of a person has these fields:",
        (correction and '{"same_person":false,"type":"character","item":{"name":"",' or '{"is_valid":true,"type":"character","item":{"name":"",') ..
        '"aliases":[],"role":"","gender":"","occupation":"","description":"","birth_date":"","birth_place":"","death_date":"","death_place":"","first_mention":""},'
            .. '"relations":[{"kind":"FAM","type":"spouse","from":"Name A","to":"Name B","from_role":"","to_role":"","between":"married","note":"","quote":""},'
            .. '{"kind":"ASSO","type":"asso","from":"Name A","to":"Name C","from_role":"what A is to C","to_role":"what C is to A","between":"","note":"","quote":""}]}',
        correction and table.concat({
            "The selected words may not name a person. Then set `type` to \"location\" for a place, or to \"term\" for an object, an office, an institution, an event, or a notion, give `item` a `name`, `aliases` and a one-sentence `description` taken from the text, and leave `relations` empty. If the reader's hint says what it is, follow the hint.",
            "KNOWN PLACES AND TERMS OF THIS PASSAGE (use exactly these names):",
            self.knownThingsForLookup and self:knownThingsForLookup(passage) or "None",
        }, "\n") or "",
        kinship,
        "KNOWN PEOPLE NAMED IN THIS PASSAGE, WITH THEIR FAMILY:",
        present ~= "" and present or "None",
        "OTHER KNOWN PEOPLE:",
        others ~= "" and others or "None",
    }, "\n")
end

-- Make one lasting person of the entries findLookedUpPerson found for the same numbered name and
-- title. The sheet of `keep` stays as it is: another entry can come from a chapter not read yet.
function M:joinSamePerson(keep, entries)
    entries = entries or self._same_person_entries
    self._same_person_entries = nil
    if not entries or not self.mergeForGood then return 0 end
    local joined, story_year = 0, M.storyYear(self)
    for _, other in ipairs(entries) do
        if other ~= keep then
            local held
            for _, text in ipairs({ other, unpack(type(other.history) == "table" and other.history or {}) }) do
                for _, field in ipairs({ "description", "biography", "role" }) do
                    local cleaned, _, death = M.takeLifeDates(text[field], story_year)
                    text[field] = cleaned
                    held = held or death
                end
            end
            local own = text_of(keep.description) or (self:isEntityVisibleAtCurrentPosition(other) and text_of(other.description)) or nil
            local gates = keep.alias_visible_from
            -- The tree has its own copy of the other entry: its text must not take over either
            pcall(function()
                local graph = self:loadOrCreateSeriesGraph()
                local twin = self:getSeriesGraphStore():findPersonForCharacter(graph, other)
                if twin and twin.id ~= keep.graph_id and utils.nameKey(twin.name) == utils.nameKey(other.name) then
                    twin.description, twin.states = nil, nil
                    for _, field in ipairs(RichFields.TEXT_FIELDS) do twin[field] = nil end
                end
            end)
            if self:mergeForGood(self.characters, "characters", keep, other, own, true) then
                keep.alias_visible_from = gates
                joined = joined + 1
                local year = M.yearOf(held)
                if year and not text_of(keep.death_date) then
                    self:holdDeath(keep, { death_date = held, year = year }, keep.visible_from or {})
                end
                for _, binding in ipairs(self.book_data.mention_bindings or {}) do
                    if binding.chosen == other.name then binding.chosen = keep.name end
                end
                self:log("XRayPlugin: '" .. tostring(other.name) .. "' joined to '" .. tostring(keep.name) .. "', the same person")
            end
        end
    end
    if joined > 0 then self._visibility_cache = nil end
    return joined
end

-- Keep a death for the day the story reaches its year
function M:holdDeath(person, held, gate)
    if not held then return end
    person.pending_rich = person.pending_rich or {}
    for _, entry in ipairs(person.pending_rich) do
        if entry.death_year == held.year then return end
    end
    table.insert(person.pending_rich, {
        gate = { book_index = gate.book_index, chapter_index = gate.chapter_index, page_hint = gate.page_hint, chapter_end_page = gate.ch_end_page },
        defer_death = true,
        death_year = held.year,
        src = { name = person.name, death_date = held.death_date, death_place = held.death_place },
    })
end

-- Links of the answer, under the name the person has here
function M:addLookupRelations(relations, person, other_names, gate)
    if type(relations) ~= "table" or #relations == 0 or not self.mergeChapterDeltaRelations then return end
    local own = {}
    for _, name in ipairs(other_names) do own[utils.nameKey(name)] = true end
    local list = {}
    for _, relation in ipairs(relations) do
        if type(relation) == "table" then
            local copy = {}
            for key, value in pairs(relation) do copy[key] = value end
            if own[utils.nameKey(copy.from)] then copy.from = person.name end
            if own[utils.nameKey(copy.to)] then copy.to = person.name end
            table.insert(list, copy)
        end
    end
    return self:mergeChapterDeltaRelations({ relations = list }, {
        chapter_index = gate.chapter_index,
        page_hint = gate.page_hint,
        characters = self.characters,
        append = true,
    })
end

return M
