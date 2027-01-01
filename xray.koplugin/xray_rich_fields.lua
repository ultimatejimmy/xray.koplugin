--[[
    xray_rich_fields.lua
    Collects website-ready character and chapter fields during chapter extraction:
    portrait traits, quotes, dated chronology, and chapter frises.
    Lua cache / series graph stay master; GEDCOM + sidecar carry the fields out.
]]

local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
local utils = require(plugin_path .. "xray_utils")

local M = {}

M.ENRICHMENT_VERSION = 2

M.TEXT_FIELDS = {
    "gender",
    "occupation",
    "physical_traits",
    "mental_traits",
    "opinions",
    "decisive_actions",
    "first_mention",
    "birth_date",
    "birth_place",
    "death_date",
    "death_place",
    "age",
}

local function trim(s)
    if type(s) ~= "string" then return "" end
    return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function present(val)
    if type(val) ~= "string" then return false end
    local t = trim(val)
    return t ~= "" and t ~= "---"
end

local function norm(s)
    if type(s) ~= "string" then return "" end
    -- Most names need none of these: looking first makes no new string
    if s:find("^%s") or s:find("%s$") then s = trim(s) end
    s = s:lower()
    if s:find("’", 1, true) then s = s:gsub("’", "'") end
    if s:find("%s%s") or s:find("[\t\n\r\v\f]") then s = s:gsub("%s+", " ") end
    return s
end

local function copy_list(src)
    local out = {}
    for _, item in ipairs(src or {}) do
        table.insert(out, item)
    end
    return out
end

local function add_unique_text(list, value)
    value = trim(value or "")
    if value == "" then return false end
    local key = norm(value)
    for _, existing in ipairs(list) do
        if norm(existing) == key then return false end
    end
    table.insert(list, value)
    return true
end

local function is_estimated_date(value)
    return type(value) == "string" and trim(value):upper():match("^ABT%s+") ~= nil
end

local function mark_estimated_date(value, estimated)
    value = trim(value or "")
    if value == "" then return "" end
    if estimated and not is_estimated_date(value) then
        return "ABT " .. value
    end
    return value
end

local function merge_text(dst, field, value)
    if not present(value) then return false end
    value = trim(value)
    if not present(dst[field]) then
        dst[field] = value
        return true
    end
    if field == "birth_date" and dst.birth_estimated and not dst.birth_verified and not is_estimated_date(value) then
        dst[field] = value
        dst.birth_estimated = false
        return true
    end
    if field == "decisive_actions" or field == "opinions" then
        if not norm(dst[field]):find(norm(value), 1, true) then
            dst[field] = trim(dst[field] .. " " .. value)
            return true
        end
    elseif field == "birth_date" or field == "death_date" then
        -- Two dates: a longer one is only better when it says the same year more precisely.
        local year = tostring(value):match("%d%d%d%d")
        if not dst.birth_verified and #value > #dst[field] and year == tostring(dst[field]):match("%d%d%d%d")
            and not is_estimated_date(value) then
            dst[field] = value
            return true
        end
    elseif #value > #(dst[field] or "") then
        dst[field] = value
        return true
    end
    return false
end

local function date_place(src, key)
    local block = src and src[key]
    if type(block) == "table" then
        return trim(block.date or ""), trim(block.place or "")
    end
    if type(block) == "string" then
        return trim(block), ""
    end
    return trim(src and (src[key .. "_date"] or "") or ""), trim(src and (src[key .. "_place"] or "") or "")
end

function M.chapterKey(chapter, chapter_idx)
    chapter = chapter or {}
    local title = chapter.title or ("Chapter " .. tostring(chapter_idx or chapter.toc_index or 1))
    local page = chapter.page or chapter.toc_index or chapter_idx or 0
    return tostring(title) .. "_" .. tostring(page)
end

function M.findCharacter(list, name, aliases)
    local want = norm(name)
    if want == "" then return nil end
    for _, entity in ipairs(list or {}) do
        if norm(entity.name) == want then return entity end
    end
    local function taken_by_another(given, except)
        if given:find(" ", 1, true) then return false end
        for _, other in ipairs(list or {}) do
            if other ~= except then
                local other_name = norm(other.name)
                if other_name ~= given and other_name:sub(1, #given + 1) == given .. " " then
                    return true
                end
            end
        end
        return false
    end
    for _, entity in ipairs(list or {}) do
        for _, alias in ipairs(entity.aliases or {}) do
            if norm(alias) == want and not taken_by_another(want, entity) then return entity end
        end
        local entity_name = norm(entity.name)
        local both_full = entity_name:find(" ", 1, true) and want:find(" ", 1, true) and entity_name ~= want
        if not both_full then
            for _, alias in ipairs(aliases or {}) do
                if entity_name == norm(alias) then return entity end
            end
        end
    end
    return nil
end

function M.mergeQuotes(dst, quotes)
    dst.quotes = dst.quotes or {}
    local added = 0
    if type(quotes) == "string" then quotes = { quotes } end
    for _, item in ipairs(quotes or {}) do
        local text = item
        if type(item) == "table" then
            text = item.text or item.quote or item.phrase
        end
        if add_unique_text(dst.quotes, text) then added = added + 1 end
    end
    return added
end

function M.mergeEvents(dst, events, gate)
    dst.events = dst.events or {}
    local added = 0
    for _, ev in ipairs(events or {}) do
        if type(ev) == "table" then
            local typ = trim(ev.type or ev.label or "")
            local note = trim(ev.note or ev.summary or ev.event or "")
            local date = trim(ev.date or "")
            local place = trim(ev.place or "")
            if typ ~= "" or note ~= "" then
                local dup = false
                for _, existing in ipairs(dst.events) do
                    if norm(existing.type or "") == norm(typ) and norm(existing.note or "") == norm(note)
                        and tostring(existing.date or "") == date then
                        dup = true
                        break
                    end
                end
                if not dup then
                    table.insert(dst.events, {
                        type = typ ~= "" and typ or "Événement",
                        date = date ~= "" and date or nil,
                        place = place ~= "" and place or nil,
                        note = note ~= "" and note or nil,
                        quote = present(ev.quote) and trim(ev.quote) or nil,
                        visible_from = gate,
                    })
                    added = added + 1
                end
            end
        end
    end
    return added
end

function M.opinionsOf(src)
    if type(src) ~= "table" then return nil end
    if present(src.opinions) then return trim(src.opinions) end
    if present(src.political_opinions) then return trim(src.political_opinions) end
    if present(src.opinions_politiques) then return trim(src.opinions_politiques) end
    return nil
end

function M.migrateOpinions(person)
    if type(person) ~= "table" then return false end
    local value = M.opinionsOf(person)
    if not value then return false end
    if person.opinions == value then return false end
    person.opinions = value
    return true
end

function M.mergeCharacterRichFields(character, src, gate)
    if type(character) ~= "table" or type(src) ~= "table" then return false end
    local changed = false
    local before = {}
    for _, field in ipairs(M.TEXT_FIELDS) do before[field] = character[field] end
    local quotes_before = type(character.quotes) == "table" and #character.quotes or 0
    if M.migrateOpinions(character) then changed = true end
    for _, field in ipairs(M.TEXT_FIELDS) do
        local value = src[field]
        if field == "opinions" then value = M.opinionsOf(src) end
        if merge_text(character, field, value) then changed = true end
    end
    local bdate, bplace = date_place(src, "birth")
    local ddate, dplace = date_place(src, "death")
    local birth_estimated = src.birth_estimated == true
        or (type(src.birth) == "table" and src.birth.estimated == true)
        or is_estimated_date(bdate)
    bdate = mark_estimated_date(bdate, birth_estimated)
    if merge_text(character, "birth_date", bdate) then
        changed = true
        character.birth_estimated = birth_estimated or is_estimated_date(character.birth_date)
    elseif present(character.birth_date) and not birth_estimated and character.birth_estimated then
        character.birth_estimated = false
        changed = true
    end
    if merge_text(character, "birth_place", bplace) then changed = true end
    if merge_text(character, "death_date", ddate) then changed = true end
    if merge_text(character, "death_place", dplace) then changed = true end
    if M.mergeQuotes(character, src.quotes or src.spoken_quotes or src.important_quotes) > 0 then
        changed = true
    end
    if present(src.first_mention) and not present(character.first_mention) then
        character.first_mention = trim(src.first_mention)
        changed = true
    elseif present(src.evidence) and not present(character.first_mention) then
        character.first_mention = trim(src.evidence)
        changed = true
    end
    if M.mergeEvents(character, src.events, gate) > 0 then changed = true end
    -- A JSON null arrives as a function and must not be stored as text.
    if (type(src.age) == "string" or type(src.age) == "number") and tostring(src.age) ~= "" then
        if merge_text(character, "age", tostring(src.age)) then changed = true end
    end
    if M.migrateOpinions(character) then changed = true end
    if gate and changed then
        character.rich_visible_from = character.rich_visible_from or gate
    end
    local function learnt(field)
        local from = type(src.rich_from) == "table" and src.rich_from[field] or gate
        -- The text of the chapter says where (xray_told.lua)
        local told = from and from == gate and type(src.told_at) == "table" and tonumber(src.told_at[field])
        if told then from = { book_index = gate.book_index, chapter_index = gate.chapter_index, chapter_pct = told } end
        if from then
            character.rich_from = character.rich_from or {}
            character.rich_from[field] = { book_index = from.book_index, chapter_index = from.chapter_index,
                page_hint = from.page_hint or from.page, chapter_pct = from.chapter_pct,
                ch_start_page = from.ch_start_page, ch_end_page = from.ch_end_page }
        end
    end
    for _, field in ipairs(M.TEXT_FIELDS) do
        if character[field] ~= before[field] then learnt(field) end
    end
    if type(character.quotes) == "table" and #character.quotes > quotes_before then learnt("quotes") end
    return changed
end

-- Take out of `view` the details learnt after the reader's place. `reached` answers for a gate.
-- Entries made before the details kept their chapter only know where the first one came from.
function M.dropUnreached(view, entity, reached)
    local from = type(entity.rich_from) == "table" and entity.rich_from or {}
    local oldest = entity.rich_visible_from
    local function hidden(field)
        local gate = from[field] or oldest
        return type(gate) == "table" and not reached(gate)
    end
    for _, field in ipairs(M.TEXT_FIELDS) do
        if field ~= "gender" and hidden(field) then view[field] = nil end
    end
    if hidden("opinions") then view.political_opinions, view.opinions_politiques = nil, nil end
    if hidden("quotes") then view.quotes = nil end
    if type(view.events) == "table" then
        local kept = {}
        for _, event in ipairs(view.events) do
            if type(event) ~= "table" or type(event.visible_from) ~= "table" or reached(event.visible_from) then table.insert(kept, event) end
        end
        view.events = kept
    end
    return view
end

local NARRATIVE_KEYS = {
    "chapter", "event", "summary", "description", "date", "date_label",
    "place", "location", "start", "end", "finish", "span_label", "spanLabel",
    "note", "source_quote", "sourceQuote", "moments", "travels", "movements",
}

local function timeline_from_delta(delta)
    if type(delta) ~= "table" then return nil end
    local out = {}
    local ev = delta.timeline_event
    if type(ev) == "string" then
        out.event = ev
    elseif type(ev) == "table" then
        for key, value in pairs(ev) do out[key] = value end
    end
    -- Batch schemas used to show timeline_event as a plain string. Keep any
    -- dated frieze fields the model placed beside that string.
    for _, key in ipairs(NARRATIVE_KEYS) do
        if out[key] == nil and delta[key] ~= nil then
            out[key] = delta[key]
        end
    end
    if next(out) then return out end
    if delta.event or delta.moments or delta.date then return delta end
    return nil
end

function M.narrativeIsCompanionReady(narrative)
    if type(narrative) ~= "table" then return false end
    local stamp = trim(narrative.start or narrative.date or narrative.date_label or "")
    local place = trim(narrative.location or narrative.place or "")
    if stamp == "" or place == "" then return false end
    local moments = narrative.moments
    if type(moments) ~= "table" or #moments == 0 then return false end
    for _, moment in ipairs(moments) do
        if type(moment) == "table"
            and trim(moment.at or moment.date or "") ~= ""
            and trim(moment.place or moment.location or "") ~= "" then
            return true
        end
    end
    return false
end

local function keep_text(incoming, previous)
    if present(incoming) then return trim(incoming) end
    if present(previous) then return trim(previous) end
    return trim(incoming or previous or "")
end

function M.mergeNarrative(previous, incoming)
    if type(incoming) ~= "table" then return previous end
    if type(previous) ~= "table" then return incoming end
    local out = {}
    for key, value in pairs(previous) do out[key] = value end
    for key, value in pairs(incoming) do
        if key == "moments" or key == "travels" then
            if type(value) == "table" and #value > 0 then out[key] = value end
        elseif type(value) == "string" or type(previous[key]) == "string" then
            out[key] = keep_text(value, previous[key])
        elseif value ~= nil then
            out[key] = value
        end
    end
    return out
end

function M.normalizeNarrative(src, chapter, chapter_idx, book_index)
    src = src or {}
    local moments = {}
    for _, moment in ipairs(src.moments or {}) do
        if type(moment) == "table" then
            local chars = {}
            for _, name in ipairs(moment.characters or moment.cast or {}) do
                if type(name) == "string" and trim(name) ~= "" then
                    table.insert(chars, trim(name))
                elseif type(name) == "table" and present(name.name) then
                    table.insert(chars, trim(name.name))
                end
            end
            table.insert(moments, {
                at = trim(moment.at or moment.date or ""),
                label = trim(moment.label or moment.title or ""),
                summary = trim(moment.summary or moment.event or moment.note or ""),
                place = trim(moment.place or moment.location or ""),
                characters = chars,
            })
        end
    end
    local travels = {}
    for _, travel in ipairs(src.travels or src.movements or src.deplacements or {}) do
        if type(travel) == "table" then
            local chars = {}
            for _, name in ipairs(travel.characters or travel.cast or {}) do
                if type(name) == "string" and trim(name) ~= "" then
                    table.insert(chars, trim(name))
                elseif type(name) == "table" and present(name.name) then
                    table.insert(chars, trim(name.name))
                end
            end
            local from_place = trim(travel.from or travel.from_place or travel.origin or "")
            local to_place = trim(travel.to or travel.to_place or travel.destination or "")
            if from_place ~= "" and to_place ~= "" then
                table.insert(travels, {
                    from = from_place,
                    to = to_place,
                    label = trim(travel.label or travel.title or ""),
                    summary = trim(travel.summary or travel.event or travel.note or ""),
                    characters = chars,
                })
            end
        end
    end
    if #travels == 0 then
        local previous = trim(src.location or src.place or "")
        for _, moment in ipairs(moments) do
            local here = trim(moment.place or "")
            if here ~= "" and previous ~= "" and norm(here) ~= norm(previous) then
                table.insert(travels, {
                    from = previous,
                    to = here,
                    label = moment.label,
                    summary = moment.summary,
                    characters = moment.characters,
                })
            end
            if here ~= "" then previous = here end
        end
    end
    return {
        book_index = book_index,
        chapter_index = chapter_idx or (chapter and (chapter.toc_index or chapter.scan_index)),
        chapter_title = (chapter and chapter.title) or src.chapter,
        page = chapter and chapter.page,
        date = trim(src.date or src.date_label or ""),
        date_label = trim(src.date_label or src.date or ""),
        place = trim(src.place or src.location or ""),
        start = trim(src.start or src.date or src.date_label or ""),
        ["end"] = trim(src["end"] or src.finish or src.date or src.date_label or ""),
        span_label = trim(src.span_label or src.spanLabel or ""),
        location = trim(src.location or src.place or ""),
        note = trim(src.note or ""),
        source_quote = trim(src.source_quote or src.sourceQuote or ""),
        event = trim(src.event or src.summary or src.description or ""),
        moments = moments,
        travels = travels,
    }
end

local function copy_moments(moments)
    local out = {}
    for _, moment in ipairs(moments or {}) do
        if type(moment) == "table" then
            local chars = {}
            for _, name in ipairs(moment.characters or {}) do
                table.insert(chars, name)
            end
            table.insert(out, {
                at = moment.at,
                label = moment.label,
                summary = moment.summary,
                place = moment.place or moment.location,
                characters = chars,
            })
        end
    end
    return out
end

function M.applyNarrativeToTimeline(timeline, narrative)
    if type(timeline) ~= "table" or type(narrative) ~= "table" then return end
    local want = norm(narrative.chapter_title or "")
    for _, ev in ipairs(timeline) do
        local same_title = want ~= "" and norm(ev.chapter or "") == want
        local same_index = narrative.chapter_index and ev.chapter_index == narrative.chapter_index
        if same_title or same_index then
            if present(narrative.date) then ev.date = narrative.date end
            if present(narrative.date_label) then ev.date_label = narrative.date_label end
            if present(narrative.place) then ev.place = narrative.place end
            if present(narrative.start) then ev.start = narrative.start end
            if present(narrative["end"]) then ev["end"] = narrative["end"] end
            if present(narrative.span_label) then ev.span_label = narrative.span_label end
            if present(narrative.source_quote) then ev.source_quote = narrative.source_quote end
            if narrative.moments and #narrative.moments > 0 then ev.moments = copy_moments(narrative.moments) end
            if narrative.travels and #narrative.travels > 0 then ev.travels = narrative.travels end
            if present(narrative.event) and (not present(ev.event) or #narrative.event >= #(ev.event or "")) then
                ev.event = narrative.event
            end
            return ev
        end
    end
    return nil
end

function M.restoreNarrativeMoments(cache)
    if type(cache) ~= "table" then return cache end
    local by_title, by_index = {}, {}
    for _, ev in pairs(cache.timeline or {}) do
        if type(ev) == "table" and type(ev.moments) == "table" and #ev.moments > 0 then
            if ev.chapter then by_title[ev.chapter] = ev.moments end
            if ev.chapter_index then by_index[tonumber(ev.chapter_index)] = ev.moments end
        end
    end
    for _, narrative in pairs(cache.chapter_narratives or {}) do
        if type(narrative) == "table" and (type(narrative.moments) ~= "table" or #narrative.moments == 0) then
            local moments = by_title[narrative.chapter_title or ""] or by_index[tonumber(narrative.chapter_index or 0)]
            if moments then
                narrative.moments = copy_moments(moments)
            end
        end
    end
    return cache
end

function M.mergeChapterRichFields(plugin, delta, chapter, chapter_idx, ctx)
    if type(plugin) ~= "table" or type(delta) ~= "table" then return end
    ctx = ctx or {}
    chapter = chapter or {}
    chapter_idx = chapter_idx or chapter.narrative_chapter or chapter.toc_index or chapter.scan_index or 1
    if chapter.narrative_chapter ~= nil then
        chapter_idx = chapter.narrative_chapter
    elseif plugin.narrativeChapterForTocIndex and chapter.toc_index then
        local narrative = plugin:narrativeChapterForTocIndex(chapter.toc_index)
        if narrative ~= nil then chapter_idx = narrative end
    end
    local gate = {
        book_index = ctx.book_index,
        chapter_index = chapter_idx,
        page_hint = chapter.page,
        chapter_title = chapter.title,
    }

    local function stash_rich(character, src)
        character.pending_rich = character.pending_rich or {}
        local copy = {}
        for k, v in pairs(src) do copy[k] = v end
        table.insert(character.pending_rich, {
            gate = {
                book_index = gate.book_index,
                chapter_index = gate.chapter_index,
                page_hint = gate.page_hint,
                chapter_title = gate.chapter_title,
                chapter_end_page = ctx.chapter_end_page,
            },
            src = copy,
            defer_death = true,
        })
    end

    local function apply_to_named(src)
        if type(src) ~= "table" or not present(src.name) then return end
        local existing = M.findCharacter(plugin.characters, src.name, src.aliases)
        if existing then
            if ctx.ahead then
                stash_rich(existing, src)
            else
                local death_date, death_place = src.death_date or (type(src.death) == "table" and src.death.date), src.death_place
                local hold_death = ctx.reader_page and ctx.chapter_end_page
                    and tonumber(ctx.reader_page) < tonumber(ctx.chapter_end_page)
                    and (death_date or death_place or src.death)
                if hold_death then
                    local safe = {}
                    for k, v in pairs(src) do safe[k] = v end
                    safe.death = nil
                    safe.death_date = nil
                    safe.death_place = nil
                    M.mergeCharacterRichFields(existing, safe, gate)
                    stash_rich(existing, {
                        name = src.name,
                        death = src.death,
                        death_date = src.death_date,
                        death_place = src.death_place,
                    })
                else
                    M.mergeCharacterRichFields(existing, src, gate)
                end
            end
        end
    end

    for _, c in ipairs(delta.new_characters or {}) do apply_to_named(c) end
    for _, c in ipairs(delta.character_state_updates or {}) do apply_to_named(c) end
    for _, c in ipairs(delta.character_profiles or {}) do apply_to_named(c) end

    local narrative_src = timeline_from_delta(delta) or {}
    if type(delta.chapter_narrative) == "table" then
        for k, v in pairs(delta.chapter_narrative) do
            if narrative_src[k] == nil then narrative_src[k] = v end
        end
    end
    local narrative = M.normalizeNarrative(narrative_src, chapter, chapter_idx, ctx.book_index)
    plugin.book_data = plugin.book_data or {}
    plugin.book_data.chapter_narratives = plugin.book_data.chapter_narratives or {}
    local key = M.chapterKey(chapter, chapter_idx)
    narrative = M.mergeNarrative(plugin.book_data.chapter_narratives[key], narrative)
    plugin.book_data.chapter_narratives[key] = narrative
    plugin.timeline = plugin.timeline or {}
    M.applyNarrativeToTimeline(plugin.timeline, narrative)
    plugin.book_data.enrichment_version = M.ENRICHMENT_VERSION
end

function M.chapterNeedsEnrichment(chapter, cache)
    if not chapter or type(cache) ~= "table" then return true end
    local key = M.chapterKey(chapter, chapter.toc_index or chapter.scan_index)
    local enriched = cache.chapters_enriched
    if type(enriched) == "table" then
        if enriched[key] then return false end
        local title = chapter.title or ""
        for stored, val in pairs(enriched) do
            if val and type(stored) == "string" then
                local stored_title = stored:match("^(.-)_%-?%d+$") or stored
                if norm(stored_title) == norm(title) then return false end
            end
        end
    end
    return true
end

function M.markChapterEnriched(cache, chapter, chapter_idx)
    if type(cache) ~= "table" then return end
    cache.chapters_enriched = cache.chapters_enriched or {}
    cache.chapters_enriched[M.chapterKey(chapter, chapter_idx)] = true
    cache.enrichment_version = M.ENRICHMENT_VERSION
end

local function loc_t(loc, key, fallback)
    if loc and loc.t then
        local val = loc:t(key)
        if val and val ~= "" and val ~= key then return val end
    end
    return fallback
end

function M.formatCharacterSheet(character, loc)
    if type(character) ~= "table" then return "" end
    local lines = {}
    local function add(label_key, fallback, value)
        if present(value) then
            table.insert(lines, loc_t(loc, label_key, fallback) .. " : " .. trim(value))
        end
    end
    add("label_physical_traits", "Traits physiques", character.physical_traits)
    add("label_mental_traits", "Traits mentaux", character.mental_traits)
    add("label_opinions", "Opinions", M.opinionsOf(character))
    add("label_decisive_actions", "Actions décisives", character.decisive_actions)
    if present(character.birth_date) or present(character.birth_place) then
        table.insert(lines, loc_t(loc, "label_birth", "Naissance") .. " : "
            .. trim((character.birth_date or "") .. (present(character.birth_place) and (", " .. character.birth_place) or "")))
    end
    if present(character.death_date) or present(character.death_place) then
        table.insert(lines, loc_t(loc, "label_death", "Mort") .. " : "
            .. trim((character.death_date or "") .. (present(character.death_place) and (", " .. character.death_place) or "")))
    end
    if present(character.first_mention) then
        table.insert(lines, loc_t(loc, "label_first_mention", "Première mention") .. " : « " .. trim(character.first_mention) .. " »")
    end
    local quotes = character.quotes or {}
    if #quotes > 0 then
        table.insert(lines, loc_t(loc, "label_quotes", "Phrases") .. " :")
        local limit = math.min(#quotes, 4)
        for i = 1, limit do
            table.insert(lines, "« " .. trim(quotes[i]) .. " »")
        end
    end
    return table.concat(lines, "\n")
end

function M.formatTimelineSheet(ev, loc)
    if type(ev) ~= "table" then return "" end
    local lines = {}
    local when = ev.date_label or ev.date or ev.start
    if present(when) then
        table.insert(lines, loc_t(loc, "label_when", "Quand") .. " : " .. trim(when))
    end
    if present(ev.place or ev.location) then
        table.insert(lines, loc_t(loc, "label_place", "Lieu") .. " : " .. trim(ev.place or ev.location))
    end
    if present(ev.span_label) then
        table.insert(lines, trim(ev.span_label))
    end
    for i, moment in ipairs(ev.moments or {}) do
        if i > 6 then break end
        local label = trim(moment.label or "")
        local summary = trim(moment.summary or "")
        if label ~= "" or summary ~= "" then
            table.insert(lines, (label ~= "" and (label .. " — ") or "") .. summary)
        end
    end
    return table.concat(lines, "\n")
end

function M.copyPersonRichFields(dst, src)
    if type(dst) ~= "table" or type(src) ~= "table" then return dst end
    for _, field in ipairs(M.TEXT_FIELDS) do
        if present(src[field]) then dst[field] = src[field] end
    end
    local opinions = M.opinionsOf(src)
    if opinions then dst.opinions = opinions end
    if type(src.quotes) == "table" then dst.quotes = copy_list(src.quotes) end
    if type(src.events) == "table" then dst.events = src.events end
    if src.birth_estimated then dst.birth_estimated = true end
    if type(src.rich_from) == "table" then dst.rich_from = src.rich_from end
    return dst
end

local NOTE_LABELS = {
    { field = "physical_traits", patterns = { "^Traits physiques%s*:", "^Physical traits%s*:" } },
    { field = "mental_traits", patterns = { "^Traits mentaux%s*:", "^Mental traits%s*:" } },
    { field = "opinions", patterns = { "^Opinions politiques%s*:", "^Opinions%s*:", "^Political views%s*:", "^Political opinions%s*:" } },
    { field = "decisive_actions", patterns = { "^Actions décisives principales%s*:", "^Actions décisives%s*:", "^Main decisive actions%s*:" } },
}

function M.parseNoteFields(note)
    local out = {}
    if type(note) ~= "string" then return out end
    for line in (note .. "\n"):gmatch("(.-)\n") do
        local trimmed = trim(line)
        for _, spec in ipairs(NOTE_LABELS) do
            for _, pat in ipairs(spec.patterns) do
                local value = trimmed:match(pat .. "%s*(.*)$")
                if value and trim(value) ~= "" then
                    out[spec.field] = trim(value)
                end
            end
        end
        local role = trimmed:match("^[Rr]ôle%s*:%s*(.*)$") or trimmed:match("^[Rr]ole%s*:%s*(.*)$")
        if role and trim(role) ~= "" then out.role = trim(role) end
    end
    return out
end

-- The lines gedcomNoteLines adds under the description. Each has its own field: left in the
-- description, they would be written once more at every export.
local ADDED_LINES = {
    "^Traits physiques : ", "^Traits mentaux : ", "^Rôle : ", "^Opinions : ",
    "^Actions décisives principales : ", "^Âge : ", "^Status: ",
}

-- The description alone, without those lines
function M.descriptionOfNote(text)
    if type(text) ~= "string" then return text end
    local kept, removed = {}, false
    for line in (text .. "\n"):gmatch("(.-)\r?\n") do
        local added = false
        for _, pattern in ipairs(ADDED_LINES) do
            if line:find(pattern) then added = true; break end
        end
        if added then removed = true else table.insert(kept, line) end
    end
    if not removed then return text end
    return trim(table.concat(kept, "\n"))
end

function M.gedcomNoteLines(person)
    local lines = {}
    if present(person.description) then
        table.insert(lines, trim(person.description))
    end
    local function cont(label, value)
        if present(value) then
            table.insert(lines, label .. " : " .. trim(value))
        end
    end
    cont("Traits physiques", person.physical_traits)
    cont("Traits mentaux", person.mental_traits)
    if present(person.role) then cont("Rôle", person.role) end
    cont("Opinions", M.opinionsOf(person))
    cont("Actions décisives principales", person.decisive_actions)
    cont("Âge", person.age)
    if present(person.status) and person.status ~= "alive" then
        table.insert(lines, "Status: " .. trim(person.status))
    end
    return lines
end

local function json_escape(s)
    s = tostring(s or "")
    s = s:gsub("\\", "\\\\"):gsub('"', '\\"'):gsub("\n", "\\n"):gsub("\r", "\\r"):gsub("\t", "\\t")
    return s
end

function M.encodeJson(obj)
    local kind = type(obj)
    if obj == nil then return "null" end
    if kind == "boolean" then return obj and "true" or "false" end
    if kind == "number" then return tostring(obj) end
    if kind == "string" then return '"' .. json_escape(obj) .. '"' end
    if kind ~= "table" then return "null" end
    local is_array = true
    local n = 0
    for k, _ in pairs(obj) do
        n = n + 1
        if type(k) ~= "number" then is_array = false; break end
    end
    if is_array then
        for i = 1, n do
            if obj[i] == nil then is_array = false; break end
        end
    end
    local parts = {}
    if is_array then
        for i = 1, #obj do table.insert(parts, M.encodeJson(obj[i])) end
        return "[" .. table.concat(parts, ",") .. "]"
    end
    local keys = {}
    for k, _ in pairs(obj) do table.insert(keys, k) end
    table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
    for _, k in ipairs(keys) do
        table.insert(parts, '"' .. json_escape(tostring(k)) .. '":' .. M.encodeJson(obj[k]))
    end
    return "{" .. table.concat(parts, ",") .. "}"
end

-- name or alias -> id. A name goes before an alias.
local function people_by_name(people)
    local index, by_alias = {}, {}
    for id, person in utils.sortedPairs(people or {}) do
        local key = norm(person.name)
        index[key] = index[key] or id
        for _, alias in ipairs(person.aliases or {}) do
            key = norm(alias)
            by_alias[key] = by_alias[key] or id
        end
    end
    for key, id in pairs(by_alias) do index[key] = index[key] or id end
    return index
end

-- `index`: see people_by_name, made here when it is not given
function M.mapMomentCharacters(moments, people, index)
    index = index or people_by_name(people)
    local mapped = {}
    for _, moment in ipairs(moments or {}) do
        local ids = {}
        for _, name in ipairs(moment.characters or {}) do
            local found = index[norm(name)]
            table.insert(ids, found and ("@" .. tostring(found):gsub("@", "") .. "@") or name)
        end
        table.insert(mapped, {
            at = moment.at,
            label = moment.label,
            summary = moment.summary,
            place = moment.place or moment.location,
            characters = ids,
        })
    end
    return mapped
end

function M.buildSidecar(graph, ctx)
    graph = graph or {}
    ctx = ctx or {}
    local books = {}
    local narratives = graph.chapter_narratives or {}
    local by_name = people_by_name(graph.people)
    local by_book = {}
    for _, narrative in pairs(narratives) do
        if type(narrative) == "table" then
            local b = tonumber(narrative.book_index) or 0
            by_book[b] = by_book[b] or {}
            table.insert(by_book[b], narrative)
        end
    end
    local book_ids = {}
    for b, _ in pairs(by_book) do table.insert(book_ids, b) end
    table.sort(book_ids)
    for _, b in ipairs(book_ids) do
        table.sort(by_book[b], function(a, c)
            return (tonumber(a.chapter_index) or 0) < (tonumber(c.chapter_index) or 0)
        end)
        local chapters = {}
        for _, narrative in ipairs(by_book[b]) do
            table.insert(chapters, {
                chapter_index = narrative.chapter_index,
                title = narrative.chapter_title,
                narrative = {
                    start = narrative.start ~= "" and narrative.start or narrative.date,
                    ["end"] = narrative["end"] ~= "" and narrative["end"] or narrative.date,
                    spanLabel = narrative.span_label,
                    location = narrative.location or narrative.place,
                    note = narrative.note,
                    sourceQuote = narrative.source_quote,
                    moments = M.mapMomentCharacters(narrative.moments, graph.people, by_name),
                    travels = narrative.travels or {},
                    reached_only = narrative.reached_only,
                },
            })
        end
        table.insert(books, { index = b, chapters = chapters })
    end

    local current_book = tonumber(ctx.book_index)
    local current_chapter = tonumber(ctx.chapter_index)
    if current_book and current_book > 0 then
        local book_entry
        for _, book in ipairs(books) do
            if tonumber(book.index) == current_book then
                book_entry = book
                break
            end
        end
        if not book_entry then
            book_entry = { index = current_book, chapters = {} }
            table.insert(books, book_entry)
            table.sort(books, function(a, c)
                return (tonumber(a.index) or 0) < (tonumber(c.index) or 0)
            end)
        end
        if current_chapter and current_chapter > 0 then
            local has_chapter = false
            for _, chapter in ipairs(book_entry.chapters) do
                if tonumber(chapter.chapter_index) == current_chapter then
                    has_chapter = true
                    break
                end
            end
            if not has_chapter then
                table.insert(book_entry.chapters, {
                    chapter_index = current_chapter,
                    title = ctx.chapter_title or ctx.chapter,
                    narrative = {
                        start = "",
                        ["end"] = "",
                        spanLabel = "",
                        location = "",
                        note = "",
                        sourceQuote = "",
                        moments = {},
                    },
                })
                table.sort(book_entry.chapters, function(a, c)
                    return (tonumber(a.chapter_index) or 0) < (tonumber(c.chapter_index) or 0)
                end)
            end
        end
    end

    local people = {}
    for id, person in pairs(graph.people or {}) do
        people[id] = {
            name = person.name,
            aliases = person.aliases,
            occupation = person.occupation,
            role = person.role,
            description = person.description,
            gender = person.gender,
            physical_traits = person.physical_traits,
            mental_traits = person.mental_traits,
            opinions = M.opinionsOf(person),
            political_opinions = M.opinionsOf(person),
            decisive_actions = person.decisive_actions,
            first_mention = person.first_mention,
            quotes = person.quotes,
            events = person.events,
            birth_date = person.birth_date,
            birth_place = person.birth_place,
            birth_estimated = person.birth_estimated and true or nil,
            death_date = person.death_date,
            death_place = person.death_place,
            age = person.age,
            visible_from = person.visible_from,
        }
    end

    -- Links the reader removed. The family records can still imply some of them: two
    -- children of one father stay brothers there, whatever the reader said.
    local removed_links = {}
    for key, removed in pairs(graph.deleted_relationships or {}) do
        if removed == true then table.insert(removed_links, tostring(key)) end
    end
    table.sort(removed_links)

    return {
        removed_links = removed_links,
        format = "xray-character-map-sidecar",
        version = 1,
        series_slug = graph.series_slug,
        series_name = graph.series_name,
        book_index = ctx.book_index,
        chapter_index = ctx.chapter_index,
        exported_at = os.time(),
        website_note = "The GEDCOM file carries people, notes, quotes, events and relations. Chapter frises live in this sidecar until the website catalog reads them.",
        books = books,
        people = people,
        places = ctx.places or graph.places or {},
        pair_labels = graph.pair_labels or {},
    }
end

function M.writeSidecar(path, sidecar)
    if not path or type(sidecar) ~= "table" then return false, "missing sidecar" end
    local payload = M.encodeJson(sidecar)
    local tmp = path .. ".tmp"
    local f, err = io.open(tmp, "w")
    if not f then return false, err end
    f:write(payload)
    f:write("\n")
    f:close()
    os.remove(path)
    local ok = os.rename(tmp, path)
    return ok and true or false
end

function M.sidecarPathForGedcom(ged_path)
    if type(ged_path) ~= "string" then return nil end
    return (ged_path:gsub("%.ged$", "") .. ".xray.json")
end

local function narrative_year(plugin)
    local narratives = plugin and plugin.book_data and plugin.book_data.chapter_narratives
    local best
    for _, narrative in pairs(narratives or {}) do
        local stamp = trim(narrative.start or narrative.date or narrative.date_label or "")
        local year = tonumber(stamp:match("(%d%d%d%d)"))
        if year and (not best or year > best) then best = year end
    end
    return best
end

function M.estimateBirthFromAge(character, year)
    if type(character) ~= "table" or present(character.birth_date) then return false end
    local age = tonumber(tostring(character.age or ""):match("(%d+)"))
    year = tonumber(year)
    if not age or age <= 0 or not year then return false end
    character.birth_date = "ABT " .. tostring(year - age)
    character.birth_estimated = true
    return true
end

function M.buildBirthEstimatePrompt(people, context)
    context = context or {}
    local lines = {
        "Give a birth year for the people of this novel whose age can be worked out.",
        "Series: " .. tostring(context.series_name or ""),
        "Book: " .. tostring(context.book_title or ""),
        "Current story year if known: " .. tostring(context.year or "unknown"),
        "Use only the facts given here. If an age is stated, subtract it from the story year.",
        "Leave out everyone else: never guess from a role, a title, or words such as 'son' and 'young'.",
        "Return only JSON: {\"people\":[{\"name\":\"...\",\"birth_date\":\"ABT 1280\",\"birth_estimated\":true,\"birth_place\":\"\"}]}",
        "People:",
    }
    for _, person in ipairs(people or {}) do
        lines[#lines + 1] = string.format(
            "- name: %s | role: %s | age: %s | occupation: %s | description: %s",
            tostring(person.name or ""),
            tostring(person.role or ""),
            tostring(person.age or ""),
            tostring(person.occupation or ""),
            tostring(person.description or ""):gsub("%s+", " "):sub(1, 180)
        )
    end
    return table.concat(lines, "\n")
end

function M.parseBirthEstimates(result)
    if type(result) == "string" then
        local ok, decoded = pcall(require("json").decode, result)
        result = ok and decoded or nil
    end
    if type(result) ~= "table" then return {} end
    local rows = result.people or result.characters or result
    local found = {}
    if type(rows) ~= "table" then return found end
    local list = rows
    if #rows == 0 then
        list = {}
        for _, item in pairs(rows) do
            if type(item) == "table" then list[#list + 1] = item end
        end
    end
    for _, row in ipairs(list) do
        local name = trim(row.name or "")
        local date = trim(row.birth_date or row.birth or "")
        if name ~= "" and date ~= "" then
            found[norm(name)] = {
                birth_date = mark_estimated_date(date, row.birth_estimated ~= false),
                birth_place = trim(row.birth_place or ""),
                birth_estimated = true,
            }
        end
    end
    return found
end

local function apply_birth_to_named(characters, name, hit)
    if type(characters) ~= "table" or not hit then return 0 end
    local want = norm(name)
    local changed = 0
    for _, character in ipairs(characters) do
        if type(character) == "table" and norm(character.name) == want then
            if M.mergeCharacterRichFields(character, hit) then changed = changed + 1 end
        end
    end
    return changed
end

function M:spreadBirthEstimates(filled_people)
    if type(filled_people) ~= "table" or #filled_people == 0 then return end
    local graph = self._series_graph
    if graph and type(graph.people) == "table" then
        for _, person in pairs(graph.people) do
            for _, src in ipairs(filled_people) do
                if type(person) == "table" and norm(person.name) == norm(src.name) then
                    M.mergeCharacterRichFields(person, src)
                end
            end
        end
    end
    local books = self.seriesBookCaches and self:seriesBookCaches() or {}
    if #books == 0 then return end
    local manager = self.cache_manager
    if not manager then
        local ok, CacheManager = pcall(require, plugin_path .. "xray_cachemanager")
        if ok and CacheManager then
            manager = CacheManager:new()
            self.cache_manager = manager
        end
    end
    if not manager then return end
    local current = self.ui and self.ui.document and self.ui.document.file
    for _, book in ipairs(books) do
        if book.path and book.path ~= current then
            local cache = manager:loadCache(book.path)
            local changed = false
            for _, src in ipairs(filled_people) do
                if apply_birth_to_named(cache and cache.characters, src.name, src) > 0 then
                    changed = true
                end
            end
            if changed then manager:saveCache(book.path, cache) end
        end
    end
end

function M:estimateMissingBirths(opts)
    opts = opts or {}
    local year = narrative_year(self)
    local pending = {}
    local filled_people = {}
    local filled = 0
    -- Saving puts verified facts back. Estimating what they call unknown would start again for
    -- ever, with the whole book written each time.
    local Facts = require(plugin_path .. "xray_reference_facts")
    local ok_facts, facts = pcall(function() return Facts.forSeries(self.book_data and self.book_data.series_slug) end)
    facts = ok_facts and facts or nil
    for _, character in ipairs(self.characters or {}) do
        if type(character) == "table" and present(character.name) and not present(character.birth_date)
            and not Facts.settlesBirth(facts, character) then
            if M.estimateBirthFromAge(character, year) then
                filled = filled + 1
                filled_people[#filled_people + 1] = character
            else
                pending[#pending + 1] = character
            end
        end
    end
    local can_ask_ai = self.ai_helper and self.ai_helper.executeUnifiedRequest
        and not (self.ai_helper.hasApiKey and not self.ai_helper:hasApiKey())
        and not opts.silent
    local limit = tonumber(opts.limit)
    local props = self.ui and self.ui.document and self.ui.document.getProps and self.ui.document:getProps() or {}
    if can_ask_ai and #pending > 0 then
        local batch_size = 20
        local processed = 0
        for start = 1, #pending, batch_size do
            if limit and processed >= limit then break end
            local batch = {}
            for i = start, math.min(start + batch_size - 1, #pending) do
                if limit and processed >= limit then break end
                batch[#batch + 1] = pending[i]
                processed = processed + 1
            end
            if #batch == 0 then break end
            local prompt = M.buildBirthEstimatePrompt(batch, {
                series_name = (self.book_data and self.book_data.series_name) or "",
                book_title = props.title or (self.book_data and self.book_data.title) or "",
                year = year,
            })
            local result = self.ai_helper:executeUnifiedRequest(prompt)
            local parsed = M.parseBirthEstimates(result)
            for _, character in ipairs(batch) do
                local hit = parsed[norm(character.name)]
                if hit then
                    M.mergeCharacterRichFields(character, hit)
                    filled = filled + 1
                    filled_people[#filled_people + 1] = character
                end
            end
        end
    end
    if self.book_data then self.book_data.characters = self.characters end
    if filled > 0 then
        if self.saveCurrentBookCache and self.book_data then self:saveCurrentBookCache(self.book_data) end
        self:spreadBirthEstimates(filled_people)
    end
    local remaining = 0
    for _, character in ipairs(self.characters or {}) do
        if type(character) == "table" and present(character.name) and not present(character.birth_date) then
            remaining = remaining + 1
        end
    end
    return filled, remaining
end

function M:scheduleReadingEnrichment()
    if self.destroyed or self._reading_enrichment_running then return end
    self._reading_enrichment_running = true
    local UIManager = require("ui/uimanager")
    UIManager:scheduleIn(4, function()
        if self.destroyed then
            self._reading_enrichment_running = false
            return
        end
        if self.locateRealPlaces then
            pcall(function() self:locateRealPlaces({ silent = true }) end)
        end
        local remaining = 0
        local filled = 0
        if self.estimateMissingBirths then
            local ok, count, left = pcall(function()
                return self:estimateMissingBirths({ silent = true, limit = 20 })
            end)
            if ok then
                filled = tonumber(count) or 0
                remaining = tonumber(left) or 0
            end
        end
        if filled > 0 and self.scheduleCompanionSync then
            pcall(function() self:scheduleCompanionSync() end)
        end
        self._reading_enrichment_running = false
        -- Another round only while it gets somewhere, whatever undoes its work
        local before = self._births_remaining
        self._births_remaining = remaining
        if filled > 0 and remaining > 0 and (not before or remaining < before) and not self.destroyed then
            UIManager:scheduleIn(8, function()
                if not self.destroyed and self.scheduleReadingEnrichment then
                    self:scheduleReadingEnrichment()
                end
            end)
        end
    end)
end

local function fold_text(value)
    return norm(value)
end

-- Says which of `entities` a text names. The text and the full names it holds are prepared once:
-- they were converted again for each of a thousand entries, and that froze the screen before a scan.
local function mention_finder(text, entities)
    local haystack = fold_text(text)
    local full_names = {}
    for _, other in ipairs(entities or {}) do
        local full = fold_text(other.name)
        if full ~= "" and haystack:find(full, 1, true) then full_names[#full_names + 1] = full end
    end
    -- "Anna" in "Anna Reed" is not another Anna
    local function hidden_by_longer_name(alias)
        for _, full in ipairs(full_names) do
            if full ~= alias and full:find(alias, 1, true) then return true end
        end
        return false
    end
    return function(entity)
        if type(entity) ~= "table" then return false end
        local name = fold_text(entity.name)
        if #name >= 3 and haystack:find(name, 1, true) then return true end
        for _, alias in ipairs(entity.aliases or {}) do
            alias = fold_text(alias)
            if #alias >= 3 and haystack:find(alias, 1, true) and not hidden_by_longer_name(alias) then return true end
        end
        return false
    end
end
M.mentionFinder = mention_finder

local function missing_fields(character)
    local fields = {}
    if not present(character.gender) then table.insert(fields, "gender") end
    if not present(character.occupation) then table.insert(fields, "occupation") end
    if not present(character.physical_traits) then table.insert(fields, "physical_traits") end
    if not present(character.mental_traits) then table.insert(fields, "mental_traits") end
    if not present(character.opinions) then table.insert(fields, "opinions") end
    if not present(character.birth_date) then table.insert(fields, "birth") end
    if type(character.quotes) ~= "table" or #character.quotes == 0 then table.insert(fields, "quotes") end
    return fields
end

-- Ask only for sheet fields that are still empty, and only for people named here.
function M.missingSheetFieldsNote(plugin, chapter_text)
    local mentioned = mention_finder(chapter_text, plugin and plugin.characters)
    local lines = {
        "MISSING SHEET FIELDS:",
        "- Return a character_profiles entry only for a person listed below, and only for the listed fields that THIS chapter supports.",
        "- Do not repeat a field that is already stored.",
        "- If a listed person still has no birth date, give a year only when this chapter states an age or a date. Mark it ABT YYYY.",
    }
    local listed = 0
    for _, character in ipairs((plugin and plugin.characters) or {}) do
        if mentioned(character) then
            local fields = missing_fields(character)
            if #fields > 0 then
                listed = listed + 1
                table.insert(lines, "- " .. tostring(character.name) .. ": " .. table.concat(fields, ", "))
            end
        end
    end
    if listed == 0 then
        table.insert(lines, "- None. Do not add character_profiles for people whose sheets are already filled.")
    end
    return table.concat(lines, "\n")
end

function M.entityMentionedInText(entity, chapter_text, entities)
    return mention_finder(chapter_text, entities)(entity)
end

-- Mixin wrappers used by fetch / scan / UI.
function M:mergeChapterRichFieldsFromDelta(delta, chapter, chapter_idx, ctx)
    M.mergeChapterRichFields(self, delta, chapter, chapter_idx, ctx)
end

-- Apply rich fields that were held back while the reader had not reached them.
function M:applyPendingChapterRichFields()
    local page = self.getReadingProgressPage and self:getReadingProgressPage()
        or (self.getCurrentDocPage and self:getCurrentDocPage())
        or (self.ui and self.ui.getCurrentPage and self.ui:getCurrentPage())
    local chapter = self.getCurrentChapterIndex and page and self:getCurrentChapterIndex(page)
    local changed = false
    for _, character in ipairs(self.characters or {}) do
        local pending = character.pending_rich
        if type(pending) == "table" and #pending > 0 then
            local kept = {}
            for _, item in ipairs(pending) do
                local gate = item.gate or {}
                local gate_chap = tonumber(gate.chapter_index)
                local reached_chapter = not gate_chap or not chapter or tonumber(chapter) >= gate_chap
                if reached_chapter and item.defer_death then
                    local end_page = tonumber(gate.chapter_end_page or gate.page_hint)
                    if gate_chap and chapter and self.getChapterPageBounds then
                        local _, live_end = self:getChapterPageBounds(gate_chap)
                        end_page = live_end or end_page
                    end
                    local passed = gate_chap and chapter and tonumber(chapter) > gate_chap
                    local reached_end = passed or not end_page or not page or tonumber(page) >= end_page
                    -- A death the text has not told waits until the story reaches that year
                    if item.death_year then
                        local year = narrative_year(self)
                        reached_end = year ~= nil and year >= item.death_year
                    end
                    if reached_end then
                        M.mergeCharacterRichFields(character, item.src, gate)
                        changed = true
                    else
                        local safe = {}
                        for k, v in pairs(item.src or {}) do safe[k] = v end
                        safe.death = nil
                        safe.death_date = nil
                        safe.death_place = nil
                        M.mergeCharacterRichFields(character, safe, gate)
                        item.src.death = item.src.death
                        table.insert(kept, {
                            gate = gate,
                            defer_death = true,
                            death_year = item.death_year,
                            src = {
                                name = item.src and item.src.name,
                                death = item.src and item.src.death,
                                death_date = item.src and item.src.death_date,
                                death_place = item.src and item.src.death_place,
                            },
                        })
                        changed = true
                    end
                else
                    table.insert(kept, item)
                end
            end
            character.pending_rich = #kept > 0 and kept or nil
        end
    end
    if changed and self.book_data then
        self.book_data.characters = self.characters
    end
    return changed
end

function M:formatRichCharacterSheet(character)
    return M.formatCharacterSheet(character, self.loc)
end

function M:formatRichTimelineSheet(ev)
    return M.formatTimelineSheet(ev, self.loc)
end

function M.parseYearFromDate(value)
    if not present(value) then return nil end
    return tonumber(tostring(value):match("(%d%d%d%d)"))
end

function M.formatBirthDateForDisplay(value, estimated, loc)
    value = trim(value or "")
    if value == "" then return nil end
    local abt = value:match("^[Aa][Bb][Tt]%s+(%d+)$")
    if abt then
        local about = (loc and loc.t and loc:t("birth_about")) or "c. "
        return about .. abt
    end
    if estimated then
        local about = (loc and loc.t and loc:t("birth_about")) or "c. "
        local year = value:match("(%d%d%d%d)")
        if year then return about .. year end
    end
    return value
end

function M.narrativeContextForPlugin(plugin)
    if not plugin then return nil end
    local page = plugin.getReadingProgressPage and plugin:getReadingProgressPage()
        or (plugin.getCurrentDocPage and plugin:getCurrentDocPage())
        or (plugin.ui and plugin.ui.getCurrentPage and plugin.ui:getCurrentPage())
    local chapter_idx = plugin.getCurrentChapterIndex and page and plugin:getCurrentChapterIndex(page)
    local narratives = plugin.book_data and plugin.book_data.chapter_narratives
    if not narratives or not chapter_idx then return nil end
    local book_idx = tonumber(plugin.book_data.series_index) or tonumber(plugin.book_data.book_index) or 0
    local narrative = narratives[tostring(book_idx) .. ":" .. tostring(chapter_idx)]
    if not narrative then
        for key, candidate in pairs(narratives) do
            if tonumber(candidate.chapter_index) == tonumber(chapter_idx)
                or tostring(key):match(":" .. tostring(chapter_idx) .. "$") then
                narrative = candidate
                break
            end
        end
    end
    local stamp = trim((narrative and (narrative.start or narrative.date or narrative.date_label)) or "")
    local year = M.parseYearFromDate(stamp) or M.parseYearFromDate(narrative and narrative.date_label)
    if not year then return nil end
    return { year = year, label = stamp, narrative = narrative }
end

local MONTHS = {
    en = { "January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December" },
    fr = { "janvier", "février", "mars", "avril", "mai", "juin", "juillet", "août", "septembre", "octobre", "novembre", "décembre" },
    es = { "enero", "febrero", "marzo", "abril", "mayo", "junio", "julio", "agosto", "septiembre", "octubre", "noviembre", "diciembre" },
    de = { "Januar", "Februar", "März", "April", "Mai", "Juni", "Juli", "August", "September", "Oktober", "November", "Dezember" },
    it = { "gennaio", "febbraio", "marzo", "aprile", "maggio", "giugno", "luglio", "agosto", "settembre", "ottobre", "novembre", "dicembre" },
}

local function language_of(loc)
    if loc and loc.getLanguage then
        local ok, lang = pcall(function() return loc:getLanguage() end)
        if ok and type(lang) == "string" and lang ~= "" then return lang end
    end
    return "en"
end

local function looks_like_iso(value)
    return tostring(value or ""):match("^%d%d%d%d%-%d%d") ~= nil
end

local function looks_approximate(value)
    local text = tostring(value or ""):lower()
    return text:find("abt", 1, true) or text:find("circa", 1, true)
        or text:find("vers ", 1, true) or text:find("~", 1, true)
        or text:find("environ", 1, true) or text:sub(1, 2) == "c."
end

function M.formatNarrativeDate(narrative, loc)
    narrative = narrative or {}
    local label = trim(narrative.date_label or "")
    if label ~= "" and not looks_like_iso(label) then
        if looks_approximate(label) and label:sub(1, 1) ~= "~" then
            return "~" .. label
        end
        return label
    end
    local stamp = label ~= "" and label or trim(narrative.start or narrative.date or "")
    local year, month = stamp:match("^(%d%d%d%d)%-(%d%d)")
    if not year then
        year = stamp:match("(%d%d%d%d)")
        if not year then return label ~= "" and label or nil end
        local shown = year
        if looks_approximate(stamp) or looks_approximate(label) then shown = "~" .. shown end
        return shown
    end
    local lang = language_of(loc)
    local months = MONTHS[lang] or MONTHS[lang:sub(1, 2)] or MONTHS.en
    local month_name = months[tonumber(month)] or month
    if lang == "fr" and month_name ~= "" then
        month_name = month_name:sub(1, 1):upper() .. month_name:sub(2)
    end
    local shown = month_name .. " " .. year
    if looks_approximate(stamp) or looks_approximate(narrative.date_label) then
        shown = "~" .. shown
    end
    return shown
end

function M.ageDisplayForCharacter(plugin, character)
    if type(character) ~= "table" then return nil end
    local ctx = M.narrativeContextForPlugin(plugin)
    local stated = tonumber(tostring(character.age or ""):match("(%d+)"))
    local under = tostring(character.age or ""):lower():find("moins", 1, true)
    local birth_year = M.parseYearFromDate(character.birth_date)
    local loc = plugin and plugin.loc
    local years_word = (loc and loc.t and loc:t("years_old")) or "years"
    local in_chapter = (loc and loc.t and loc:t("age_in_this_chapter")) or "in this chapter"
    if in_chapter == "age_in_this_chapter" then in_chapter = "in this chapter" end
    if ctx and ctx.year and birth_year then
        local computed = ctx.year - birth_year
        if computed < 0 or computed > 100 then return nil end
        -- An age read in an earlier volume is out of date once the story has moved on.
        if character.birth_verified and stated and math.abs(stated - computed) > 1 then
            stated, under = nil, nil
        end
        local when = M.formatNarrativeDate(ctx.narrative, loc) or tostring(ctx.year)
        local age
        if under and stated then
            age = string.format("< %d %s", stated, years_word)
        elseif stated and stated > 0 then
            age = string.format("%d %s", stated, years_word)
        else
            age = string.format("~%d %s", computed, years_word)
        end
        return string.format("%s %s (%s)", age, in_chapter, when)
    end
    if stated and stated > 0 then
        if under then return "< " .. stated .. " " .. years_word end
        return stated .. " " .. years_word
    end
    return nil
end

function M.reconcileBirthAtStoryTime(character, plugin, hint_text)
    if type(character) ~= "table" then return end
    local ctx = M.narrativeContextForPlugin(plugin)
    if not ctx or not ctx.year then return end
    local blob = norm((hint_text or "") .. " " .. tostring(character.age or ""))
    local under = blob:match("moins de (%d+)")
    if under then
        local n = tonumber(under)
        if n and n > 0 then
            local birth_year = ctx.year - math.max(1, n - 1)
            character.birth_date = "ABT " .. tostring(birth_year)
            character.birth_estimated = true
            character.age = "moins de " .. under
        end
        return
    end
    local stated = tonumber(tostring(character.age or ""):match("(%d+)"))
    local current = M.parseYearFromDate(character.birth_date)
    if current and stated and stated > 0 then
        local implied = ctx.year - current
        if implied >= stated + 2 then
            character.birth_date = "ABT " .. tostring(ctx.year - stated)
            character.birth_estimated = true
        end
    end
    local age = tonumber(blob:match("(%d+)%s*ans")) or stated
    if age and age > 0 then
        local birth_year = ctx.year - age
        local current = M.parseYearFromDate(character.birth_date)
        if not current or math.abs(current - birth_year) > 2 then
            character.birth_date = "ABT " .. tostring(birth_year)
            character.birth_estimated = true
        end
    end
end

return M
