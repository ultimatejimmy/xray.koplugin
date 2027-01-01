--[[
    xray_fix_ai.lua
    "Fix with AI" for one character, or for the link between two.

    1. The reader says what is wrong (optional) and where to look: this chapter, this book or
       the series, never past the page being read.
    2. The passages naming the character are found here (xray_passages.lua); only they are sent.
    3. Each change in the answer needs a passage that proves it (readFixAnswer).
    4. The reader sees every change, before and after, and accepts or refuses each of them.
       Accepted ones count as the reader's own edits. Refused ones are not proposed again.
]]

local UIManager = require("ui/uimanager")
local ButtonDialog = require("ui/widget/buttondialog")
local InfoMessage = require("ui/widget/infomessage")

local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
local utils = require(plugin_path .. "xray_utils")
local Evidence = require(plugin_path .. "xray_evidence")
local Passages = require(plugin_path .. "xray_passages")
local Store = require(plugin_path .. "xray_correction_store")
local TextDialog = require(plugin_path .. "xray_text_dialog")
local ReferenceFacts = require(plugin_path .. "xray_reference_facts")

local ok_lfs, lfs = pcall(require, "libs/libkoreader-lfs")
if not ok_lfs or type(lfs) ~= "table" then lfs = nil end

local M = {}

local key_of = utils.nameKey
local CHARS_PER_TOKEN = 3.5
local REQUEST_TOKENS = 3000     -- instructions and sheet, on top of the passages
local TIMEOUT = 300
local FAMILY = { parent = true, child = true, spouse = true, sibling = true }
local OPPOSITE = { parent = "child", child = "parent", spouse = "spouse", sibling = "sibling" }
-- What the AI may change, in the order it is shown.
local FIELDS = { "description", "role", "occupation", "gender", "birth_date", "birth_place", "death_date",
    "death_place", "physical_traits", "mental_traits", "opinions", "decisive_actions" }
local FREE_TEXT = { description = true, role = true, occupation = true, physical_traits = true,
    mental_traits = true, opinions = true, decisive_actions = true }
local IS_FIELD = {}
for _, field in ipairs(FIELDS) do IS_FIELD[field] = true end

local function t(self, key, fallback)
    local text = self.loc and self.loc.t and self.loc:t(key)
    if text and text ~= "" and text ~= key then return text end
    return fallback
end

local function filled(value)
    return type(value) == "string" and value:match("%S") ~= nil
end

local function notify(text, timeout)
    UIManager:show(InfoMessage:new{ text = text, timeout = timeout or 5 })
end

-- ── Text of the books, up to the page being read ────────────────────────────

local function text_between(doc, from, to)
    local ok, text = pcall(function() return doc:getTextFromXPointers(from, to) end)
    return ok and type(text) == "string" and text or ""
end

-- Narrative chapters of an open book, with their text. `last_page` cuts the current one.
local function chapters_of(self, doc, toc, book_index, last_page, ui)
    local list = self:buildSeriesScanChapters(toc, function(title)
        return self.isNonNarrativeChapter and self:isNonNarrativeChapter(title)
    end)
    local by_xpointer = doc.getTextFromXPointers ~= nil and list[1] ~= nil and list[1].xpointer ~= nil
    local out = {}
    for i, chapter in ipairs(list) do
        if last_page and tonumber(chapter.page) and chapter.page > last_page then break end
        local after = toc[(chapter.toc_index or 0) + 1]
        local is_last = last_page and not (after and tonumber(after.page) and after.page <= last_page)
        local text
        if by_xpointer then
            local to = after and after.xpointer
            if is_last then
                local ok, xp = pcall(function() return doc:getPageXPointer(last_page + 1) end)
                if ok and xp then to = xp end
            end
            if not to then
                local ok, xp = pcall(function() return doc:getEndXPointer() end)
                to = ok and xp or nil
            end
            text = to and text_between(doc, chapter.xpointer, to) or ""
        elseif ui then
            local analyzer = require(plugin_path .. "xray_chapteranalyzer")
            text = analyzer:getSingleChapterText(ui, chapter, list[i + 1], is_last and last_page or nil, 400000) or ""
        end
        table.insert(out, { book_index = book_index, chapter_index = chapter.narrative_chapter or chapter.scan_index,
            title = chapter.title, text = text or "" })
    end
    return out
end

function M:currentBookChapters()
    local ui = self.ui
    local toc = self._getFlatToc and self:_getFlatToc() or utils:flattenTOC(ui.document:getToc()) or {}
    local ctx = self:getSeriesGraphContext()
    local page = ctx.full_book and ui.document:getPageCount() or tonumber(ctx.page) or 1
    return chapters_of(self, ui.document, toc, tonumber(ctx.book_index) or 1, page, ui)
end

-- Earlier volumes are large files that take long to open: their text is kept on disk.
local function text_file(slug, index)
    return require("datastorage"):getSettingsDir() .. "/xray/text/" .. slug .. "_" .. tostring(index) .. ".lua"
end

local function stamp_of(path)
    local info = lfs and lfs.attributes and lfs.attributes(path)
    return info and (tostring(info.modification) .. ":" .. tostring(info.size)) or nil
end

local function stored_text(slug, book)
    local stamp = stamp_of(book.path)
    local data = stamp and utils.loadLuaTableFile and stamp_of(text_file(slug, book.index)) and utils.loadLuaTableFile(text_file(slug, book.index))
    return type(data) == "table" and data.stamp == stamp and type(data.chapters) == "table" and data.chapters or nil
end

local function store_text(slug, book, chapters)
    local path, stamp = text_file(slug, book.index), stamp_of(book.path)
    if not stamp then return end
    pcall(function() lfs.mkdir(path:match("^(.*)/")) end)
    local file = io.open(path .. ".tmp", "w")
    if not file then return end
    file:write(("return { stamp = %q, chapters = {\n"):format(stamp))
    for _, chapter in ipairs(chapters) do
        file:write(("{ book_index = %d, chapter_index = %d, title = %q, text = %q },\n"):format(
            chapter.book_index, chapter.chapter_index, chapter.title or "", chapter.text))
    end
    file:write("} }\n")
    file:close()
    os.remove(path)
    os.rename(path .. ".tmp", path)
end

-- The text of a volume if it is kept already, nil if not: nothing is opened
function M:storedVolumeChapters(slug, book) return slug and stored_text(slug, book) or nil end

function M:earlierVolumes()
    local ctx, list = self:getSeriesGraphContext(), {}
    if not ctx.slug or not tonumber(ctx.book_index) then return list, ctx end
    for _, book in ipairs(self.listSeriesScanBooks and self:listSeriesScanBooks() or {}) do
        if not book.is_current and tonumber(book.index) and book.index < tonumber(ctx.book_index) then table.insert(list, book) end
    end
    return list, ctx
end

-- done(chapters, unread) with every earlier volume in order, one volume per tick. `unread`
-- holds the titles of those that could not be read.
function M:earlierVolumeChapters(done, on_volume, is_cancelled)
    local books, ctx = self:earlierVolumes()
    local all, unread, i = {}, {}, 0
    local function step()
        if self.destroyed or (is_cancelled and is_cancelled()) then return end
        i = i + 1
        local book = books[i]
        if not book then return done(all, unread) end
        local chapters = stored_text(ctx.slug, book)
        if not chapters and on_volume then on_volume(book, i, #books) end
        UIManager:scheduleIn(chapters and 0 or 0.3, function()
            if self.destroyed or (is_cancelled and is_cancelled()) then return end
            if not chapters then
                local handle = self:openSeriesScanDocument(book.path)
                if handle then
                    local ok, found = pcall(function()
                        return chapters_of(self, handle.document, utils:flattenTOC(handle.document:getToc()) or {}, book.index)
                    end)
                    self:closeSeriesScanDocument(handle)
                    local size = 0
                    for _, chapter in ipairs(ok and found or {}) do size = size + #chapter.text end
                    if size > 0 then
                        chapters = found
                        store_text(ctx.slug, book, chapters)
                    end
                end
            end
            if not chapters then table.insert(unread, book.title or tostring(book.index)) end
            for _, chapter in ipairs(chapters or {}) do table.insert(all, chapter) end
            step()
        end)
    end
    step()
end

-- ── Request ─────────────────────────────────────────────────────────────────

local function role_between(item, me)
    -- "other" links are told from the first person's side.
    return item.from == me and item.rela or nil, item.from ~= me and item.rela or nil
end

-- Recorded links of `me`, as { other_id, link, mine, theirs, item }; `link` says what the
-- other person is to `me`.
local function links_of(store, graph, me, other_id)
    local ids, out = {}, {}
    if other_id then
        ids[other_id] = true
    else
        for _, fam in pairs(graph.families or {}) do
            local members, inside = {}, false
            for _, id in ipairs({ fam.husb or false, fam.wife or false }) do if id then table.insert(members, id) end end
            for _, child in ipairs(fam.children or {}) do table.insert(members, store:childId(child)) end
            for _, id in ipairs(members) do inside = inside or id == me end
            if inside then for _, id in ipairs(members) do ids[id] = true end end
        end
        for _, asso in ipairs(graph.associations or {}) do
            if asso.from == me then ids[asso.to] = true elseif asso.to == me then ids[asso.from] = true end
        end
        ids[me] = nil
    end
    for id in utils.sortedPairs(ids) do
        for _, item in ipairs(graph.people[id] and store:linksBetween(graph, me, id) or {}) do
            local link = item.link
            if link == "parent" then link = item.from == me and "child" or "parent" end
            local mine, theirs = role_between(item, me)
            table.insert(out, { other_id = id, link = link, mine = link == "other" and mine or nil, theirs = link == "other" and theirs or nil, item = item })
        end
    end
    return out
end

function M:currentFixValues(character, person, ctx, store)
    local view = store:resolvePersonAt(person, ctx) or person
    local sheet = self.resolvedCharacterForGraph and character and self:resolvedCharacterForGraph(character) or character or {}
    local values = {}
    for _, field in ipairs(FIELDS) do
        values[field] = filled(sheet[field]) and sheet[field] or filled(view[field]) and view[field] or nil
    end
    values.first_mention = filled(sheet.first_mention) and sheet.first_mention or view.first_mention
    values.aliases = view.aliases or {}
    return values
end

-- The people the reader has met whose name, or another name of theirs, stands in the passages
function M.peopleNamedIn(job)
    local RelationLabels = require(plugin_path .. "xray_relation_labels")
    local function plain(text) return " " .. RelationLabels.fold(utils:utf8Lower(text)):gsub("%p", " "):gsub("%s+", " ") .. " " end
    local texts = {}
    for i, passage in ipairs(job.passages) do texts[i] = plain(passage.text) end
    local all, out = table.concat(texts, "\n"), {}
    for _, view in ipairs(job.store:visiblePeople(job.graph, job.ctx)) do
        if view.id ~= job.person.id then
            local found = all:find(plain(view.name), 1, true) and "" or nil
            for _, alias in ipairs(not found and view.aliases or {}) do
                if type(alias) == "string" and #alias >= 3 and all:find(plain(alias), 1, true) then found = " (" .. alias .. ")" break end
            end
            if found then table.insert(out, view.name .. found) end
        end
    end
    return out
end

-- job = { person, other, graph, store, ctx, values, note, passages, people, refused }
function M:fixPrompt(job)
    local person, other = job.person, job.other
    local lines = {}
    local function add(...) for _, line in ipairs({ ... }) do table.insert(lines, line) end end
    add("You check what a reader's notes say about one character against the book itself, and return only what must change.",
        "CHARACTER: " .. person.name,
        "OTHER NAMES IN THE NOTES: " .. (#job.values.aliases > 0 and table.concat(job.values.aliases, " | ") or "none"))
    if other then add("ONLY THE LINK WITH THIS PERSON IS TO BE CHECKED: " .. other.name) end
    if job.complete then
        add("THE READER ASKS TO COMPLETE THE SHEET. They have just read the passages below and expect the notes to gain everything these tell about " .. person.name .. ". Work in this order:",
            "1. Read the passages sentence by sentence and keep each one that says something of " .. person.name .. ", named, called by a title, or meant by a pronoun: past or present office, service, rank, origin, age, family, looks, character, opinion, what they did before and what they do here. What is told of the past, in a memory or in passing, counts as much as the present.",
            "2. For each of these facts, look at the notes. A fact they do not have is a change: fill the empty note, or return the whole `description` (or other long text) with the fact added to it.",
            "3. Take the people named in the passages one by one. Say what " .. person.name .. " is, or was, to each of them: service, office, protection, trust, debt, complicity, conflict, family. A link with somebody who is dead counts. Return add_link for each one the passages state or plainly show and the notes do not have.",
            "Return no change only when the passages truly tell nothing that the notes lack.")
        local named = self.peopleNamedIn(job)
        if #named > 0 then
            add("PEOPLE OF THE NOTES WHO ARE NAMED IN THE PASSAGES (write these names exactly so in `other`):")
            for _, one in ipairs(named) do add("- " .. one) end
        end
    end
    if filled(job.note) then add("WHAT THE READER SAYS IS WRONG (trust it): " .. job.note) end
    add("", "NOTES TO CHECK:")
    if not other then
        for _, field in ipairs(FIELDS) do add("- " .. field .. ": " .. (job.values[field] or "(empty)")) end
        add("- first_mention: " .. (job.values.first_mention or "(empty)"))
    end
    local links = links_of(job.store, job.graph, person.id, other and other.id)
    add("LINKS IN THE NOTES (what the other person is to " .. person.name .. "):")
    if #links == 0 then add("- none") end
    for _, link in ipairs(links) do
        local text = link.link
        if link.link == "other" then
            text = link.mine and ("other, " .. person.name .. " is: " .. link.mine) or ("other, they are: " .. tostring(link.theirs))
        end
        add("- " .. job.graph.people[link.other_id].name .. " | " .. text)
    end
    local alike = self.sameGivenNameNote and self.sameGivenNameNote(job.people, person.name .. " " .. (other and other.name or "")) or ""
    if alike ~= "" then add("", alike) end
    if #job.refused > 0 then
        add("", "ALREADY REFUSED BY THE READER (do not propose these again, in any wording):")
        for _, entry in ipairs(job.refused) do add("- " .. entry.text) end
    end
    add("",
        "RULES:",
        job.complete and "- Somebody else may have the same name or title: use only what is said of " .. person.name .. ". Leave `not_about` empty."
            or "- The passages were found by searching for the names. Some are about somebody else who has the same name or title. List their numbers in `not_about` and use nothing from them.",
        "- Use only the passages. No outside knowledge, no guess. An empty note stays empty when no passage fills it.",
        "- Return only changes: a wrong note, a missing fact, a missing link. Never return a note that is already right or a mere rewording.",
        "- `description` and other long texts replace the old text: keep everything in it that is right.",
        "- Every change needs `quote`: 5 to 30 consecutive words copied EXACTLY from one passage, in the language of the book, never translated. A program looks it up and throws the change away when it is not there. When the reader's own words above are the only source, set `from_note` to true instead.",
        "- `first_mention`: the sentence where the character is first named, from the earliest passage that is really about them. Return it only when the note is empty or a passage before it names them.",
        "- Dates: YYYY, YYYY-MM-DD, or ABT YYYY when worked out from an age.",
        "- `reason`: one short sentence for the reader, in the output language.",
        "",
        "ANSWER with JSON only:",
        '{"not_about":["P2"],"changes":[')
    if not other then
        add('{"type":"field","field":"' .. table.concat(FIELDS, "|") .. '","value":"","quote":"","reason":""},',
            '{"type":"first_mention","quote":"","reason":""},',
            '{"type":"add_alias","alias":"","quote":"","reason":""},',
            '{"type":"remove_alias","alias":"","quote":"","reason":""},')
    end
    add('{"type":"add_link","other":"full name as in the notes","link":"parent|child|spouse|sibling|other","role":"","other_role":"","quote":"","reason":""},',
        '{"type":"remove_link","other":"","link":"","role":"","quote":"","reason":""}]}',
        "- `link` is what the other person is TO " .. person.name .. ": parent means the other person is the parent. Use other for every link that is not parent, child, spouse, or sibling by blood; then `role` is what " .. person.name .. " is to them and `other_role` what they are to " .. person.name .. ".",
        "- To replace a wrong link return the right one with add_link; also return remove_link for the wrong one.")
    local helper = self.ai_helper
    if helper and helper.kinshipRulesInstruction then add("", helper:kinshipRulesInstruction()) end
    if helper and helper.getTargetLanguageMandate then
        add("", helper:getTargetLanguageMandate(), "`quote` is the only exception: it stays in the language of the book.")
    end
    add("", "PASSAGES:")
    for i, passage in ipairs(job.passages) do
        add(("[P%d | volume %s, chapter %s%s]"):format(i, tostring(passage.book_index or "?"), tostring(passage.chapter_index or "?"),
            passage.names and #passage.names > 0 and (" | found by: " .. table.concat(passage.names, ", ")) or ""), passage.text, "")
    end
    local prompt = table.concat(lines, "\n")
    return helper and helper.sanitize_utf8 and helper:sanitize_utf8(prompt) or prompt
end

-- ── Reading the answer ──────────────────────────────────────────────────────

-- Share of the words of `a` that `b` has too.
local function likeness(a, b)
    local words, total, common = {}, 0, 0
    for word in key_of(b):gmatch("[^%s%p]+") do words[word] = true end
    for word in key_of(a):gmatch("[^%s%p]+") do
        total = total + 1
        if words[word] then common = common + 1 end
    end
    return total > 0 and common / total or 0
end

function M.isRefusedChange(refused, change)
    for _, entry in ipairs(refused or {}) do
        if entry.sign == change.sign then return true end
        if change.free and entry.field == change.field and likeness(change.after, entry.value) >= 0.6 then return true end
    end
    return false
end

function M:refusedChanges(slug, name)
    local out = {}
    for _, entry in ipairs(Store.load(slug)) do
        if entry.kind == "refused" and key_of(entry.name) == key_of(name) then table.insert(out, entry) end
    end
    return out
end

local function is_date(value)
    return value:match("^%d%d%d%d?$") or value:match("^%d%d%d%d?%-%d%d?%-?%d*$") or value:match("^ABT %d%d%d%d?$")
end

local function link_text(self, link, mine, theirs, me_name, other_name)
    if link == "other" then
        local text = mine and ("%s : %s"):format(me_name, mine) or ("%s : %s"):format(other_name, theirs or "?")
        if mine and theirs then text = text .. (" / %s : %s"):format(other_name, theirs) end
        return text
    end
    -- Said from the character's side: "child of", when the other one is the parent.
    return ("%s — %s — %s"):format(me_name, t(self, "fix_link_" .. link, OPPOSITE[link] .. " of"), other_name)
end

-- The changes of an answer that hold: proved, new, allowed, and not refused before.
function M:readFixAnswer(answer, job)
    local changes, dropped = {}, {}
    if type(answer) ~= "table" then return nil end
    local person, graph, store = job.person, job.graph, job.store
    local not_about = {}
    for _, label in ipairs(type(answer.not_about) == "table" and answer.not_about or {}) do
        not_about[tonumber(tostring(label):match("%d+")) or 0] = true
    end
    local indexes = {}
    for i, passage in ipairs(job.passages) do
        if job.complete or not not_about[i] then table.insert(indexes, { passage = passage, index = Evidence.index(passage.text) }) end
    end
    local function proof(quote)
        for _, item in ipairs(indexes) do
            if Evidence.hasQuote(item.index, quote) then return item.passage end
        end
    end
    local facts = ReferenceFacts.forSeries(job.ctx.slug)
    local verified = facts and facts.by_name[key_of(person.name)]
    local sheet = job.character or {}

    local function add(raw, change)
        local passage = proof(raw.quote)
        local by_note = not passage and raw.from_note == true and filled(job.note)
        if not passage and not by_note then return "no proof" end
        change.quote = passage and raw.quote or nil
        change.from_note = by_note or nil
        change.book_index, change.chapter_index = passage and passage.book_index, passage and passage.chapter_index
        change.reason = filled(raw.reason) and raw.reason or nil
        if M.isRefusedChange(job.refused, change) then return "refused before" end
        for _, other in ipairs(changes) do if other.sign == change.sign then return "twice" end end
        change.accepted = not change.own
        table.insert(changes, change)
    end

    local function read(raw)
        if raw.type == "field" and not job.other then
            local field, value = raw.field, raw.value
            if not IS_FIELD[field] or not filled(value) then return "unknown field" end
            value = value:match("^%s*(.-)%s*$")
            local before = job.values[field]
            if key_of(value) == key_of(before) then return "already so" end
            if field:find("_date", 1, true) and not is_date(value) then return "not a date" end
            if field == "gender" and (not utils.genderKey(value) or utils.genderKey(value) == utils.genderKey(before)) then return "already so" end
            if verified and ((field == "birth_date" and verified.birth ~= nil) or (verified.fields and verified.fields[field])) then return "verified fact" end
            return add(raw, { kind = "field", field = field, before = before, after = value, value = value,
                own = Store.pinned(sheet, field) or Store.pinned(person, field), free = FREE_TEXT[field],
                sign = "field|" .. field .. "|" .. key_of(value) })
        elseif raw.type == "first_mention" and not job.other then
            local passage = proof(raw.quote)
            if not passage then return "no proof" end
            local before = job.values.first_mention
            if filled(before) then
                -- Where the noted sentence stands, if the text that was searched has it at all.
                local at
                for n, chapter in ipairs(job.chapters or {}) do
                    if not at and Evidence.hasQuote(Evidence.index(chapter.text), before) then at = n end
                end
                if at and at < passage.chapter then return "not earlier" end
                if at == passage.chapter then
                    local text = job.chapters[at].text
                    local old = text:find(before:sub(1, 40), 1, true)
                    if not old or old <= (text:find(raw.quote:sub(1, 40), 1, true) or passage.from) then return "not earlier" end
                elseif not at and not job.from_start then
                    return "earlier volumes were not searched"
                end
            end
            return add(raw, { kind = "field", field = "first_mention", before = before, after = raw.quote, value = raw.quote,
                own = Store.pinned(sheet, "first_mention") or Store.pinned(person, "first_mention"),
                sign = "field|first_mention|" .. key_of(raw.quote) })
        elseif (raw.type == "add_alias" or raw.type == "remove_alias") and not job.other then
            local alias = raw.alias
            if not filled(alias) or key_of(alias) == key_of(person.name) then return "not an alias" end
            local has = false
            for _, known in ipairs(job.values.aliases) do has = has or key_of(known) == key_of(alias) end
            local adding = raw.type == "add_alias"
            if has == adding then return "already so" end
            if adding then
                if utils.isOtherNumber(alias, person.name) then return "another ruler" end
                local owner = store:findPersonByPrimaryName(graph, alias)
                if owner and owner ~= person then return "the name of " .. owner.name end
                if verified and verified.aliases then return "verified fact" end
            end
            local pin = person.pins and person.pins.aliases or {}
            local own = sheet.name_backup ~= nil
            for _, name in ipairs(adding and pin.drop or pin.add or {}) do own = own or key_of(name) == key_of(alias) end
            return add(raw, { kind = "alias", alias = alias, adding = adding, own = own,
                before = not adding and alias or nil, after = adding and alias or nil, sign = raw.type .. "|" .. key_of(alias) })
        elseif raw.type == "add_link" or raw.type == "remove_link" then
            local other = filled(raw.other) and store:findPersonByName(graph, raw.other)
            if job.other then other = job.other end
            if not other or other == person then return "unknown person " .. tostring(raw.other) end
            local link = FAMILY[tostring(raw.link):lower()] and tostring(raw.link):lower() or "other"
            local mine, theirs = filled(raw.role) and raw.role or nil, filled(raw.other_role) and raw.other_role or nil
            local known = links_of(store, graph, person.id, other.id)
            local own = store:isPairEdited(graph, person.id, other.id)
            local function shown(item) return link_text(self, item.link, item.mine, item.theirs, person.name, other.name) end
            local function removal(items)
                local edits = {}
                for _, item in ipairs(items) do
                    table.insert(edits, { kind = "relation", action = "remove", me = person.id, other = other.id,
                        role = item.link, rela = item.mine, otherRela = item.theirs })
                end
                return edits
            end
            if raw.type == "remove_link" then
                local gone, before = {}, {}
                for _, item in ipairs(known) do
                    if item.link == link and (link ~= "other" or not mine or key_of(item.mine) == key_of(mine) or key_of(item.theirs) == key_of(mine)
                        or (theirs and key_of(item.theirs) == key_of(theirs))) then
                        table.insert(gone, item)
                        table.insert(before, shown(item))
                    end
                end
                if #gone == 0 then return "no such link" end
                return add(raw, { kind = "link", other = other.name, link = link, before = table.concat(before, "\n"), own = own,
                    edits = removal(gone), sign = "remove_link|" .. link .. "|" .. key_of(other.name) .. "|" .. key_of(mine) })
            end
            if link == "other" and not mine then return "no role" end
            local against, before = {}, {}
            for _, item in ipairs(known) do
                if item.link == link and (link ~= "other" or key_of(item.mine) == key_of(mine)) then return "already so" end
                if link ~= "other" and item.link ~= "other" then
                    table.insert(against, item)
                    table.insert(before, shown(item))
                end
            end
            if link == "parent" and not ReferenceFacts.generationPossible(other, person)
                or link == "child" and not ReferenceFacts.generationPossible(person, other) then return "impossible dates" end
            local edits = removal(against)
            table.insert(edits, { kind = "relation", action = "add", me = person.id, other = other.id, role = link,
                myRole = mine, theirRole = theirs, quote = raw.quote })
            return add(raw, { kind = "link", other = other.name, link = link, before = #before > 0 and table.concat(before, "\n") or nil,
                after = link_text(self, link, mine, theirs, person.name, other.name), own = own, edits = edits, adds = true,
                sign = "add_link|" .. link .. "|" .. key_of(other.name) .. "|" .. (link == "other" and key_of(mine) or "") })
        end
        return "unknown change"
    end

    for _, raw in ipairs(type(answer.changes) == "table" and answer.changes or {}) do
        local why = type(raw) == "table" and read(raw) or type(raw) ~= "table" and "not an object"
        if why then
            table.insert(dropped, why)
            if self.log then self:log(("XRayPlugin: Fix with AI, not shown (%s): %s %s"):format(why, tostring(type(raw) == "table" and raw.type), tostring(type(raw) == "table" and (raw.field or raw.alias or raw.other) or ""))) end
        end
    end
    -- "Parent" replaced by "sibling" already takes the parent link out: one line is enough.
    for i = #changes, 1, -1 do
        local change = changes[i]
        if change.kind == "link" and not change.adds and FAMILY[change.link] then
            for _, other in ipairs(changes) do
                if other.adds and other.other == change.other and other.before and other.before:find(change.before, 1, true) then
                    table.remove(changes, i)
                    break
                end
            end
        end
    end
    return changes, dropped
end

-- ── Applying what the reader accepted ───────────────────────────────────────

-- The accepted changes as edits in the website's format, see xray_companion_edits.lua.
function M.editsFor(job, changes)
    local fields, traits, any = {}, {}, false
    local birth, death = {}, {}
    local aliases, aliases_changed = {}, false
    for _, alias in ipairs(job.values.aliases) do table.insert(aliases, alias) end
    local edits = {}
    for _, change in ipairs(changes) do
        if change.kind == "field" then
            any = true
            local what, part = change.field:match("^(%a+)_(%a+)$")
            if what == "birth" or what == "death" then
                (what == "birth" and birth or death)[part] = change.value
            elseif change.field == "first_mention" then
                fields.firstMentions = { change.value }
            elseif change.field == "gender" then
                fields.sex = utils.genderKey(change.value) == "female" and "F" or "M"
            elseif change.field == "occupation" then
                fields.occupation = change.value
            else
                traits[change.field] = change.value
            end
        elseif change.kind == "alias" then
            any, aliases_changed = true, true
            if change.adding then
                table.insert(aliases, change.alias)
            else
                for i = #aliases, 1, -1 do if key_of(aliases[i]) == key_of(change.alias) then table.remove(aliases, i) end end
            end
        else
            for _, edit in ipairs(change.edits) do table.insert(edits, edit) end
        end
    end
    -- Date and place travel together: the one that stays goes along unchanged.
    if next(birth) then fields.birth = { date = birth.date or job.values.birth_date, place = birth.place or job.values.birth_place } end
    if next(death) then fields.death = { date = death.date or job.values.death_date, place = death.place or job.values.death_place } end
    if aliases_changed then fields.aliases = aliases end
    if next(traits) then fields.traits = traits end
    if any then table.insert(edits, 1, { kind = "person", person = job.person.id, fields = fields }) end
    return edits
end

function M:applyFixChanges(job, changes)
    local accepted, list, now = {}, Store.load(job.ctx.slug), os.time()
    local refused = false
    for _, change in ipairs(changes) do
        if change.accepted then
            table.insert(accepted, change)
        else
            refused = true
            table.insert(list, { kind = "refused", name = job.person.name, sign = change.sign, field = change.field,
                value = change.free and change.after or nil, text = self:describeFixChange(change), at = now })
        end
    end
    if refused then Store.save(job.ctx.slug, list) end
    if #accepted == 0 then return 0 end
    return self:applyApprovedEdits(M.editsFor(job, accepted)) and #accepted or nil
end

-- ── Screens ─────────────────────────────────────────────────────────────────

local function field_label(self, field)
    local keys = { physical_traits = "label_physical_traits", mental_traits = "label_mental_traits", opinions = "label_opinions",
        decisive_actions = "label_decisive_actions" }
    return t(self, keys[field] or ("edit_field_" .. field), (field:gsub("_", " ")))
end

local function short(text, size)
    text = tostring(text or ""):gsub("%s+", " ")
    if #text <= size then return text end
    while size > 0 and (text:byte(size + 1) or 0) >= 0x80 and (text:byte(size + 1) or 0) < 0xC0 do size = size - 1 end
    return text:sub(1, size) .. "…"
end

function M:describeFixChange(change, size)
    if change.kind == "alias" then
        return (change.adding and t(self, "fix_alias_add", "Add the name “%s”") or t(self, "fix_alias_remove", "Remove the name “%s”")):format(change.alias)
    elseif change.kind == "link" then
        if not change.after then return t(self, "fix_link_remove", "Remove: %s"):format(change.before) end
        return change.before and (change.before .. " → " .. change.after) or change.after
    end
    return ("%s : %s → %s"):format(field_label(self, change.field), change.before and short(change.before, size or 60) or "—", short(change.after, size or 60))
end

function M:showFixChange(changes, i, on_close)
    local change = changes[i]
    local lines = {}
    local title = change.kind == "field" and field_label(self, change.field)
        or change.kind == "alias" and t(self, "fix_title_name", "Other names") or t(self, "fix_title_link", "Relationship")
    table.insert(lines, t(self, "fix_before", "BEFORE") .. "\n" .. (change.before or t(self, "fix_nothing", "nothing")))
    table.insert(lines, t(self, "fix_after", "AFTER") .. "\n" .. (change.after or t(self, "fix_removed", "removed")))
    if change.quote then
        table.insert(lines, t(self, "fix_proof", "IN THE BOOK (volume %s, chapter %s)"):format(tostring(change.book_index or "?"), tostring(change.chapter_index or "?"))
            .. "\n« " .. change.quote .. " »")
    else
        table.insert(lines, t(self, "fix_from_note", "From your note, not from the book."))
    end
    if change.reason then table.insert(lines, change.reason) end
    if change.own then table.insert(lines, t(self, "fix_own", "⚠ You chose the current value yourself.")) end
    local dialog
    local function go(to)
        UIManager:close(dialog)
        if to and changes[to] then self:showFixChange(changes, to, on_close) else on_close() end
    end
    local function decide(accepted)
        return function()
            change.accepted = accepted
            go(i + 1)
        end
    end
    dialog = TextDialog.show{
        title = ("%s (%d/%d)"):format(title, i, #changes), text = table.concat(lines, "\n\n"), on_close = on_close,
        buttons = {
            { { text = (change.accepted and "" or "✓ ") .. t(self, "fix_refuse", "Refuse"), callback = decide(false) },
              { text = (change.accepted and "✓ " or "") .. t(self, "fix_accept", "Accept"), callback = decide(true) } },
            { { text = "◀", enabled = i > 1, callback = function() go(i - 1) end },
              { text = t(self, "fix_list", "All changes"), callback = function() go(nil) end },
              { text = "▶", enabled = i < #changes, callback = function() go(i + 1) end } },
        },
    }
end

function M:showFixChanges(job, changes)
    local function close_menu()
        if self.fix_menu then UIManager:close(self.fix_menu) end
        self.fix_menu = nil
    end
    close_menu()
    local count, items = 0, {}
    for _, change in ipairs(changes) do if change.accepted then count = count + 1 end end
    for i, change in ipairs(changes) do
        table.insert(items, {
            text = (change.accepted and "☑  " or "☐  ") .. self:describeFixChange(change),
            callback = function()
                close_menu()
                self:showFixChange(changes, i, function() self:showFixChanges(job, changes) end)
            end,
        })
    end
    table.insert(items, {
        text = "▶  " .. (count > 0 and t(self, "fix_apply", "Apply the %d checked changes"):format(count) or t(self, "fix_apply_none", "Refuse everything")),
        bold = true,
        callback = function()
            close_menu()
            local done = self:applyFixChanges(job, changes)
            if not done then
                notify(t(self, "fix_failed", "The changes could not be saved."))
            elseif done > 0 then
                notify(t(self, "fix_done", "%d changes saved."):format(done), 3)
            end
            if job.on_done then job.on_done() end
        end,
    })
    self.fix_menu = self:newMenu("fix_menu", { modal = true,
        title = t(self, "fix_review_title", "Proposed changes: %s"):format(job.person.name),
        item_table = items,
    })
    UIManager:show(self.fix_menu)
end

local function run_request(self, job)
    local cancelled, progress = false, nil
    local prompt = self:fixPrompt(job)
    local helper = self.ai_helper
    local request, _, why = helper:buildComprehensiveRequest(nil, nil, nil, prompt, { extraction = not job.complete }) -- to complete, it must think
    local result_file = require("datastorage"):getSettingsDir() .. "/xray/fix_" .. tostring(os.time()) .. ".json"
    local pid, code, message
    if request then pid, code, message = helper:makeRequestAsync(request, result_file, { wait = true }) end
    if not pid then
        notify(t(self, "fix_ai_failed", "The AI could not be asked.") .. "\n" .. tostring(message or code or why or ""))
        return
    end
    if self.log then self:log(("XRayPlugin: Fix with AI, %s: %d passages, %d characters sent."):format(job.person.name, #job.passages, #prompt)) end
    progress = ButtonDialog:new{ modal = true,
        title = job.complete and t(self, "complete_reading", "The AI is completing the sheet of %s with what you have read…"):format(job.person.name)
            or t(self, "fix_reading", "The AI is reading %d passages about %s…"):format(#job.passages, job.person.name), dismissable = false,
        buttons = { { { text = t(self, "cancel", "Cancel"), callback = function()
            cancelled = true
            UIManager:close(progress)
            if helper.cancelAsyncChild then helper:cancelAsyncChild(pid) end
            pcall(os.remove, result_file)
        end } } },
    }
    UIManager:show(progress)
    local started = os.time()
    local function poll()
        if cancelled or self.destroyed then return end
        local data = helper:checkAsyncResult(result_file, pid)
        if helper.isRequestWaiting and helper:isRequestWaiting(pid) then started = os.time() end
        if data == nil and os.time() - started < TIMEOUT then
            UIManager:scheduleIn(2, poll)
            return
        end
        UIManager:close(progress)
        pcall(os.remove, result_file)
        if data == nil and helper.cancelAsyncChild then helper:cancelAsyncChild(pid) end
        local changes, dropped = self:readFixAnswer(data, job)
        if self.log and changes then self:log(("XRayPlugin: Fix with AI, %s: %d changes to show, %d not kept."):format(job.person.name, #changes, #dropped)) end
        if not changes then
            notify(t(self, "fix_ai_failed", "The AI could not be asked."))
        elseif #changes == 0 and job.complete then
            self:offerBookSearch(job, dropped)
        elseif #changes == 0 then
            notify(t(self, "fix_nothing_found", "The AI read %d passages and found nothing to change that the book proves."):format(#job.passages), 6)
        else
            self:showFixChanges(job, changes)
        end
    end
    UIManager:scheduleIn(2, poll)
end

local function cost(passages)
    return math.ceil((Passages.size(passages) / CHARS_PER_TOKEN + REQUEST_TOKENS) / 1000) * 1000
end

local function thousands(number)
    return (tostring(number):reverse():gsub("(%d%d%d)", "%1 "):reverse():gsub("^ ", ""))
end

-- The passages for one scope, chosen within the budget.
local function passages_for(job, chapters)
    local found = Passages.collect(chapters, { name = job.person.name, aliases = job.names }, job.people)
    if job.other then
        local both = Passages.naming(found, job.other, job.people)
        if #both > 0 then found = both end
    end
    local chosen, cut = Passages.choose(found, { note = job.note, person = job.person, others = job.people })
    return chosen, #found, cut
end

local function ask_where(self, job)
    local chapters = self:currentBookChapters()
    local current = chapters[#chapters]
    if not current then
        notify(t(self, "fix_no_text", "The text of this book could not be read."))
        return
    end
    local dialog
    local function start(passages, searched, from_start)
        if dialog then UIManager:close(dialog) end
        job.passages, job.chapters, job.from_start = passages, searched, from_start
        require("ui/network/manager"):runWhenOnline(function() if not self.destroyed then run_request(self, job) end end)
    end
    local function label(text, passages, total, cut)
        if total == 0 then return text .. " — " .. t(self, "fix_no_passage", "not named here") end
        local count = cut and t(self, "fix_count_cut", "%d of %d passages"):format(#passages, total) or t(self, "fix_count", "%d passages"):format(total)
        return text .. " — " .. count .. " · " .. t(self, "fix_cost", "about %s tokens"):format(thousands(cost(passages)))
    end
    local buttons = {}
    local function row(text, enabled, callback)
        table.insert(buttons, { { text = text, enabled = enabled, align = "left", callback = callback } })
    end
    local volumes, ctx = self:earlierVolumes()
    local first_volume = #volumes == 0 and (tonumber(ctx.book_index) or 1) <= 1

    if #volumes > 0 then
        local ready = true
        for _, book in ipairs(volumes) do ready = ready and stored_text(ctx.slug, book) ~= nil end
        local name = t(self, "fix_scope_series", "The series so far")
        local function gather(done)
            local cancelled, progress = false, nil
            self:earlierVolumeChapters(function(earlier, unread)
                if progress then UIManager:close(progress) end
                for _, chapter in ipairs(chapters) do table.insert(earlier, chapter) end
                local passages, total, cut = passages_for(job, earlier)
                done(passages, total, cut, earlier, unread)
            end, function(book, i, count)
                if progress then UIManager:close(progress) end
                progress = ButtonDialog:new{ modal = true, dismissable = false,
                    title = t(self, "fix_opening", "Reading volume %d of %d: %s\n\nThis is slow only the first time."):format(i, count, book.title or ""),
                    buttons = { { { text = t(self, "cancel", "Cancel"), callback = function()
                        cancelled = true
                        UIManager:close(progress)
                    end } } } }
                UIManager:show(progress)
            end, function() return cancelled end)
        end
        row(name .. " — " .. (ready and t(self, "fix_series_ready", "volumes 1 to %s"):format(tostring(ctx.book_index))
            or t(self, "fix_series_open", "the earlier volumes are opened first")), true, function()
            UIManager:close(dialog)
            dialog = nil
            gather(function(passages, total, cut, searched, unread)
                if total == 0 then return notify(t(self, "fix_nowhere", "None of the names was found.")) end
                local text = label(name, passages, total, cut)
                if #unread > 0 then text = text .. "\n\n" .. t(self, "fix_unread", "Could not be read: %s"):format(table.concat(unread, ", ")) end
                dialog = ButtonDialog:new{ modal = true, title = text, buttons = { {
                    { text = t(self, "cancel", "Cancel"), callback = function() UIManager:close(dialog) end },
                    { text = t(self, "fix_go", "Ask the AI"), is_enter_default = true, callback = function() start(passages, searched, #unread == 0) end },
                } } }
                UIManager:show(dialog)
            end)
        end)
    end
    local in_book, book_total, book_cut = passages_for(job, chapters)
    row(label(t(self, "fix_scope_book", "This book so far"), in_book, book_total, book_cut), book_total > 0,
        function() start(in_book, chapters, first_volume) end)
    local in_chapter, chapter_total, chapter_cut = passages_for(job, { current })
    row(label(t(self, "fix_scope_chapter", "This chapter"), in_chapter, chapter_total, chapter_cut), chapter_total > 0,
        function() start(in_chapter, { current }, first_volume and #chapters == 1) end)
    local whole = { { chapter = 1, book_index = current.book_index, chapter_index = current.chapter_index, title = current.title, text = current.text, from = 1 } }
    row(t(self, "fix_scope_full", "The whole text of this chapter") .. " — "
        .. t(self, "fix_cost", "about %s tokens"):format(thousands(cost(whole))), #current.text > 0, function() start(whole, { current }, false) end)
    if #job.refused > 0 then
        row(t(self, "fix_forget", "Forget the %d changes I refused"):format(#job.refused), true, function()
            UIManager:close(dialog)
            local list = Store.load(job.ctx.slug)
            for i = #list, 1, -1 do
                if list[i].kind == "refused" and key_of(list[i].name) == key_of(job.person.name) then table.remove(list, i) end
            end
            Store.save(job.ctx.slug, list)
            job.refused = {}
            ask_where(self, job)
        end)
    end
    table.insert(buttons, { { text = t(self, "cancel", "Cancel"), callback = function()
        UIManager:close(dialog)
        if job.on_cancel then job.on_cancel() end
    end } })
    dialog = ButtonDialog:new{ modal = true,
        title = t(self, "fix_where", "Where should the AI look?\n\nOnly the passages naming %s are sent, up to the page you have reached."):format(job.person.name),
        buttons = buttons,
    }
    UIManager:show(dialog)
end

-- The pages had nothing more: what the reader is looking for may have been told earlier.
function M:offerBookSearch(job, dropped)
    local text = t(self, "complete_nothing", "These pages say nothing of %s that the sheet does not have."):format(job.person.name)
    for _, why in ipairs(dropped or {}) do
        local name = why:match("^unknown person (.+)$")
        if name and name ~= "nil" then text = text .. "\n\n" .. t(self, "complete_no_sheet", "A link with %s was found, but nobody with that name has a sheet."):format(name) end
    end
    local dialog
    dialog = ButtonDialog:new{ modal = true, title = text, buttons = {
        { { text = t(self, "complete_search_book", "Look in what I have read already…"), callback = function()
            UIManager:close(dialog)
            ask_where(self, job)
        end } },
        { { text = t(self, "close", "Close"), callback = function() UIManager:close(dialog) end } },
    } }
    UIManager:show(dialog)
end

-- The button of the edit page.
function M:correctCharacterSheet(character, opts)
    opts = opts or {}
    self:fixWithAI(character, { on_cancel = opts.on_cancel, on_done = function()
        if self.showCharacterDetails then self:showCharacterDetails(character, opts) end
    end })
end

-- What the reader has under their eyes, this page or both of a wide screen, and as much before it.
function M:pageUnderEyes()
    local page = tonumber(self.getCurrentDocPage and self:getCurrentDocPage())
    if not page or not self.ui or not self.ui.document then return nil end
    local ok, count = pcall(function() return tonumber(self.ui.document:getVisiblePageCount()) end)
    local analyzer = require(plugin_path .. "xray_chapteranalyzer")
    local shown = math.max(1, ok and count or 1)
    local text = analyzer:getTextFromPageRange(self.ui, page, page + shown, 60000)
    if not filled(text) then return nil end
    local earlier = page > 1 and analyzer:getTextFromPageRange(self.ui, math.max(1, page - shown), page, 60000) or ""
    return earlier .. text, page
end

-- The button of a sheet: the empty notes of this character, from the page being read. One request.
function M:completeFromPage(character, opts)
    opts = opts or {}
    if not character or not character.name then return end
    local person, graph, ctx, store = self:ensureSeriesGraphPerson(character)
    local text, page = self:pageUnderEyes()
    if not person or not text then return notify(t(self, "fix_no_text", "The text of this book could not be read.")) end
    local chapter = { book_index = tonumber(ctx.book_index), chapter_index = self.getCurrentChapterIndex and tonumber(self:getCurrentChapterIndex(page)), text = text }
    local people = {}
    for _, other in utils.sortedPairs(graph.people) do table.insert(people, other) end
    local job = {
        complete = true, note = "", names = {}, character = character, person = person, graph = graph, ctx = ctx, store = store, people = people,
        values = self:currentFixValues(character, person, ctx, store), refused = self:refusedChanges(ctx.slug, person.name),
        chapters = { chapter }, passages = { { chapter = 1, book_index = chapter.book_index, chapter_index = chapter.chapter_index, text = text, from = 1 } },
        on_done = function() if self.showCharacterDetails then self:showCharacterDetails(character, opts) end end,
    }
    for _, list in ipairs({ job.values.aliases, character.aliases or {} }) do
        for _, alias in ipairs(list) do table.insert(job.names, alias) end
    end
    require("ui/network/manager"):runWhenOnline(function() if not self.destroyed then run_request(self, job) end end)
end

-- character: a sheet. opts.other: a person of the graph, to check only the link with them.
function M:fixWithAI(character, opts)
    opts = opts or {}
    if not character or not character.name then return end
    local person, graph, ctx, store = self:ensureSeriesGraphPerson(character)
    if not person then return end
    local dialog
    local function continue(note)
        UIManager:close(dialog)
        local people = {}
        for _, other in utils.sortedPairs(graph.people) do table.insert(people, other) end
        local values = self:currentFixValues(character, person, ctx, store)
        local names = {}
        for _, list in ipairs({ values.aliases, character.aliases or {} }) do
            for _, alias in ipairs(list) do table.insert(names, alias) end
        end
        local waiting = InfoMessage:new{ text = t(self, "fix_searching", "Looking for %s in the book…"):format(person.name) }
        UIManager:show(waiting)
        UIManager:scheduleIn(0.2, function()
            UIManager:close(waiting)
            if self.destroyed then return end
            ask_where(self, {
                character = character, person = person, other = opts.other, graph = graph, ctx = ctx, store = store,
                values = values, names = names, people = people, note = note,
                refused = self:refusedChanges(ctx.slug, person.name), on_cancel = opts.on_cancel, on_done = opts.on_done,
            })
        end)
    end
    dialog = require("ui/widget/inputdialog"):new{ modal = true,
        title = opts.other and t(self, "graph_fix_relation", "Fix with AI") .. ": " .. person.name .. " — " .. opts.other.name
            or t(self, "graph_fix_relation", "Fix with AI") .. ": " .. person.name,
        input = "",
        input_hint = t(self, "fix_note_hint", "What is wrong? You can leave this empty."),
        buttons = { {
            { text = t(self, "cancel", "Cancel"), callback = function()
                UIManager:close(dialog)
                if opts.on_cancel then opts.on_cancel() end
            end },
            { text = t(self, "force_scan_continue", "Continue"), is_enter_default = true, callback = function() continue(dialog:getInputText() or "") end },
        } },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

return M
