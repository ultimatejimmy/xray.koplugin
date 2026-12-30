-- Page numbers belong to one layout: a new font size, a rotation or a split screen moves them all.
--
-- A page is stored with the position it had in the layout of that day. This module finds the page
-- that holds the same passage now, through its place inside its chapter. The chapter limits come
-- from the entry itself or, for older entries that hold a page alone, from the other entries of
-- the same chapter.
local M = {}

local function limits(first, last)
    first, last = tonumber(first), tonumber(last)
    if first and last and last > first then return first, last end
end

-- The layouts seen in the stored entries: { [chapter] = { { first, last, count }, ... } },
-- the most frequent one first.
function M.collectLayouts(book_data)
    local by_chapter = {}
    local function note(gate)
        if type(gate) ~= "table" or gate.chapter_pct == nil then return end
        local chapter = tonumber(gate.chapter_index)
        local first, last = limits(gate.ch_start_page, gate.ch_end_page)
        if not chapter or not first then return end
        by_chapter[chapter] = by_chapter[chapter] or {}
        for _, seen in ipairs(by_chapter[chapter]) do
            if seen.first == first and seen.last == last then
                seen.count = seen.count + 1
                return
            end
        end
        table.insert(by_chapter[chapter], { first = first, last = last, count = 1 })
    end
    for _, list in ipairs({ "characters", "locations", "terms", "historical_figures" }) do
        for _, entity in ipairs(book_data and book_data[list] or {}) do
            -- A copy from another volume counts the pages of that volume
            if entity.source ~= "series_prior" then
                note(entity.visible_from)
                for _, state in ipairs(entity.states or {}) do note(state) end
                for _, edit in ipairs(entity.user_edits or {}) do note(edit) end
                for _, gate in pairs(type(entity.alias_visible_from) == "table" and entity.alias_visible_from or {}) do note(gate) end
            end
        end
    end
    for _, seen in pairs(by_chapter) do
        table.sort(seen, function(a, b)
            if a.count ~= b.count then return a.count > b.count end
            return a.first < b.first
        end)
    end
    return by_chapter
end

local function layoutHolding(layouts, page)
    for _, seen in ipairs(layouts or {}) do
        if seen.first == page then return seen end
    end
    for _, seen in ipairs(layouts or {}) do
        if page >= seen.first and page <= seen.last then return seen end
    end
    -- Just outside: a layout close to one of these, and not the one in use
    local nearest, gap
    for _, seen in ipairs(layouts or {}) do
        local away = page < seen.first and seen.first - page or page - seen.last
        if away <= 5 and (not gap or away < gap) then nearest, gap = seen, away end
    end
    return nearest
end

-- Never earlier than the passage itself, so a rounded page cannot reveal it too soon.
local function placeIn(page, first, last, live_first, live_last)
    local part = math.max(0, math.min(1, (page - first) / (last - first)))
    return math.min(live_last, math.ceil(live_first + part * (live_last - live_first) - 0.01))
end

function M:_pageLayouts()
    local pages = self._cached_toc_pages or 0
    local cached = self._page_layouts
    if not cached or cached.data ~= self.book_data or cached.pages ~= pages then
        cached = { data = self.book_data, pages = pages, by_chapter = M.collectLayouts(self.book_data) }
        self._page_layouts = cached
    end
    return cached.by_chapter
end

-- The page that `page`, stored for this chapter, has now. `first` and `last` are the limits the
-- chapter had then, when the entry knows them. Without any clue the page is returned unchanged.
function M:livePage(page, chapter, first, last)
    page, chapter = tonumber(page), tonumber(chapter)
    if not page or not chapter or not self.getChapterPageBounds then return page end
    local live_first, live_last = self:getChapterPageBounds(chapter)
    if not live_first or not live_last then return page end
    first, last = limits(first, last)
    if not first then
        local layouts = self:_pageLayouts()[chapter]
        local seen = layoutHolding(layouts, page)
        if seen then
            first, last = seen.first, seen.last
        elseif page >= live_first and page <= live_last then
            return page
        elseif page < live_first then
            return live_first
        else
            return live_last
        end
    end
    if first == live_first and last == live_last then return page end
    return placeIn(page, first, last, live_first, live_last)
end

-- Older history entries name their chapter by its title.
function M:livePageOfHistory(entry)
    if type(entry) ~= "table" then return nil end
    local page = entry.page_hint or entry.page
    local chapter = tonumber(entry.chapter_index)
    if not chapter and type(entry.chapter) == "string" and entry.chapter ~= "" and self.narrativeChapterMap then
        local map = self:narrativeChapterMap()
        for number, title in pairs(map and map.title or {}) do
            if title == entry.chapter then chapter = number; break end
        end
    end
    return self:livePage(page, chapter, entry.ch_start_page, entry.ch_end_page)
end

local function chapterStarts(toc)
    local starts = {}
    for i, entry in ipairs(toc) do starts[i] = tonumber(entry.page) or 0 end
    return starts
end

local function convertBetween(page, old, starts, pages)
    local at
    for i, start in ipairs(old.starts) do
        if start <= page and (not at or start >= old.starts[at]) then at = i end
    end
    local function span(list, total)
        local first = at and list[at] or 1
        local last = total + 1
        for _, start in ipairs(list) do
            if start > first and start < last then last = start end
        end
        return first, last
    end
    local first, last = span(old.starts, old.pages)
    local new_first, new_last = span(starts, pages)
    if last <= first then return new_first end
    return placeIn(page, first, last, new_first, new_last)
end

-- Take the current page count as the one in use. The markers that hold a bare page ("read up to",
-- "scanned up to") are moved to it: otherwise a layout with more pages looks like unread text,
-- and would be sent to the AI again.
function M:acknowledgePageLayout()
    local doc, data = self.ui and self.ui.document, self.book_data
    if type(data) ~= "table" or not doc or not doc.getPageCount or not self._getFlatToc then return false end
    local ok, pages = pcall(function() return tonumber(doc:getPageCount()) end)
    if not ok or not pages or pages <= 0 then return false end
    local old = data.page_layout
    if type(old) == "table" and old.pages == pages then return false end
    local toc = self:_getFlatToc()
    if type(toc) ~= "table" or #toc == 0 then return false end
    local starts = chapterStarts(toc)
    data.page_layout = { pages = pages, starts = starts }
    if type(old) ~= "table" or type(old.starts) ~= "table" or #old.starts ~= #starts then return false end

    -- Each marker is converted from the layout it was set in. Converting the converted value would
    -- push it a little further every time the split screen is opened and closed.
    local function move(owner, key, origins, name)
        local page = tonumber(owner[key])
        if not page or page <= 0 then return end
        local origin = origins[name]
        if type(origin) ~= "table" or origin.written ~= page then
            origin = { page = page, pages = old.pages, starts = old.starts }
            origins[name] = origin
        end
        owner[key] = origin.pages == pages and origin.page or convertBetween(origin.page, origin, starts, pages)
        origin.written = owner[key]
    end
    data.page_markers = type(data.page_markers) == "table" and data.page_markers or {}
    self._page_markers = self._page_markers or {}
    move(data, "last_fetch_page", data.page_markers, "last_fetch_page")
    move(data, "reading_progress_page", data.page_markers, "reading_progress_page")
    move(data, "reading_furthest_page", data.page_markers, "reading_furthest_page")
    for id, state in pairs(type(data.story_fetch_state) == "table" and data.story_fetch_state or {}) do
        if type(state) == "table" then move(state, "last_fetch_page", data.page_markers, "story:" .. tostring(id)) end
    end
    for _, key in ipairs({ "_reading_progress_page", "_note_visit_anchor", "_pending_note_origin" }) do
        move(self, key, self._page_markers, key)
    end
    self._visibility_cache = nil
    self._entity_underline_page_stash = nil
    if self.log then
        self:log(string.format("XRayPlugin: page count changed from %d to %d, positions moved with it",
            tonumber(old.pages) or 0, pages))
    end
    return true
end

return M
