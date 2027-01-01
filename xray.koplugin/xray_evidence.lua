--[[
    xray_evidence.lua
    Is a quote the AI gives as proof really in the chapter? Is a person named there?

    The AI is told to copy its proof word for word, and this is where it is checked. Texts are
    compared as words, so quotation marks, line breaks and page markers do not matter, and a
    slip on one word of a long quote is forgiven. No language is assumed: scripts written
    without spaces are compared character by character.
]]

local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
local utils = require(plugin_path .. "xray_utils")

local M = {}

local MIN_WORDS = 3      -- shorter "quotes" prove nothing
local MIN_SHARE = 0.75   -- of the quote's three-word sequences

-- Separators inside the multi-byte ranges: Latin-1 signs, general and CJK punctuation.
local function is_separator(char, lead)
    if lead == 0xC2 then return true end
    if lead == 0xE2 then return char:byte(2) == 0x80 or char:byte(2) == 0x81 end
    if lead == 0xE3 then return char:byte(2) == 0x80 end
    if lead == 0xEF then return char:byte(2) == 0xBC or char:byte(2) == 0xBD or char:byte(2) == 0xBB end
    return false
end

-- Thai, Lao, kana and Chinese characters: words are not separated by spaces.
local function stands_alone(char, lead)
    if lead == 0xE0 then return char:byte(2) >= 0xB8 and char:byte(2) <= 0xBB end
    return lead == 0xE3 or (lead >= 0xE4 and lead <= 0xE9) or lead == 0xF0
end

local function words(text)
    text = tostring(text or ""):gsub("%[PAGE %d+%]", " "):gsub("\194\173", "") -- soft hyphens
    text = utils:utf8Lower(text)
    local list, word = {}, {}
    local function close()
        if #word > 0 then
            list[#list + 1] = table.concat(word)
            word = {}
        end
    end
    for char in text:gmatch("[%z\1-\127\194-\244][\128-\191]*") do
        local lead = char:byte(1)
        if lead < 0x80 then
            if char:find("%w") then word[#word + 1] = char else close() end
        elseif is_separator(char, lead) then
            close()
        elseif stands_alone(char, lead) then
            close()
            list[#list + 1] = char
        else
            word[#word + 1] = char
        end
    end
    close()
    return list
end

-- Prepared once per chapter, then asked many times.
function M.index(text)
    return " " .. table.concat(words(text), " ") .. " "
end

local function has(index, text)
    return index:find(" " .. text .. " ", 1, true) ~= nil
end

function M.hasQuote(index, quote)
    if type(index) ~= "string" or type(quote) ~= "string" then return false end
    -- "He came in ... and his sister followed": each part must be there.
    quote = quote:gsub("%[%s*%.%.%.%s*%]", "\1"):gsub("%[%s*…%s*%]", "\1"):gsub("%.%.%.", "\1"):gsub("…", "\1")
    local total, sequences, found = 0, 0, 0
    for part in quote:gmatch("[^\1]+") do
        local list = words(part)
        total = total + #list
        if #list >= 3 then
            for i = 1, #list - 2 do
                sequences = sequences + 1
                if has(index, list[i] .. " " .. list[i + 1] .. " " .. list[i + 2]) then found = found + 1 end
            end
        elseif #list > 0 then
            sequences = sequences + 1
            if has(index, table.concat(list, " ")) then found = found + 1 end
        end
    end
    return total >= MIN_WORDS and found / sequences >= MIN_SHARE
end

-- How many letters into the text a quote is read to its end, nil when that is not sure: not there, or only
-- words that come several times
function M.where(index, quote)
    if not M.hasQuote(index, quote) then return nil end
    local list = words(quote)
    local whole = " " .. table.concat(list, " ") .. " "
    local _, last = index:find(whole, 1, true)
    if last then return last end
    for _, size in ipairs({ 8, 6, 4 }) do
        for i = 1, #list - size + 1 do
            local part = " " .. table.concat(list, " ", i, i + size - 1) .. " "
            local first = index:find(part, 1, true)
            if first and not index:find(part, first + 1, true) then return math.min(#index, first + #whole) end
        end
    end
end

-- A long word without its last letters: room for case endings
local function stem_of(word)
    local stem = #word
    if stem >= 6 then
        stem = stem - (stem >= 9 and 3 or 2)
        while stem > 4 and (word:byte(stem + 1) or 0) >= 0x80 and (word:byte(stem + 1) or 0) < 0xC0 do stem = stem - 1 end
    end
    return word:sub(1, stem)
end

-- Any word of the name long enough to mean something.
local function word_of_name(index, name)
    for _, word in ipairs(words(name)) do
        if #word >= 4 and index:find(" " .. stem_of(word), 1, true) then return true end
    end
    return false
end

-- Whether the chapter prints this very name, all its words in order. Short ones, such as a number, exactly.
function M.printed(index, name)
    if type(index) ~= "string" or type(name) ~= "string" then return false end
    local list = words(name)
    if #list == 0 then return false end
    if has(index, table.concat(list, " ")) then return true end
    for i, word in ipairs(list) do
        local stem = stem_of(word)
        list[i] = stem:gsub("%p", "%%%0") .. (stem ~= word and "[^ ]*" or "")
    end
    return index:find(" " .. table.concat(list, " ") .. " ") ~= nil
end

-- Whether the chapter names this person at all, by the full name, an alias or part of the name.
function M.names(index, name, aliases)
    if type(index) ~= "string" or type(name) ~= "string" then return false end
    local function whole(text)
        local list = words(text)
        return #list > 0 and has(index, table.concat(list, " "))
    end
    if whole(name) or word_of_name(index, name) then return true end
    for _, alias in ipairs(type(aliases) == "table" and aliases or {}) do
        if type(alias) == "string" and whole(alias) then return true end
    end
    return false
end

return M
