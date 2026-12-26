-- Maps positions in a chapter's text to page numbers (reflowable documents).
-- Reads the chapter one page at a time and notes where each page starts in the chapter's
-- text, so a match offset gives its real page. Never searches the book.

local M = {}

local YIELD_SLICE = 0.03
local MAX_END_STEPS = 5000

function M:isSupported(doc, xpointer)
    return type(xpointer) == "string" and xpointer:sub(1, 5) ~= "page:"
        and doc ~= nil and doc.getPageXPointer ~= nil and doc.getPageFromXPointer ~= nil
        and doc.getTextFromXPointers ~= nil and doc.getPageCount ~= nil
end

-- The engine has no "end of document" xpointer: getPageXPointer(page_count + 1) is empty.
-- Walk word by word from the last page's start to its end instead.
function M:getDocumentEnd(doc)
    local ok, cur = pcall(function() return doc:getPageXPointer(doc:getPageCount()) end)
    if not ok or not cur or cur == "" then return nil end
    if not doc.getNextVisibleWordEnd then return cur end
    for _ = 1, MAX_END_STEPS do
        local ok_n, nx = pcall(doc.getNextVisibleWordEnd, doc, cur)
        if not ok_n or not nx or nx == cur then break end
        cur = nx
    end
    return cur
end

-- Returns a list of { page, offset } (offset = bytes of chapter text before that page), or nil
-- when the page texts do not add up to the chapter text.
function M:build(doc, raw_text, start_xp, end_xp, yield_fn)
    if not raw_text or not start_xp or not end_xp then return nil end
    local ok, p0 = pcall(doc.getPageFromXPointer, doc, start_xp)
    local ok2, p1 = pcall(doc.getPageFromXPointer, doc, end_xp)
    p0, p1 = ok and tonumber(p0), ok2 and tonumber(p1)
    if not p0 or not p1 or p1 < p0 then return nil end

    local map, cum, cur = {}, 0, start_xp
    local last_yield = os.clock()
    for p = p0, p1 do
        local nx = end_xp
        if p < p1 then
            local ok_x, xp = pcall(doc.getPageXPointer, doc, p + 1)
            if not ok_x or not xp or xp == "" then return nil end
            nx = xp
        end
        -- Between two equal positions the engine returns one character, not an empty string
        local ok_t, chunk = true, ""
        if cur ~= nx then
            ok_t, chunk = pcall(doc.getTextFromXPointers, doc, cur, nx, false)
        end
        if not ok_t then return nil end
        chunk = chunk or ""
        if #chunk > 0 then
            -- The whole-chapter text can hold a newline the page chunks drop at a page start
            while raw_text:sub(cum + 1, cum + 1) == "\n" and chunk:sub(1, 1) ~= "\n" do
                cum = cum + 1
            end
            if raw_text:sub(cum + 1, cum + #chunk) ~= chunk then return nil end
        end
        map[#map + 1] = { page = p, offset = cum }
        cum = cum + #chunk
        cur = nx
        if yield_fn and os.clock() - last_yield > YIELD_SLICE then
            yield_fn()
            last_yield = os.clock()
        end
    end
    return map
end

-- Page holding the text byte at `pos` (1-based)
function M:pageAt(map, pos)
    if not map or #map == 0 then return nil end
    local lo, hi = 1, #map
    while lo < hi do
        local mid = math.floor((lo + hi + 1) / 2)
        if map[mid].offset < pos then lo = mid else hi = mid - 1 end
    end
    return map[lo].page
end

return M
