-- How far the reader has read, as opposed to the page on the screen.
--
-- Turning pages moves the reading position. A jump forward does not, wherever it comes from (table
-- of contents, search, progress bar, a link): it says nothing about the pages in between, and the
-- position decides what is revealed and what is scanned. After a jump into the story the reader is
-- asked. Without an answer nothing is revealed.
--
-- Pages up to the furthest one read are known: going back to look something up and returning is
-- free. Notes and end matter are handled in syncReadingProgress (xray_horizon.lua).
local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
local UIManager = require("ui/uimanager")

local M = {}

local STEP = 3 -- pages one turn can move: two on a wide screen, and one more for rounding
local ASK_AFTER = { [5] = true, [15] = true, [30] = true, [60] = true } -- pages turned since the last answer
local SETTLE = 2.5 -- seconds on the same page before asking

local function t(self, key, fallback)
    local text = self.loc and self.loc.t and self.loc:t(key)
    return text and text ~= "" and text ~= key and text or fallback
end

-- Without any data there is nothing to protect
local function has_data(self)
    local data = self.book_data
    return #(self.characters or {}) > 0 or #(self.timeline or {}) > 0
        or (type(data) == "table" and (tonumber(data.last_fetch_page) or 0) > 0)
end

-- Kept next to KOReader's own last page, which is written at the same moments: the two always
-- agree when the book is opened again. The book's cache is only written after a scan.
local SETTING = "xray_reading_position"

local function page_count(self)
    local ok, count = pcall(function() return tonumber(self.ui.document:getPageCount()) end)
    return ok and count or nil
end

function M:saveReadingPosition()
    local settings = self.ui and self.ui.doc_settings
    if not self._position_loaded or not settings or not settings.saveSetting then return end
    local data = type(self.book_data) == "table" and self.book_data or {}
    local page = tonumber(self._reading_progress_page)
    if not page then return end
    settings:saveSetting(SETTING, { page = page, furthest = math.max(tonumber(data.reading_furthest_page) or 0, page),
        away = (self._reading_away ~= nil or self._note_visit_anchor ~= nil) or nil, pages = page_count(self) })
end

-- When the book opens, once its data is there.
function M:loadReadingPosition()
    self._reading_progress_page, self._note_visit_anchor, self._last_physical_page = nil, nil, nil
    self._walking, self._reading_away = false, nil
    self._position_loaded = true
    local page = tonumber(self:getCurrentDocPage())
    -- Without a cache there is nothing to write in: an empty one would pass for the book's own
    local data = type(self.book_data) == "table" and self.book_data or {}
    local settings = self.ui and self.ui.doc_settings
    local kept = settings and settings.readSetting and settings:readSetting(SETTING)
    if type(kept) ~= "table" or not tonumber(kept.page) then
        -- Never noted before: KOReader's page is the best that is known
        data.reading_progress_page, data.reading_away = page, nil
        data.reading_furthest_page = math.max(tonumber(data.reading_furthest_page) or 0, page or 0)
    else
        local pages, ratio = page_count(self), 1
        if pages and tonumber(kept.pages) and kept.pages > 0 and pages ~= kept.pages then ratio = pages / kept.pages end
        local function now(number) return math.max(1, math.floor((tonumber(number) or 0) * ratio)) end
        -- Closed on the page that was being read: it is that page, whatever its number is now
        data.reading_progress_page = (kept.away or ratio == 1) and now(kept.page) or page
        data.reading_furthest_page = math.max(now(kept.furthest), data.reading_progress_page or 0)
        data.reading_away = kept.away and true or nil
    end
    self._reading_progress_page = data.reading_progress_page
end

local function set_position(self, page)
    self._reading_progress_page = page
    self._reading_away = nil
    self._walking = true
    local data = self.book_data
    if type(data) == "table" then
        data.reading_progress_page = page
        data.reading_furthest_page = math.max(tonumber(data.reading_furthest_page) or 0, page)
        data.reading_away = nil
    end
    self:saveReadingPosition()
end

-- Called for each page before anything else. `relaid`: the pages have just been numbered anew.
function M:noteReadingStep(page, relaid)
    local last = self._last_physical_page
    self._last_physical_page = page
    if relaid then return end
    if last and page ~= last then
        local step = math.abs(page - last)
        if step > STEP then self._walking = false end
        local away = self._reading_away
        if away then
            if page > last and step <= STEP then away.turned = away.turned + 1
            elseif step > STEP then away.turned, away.asked = 0, false end -- another jump
        end
    end
end

-- A page of the story is on the screen: is it where the reader is?
function M:moveReadingPosition(page, relaid)
    local data = type(self.book_data) == "table" and self.book_data or {}
    local progress = tonumber(self._reading_progress_page) or tonumber(data.reading_progress_page)
    local furthest = math.max(tonumber(data.reading_furthest_page) or 0, progress or 0)
    local away = self._reading_away or (data.reading_away == true and { turned = 0 }) or nil
    if not progress or not has_data(self)
        or page <= furthest + STEP
        or self._walking -- every page since the last known position was turned
        or (relaid and not away) then -- the same passage has another number now
        set_position(self, page)
        return true
    end
    self._reading_away = away or { turned = 0 }
    data.reading_away = true
    self:saveReadingPosition()
    return false
end

function M:isReadingAway() return self._reading_away ~= nil end

function M:acceptReadingPosition()
    local page = tonumber(self:getCurrentDocPage())
    if not page then return end
    set_position(self, page)
    if self.onPageUpdate then self:onPageUpdate(page) end
end

function M:goBackToReading()
    local page = tonumber(self._reading_progress_page)
    if page and self.ui and self.ui.handleEvent then
        self.ui:handleEvent(require("ui/event"):new("GotoPage", page))
    end
end

-- Ask after a jump into the story, and again when the reader goes on turning pages there.
function M:considerReadingQuestion()
    if self._reading_question_cb then
        UIManager:unschedule(self._reading_question_cb)
        self._reading_question_cb = nil
    end
    local away = self._reading_away
    if not away or self._reading_question or (away.asked and not ASK_AFTER[away.turned]) then return end
    local page = tonumber(self:getCurrentDocPage())
    if not page or (self.isEndMatterPage and self:isEndMatterPage(page)) then return end
    local cb
    cb = function()
        if self._reading_question_cb ~= cb then return end
        self._reading_question_cb = nil
        if self.destroyed or not self.ui or not self.ui.document or self._reading_away ~= away
            or tonumber(self:getCurrentDocPage()) ~= page then return end
        -- Looking at a mention or a picture: its banner already leads back
        if self.return_banner and away.turned == 0 then return end
        self:askReadingPosition()
    end
    self._reading_question_cb = cb
    UIManager:scheduleIn(SETTLE, cb)
end

function M:askReadingPosition()
    local away = self._reading_away
    if not away then return end
    away.asked = true
    local page, progress = tonumber(self:getCurrentDocPage()) or 0, tonumber(self._reading_progress_page) or 0
    local function place(number)
        local title = self.chapterTitleAtPage and self:chapterTitleAtPage(number)
        return title and title ~= "" and "« " .. title .. " »" or "p. " .. number
    end
    local dialog
    local function choose(action)
        return function()
            UIManager:close(dialog)
            self._reading_question = nil
            if action then action() end
        end
    end
    dialog = require("ui/widget/buttondialog"):new{ modal = true,
        title = "X-Ray\n\n" .. t(self, "position_question", "You were reading %s, and this is %s.\nHave you read up to here?"):format(place(progress), place(page)),
        buttons = {
            { { text = t(self, "position_here", "Yes, I am reading here now"), callback = choose(function() self:acceptReadingPosition() end) } },
            { { text = t(self, "position_look", "No, I am only looking"), callback = choose() } },
            { { text = t(self, "position_back", "Go back to my page"), callback = choose(function() self:goBackToReading() end) } },
        },
        tap_close_callback = function() self._reading_question = nil end,
    }
    self._reading_question = dialog
    UIManager:show(dialog)
end

return M
