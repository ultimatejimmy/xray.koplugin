--[[
    xray_named_entries.lua
    Which known entries a text names. No AI, and nothing about one language: names are compared as
    words, in any script.
]]

local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
local utils = require(plugin_path .. "xray_utils")

local M = {}

local MIN_WORD = 4 -- letters, for one word of a longer name

-- "d'Anna-Reed," is " d anna reed "
local function plain(text)
    text = tostring(text or "")
    if text:find("[\128-\255]") then
        text = utils:utf8Lower(utils.foldApostrophes(text))
        text = text:gsub("\194\173", ""):gsub("\194\160", " "):gsub("\226\128[\144-\191]", " "):gsub("\194[\171\187]", " ")
    else
        text = text:lower()
    end
    return " " .. text:gsub("[%s%p]+", " "):gsub("^ ", ""):gsub(" $", "") .. " "
end

local function letters(word)
    local _, count = word:gsub("[^\128-\191]", "")
    return count
end

local function begins_with_capital(word)
    local first = word:match("^[%z\1-\127\194-\244][\128-\191]*") or ""
    return first ~= "" and utils:utf8Lower(first) ~= first
end

local function words_with_capital(text, work)
    text = tostring(text or "")
    if text:find("[\194\226]") then
        text = utils.foldApostrophes(text):gsub("\194\160", " "):gsub("\226\128[\144-\191]", " "):gsub("\194[\171\187]", " ")
    end
    for word in text:gmatch("[^%s%p]+") do if begins_with_capital(word) then work(word) end end
end

-- namer(text) returns a function: does this text name that entry?
-- By a whole name or alias, or by one telling word of it ("Reed" for Anna Reed), but not by a title.
function M.namer(text)
    local whole, capitals, words = plain(text), {}, {}
    for word in whole:gmatch("%S+") do words[word] = true end
    words_with_capital(text, function(word) capitals[word], capitals[utils:utf8Lower(word)] = true, true end)
    local spaced = not utils:textHasCJK(text) -- some scripts put no space between words
    return function(entry, by_part)
        local names = { entry.name }
        for _, alias in ipairs(type(entry.aliases) == "table" and entry.aliases or {}) do names[#names + 1] = alias end
        for _, name in ipairs(names) do
            local key = plain(name)
            local first = key:match("%S+")
            -- Its first word is looked up before the text is searched
            if first and (not spaced or words[first]) and whole:find(spaced and key or key:sub(2, -2), 1, true) then return true end
        end
        local found = false
        if by_part then
            for _, name in ipairs(names) do
                words_with_capital(name, function(word)
                    if (capitals[word] or capitals[utils:utf8Lower(word)]) and letters(word) >= MIN_WORD and not utils:isGenericNameWord(word) then found = true end
                end)
            end
        end
        return found
    end
end

return M
