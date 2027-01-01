--[[
    xray_horizon.lua
    Horizon spoiler gating, dynamic state resolution, chapter boundaries, and character evolution dialogs for KOReader X-Ray Plugin.
--]]

local UIManager = require("ui/uimanager")
local ButtonDialog = require("ui/widget/buttondialog")
local logger = require("logger")

local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
local utils = require(plugin_path .. "xray_utils")
local Evolution = require(plugin_path .. "xray_evolution")
local SeriesManager = require(plugin_path .. "xray_seriesmanager")

local M = {}

function M:getCurrentDocPage()
    local doc_page = nil
    if self.ui then
        if type(self.ui.getCurrentPage) == "function" then
            local ok, p = pcall(function() return self.ui:getCurrentPage() end)
            if ok and p then doc_page = p end
        elseif self.ui.document and type(self.ui.document.getCurrentPage) == "function" then
            local ok, p = pcall(function() return self.ui.document:getCurrentPage() end)
            if ok and p then doc_page = p end
        elseif self.ui.view and self.ui.view.state and self.ui.view.state.page then
            doc_page = self.ui.view.state.page
        elseif self.ui.rolling and self.ui.rolling.current_page then
            doc_page = self.ui.rolling.current_page
        elseif self.ui.paging and type(self.ui.paging.getCurrentPage) == "function" then
            local ok, p = pcall(function() return self.ui.paging:getCurrentPage() end)
            if ok and p then doc_page = p end
        end
    end
    return doc_page or self.last_pageno or 1
end

local function foldVisitTitle(title)
    local folded = tostring(title or "")
    folded = folded:gsub("É", "e"):gsub("È", "e"):gsub("Ê", "e"):gsub("é", "e"):gsub("è", "e"):gsub("ê", "e")
    folded = folded:gsub("À", "a"):gsub("Â", "a"):gsub("à", "a"):gsub("â", "a")
    folded = folded:gsub("Ç", "c"):gsub("ç", "c")
    folded = folded:gsub("Ù", "u"):gsub("Û", "u"):gsub("ù", "u"):gsub("û", "u")
    folded = folded:gsub("Î", "i"):gsub("Ï", "i"):gsub("î", "i"):gsub("ï", "i")
    folded = folded:gsub("Ô", "o"):gsub("ô", "o")
    return folded:lower():gsub("^%s+", ""):gsub("%s+$", "")
end

function M:isEndMatterTitle(title)
    if not title or title == "" then return false end
    local lower = foldVisitTitle(title)
    if lower:match("^cover") or lower:match("^title") or lower:match("^copyright")
        or lower:match("^contents") or lower:match("^table ") or lower:match("^dedication")
        or lower:match("^preface") or lower:match("^foreword") or lower:match("^epigraph")
        or lower:match("^half") then
        return false
    end
    if lower:match("^notes$") or lower:match("^notes ") or lower:match("^endnotes")
        or lower:match("^footnotes") or lower:match("^glossary") or lower:match("^index$")
        or lower:match("^appendix") or lower:match("^bibliography") or lower:match("^colophon")
        or lower:match("^about the") or lower:match("^also by") or lower:match("^other books")
        or lower:match("^books by") then
        return true
    end
    if lower:find("repertoire", 1, true) or lower:find("biograph", 1, true)
        or lower:find("academie", 1, true) then
        return true
    end
    return false
end

function M:flatReadingToc()
    if self._getFlatToc then
        local ok, toc = pcall(function() return self:_getFlatToc() end)
        if ok and type(toc) == "table" and #toc > 0 then return toc end
    end
    local raw
    pcall(function()
        if self.ui and self.ui.document and self.ui.document.getToc then
            raw = self.ui.document:getToc()
        end
    end)
    return utils:flattenTOC(raw) or {}
end

function M:chapterTitleAtPage(page)
    page = tonumber(page)
    if not page then return nil end
    local toc = self:flatReadingToc()
    local title, best = nil, -1
    for _, entry in ipairs(toc) do
        local entry_page = tonumber(entry.page)
        if not entry_page and entry.xpointer and self.ui and self.ui.document and self.ui.document.getPageFromXPointer then
            pcall(function() entry_page = self.ui.document:getPageFromXPointer(entry.xpointer) end)
            entry_page = tonumber(entry_page)
        end
        if entry_page and entry_page <= page and entry_page >= best then
            best = entry_page
            title = entry.title
        end
    end
    return title
end

-- Titles that announce the end of a book only when no chapter follows them: a glossary or a note
-- of the author can also open it.
local CLOSING_TITLES = {
    "^bibliogra", "^glossa", "^glosario", "^lexique", "^annexe", "^appendi", "^postface", "^afterword", "^nachwort",
    "^remerciement", "^acknowledg", "^agradec", "^danksag", "^ringrazia", "^du meme auteur", "^dans la meme", "^table des", "^table of",
    "^sommaire", "^chronolog", "^cronolog", "^note de l", "^note d", "^note", "^author.?.?.?s note", "^anmerk", "^indice", "^index",
    "^credits", "^mentions legales", "^acheve d", "^sources", "^arbre", "^genealog", "^cartes?$", "^maps?$", "^a propos", "^about",
    "^quatrieme de couverture",
}

function M:isClosingTitle(title)
    if self:isEndMatterTitle(title) then return true end
    if self.isNonNarrativeChapter and self:isNonNarrativeChapter(title) then return true end
    local lower = foldVisitTitle(title)
    for _, pattern in ipairs(CLOSING_TITLES) do if lower:match(pattern) then return true end end
    return false
end

local function page_of_entry(self, entry)
    local page = tonumber(entry.page)
    if not page and entry.xpointer and self.ui and self.ui.document and self.ui.document.getPageFromXPointer then
        pcall(function() page = self.ui.document:getPageFromXPointer(entry.xpointer) end)
        page = tonumber(page)
    end
    return page
end

-- Where the story is over: the first of the closing titles that no chapter follows
function M:firstEndMatterPage()
    local toc, first = self:flatReadingToc(), nil
    for i = #toc, 1, -1 do
        if not self:isClosingTitle(toc[i].title) then break end
        if i == 1 then return nil end -- nothing but such titles: they say nothing
        first = page_of_entry(self, toc[i]) or first
    end
    return first
end

function M:isEndMatterPage(page)
    page = tonumber(page)
    if self:isEndMatterTitle(self:chapterTitleAtPage(page)) then return true end
    local first = page and self:firstEndMatterPage()
    return first ~= nil and page >= first
end

function M:noteReturnPage()
    local stack = self.ui and self.ui.link and self.ui.link.location_stack
    if type(stack) ~= "table" or #stack == 0 then return nil end
    local loc = stack[#stack]
    if type(loc) ~= "table" then return nil end
    if loc.xpointer and self.ui.document and self.ui.document.getPageFromXPointer then
        local ok, page = pcall(function() return self.ui.document:getPageFromXPointer(loc.xpointer) end)
        if ok and tonumber(page) then return tonumber(page) end
    end
    if tonumber(loc.page) then return tonumber(loc.page) end
    if type(loc[1]) == "table" and tonumber(loc[1].page) then return tonumber(loc[1].page) end
    return nil
end

function M:rememberFootnoteJump(link)
    local origin = self:getCurrentDocPage()
    if not origin then return end
    local document = self.ui and self.ui.document
    local footnote = false
    if type(link) == "table" and document and document.isLinkToFootnote and link.xpointer then
        local source = link.from_xpointer or link.a_xpointer
        if not source and self.ui.rolling and self.ui.rolling.getBookLocation then
            pcall(function() source = self.ui.rolling:getBookLocation() end)
        end
        if source then
            local flags = 0xE75E
            local ok, is_footnote = pcall(function()
                return document:isLinkToFootnote(source, link.xpointer, flags, 10000)
            end)
            footnote = ok and is_footnote and true or false
        end
    end
    local dest_page = nil
    if type(link) == "table" then
        if link.xpointer and document and document.getPageFromXPointer then
            pcall(function() dest_page = document:getPageFromXPointer(link.xpointer) end)
        elseif tonumber(link.page) then
            -- KOReader PDF links are zero-based.
            dest_page = tonumber(link.page) + 1
        end
    end
    dest_page = tonumber(dest_page)
    if footnote or (dest_page and self:isEndMatterPage(dest_page)) then
        self._pending_note_origin = origin
        self._pending_note_footnote = footnote and true or false
    end
end

function M:installNoteJumpHook()
    local link = self.ui and self.ui.link
    if not link or link._xray_note_hooked or type(link.onGotoLink) ~= "function" then return end
    local plugin = self
    local original = link.onGotoLink
    link.onGotoLink = function(link_self, target, ...)
        pcall(function() plugin:rememberFootnoteJump(target) end)
        return original(link_self, target, ...)
    end
    link._xray_note_hooked = true
end

function M:syncReadingProgress(physical_page)
    local physical = tonumber(physical_page) or tonumber(self:getCurrentDocPage())
    if not physical then return end
    local relaid = self.acknowledgePageLayout and self:acknowledgePageLayout() or false
    if self.noteReadingStep then self:noteReadingStep(physical, relaid) end
    local saved = self.book_data and tonumber(self.book_data.reading_progress_page) or nil
    if not self._reading_progress_page then
        self._reading_progress_page = saved or physical
    end

    local end_matter = self:isEndMatterPage(physical)
    if not saved and end_matter then
        local fetched = self.book_data and tonumber(self.book_data.last_fetch_page) or nil
        if fetched and fetched > 0 and fetched < physical and fetched < (self._reading_progress_page or physical) then
            self._reading_progress_page = fetched
        end
    end

    local anchor = tonumber(self._note_visit_anchor)
    local return_page = self:noteReturnPage()
    local end_start = self:firstEndMatterPage()
    if anchor then
        local stack_holds_reading = return_page and return_page <= anchor + 1
        local still_in_notes = end_matter or (end_start and physical >= end_start)
        if physical <= anchor then
            self._note_visit_anchor = nil
            self._note_visit_footnote = nil
        elseif still_in_notes or (self._note_visit_footnote and stack_holds_reading) then
            -- Stay on the page where the note was opened.
        else
            self._note_visit_anchor = nil
            self._note_visit_footnote = nil
        end
    end

    if not self._note_visit_anchor then
        local pending = tonumber(self._pending_note_origin)
        local progress = tonumber(self._reading_progress_page) or physical
        if pending and physical > pending then
            self._walking = false
            self._note_visit_anchor = pending
            self._note_visit_footnote = self._pending_note_footnote and true or false
            self._reading_progress_page = pending
        elseif end_matter and progress < physical then
            self._note_visit_anchor = progress
            self._reading_progress_page = progress
        elseif return_page and physical > return_page + 1 and end_start and physical >= end_start then
            self._note_visit_anchor = return_page
            self._reading_progress_page = return_page
        end
        self._pending_note_origin = nil
        self._pending_note_footnote = nil
    end

    if self._note_visit_anchor then
        self._reading_progress_page = self._note_visit_anchor
        self._reading_away = nil
        if self.book_data and self.moveReadingPosition then
            self.book_data.reading_away = true
            self:saveReadingPosition()
        end
    elseif not end_matter then
        if self.moveReadingPosition then
            self:moveReadingPosition(physical, relaid)
        else
            self._reading_progress_page = physical
        end
    end
    if self.book_data and self._reading_progress_page then
        self.book_data.reading_progress_page = self._reading_progress_page
    end
end

function M:getReadingProgressPage()
    local physical = self:getCurrentDocPage()
    self:syncReadingProgress(physical)
    return tonumber(self._note_visit_anchor) or tonumber(self._reading_progress_page) or physical or 1
end

function M:getSpoilerPage()
    if self.getReadingProgressPage then
        return self:getReadingProgressPage()
    end
    return self:getCurrentDocPage()
end

local CHAPTER_NUMBERING = "narrative_v1"

local function fold_chapter_title(title)
    return tostring(title or ""):lower():gsub("^%s+", ""):gsub("%s+$", "")
end

local function is_prologue_title(title)
    local s = fold_chapter_title(title)
    return s:match("^prologue") ~= nil
        or s:match("^prolog%f[%A]") ~= nil
        or s:match("^prologo") ~= nil
        or s:match("^πρόλογος") ~= nil
end

local function is_part_title(title)
    local s = fold_chapter_title(title)
    return s:find("partie", 1, true) ~= nil
        or s:match("^part%s+") ~= nil
        or s:match("^book%s+") ~= nil
        or s:match("^volume%s+") ~= nil
        or s:match("^tome%s+") ~= nil
end

-- Parts group chapters. They are not chapters, even when the TOC lists them
-- as their own entries. A shallower entry followed by a deeper one is the
-- same kind of container.
function M.buildNarrativeChapterMap(toc, is_non_narrative)
    local map = { by_toc = {}, start_toc = {}, title = {} }
    if type(toc) ~= "table" then return map end
    local next_number = 0
    local last = 0
    local seen_chapter = false
    for i, entry in ipairs(toc) do
        local title = entry and entry.title or ""
        local depth = tonumber(entry and entry.depth) or 1
        local nxt = toc[i + 1]
        local next_depth = nxt and (tonumber(nxt.depth) or 1) or nil
        local container = is_part_title(title) or (next_depth ~= nil and next_depth > depth)
        local non_narrative = false
        if type(is_non_narrative) == "function" then
            non_narrative = is_non_narrative(title) and true or false
        end
        local number
        if is_prologue_title(title) and not seen_chapter then
            number = 0
            last = 0
        elseif container or non_narrative then
            number = last
        else
            next_number = next_number + 1
            number = next_number
            last = number
            seen_chapter = true
            map.start_toc[number] = i
            map.title[number] = title
        end
        map.by_toc[i] = number
        if number == 0 and not map.start_toc[0] and is_prologue_title(title) then
            map.start_toc[0] = i
            map.title[0] = title
        end
    end
    return map
end

function M:narrativeChapterMap(toc)
    local owned = toc == nil
    toc = toc or self:flatReadingToc()
    if type(toc) ~= "table" or #toc == 0 then return nil end
    if owned and self._narrative_chapter_map and self._narrative_chapter_toc == toc then
        return self._narrative_chapter_map
    end
    local map = M.buildNarrativeChapterMap(toc, function(title)
        return self.isNonNarrativeChapter and self:isNonNarrativeChapter(title)
    end)
    if owned then
        self._narrative_chapter_map = map
        self._narrative_chapter_toc = toc
    end
    return map
end

function M:narrativeChapterForTocIndex(toc_index, toc)
    toc_index = tonumber(toc_index)
    if not toc_index then return nil end
    local map = self:narrativeChapterMap(toc)
    if not map then return nil end
    return map.by_toc[toc_index]
end

-- "Title_146" is how a scan marks a chapter. The page only holds for one font size and
-- orientation, so the title and the chapter number count too: paying the AI twice for a
-- chapter because the tablet was turned is worse than a chapter to rescan by hand.
local function title_of_mark(key)
    return tostring(key):match("^(.*)_%-?%d+$") or tostring(key)
end

-- A long chapter is scanned in parts, "Title (2/3)". How many depends on the page size too.
local function split_part(title)
    local base, part, parts = tostring(title):match("^(.-)%s*%((%d+)/(%d+)%)$")
    if base then return utils.nameKey(base), tonumber(part), tonumber(parts) end
    return utils.nameKey(title)
end

function M:isChapterScanned(ch, idx, toc)
    if not ch then return false end
    idx = tonumber(ch.toc_index) or tonumber(idx)
    local id = (ch.title or ("Chapter " .. tostring(idx))) .. "_" .. tostring(ch.page)
    if self.chapters_fetched and self.chapters_fetched[id] then return true end

    local title, part, parts = split_part(ch.title or "")
    toc = toc or (self._getFlatToc and self:_getFlatToc()) or {}
    local namesakes = 0
    for _, entry in ipairs(toc) do
        if split_part(entry.title or "") == title then namesakes = namesakes + 1 end
    end
    -- "Chapter 1" can open every part of a book: such a title says nothing.
    if title ~= "" and namesakes <= 1 then
        local whole, seen = false, {}
        for key, done in pairs(self.chapters_fetched or {}) do
            if done then
                local other, other_part, other_parts = split_part(title_of_mark(key))
                if other == title then
                    if not other_part then
                        whole = true
                    else
                        seen[other_parts] = seen[other_parts] or {}
                        seen[other_parts][other_part] = true
                    end
                end
            end
        end
        if whole or (part and seen[parts] and seen[parts][part]) then return true end
        for count, done in pairs(seen) do
            local all = true
            for i = 1, count do all = all and done[i] == true end
            if all then return true end
        end
    end

    local number = idx and self.narrativeChapterForTocIndex and self:narrativeChapterForTocIndex(idx) or nil
    local anthology = self.isAnthologyMode and self:isAnthologyMode()
    for _, event in ipairs(self.timeline or {}) do
        if event.source ~= "series_prior" and (not anthology or not ch.story_id or event.story_id == ch.story_id) then
            if event.page and ch.page and tonumber(event.page) == tonumber(ch.page) then return true end
            -- One part of a chapter being scanned does not mean that the others are.
            if not part and number and number > 0 and tonumber(event.chapter_index) == number then return true end
        end
    end
    return false
end

function M:pageForNarrativeChapter(chapter_number, toc)
    chapter_number = tonumber(chapter_number)
    if chapter_number == nil then return nil end
    toc = toc or self:flatReadingToc()
    local map = self:narrativeChapterMap(toc)
    local idx = map and map.start_toc[chapter_number]
    local entry = idx and toc and toc[idx]
    return entry and tonumber(entry.page) or nil
end

function M:titleForNarrativeChapter(chapter_number, toc)
    chapter_number = tonumber(chapter_number)
    if chapter_number == nil then return nil end
    local map = self:narrativeChapterMap(toc)
    return map and map.title[chapter_number] or nil
end

function M:isTocChapterContainer(entry, toc, index)
    if not entry then return false end
    local title = entry.title or entry.parent_title or ""
    if is_part_title(title) then return true end
    toc = toc or self:flatReadingToc()
    index = tonumber(index)
    if not index and toc then
        for i, item in ipairs(toc) do
            if item == entry then index = i; break end
        end
    end
    local nxt = index and toc and toc[index + 1]
    local depth = tonumber(entry.depth) or 1
    local next_depth = nxt and (tonumber(nxt.depth) or 1) or nil
    return next_depth ~= nil and next_depth > depth
end

function M:getCurrentTocIndex(current_page)
    current_page = current_page or self:getSpoilerPage()
    if not self.ui or not self.ui.document then return 1 end

    local toc_idx = nil
    pcall(function()
        if self.ui and self.ui.toc and self.ui.toc.getTocIndexByPage then
            toc_idx = self.ui.toc:getTocIndexByPage(current_page)
        end
    end)
    if toc_idx and toc_idx > 0 then return toc_idx end

    local toc = self:flatReadingToc()
    if not toc or #toc == 0 then return 1 end
    local best_idx = 1
    local max_page = -1
    for i, ch in ipairs(toc) do
        local p = tonumber(ch.page)
        if not p and ch.xpointer and self.ui.document.getPageFromXPointer then
            pcall(function() p = self.ui.document:getPageFromXPointer(ch.xpointer) end)
        end
        if p and p <= current_page and p >= max_page then
            max_page = p
            best_idx = i
        end
    end
    return best_idx
end

function M:getCurrentChapterIndex(current_page)
    local toc_idx = self:getCurrentTocIndex(current_page)
    local narrative = self:narrativeChapterForTocIndex(toc_idx)
    if narrative ~= nil then return narrative end
    return toc_idx or 1
end

local function remap_stored_chapter(value, map)
    local n = tonumber(value)
    if n == nil or not map then return value end
    local mapped = map.by_toc[n]
    if mapped == nil then return value end
    return mapped
end

local function walk_remap_chapters(node, map, seen, current_book, inherited_book, require_book)
    if type(node) ~= "table" then return end
    -- A table can be shared with a prior-book copy. Skipping that copy must not
    -- mark the table done, or the current-book visit would leave old TOC indexes.
    if seen[node] == "done" then return end
    -- source_book is the book where a person first appeared. Returning characters
    -- keep that mark, but their chapter gates in this cache belong to this book.
    local foreign = node.source == "series_prior"
    if foreign then
        if seen[node] ~= "skipped" then seen[node] = "skipped" end
        return
    end
    seen[node] = "done"
    local book = tonumber(node.book_index) or inherited_book
    local book_ok
    if require_book then
        book_ok = book ~= nil and current_book ~= nil and book == current_book
    else
        book_ok = book == nil or current_book == nil or book == current_book
    end
    if node.chapter_index ~= nil and book_ok then
        node.chapter_index = remap_stored_chapter(node.chapter_index, map)
    end
    for _, child in pairs(node) do
        if type(child) == "table" then
            walk_remap_chapters(child, map, seen, current_book, book, require_book)
        end
    end
end

local function remap_chapter_keys(tbl, map, book_index)
    if type(tbl) ~= "table" or not map then return tbl, false end
    local changed = false
    local out = {}
    for key, value in pairs(tbl) do
        local new_key = key
        local book, chap = tostring(key):match("^(%d+):(%-?%d+)$")
        if chap and (book_index == nil or tonumber(book) == tonumber(book_index)) then
            local mapped = map.by_toc[tonumber(chap)]
            if mapped ~= nil then
                new_key = tostring(book) .. ":" .. tostring(mapped)
            end
        elseif tostring(key):match("^%-?%d+$") then
            local mapped = map.by_toc[tonumber(key)]
            if mapped ~= nil then new_key = tostring(mapped) end
        end
        if new_key ~= key then changed = true end
        if out[new_key] == nil then
            out[new_key] = value
        elseif type(out[new_key]) == "table" and type(value) == "table" then
            for _, item in ipairs(value) do
                table.insert(out[new_key], item)
            end
            changed = true
        end
    end
    return out, changed
end

function M:migrateChapterNumbering()
    local data = self.book_data
    if type(data) ~= "table" then return false end
    if data.chapter_numbering == CHAPTER_NUMBERING then return false end
    local toc = self:flatReadingToc()
    local map = self:narrativeChapterMap(toc)
    if not map or not next(map.by_toc) then return false end
    local book = tonumber(data.series_index or data.book_index)
    walk_remap_chapters(data, map, {}, book, book, false)
    if type(data.chapter_relations) == "table" then
        data.chapter_relations = remap_chapter_keys(data.chapter_relations, map, book)
    end
    if type(data.chapter_narratives) == "table" then
        data.chapter_narratives = remap_chapter_keys(data.chapter_narratives, map, book)
    end
    if type(data.companion_repair_attempted) == "table" then
        data.companion_repair_attempted = remap_chapter_keys(data.companion_repair_attempted, map, book)
        self._companion_repair_attempted = data.companion_repair_attempted
    end
    data.chapter_numbering = CHAPTER_NUMBERING
    self.characters = data.characters or self.characters
    self.locations = data.locations or self.locations
    self.timeline = data.timeline or self.timeline
    self.historical_figures = data.historical_figures or self.historical_figures
    self.terms = data.terms or self.terms
    if self.saveCurrentBookCache then
        pcall(function() self:saveCurrentBookCache(data) end)
    end
    if self.log then
        self:log("XRayPlugin: Chapter numbers now skip parts; prologue is chapter 0.")
    end
    return true
end

-- Automatic scans used to file relations under the chapter's place in the table of
-- contents, which hid them until a few chapters later. The chapter summaries kept the
-- right number and share the page, so they tell which chapter a relation came from.
function M:repairGraphChapterGates(graph, book_index)
    book_index = tonumber(book_index)
    if type(graph) ~= "table" or not book_index then return 0 end
    graph.chapter_gates_repaired = graph.chapter_gates_repaired or {}
    if graph.chapter_gates_repaired[tostring(book_index)] then return 0 end
    local map = self:narrativeChapterMap()
    if not map or not next(map.by_toc) then return 0 end
    local number_at = {}
    for key, narrative in pairs(graph.chapter_narratives or {}) do
        local book, number = tostring(key):match("^(%d+):(%-?%d+)$")
        local page = type(narrative) == "table" and tonumber(narrative.page)
        if page and tonumber(book) == book_index then
            -- Two chapters on one page prove nothing.
            number_at[page] = number_at[page] == nil and tonumber(number) or false
        end
    end
    local count, seen = 0, {}
    local function walk(node)
        if seen[node] then return end
        seen[node] = true
        local stored = tonumber(node.chapter_index)
        if stored and tonumber(node.book_index) == book_index then
            local number = number_at[tonumber(node.page_hint) or false]
            if number and number ~= stored and map.by_toc[stored] == number then
                node.chapter_index = number
                count = count + 1
            end
        end
        for _, child in pairs(node) do
            if type(child) == "table" then walk(child) end
        end
    end
    walk(graph)
    graph.chapter_gates_repaired[tostring(book_index)] = true
    if self.getSeriesGraphStore and graph.series_slug then
        local store = self:getSeriesGraphStore()
        if store and store.save then pcall(function() store:save(graph.series_slug, graph) end) end
    end
    if self.log then
        self:log("XRayPlugin: " .. count .. " relation gates moved back to their own chapter.")
    end
    return count
end

function M:migrateGraphChapterNumbering(graph, book_index)
    if type(graph) ~= "table" then return false end
    book_index = tonumber(book_index)
    if not book_index then return false end
    graph.chapter_numbering = graph.chapter_numbering or {}
    if graph.chapter_numbering[book_index] == CHAPTER_NUMBERING
        or graph.chapter_numbering[tostring(book_index)] == CHAPTER_NUMBERING then
        return false
    end
    local map = self:narrativeChapterMap()
    if not map or not next(map.by_toc) then return false end
    walk_remap_chapters(graph, map, {}, book_index, nil, true)
    if tonumber(graph.built_book) == book_index and graph.built_chapter ~= nil then
        graph.built_chapter = remap_stored_chapter(graph.built_chapter, map)
    end
    if type(graph.chapter_narratives) == "table" then
        graph.chapter_narratives = remap_chapter_keys(graph.chapter_narratives, map, book_index)
    end
    graph.chapter_numbering[book_index] = CHAPTER_NUMBERING
    if self.getSeriesGraphStore and graph.series_slug then
        local store = self:getSeriesGraphStore()
        if store and store.save then
            pcall(function() store:save(graph.series_slug, graph) end)
        end
    end
    return true
end

local EVOLUTION_LISTS = { "characters", "historical_figures", "locations", "terms" }

-- The list an entry belongs to. Sheets may work on a copy, so the name decides last.
local function evolutionList(self, entity, key_of)
    for _, list in ipairs(EVOLUTION_LISTS) do
        for _, item in ipairs(self[list] or {}) do
            if item == entity then return list end
        end
    end
    local key = key_of(entity.name)
    for _, list in ipairs(EVOLUTION_LISTS) do
        for _, item in ipairs(self[list] or {}) do
            if type(item) == "table" and item.name and key_of(item.name) == key then return list end
        end
    end
    return "characters"
end

-- What the volumes before this one recorded about an entry, for Evolution.build.
-- Earlier volumes only: a later one is never read, whatever the spoiler setting.
function M:priorVolumeSnapshots(entity)
    local volumes = {}
    if type(entity) ~= "table" or type(entity.name) ~= "string" or entity.name == "" then return volumes end
    if not self.getCurrentSeriesInfo then return volumes end
    local info = self:getCurrentSeriesInfo()
    if not info or not info.slug or not tonumber(info.index) or not self.series_manager
        or not self.series_manager.loadSeriesCache then return volumes end
    local cache = self.series_manager:loadSeriesCache(info.slug)
    if not cache or not cache.books then return volumes end

    local store = self.getSeriesGraphStore and self:getSeriesGraphStore()
    local key_of = store and store.nameKey or utils.nameKey
    local list = evolutionList(self, entity, key_of)
    local is_person = list == "characters" or list == "historical_figures"

    local names = { [key_of(entity.name)] = true }
    if type(entity.name_backup) == "string" then names[key_of(entity.name_backup)] = true end
    local graph, person
    if is_person then
        -- An alias that is another entry's own name belongs to that entry.
        local taken = {}
        for _, item in ipairs(self[list] or {}) do
            if type(item) == "table" and item ~= entity and item.name then taken[key_of(item.name)] = true end
        end
        for _, alias in ipairs(type(entity.aliases) == "table" and entity.aliases or {}) do
            local key = type(alias) == "string" and key_of(alias)
            if key and key ~= "" and not taken[key] then names[key] = true end
        end
        -- The family graph knows people the reader renamed or merged.
        graph = store and store.load and store:load(info.slug)
        person = graph and graph.people and store:findPersonForCharacter(graph, entity)
        -- Its automatic aliases are not proof: they may join two people with a similar name.
        local own_key = key_of(entity.name)
        if person and (key_of(person.name) == own_key or (graph.merged_names or {})[own_key] == person.id) then
            names[key_of(person.name)] = true
            for key, id in pairs(graph.merged_names or {}) do
                if id == person.id then names[key] = true end
            end
        end
    end

    for _, index in ipairs(SeriesManager.priorIndicesIn(cache.books, info.index)) do
        local book = cache.books[index]
        local snapshots = {}
        for _, source in ipairs(is_person and { "characters", "historical_figures" } or { list }) do
            for _, item in ipairs(book and book[source] or {}) do
                if type(item) == "table" and item.source ~= "series_prior" and item.name and names[key_of(item.name)] then
                    local other = person and store:findPersonForCharacter(graph, item)
                    if not other or other.id == person.id then
                        for _, snapshot in ipairs(Evolution.volumeSnapshots(item)) do table.insert(snapshots, snapshot) end
                    end
                end
            end
        end
        if #snapshots > 0 then
            table.insert(volumes, { index = index, title = book.title, snapshots = snapshots })
        end
    end
    return volumes
end

-- Adds the earlier volumes, and this volume's number and title, to an Evolution.build context.
function M:addSeriesEvolution(entity, ctx)
    local ok, volumes = pcall(self.priorVolumeSnapshots, self, entity)
    if not ok then
        logger.warn("XRayPlugin: earlier volumes left out of the evolution: " .. tostring(volumes))
        return ctx
    end
    if #volumes > 0 then
        ctx.prior_volumes = volumes
        ctx.book_index = self.book_data and tonumber(self.book_data.series_index)
        ctx.book_title = self.book_data and (self.book_data.book_title or self.book_data.title)
    end
    return ctx
end

function M:hasEntityEvolution(entity)
    if not entity then return false end
    local state_count = (entity.states and type(entity.states) == "table") and #entity.states or 0
    local hist_count = (entity.history and type(entity.history) == "table") and #entity.history or 0
    if state_count + hist_count > 0
        and #Evolution.filterKey(Evolution.build(entity, { is_full_book = true })) >= 2 then
        return true
    end
    -- Too little in this volume: the earlier ones may still tell a story.
    local ctx = self:addSeriesEvolution(entity, { is_full_book = true })
    return ctx.prior_volumes ~= nil and #Evolution.filterKey(Evolution.build(entity, ctx)) >= 2
end

function M:getChapterPageBounds(cur_chap)
    cur_chap = tonumber(cur_chap)
    if cur_chap == nil then return nil, nil end
    local toc = (self._getFlatToc and self:_getFlatToc()) or (self.ui and self.ui.document and self.ui.document.getToc and utils:flattenTOC(self.ui.document:getToc()))
    if not toc or next(toc) == nil then return nil, nil end
    -- Asked once per entry on a page turn: the limits only change with the layout
    local cache = toc == self._cached_toc and self._chapter_bounds or nil
    if cache and cache.toc == toc then
        local known = cache[cur_chap]
        if known then return known[1], known[2] end
    elseif toc == self._cached_toc then
        cache = { toc = toc }
        self._chapter_bounds = cache
    end
    local map = self.narrativeChapterMap and self:narrativeChapterMap(toc)
    local start_idx = map and map.start_toc[cur_chap] or nil
    -- Callers that still pass a TOC index keep working when that entry is the chapter start.
    if not start_idx and toc[cur_chap] and (not map or map.start_toc[map.by_toc[cur_chap]] == cur_chap) then
        start_idx = cur_chap
    end
    local entry = start_idx and toc[start_idx]
    if not entry or not entry.page then return nil, nil end
    local start_p = tonumber(entry.page)
    local end_p = nil
    local owner = map and map.by_toc[start_idx] or cur_chap
    for i = (start_idx or cur_chap) + 1, #toc do
        local next_number = map and map.by_toc[i]
        local starts_new = map and map.start_toc[next_number] == i and next_number ~= owner
        if starts_new or (not map and toc[i]) then
            if toc[i] and toc[i].page then
                end_p = tonumber(toc[i].page) - 1
            end
            break
        end
    end
    if not end_p then
        local total_p = self.ui and self.ui.document and self.ui.document.getPageCount and self.ui.document:getPageCount()
        end_p = tonumber(total_p)
    end
    if end_p and start_p and end_p < start_p then
        end_p = start_p
    end
    if cache then cache[cur_chap] = { start_p, end_p } end
    return start_p, end_p
end

function M:isPositionGateUnlocked(gate, cur_chap, cur_page, opts)
    if not gate or type(gate) ~= "table" then return true end
    local is_full_book = (self.ai_helper and self.ai_helper.settings and self.ai_helper.settings.spoiler_setting == "full_book")
    -- enforce_position gates at the reading position whatever the spoiler setting
    if is_full_book and not (opts and opts.enforce_position) then return true end

    cur_page = tonumber(cur_page) or tonumber(self:getSpoilerPage())
    cur_chap = tonumber(cur_chap) or tonumber(self:getCurrentChapterIndex(cur_page)) or 1

    -- A chapter number of another volume says nothing about this one
    local g_book, book = tonumber(gate.book_index), tonumber(self.book_data and self.book_data.series_index)
    if g_book and book and g_book ~= book then return g_book < book end

    local g_chap = tonumber(gate.chapter_index)
    if g_chap and cur_chap then
        if cur_chap < g_chap then
            return false
        elseif cur_chap > g_chap then
            return true
        end
    end

    local live_start, live_end = self:getChapterPageBounds(cur_chap)
    local p_hint = tonumber(gate.page_hint or gate.page)

    local gate_start, gate_end = tonumber(gate.ch_start_page), tonumber(gate.ch_end_page)
    local has_place = gate.chapter_pct ~= nil and gate_start and gate_end and gate_end > gate_start
    -- A page alone says nothing about the layout it was counted in
    if p_hint and not has_place and self.livePage then
        p_hint = self:livePage(p_hint, g_chap or cur_chap)
    end

    if gate.chapter_pct ~= nil then
        local g_pct = tonumber(gate.chapter_pct) or 0.0
        local is_repaginated = has_place and live_start and live_end and live_end > live_start and (live_start ~= gate.ch_start_page or live_end ~= gate.ch_end_page)
        if is_repaginated and cur_page then
            local r_pct = math.max(0, math.min(1, (cur_page - live_start) / (live_end - live_start)))
            return (r_pct + 0.0005) >= g_pct
        end

        if p_hint and cur_page then
            return cur_page >= p_hint
        elseif live_start and live_end and live_end > live_start and cur_page then
            local r_pct = math.max(0, math.min(1, (cur_page - live_start) / (live_end - live_start)))
            return (r_pct + 0.0005) >= g_pct
        else
            return g_pct <= 0.0
        end
    end

    -- Legacy Cache Self-Healing:
    -- If this is a state update (opts.is_state_update is true) and page_hint equals chapter start on a multi-page chapter,
    -- gate at chapter end!
    if opts and opts.is_state_update and live_start and live_end and live_end > live_start and cur_page then
        if p_hint and p_hint == live_start then
            return cur_page >= live_end
        end
    end

    if p_hint and cur_page then
        return cur_page >= p_hint
    end

    return true
end

-- Whether the Timeline shows this event. The list and the timeline summary
-- both use this, so a summary never covers an event the list hides.
-- opts: is_spoiler_free, is_anthology, cur_story, show_all, enforce_position
function M:isTimelineEventVisible(ev, cur_chap, cur_page, opts)
    opts = opts or {}
    local visible = true
    if opts.is_spoiler_free then
        local gate = {
            chapter_index = ev.chapter_index,
            page_hint = ev.end_page or ev.page,
            chapter_pct = ev.chapter_pct,
            ch_start_page = ev.page,
            ch_end_page = ev.end_page,
        }
        if self.isPositionGateUnlocked then
            visible = self:isPositionGateUnlocked(gate, cur_chap, cur_page,
                { is_state_update = true, enforce_position = opts.enforce_position })
        else
            if ev.chapter_index and cur_chap and ev.chapter_index > cur_chap then
                visible = false
            elseif (ev.end_page or ev.page) and cur_page and tonumber(ev.end_page or ev.page) and tonumber(ev.end_page or ev.page) > cur_page then
                if not (ev.chapter_index and cur_chap and ev.chapter_index < cur_chap) then
                    visible = false
                end
            end
        end
    end
    if opts.is_anthology and visible then
        local cur_story = opts.cur_story
        local st_role, in_cur = self.getEntityStoryRole and self:getEntityStoryRole(ev, cur_story and cur_story.story_id)
        if not (in_cur or st_role == "current") and not opts.show_all and opts.is_spoiler_free and cur_story and self.isStoryAfterCurrent and self:isStoryAfterCurrent(ev, cur_story) then
            visible = false
        end
    end
    return visible
end

function M:getUnlockedAliases(entity, cur_chap, cur_page)
    if type(entity) ~= "table" or type(entity.aliases) ~= "table" then
        return {}
    end
    local is_full_book = (self.ai_helper and self.ai_helper.settings and self.ai_helper.settings.spoiler_setting == "full_book")
    local gates, hidden = entity.alias_visible_from, entity.alias_hidden_from
    if is_full_book or not (type(gates) == "table" or hidden or entity.name_history) then
        return entity.aliases
    end
    cur_page = tonumber(cur_page) or tonumber(self:getSpoilerPage())
    cur_chap = tonumber(cur_chap) or tonumber(self:getCurrentChapterIndex(cur_page)) or 1
    -- While an earlier name is shown, it is the name and not an alias
    local shown = entity.name_history and self.getDisplayName and self:getDisplayName(entity, cur_page)
    local unlocked = {}
    for _, a in ipairs(entity.aliases) do
        if a and a ~= "" and not (shown and a:lower() == shown:lower()) then
            local gate = gates and gates[a:lower()]
            local gone = hidden and hidden[a:lower()]
            if (not gate or self:isPositionGateUnlocked(gate, cur_chap, cur_page, { is_state_update = true }))
               and not (gone and self:isPositionGateUnlocked(gone, cur_chap, cur_page)) then
                table.insert(unlocked, a)
            end
        end
    end
    return unlocked
end

-- The page of a history entry in the current layout
local function historyPage(self, entry)
    if self.livePageOfHistory then return tonumber(self:livePageOfHistory(entry)) end
    return tonumber(entry.page_hint or entry.page)
end

function M:getUnlockedStateCount(entity, cur_chap, cur_page, is_full_book)
    if not entity then return 0 end
    local has_states = (entity.states and type(entity.states) == "table" and #entity.states > 0)
    local has_history = (entity.history and type(entity.history) == "table" and #entity.history > 0)
    if not has_states and not has_history then return 0 end

    if is_full_book == nil then
        is_full_book = (self.ai_helper and self.ai_helper.settings and self.ai_helper.settings.spoiler_setting == "full_book")
    end
    if is_full_book then
        return has_states and #entity.states or #entity.history
    end

    cur_page = tonumber(cur_page) or tonumber(self:getSpoilerPage()) or 1
    cur_chap = tonumber(cur_chap) or tonumber(self:getCurrentChapterIndex(cur_page)) or 1

    if has_states then
        local count = 0
        for idx, s in ipairs(entity.states) do
            local is_upd = (idx > 1) or has_history or (entity.is_series == true) or (entity.from_series == true)
            if self:isPositionGateUnlocked(s, cur_chap, cur_page, { is_state_update = is_upd }) then
                count = count + 1
            end
        end
        return count
    else
        local count = 0
        for _, h in ipairs(entity.history) do
            local applies = false
            local h_chap = tonumber(h.chapter_index or h.chapter)
            local h_page = historyPage(self, h)
            if h_chap then
                if h_chap < cur_chap then
                    applies = true
                elseif h_chap == cur_chap then
                    if h_page and cur_page then
                        applies = (cur_page >= h_page)
                    else
                        applies = true
                    end
                end
            elseif h_page and cur_page then
                applies = (cur_page >= h_page)
            else
                applies = true
            end
            if applies then
                count = count + 1
            end
        end
        return count
    end
end

function M:isEntityVisibleAtCurrentPosition(entity, current_chapter_idx, current_page)
    if not entity then return false end
    local page = current_page or (self.getSpoilerPage and self:getSpoilerPage()) or 0
    local chapter = current_chapter_idx or (self.getCurrentChapterIndex and self:getCurrentChapterIndex(page)) or 0
    local cache_key = tostring(chapter) .. ":" .. tostring(page) .. ":" .. tostring(self._cached_toc_pages or "")
    if self._visibility_cache_key ~= cache_key then
        self._visibility_cache = {}
        self._visibility_cache_key = cache_key
    end
    self._visibility_cache = self._visibility_cache or {}
    if self._visibility_cache[entity] ~= nil then
        return self._visibility_cache[entity]
    end
    local visible = self:computeEntityVisibleAtCurrentPosition(entity, chapter, page)
    self._visibility_cache[entity] = visible
    return visible
end

function M:computeEntityVisibleAtCurrentPosition(entity, current_chapter_idx, current_page)
    if not entity then return false end
    local is_full_book = (self.ai_helper and self.ai_helper.settings and self.ai_helper.settings.spoiler_setting == "full_book")
    if is_full_book then return true end

    current_page = current_page or self:getSpoilerPage()
    current_chapter_idx = current_chapter_idx or self:getCurrentChapterIndex(current_page)

    -- Carried over from a prior book and never given a current-book gate
    if entity.source == "series_prior" or (entity.source_book and not entity.visible_from) then
        return true
    end

    if entity.is_series or entity.from_series then
        -- Terms can hold the prior-book section in either field
        if SeriesManager.hasPriorSection(entity.description) or SeriesManager.hasPriorSection(entity.definition) then
            return true
        end
    end

    if entity.visible_from then
        if not self:isPositionGateUnlocked(entity.visible_from, current_chapter_idx, current_page, { is_state_update = false }) then
            return false
        end
    end

    if entity.states and #entity.states > 0 then
        local any_unlocked = false
        for idx, st in ipairs(entity.states) do
            local has_prior_history = (type(entity.history) == "table" and #entity.history > 0)
            local is_upd = (idx > 1) or has_prior_history or (entity.is_series == true) or (entity.from_series == true)
            if self:isPositionGateUnlocked(st, current_chapter_idx, current_page, { is_state_update = is_upd }) then
                any_unlocked = true
                break
            end
        end
        if not any_unlocked then
            if entity.history and #entity.history > 0 then
                for _, h in ipairs(entity.history) do
                    local h_page = historyPage(self, h)
                    if h_page and current_page and h_page <= current_page then
                        any_unlocked = true
                        break
                    end
                end
            end
            if not any_unlocked then
                return false
            end
        end
    end

    return true
end

-- True when position `a` comes after position `b` (states, history entries and user edits)
function M:isPositionAfter(a, b)
    local ca, cb = tonumber(a.chapter_index), tonumber(b.chapter_index)
    if ca and cb and ca ~= cb then return ca > cb end
    return (tonumber(a.page_hint or a.page) or 0) > (tonumber(b.page_hint or b.page) or 0)
end

-- Facts that are true from the first page: a correction applies to the whole book
local WHOLE_BOOK_FIELDS = { first_mention = true, birth_date = true, birth_place = true, quotes = true, gender = true }

function M:isWholeBookField(field)
    return WHOLE_BOOK_FIELDS[field] == true
end

-- The latest of the user's edits that sets `field` and is visible at this position. An edit stands where it
-- was typed; `since[field]` says from where it holds, when it corrects a mistake made earlier.
function M:getUserEdit(entity, field, current_chapter_idx, current_page, ignore_position)
    local best
    ignore_position = ignore_position or WHOLE_BOOK_FIELDS[field]
    for _, e in ipairs(entity.user_edits or {}) do
        if e.fields and e.fields[field] ~= nil
           and (ignore_position or self:isPositionGateUnlocked(e.since and e.since[field] or e, current_chapter_idx, current_page))
           and (not best or not self:isPositionAfter(best, e)) then
            best = e
        end
    end
    return best
end

-- The user's value replaces the AI's until the AI has data from further into the book than the
-- edit. Data that existed when the edit was made is hidden or marked stale, so it never counts.
function M:applyUserEdit(entity, field, ai_value, current_chapter_idx, current_page, ignore_position)
    if not entity or not entity.user_edits then return ai_value end
    local edit = self:getUserEdit(entity, field, current_chapter_idx, current_page, ignore_position)
    if not edit then return ai_value end

    if field == "description" or field == "role" or field == "status" then
        local function supersedes(record, value)
            return not record.stale and value and value ~= "" and self:isPositionAfter(record, edit)
               and (ignore_position or self:isPositionGateUnlocked(record, current_chapter_idx, current_page))
        end
        for _, s in ipairs(entity.states or {}) do
            if supersedes(s, s[field]) then return ai_value end
        end
        for _, h in ipairs(entity.history or {}) do
            local value = h[field]
            if field == "description" then value = h.biography or h.definition or h.description end
            if supersedes(h, value) then return ai_value end
        end
    end
    return edit.fields[field]
end

-- Gender, occupation and other details shown on cards
function M:resolveEntityDetail(entity, field, current_page)
    if not entity then return nil end
    if not entity.user_edits then return entity[field] end
    current_page = current_page or self:getSpoilerPage()
    return self:applyUserEdit(entity, field, entity[field], self:getCurrentChapterIndex(current_page), current_page)
end

function M:resolveEntityState(entity, current_chapter_idx, current_page)
    local role, status, desc = self:resolveAIEntityState(entity, current_chapter_idx, current_page)
    if not entity or not entity.user_edits then return role, status, desc end
    current_page = current_page or self:getSpoilerPage()
    current_chapter_idx = current_chapter_idx or self:getCurrentChapterIndex(current_page)
    return self:applyUserEdit(entity, "role", role, current_chapter_idx, current_page),
        self:applyUserEdit(entity, "status", status, current_chapter_idx, current_page),
        self:applyUserEdit(entity, "description", desc, current_chapter_idx, current_page)
end

function M:resolveAIEntityState(entity, current_chapter_idx, current_page)
    if not entity then return nil, nil, nil end
    local is_full_book = (self.ai_helper and self.ai_helper.settings and self.ai_helper.settings.spoiler_setting == "full_book")
    current_page = current_page or self:getSpoilerPage()
    current_chapter_idx = current_chapter_idx or self:getCurrentChapterIndex(current_page)

    local desc_key = (entity.biography and "biography") or (entity.definition and "definition") or "description"
    local base_desc = entity[desc_key] or entity.description

    local prior_sections = {}
    if base_desc and type(base_desc) == "string" and base_desc:find("%[From Book [%d%.]+%]") then
        for sec in (base_desc .. "\n\n"):gmatch("(.-)\n%s*\n+") do
            local trimmed = sec:match("^%s*(.-)%s*$")
            if trimmed and trimmed:find("^%[From Book [%d%.]+%]") then
                table.insert(prior_sections, trimmed)
            end
        end
    end

    local function combineWithPrior(raw_text)
        if not raw_text or raw_text == "" or raw_text == "---" then
            if #prior_sections > 0 then
                return SeriesManager.reorderSeriesDescription(table.concat(prior_sections, "\n\n"))
            end
            return raw_text
        end
        if #prior_sections > 0 and not raw_text:find("%[From Book [%d%.]+%]") then
            return SeriesManager.reorderSeriesDescription(raw_text .. "\n\n" .. table.concat(prior_sections, "\n\n"))
        end
        return SeriesManager.reorderSeriesDescription(raw_text)
    end

    if not entity.states or #entity.states == 0 then
        return entity.role or entity.category, entity.status or "alive", combineWithPrior(base_desc)
    end

    if is_full_book then
        local latest_state = entity.states[#entity.states]
        local raw_d = latest_state.description or base_desc
        return latest_state.role or entity.role or entity.category, latest_state.status or entity.status or "alive", combineWithPrior(raw_d)
    end

    local best_state = nil
    for idx, s in ipairs(entity.states) do
        local has_prior_history = (type(entity.history) == "table" and #entity.history > 0)
        local is_upd = (idx > 1) or has_prior_history or (entity.is_series == true) or (entity.from_series == true)
        local applies = self:isPositionGateUnlocked(s, current_chapter_idx, current_page, { is_state_update = is_upd })
        if applies then
            if not best_state then
                best_state = s
            else
                local best_chap = best_state.chapter_index or 1
                local s_chap = s.chapter_index or 1
                if s_chap > best_chap then
                    best_state = s
                elseif s_chap == best_chap then
                    local p1, p2 = s.page_hint or 0, best_state.page_hint or 0
                    if p1 > p2 then
                        best_state = s
                    elseif p1 == p2 and (s.chapter_pct or 0) >= (best_state.chapter_pct or 0) then
                        best_state = s
                    end
                end
            end
        end
    end

    if best_state then
        local raw_d = best_state.description or base_desc
        return best_state.role or entity.role or entity.category, best_state.status or entity.status or "alive", combineWithPrior(raw_d)
    end

    -- If reader is earlier than all states: do NOT return future states!
    -- Consult history first
    if entity.history and #entity.history > 0 and current_page then
        local best_hist, best_page = nil, nil
        for _, h in ipairs(entity.history) do
            local h_page = historyPage(self, h)
            if h_page and h_page <= current_page then
                if not best_hist or h_page >= best_page then
                    best_hist, best_page = h, h_page
                end
            end
        end
        if best_hist then
            local raw_h = best_hist[desc_key] or best_hist.description or best_hist.event or ""
            return best_hist.role or entity.role or entity.category, best_hist.status or entity.status or "alive", combineWithPrior(raw_h)
        end
    end

    -- If prior series section exists, show that
    if #prior_sections > 0 then
        return entity.role or entity.category, entity.status or "alive", combineWithPrior(nil)
    end

    return nil, nil, nil
end

function M:resolveDescriptionForPage(entity, current_page)
    local desc = self:resolveAIDescription(entity, current_page)
    if not entity or not entity.user_edits then return desc end
    current_page = current_page or self:getSpoilerPage()
    return self:applyUserEdit(entity, "description", desc, self:getCurrentChapterIndex(current_page), current_page)
end

function M:resolveAIDescription(entity, current_page)
    if not entity then return "---" end
    local desc_key = (entity.biography and "biography") or (entity.definition and "definition") or "description"

    -- Route through state resolution if states exist
    if entity.states and #entity.states > 0 then
        local _, _, r_desc = self:resolveEntityState(entity, nil, current_page)
        if r_desc and r_desc ~= "" and r_desc ~= "---" then
            return SeriesManager.reorderSeriesDescription(r_desc)
        end
        return "---"
    end

    -- If there's no history table, return the default description/biography/definition
    if not entity.history or #entity.history == 0 then
        local raw_d = entity[desc_key] or entity.description or entity.definition
        return raw_d and SeriesManager.reorderSeriesDescription(raw_d) or "---"
    end

    -- Default current_page fallback
    current_page = current_page or self:getSpoilerPage()

    -- History entries hold current-book text only; add the prior-book sections, and nothing newer
    local prior = SeriesManager.priorSections(entity[desc_key] or entity.description or entity.definition)
    local function withPrior(raw_d)
        if not raw_d then return "---" end
        if prior and not SeriesManager.hasPriorSection(raw_d) then
            raw_d = raw_d .. "\n\n" .. prior
        end
        return SeriesManager.reorderSeriesDescription(raw_d)
    end

    -- Traverse history and find the latest entry where entry.page <= current_page
    local best_entry, best_page = nil, nil
    for _, entry in ipairs(entity.history) do
        local entry_page = historyPage(self, entry)
        if entry_page and entry_page <= current_page then
            if not best_entry or entry_page >= best_page then
                best_entry, best_page = entry, entry_page
            end
        end
    end

    if best_entry then
        return withPrior(best_entry[desc_key] or best_entry.description or best_entry.definition)
    end

    -- Fallback to the first history entry only if spoiler_setting is full_book
    local is_full_book = (self.ai_helper and self.ai_helper.settings and self.ai_helper.settings.spoiler_setting == "full_book")
    if is_full_book and #entity.history > 0 then
        return withPrior(entity.history[1][desc_key] or entity.history[1].description or entity.history[1].definition)
    end

    return prior or "---"
end

local function has_story(entity)
    return (type(entity.states) == "table" and #entity.states > 0) or (type(entity.history) == "table" and #entity.history > 0)
end

local function shows_all(self)
    return self.ai_helper and self.ai_helper.settings and self.ai_helper.settings.spoiler_setting == "full_book"
end

-- The text of an entry at the reader's place, or nil. When everything it holds comes later there
-- is nothing to show: the latest text must never stand in for it.
function M:readableText(entity)
    if not shows_all(self) and entity.source ~= "series_graph" and not self:isEntityVisibleAtCurrentPosition(entity) then return nil end
    local text = self:resolveDescriptionForPage(entity)
    if text and text ~= "" and text ~= "---" then return text end
    if has_story(entity) and not shows_all(self) then return nil end
    return entity.description or entity.definition or entity.biography
end

-- Remove from `view`, a copy of `entity`, all that the reader has not reached.
function M:hideUnreached(view, entity)
    if shows_all(self) or type(entity) ~= "table" then return view end
    local met = entity.source == "series_graph" or self:isEntityVisibleAtCurrentPosition(entity)
    if not met then
        view.description, view.biography, view.definition, view.role, view.status = nil, nil, nil, nil, nil
    elseif has_story(entity) then
        local role, status, text = self:resolveEntityState(entity)
        if not text or text == "" or text == "---" then text = self:readableText(entity) end
        -- The copy holds the latest text: put the one of this place instead, or nothing
        for _, field in ipairs({ "description", "biography", "definition" }) do
            if view[field] then view[field] = text end
        end
        if type(entity.states) == "table" and #entity.states > 0 then
            view.role = role
            view.status = status
        end
    end
    if entity.source ~= "series_prior" then
        require(plugin_path .. "xray_rich_fields").dropUnreached(view, entity, function(gate)
            return self:isPositionGateUnlocked(gate)
        end)
    end
    return view
end

-- The person to show for `character`. One whose sheet only begins in a later chapter can be known
-- already, from an earlier volume or chapter: the family tree then holds what was said there.
-- Nil when the reader has not met them at all.
function M:personForReading(character)
    if type(character) ~= "table" or shows_all(self) or not self.isEntityVisibleAtCurrentPosition
        or character.source == "series_graph" or self:isEntityVisibleAtCurrentPosition(character) then
        return character
    end
    local shown
    pcall(function()
        local graph, ctx = self:loadOrCreateSeriesGraph()
        local store = self:getSeriesGraphStore()
        local person = graph and store:findPersonForCharacter(graph, character)
        if person and store:isPersonVisible(person, ctx) then
            shown = self.characterFromGraphPerson(store:resolvePersonAt(person, ctx))
        end
    end)
    return shown
end

function M:showPastEvolution(entity, opts)
    if not entity then return end
    local ok, err = pcall(function()
        if self.active_evolution_menu then
            UIManager:close(self.active_evolution_menu)
            self.active_evolution_menu = nil
        end
        local EntityListOverlay = require(plugin_path .. "xray_entity_list")
        self.active_evolution_menu = EntityListOverlay:new{
            plugin = self,
            mode = "evolution",
            entity = entity,
            opts = opts or {},
            on_close_callback = function()
                self.active_evolution_menu = nil
            end,
        }
        UIManager:show(self.active_evolution_menu, "ui")
    end)
    if not ok then
        logger.warn("XRayPlugin: showPastEvolution error: " .. tostring(err))
        local InfoMessage = require("ui/widget/infomessage")
        UIManager:show(InfoMessage:new{
            text = "Could not display story arc: " .. tostring(err),
            timeout = 3,
        })
    end
end


return M
