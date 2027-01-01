-- xray_entityscanner.lua - Native Entity Footnotes with Asynchronous Background Scanning
-- Underlines AI-identified entities (characters, historical figures, locations, terms)
-- directly in the reading text and shows footnote-style popup or compact tooltip on tap.
-- Matches against entities already extracted into self.characters / self.historical_figures /
-- self.locations / self.terms without freezing reading or page turns.

local UIManager = require("ui/uimanager")
local Screen = require("device").screen
local Blitbuffer = require("ffi/blitbuffer")
local GestureRange = require("ui/gesturerange")
local InputContainer = require("ui/widget/container/inputcontainer")
local FrameContainer = require("ui/widget/container/framecontainer")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local TextBoxWidget = require("ui/widget/textboxwidget")
local ProgressBarDialog = require("ui/widget/progressbardialog")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local DocSettings = require("docsettings")
local OverlapGroup = require("ui/widget/overlapgroup")
local Widget = require("ui/widget/widget")

local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
local XRayLogger = require(plugin_path .. "xray_logger")
local xray_utils = require(plugin_path .. "xray_utils")
local ReaderWords = require(plugin_path .. "xray_reader_words")
local xray_theme = require(plugin_path .. "xray_theme")
local conductor = require(plugin_path .. "xray_conductor")

local function log(msg)
    XRayLogger:log("EntityScanner: " .. tostring(msg))
end

local M = {}

-- Idempotency flag for Dukko's user patch: if 2-xray-entity-footnotes.lua is installed,
-- its userpatch hook checks this flag and exits immediately, preventing conflicts.
M.__entity_footnotes_patched = true

local ENTITY_SCAN_POLL_INTERVAL = 0.1   -- 100ms poll for child process
local ENTITY_SCAN_TIMEOUT = 300         -- 5 minutes watchdog
local ENTITY_SCAN_SLICE = 0.03          -- 30ms coroutine slice for in-process fallback
local ENTITY_SCAN_STEP_DELAY = 0.05     -- 50ms event-loop breather between in-process slices
local ENTITY_LOW_MEM_MAX_RETRIES = 3    -- Max retries when deferred due to low memory
local ENTITY_LOW_MEM_RETRY_DELAY = 60   -- Seconds between low-memory retries
local ENTITY_AUTO_RETRY_DELAY = 30      -- Seconds before single auto-scan subprocess retry
local ENTITY_BUCKET_SLICE_SIZE = 100    -- Matches processed per slice during async bucket rebuild
local ENTITY_CACHE_LOGIC_VERSION = "v15" -- v15: "madame Reed" is found as "Madame Reed"
local MIN_TERM_LEN = 3                  -- Minimum character length for entity terms
local MAX_REGEX_LEN = 3000              -- SRELL regex engine safe chunk size

local CATEGORY_LABELS = {
    character = "Character",
    historical_figure = "Historical Figure",
    location = "Location",
    term = "Term",
}

local function _getFFIUtil()
    if _G.XRAY_DISABLE_ENTITY_SUBPROCESS then return nil end
    local ok, ffiutil = pcall(require, "ffi/util")
    if not ok or type(ffiutil) ~= "table" then return nil end
    if type(ffiutil.runInSubProcess) ~= "function"
        or type(ffiutil.isSubProcessDone) ~= "function"
        or type(ffiutil.terminateSubProcess) ~= "function"
        or type(ffiutil.readAllFromFD) ~= "function"
        or type(ffiutil.writeToFD) ~= "function" then
        return nil
    end
    return ffiutil
end
M._getFFIUtil = _getFFIUtil

local function _getCurrentPage(plugin)
    local live = xray_utils:getCurrentPage(plugin)
    if live then
        if plugin then plugin.last_pageno = live end
        return live
    end
    if plugin and plugin.last_pageno then return plugin.last_pageno end
    return 1
end

-- SRELL ECMAScript regex escaping: escape only ^ $ . * + ? ( ) [ ] { } | \
-- Explicitly do NOT escape '-' or '%' because SRELL returns error_escape (102).
-- The small words inside a name: a book can print "de La Tour" where the sheet says "de la Tour".
local SMALL_WORDS = {}
for word in ("de du des la le les of the and van von der den di da del della y e et"):gmatch("%S+") do SMALL_WORDS[word] = true end

local function either_case(s)
    if s == s:upper() then return s end
    return (s:gsub("(%s)([%a]+)", function(space, word)
        local low = word:lower()
        if (word == "d" or word == "D" or word == "l" or word == "L") then return space .. "[" .. word:upper() .. word:lower() .. "]" end
        if not SMALL_WORDS[low] or word == word:upper() and #word > 1 then return space .. word end
        return space .. "[" .. low:sub(1, 1):upper() .. low:sub(1, 1) .. "]" .. low:sub(2)
    end))
end

-- After a first name alone: "<Name> de <Other>" must not lead to somebody else called <Name> when nobody
-- of that full name is known.
local OTHER_FAMILY_NAME = "(?!\\s+(?:(?:[Dd]e|[Dd]u|[Dd]es|[Ll]e|[Oo]f|[Vv]an|[Vv]on)(?:\\s+(?:[Ll]a|[Ll]es?|[Tt]he|[Dd]er|[Dd]en))?\\s+|[Dd]e\\s+[Ll](?:'|\226\128\153)|[Dd](?:'|\226\128\153))"
    .. "(?:[A-Z]|\195\137|\195\128|\195\136|\195\138|\195\142|\195\148|\195\130|\195\135|\197\146))"

local function escape_pattern(s)
    local esc = s:gsub("([%^%$%.%*%+%?%(%)%[%]%{%}|\\])", "\\%1")
    esc = either_case(esc):gsub("%s+", "\\s+")
    -- Names are listed with a straight apostrophe; the book may print either.
    return (esc:gsub("'", "(?:'|\226\128\153)"))
end

local function _normalize(s)
    return (s or ""):gsub("\194\160", " "):gsub("\194\183", " "):gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")
end

local function _parseXPointerOffset(xp)
    if not xp then return nil, nil end
    local node_path, off_str = xp:match("^(.*)%.([0-9]+)$")
    if node_path and off_str then
        return node_path, tonumber(off_str)
    end
    return xp, 0
end

local function _deduplicateEntityHits(hits)
    if not hits or #hits == 0 then return {} end

    -- 1. Deduplicate by exact end_xp and start_xp, keeping the longest match
    local by_end = {}
    for _, hit in ipairs(hits) do
        local key = hit.end_xp or ""
        if not by_end[key] or #hit.matched_text > #by_end[key].matched_text then
            by_end[key] = hit
        end
    end

    local by_start = {}
    for _, hit in pairs(by_end) do
        local key = hit.start_xp or ""
        if not by_start[key] or #hit.matched_text > #by_start[key].matched_text then
            by_start[key] = hit
        end
    end

    -- 2. Group by text node and deduplicate overlapping character intervals [start_offset, end_offset)
    local by_node = {}
    local non_node_hits = {}
    for _, hit in pairs(by_start) do
        local start_node, start_off = _parseXPointerOffset(hit.start_xp)
        local end_node, end_off = _parseXPointerOffset(hit.end_xp)
        if start_node and end_node and start_node == end_node and start_off and end_off then
            hit._start_off = math.min(start_off, end_off)
            hit._end_off = math.max(start_off, end_off)
            by_node[start_node] = by_node[start_node] or {}
            table.insert(by_node[start_node], hit)
        else
            table.insert(non_node_hits, hit)
        end
    end

    local final_hits = {}
    for _, node_hits in pairs(by_node) do
        -- Sort primarily by length descending so longer phrases win over sub-tokens
        table.sort(node_hits, function(a, b)
            local len_a = #a.matched_text
            local len_b = #b.matched_text
            if len_a ~= len_b then return len_a > len_b end
            return (a._start_off or 0) < (b._start_off or 0)
        end)

        local accepted_intervals = {}
        for _, hit in ipairs(node_hits) do
            local s0, s1 = hit._start_off, hit._end_off
            local overlaps = false
            for _, intv in ipairs(accepted_intervals) do
                -- Overlap condition for half-open intervals [s0, s1) and [intv[1], intv[2])
                if not (s1 <= intv[1] or s0 >= intv[2]) then
                    overlaps = true
                    break
                end
            end
            if not overlaps then
                table.insert(accepted_intervals, { s0, s1 })
                hit._start_off = nil
                hit._end_off = nil
                table.insert(final_hits, hit)
            end
        end
    end

    for _, hit in ipairs(non_node_hits) do
        hit._start_off = nil
        hit._end_off = nil
        table.insert(final_hits, hit)
    end

    table.sort(final_hits, function(a, b)
        if a.page and b.page and a.page ~= b.page then
            return a.page < b.page
        end
        return (a.start_xp or "") < (b.start_xp or "")
    end)

    return final_hits
end

-- False for a hit inside a longer word ("one" in "anyone", also when a soft hyphen
-- splits it): the engine reports the rest of the word it cut into. Context text is
-- no use here, as it runs together across paragraphs and headings.
local function _isWholeWordHit(hit)
    for _, key in ipairs({ "matched_word_prefix", "matched_word_suffix" }) do
        if type(hit[key]) == "string" and hit[key] ~= "" then return false end
    end
    return true
end

local function isTitle(low) return xray_utils.PERSON_HONORIFICS[low] == true or xray_utils.PERSON_TITLES[low] == true end
local PERSON_STOP_WORDS = xray_utils.PERSON_STOP_WORDS

local function _stripPossessive(token)
    if not token then return "" end
    return token:gsub("['’][sS]$", ""):gsub("^%p+", ""):gsub("%p+$", "")
end

local NAME_PARTICLES = {
    de = true, da = true, of = true, van = true, von = true, du = true, des = true,
    ["the"] = true, ["and"] = true,
}

local function _derivePersonSubNames(phrase)
    if type(phrase) ~= "string" or phrase == "" then return {} end
    local clean = _normalize(phrase)
    local raw_tokens = {}
    for word in clean:gmatch("%S+") do
        local stripped = _stripPossessive(word)
        if stripped ~= "" then
            table.insert(raw_tokens, stripped)
        end
    end

    local n = #raw_tokens
    if n < 2 then return {} end

    local derived = {}
    local seen = {}
    local function addCandidate(candidate)
        if not candidate or #candidate < MIN_TERM_LEN then return end
        local low = xray_utils:utf8Lower(candidate)
        if isTitle(low) or PERSON_STOP_WORDS[low] or NAME_PARTICLES[low] then return end
        -- "one" in "Little one" is a common word, not a name
        if xray_utils:isLowerCaseWord(candidate) then return end
        if not seen[low] then
            seen[low] = true
            table.insert(derived, candidate)
        end
    end

    local has_particle = false
    for _, tok in ipairs(raw_tokens) do
        if NAME_PARTICLES[tok:lower()] then
            has_particle = true
            break
        end
    end
    -- "Anna de Clairval" still yields the given name. The family name is often a place.
    if has_particle then
        local after_title = false
        for _, tok in ipairs(raw_tokens) do
            local low = xray_utils:utf8Lower(tok)
            -- "Comte de Clairval": what follows is a place, not a given name
            if after_title and NAME_PARTICLES[low] then break end
            after_title = after_title or isTitle(low)
            if not isTitle(low) and not NAME_PARTICLES[low] and not PERSON_STOP_WORDS[low] then
                addCandidate(tok)
                break
            end
        end
        return derived
    end

    local first_low = xray_utils:utf8Lower(raw_tokens[1])
    local has_honorific = isTitle(first_low)

    if has_honorific and n >= 3 then
        -- e.g. "Master Peter Cratchit" -> "<Title> <FirstName>" ("Master Peter")
        addCandidate(raw_tokens[1] .. " " .. raw_tokens[2])
        -- Core name stripped of honorific: e.g. "Peter", "Cratchit"
        addCandidate(raw_tokens[2])
        addCandidate(raw_tokens[n])
    elseif has_honorific and n == 2 then
        -- "Dame Eliabel" -> "Eliabel"
        addCandidate(raw_tokens[2])
    elseif not has_honorific then
        -- Given name and surname (e.g. "Martha Cratchit" -> "Martha", "Cratchit")
        addCandidate(raw_tokens[1])
        addCandidate(raw_tokens[n])
    end

    return derived
end

-- Glossary terms are stored capitalized ("Conclave") but prose writes most of them in
-- lower case ("le conclave"), sometimes around a proper noun ("pairs de France").
-- The search is case-sensitive, so those spellings must be listed too.
local function _lowerCaseTermVariants(clean)
    if not clean:find("%l") then return {} end -- an acronym is never written in lower case
    local first = clean:match("^[%z\1-\127\194-\244][\128-\191]*") or ""
    local variants = {}
    for _, variant in ipairs({
        xray_utils:utf8Lower(first) .. clean:sub(#first + 1),
        xray_utils:utf8Lower(clean),
    }) do
        if variant ~= clean and variant ~= variants[1] then table.insert(variants, variant) end
    end
    return variants
end

-- "Madame Reed", "Count of Arl": inside a sentence the title is written in lower case. The rest keeps a
-- capital, or "The regent" would underline every regent. A title we do not know is found once the reader selects it.
local function _lowerCaseTitleVariant(clean)
    local first, rest = clean:match("^([%z\1-\127\194-\244][\128-\191]*)(.*)$")
    if not rest or not xray_utils:isGenericNameWord(clean:match("^%S+")) then return nil end
    local after = rest:match("%s(.+)$")
    if not after or xray_utils:utf8Lower(after) == after then return nil end
    local variant = xray_utils:utf8Lower(first) .. rest
    return variant ~= clean and variant or nil
end

local function _collectEntityTerms(self, settings)
    local groups = {
        { list = self.characters, category = "character", enabled = settings.entity_cat_characters ~= false, is_person = true },
        { list = self.historical_figures, category = "historical_figure", enabled = settings.entity_cat_historical_figures ~= false, is_person = true },
        { list = self.locations, category = "location", enabled = settings.entity_cat_locations ~= false, is_person = false },
        { list = self.terms, category = "term", enabled = settings.entity_cat_terms ~= false, is_person = false },
    }

    local lookup = {}
    local terms = {}
    local seen_terms = {}

    local function add_term(t)
        if t and #t >= MIN_TERM_LEN and not seen_terms[t] then
            seen_terms[t] = true
            table.insert(terms, t)
        end
    end

    terms.bare = {} -- first names and other lone words that stand for a person

    local function register_term_variants(clean, info)
        local lower = clean:lower()
        if not lookup[lower] then
            lookup[lower] = info
        end
        local person = info.category == "character" or info.category == "historical_figure"
        if person and lookup[lower] == info and not clean:find("%s") then
            terms.bare[clean], terms.bare[clean:upper()] = true, true
        end
        add_term(clean)
        local upper = clean:upper()
        if upper ~= clean then
            add_term(upper)
        end
        local title = clean:gsub("(%a)([%w_']*)", function(first, rest)
            return first:upper() .. rest
        end)
        if title ~= clean and title ~= upper then
            add_term(title)
        end
        if person and lookup[lower] == info then add_term(_lowerCaseTitleVariant(clean)) end
        if info.category == "term" then
            for _, variant in ipairs(_lowerCaseTermVariants(clean)) do
                -- Keyed as the scan looks hits up; a person or place with that name keeps it.
                local key = variant:lower()
                if not lookup[key] then lookup[key] = info end
                if lookup[key] == info then add_term(variant) end
            end
        end
    end

    -- Pass 1: Register explicit full names first, then unambiguous aliases
    local explicit_registered = {}
    local person_entities = {}
    local explicit_alias_claims = {} -- lower_alias -> list of { entity, category, clean }

    local function isGenericPersonSingleWord(clean_phrase)
        if clean_phrase:find("%s") then return false end
        return xray_utils:isGenericNameWord(clean_phrase)
    end

    for _, group in ipairs(groups) do
        if group.enabled and group.list then
            for _, entity in ipairs(group.list) do
                local names = {}
                if entity.name and entity.name ~= "" then
                    table.insert(names, entity.name)
                    local clean = xray_utils.foldApostrophes(_normalize(entity.name))
                    if #clean >= MIN_TERM_LEN then
                        local lower = clean:lower()
                        explicit_registered[lower] = true
                        register_term_variants(clean, { entity = entity, category = group.category, canonical = entity.name })
                    end
                end
                if entity.aliases and type(entity.aliases) == "table" then
                    for _, alias in ipairs(entity.aliases) do
                        if type(alias) == "string" and alias ~= "" then
                            table.insert(names, alias)
                            local clean = xray_utils.foldApostrophes(_normalize(alias))
                            if #clean >= MIN_TERM_LEN then
                                local lower = clean:lower()
                                if group.is_person and isGenericPersonSingleWord(clean) then
                                    -- Skip generic single-word stopword/honorific aliases (e.g. "Spirit", "Ghost")
                                elseif not explicit_registered[lower] then
                                    if group.is_person and not clean:find("%s") then
                                        explicit_alias_claims[lower] = explicit_alias_claims[lower] or {}
                                        table.insert(explicit_alias_claims[lower], {
                                            entity = entity,
                                            category = group.category,
                                            clean = clean,
                                        })
                                    else
                                        explicit_registered[lower] = true
                                        register_term_variants(clean, { entity = entity, category = group.category, canonical = entity.name })
                                    end
                                end
                            end
                        end
                    end
                end
                if group.is_person then
                    table.insert(person_entities, { entity = entity, category = group.category, names = names })
                end
            end
        end
    end

    for lower, claims in pairs(explicit_alias_claims) do
        if #claims == 1 and not explicit_registered[lower] then
            local c = claims[1]
            explicit_registered[lower] = true
            register_term_variants(c.clean, { entity = c.entity, category = c.category, canonical = c.entity.name })
        end
    end

    -- Pass 2: Derive unambiguous sub-names for characters and historical figures
    -- Candidate sub-names (e.g. "Martha", "Peter", "Master Peter") are only registered
    -- if they map uniquely to exactly one entity across the book.
    local candidate_claims = {} -- lower_candidate -> list of { entity, category, candidate }
    for _, pinfo in ipairs(person_entities) do
        local entity_candidates = {}
        local seen_cand = {}
        for _, n in ipairs(pinfo.names) do
            local sub_names = _derivePersonSubNames(n)
            for _, raw_cand in ipairs(sub_names) do
                local cand = xray_utils.foldApostrophes(raw_cand)
                local cand_low = cand:lower()
                if not explicit_registered[cand_low] and not seen_cand[cand_low] then
                    seen_cand[cand_low] = true
                    table.insert(entity_candidates, cand)
                end
            end
        end
        for _, cand in ipairs(entity_candidates) do
            local cand_low = cand:lower()
            candidate_claims[cand_low] = candidate_claims[cand_low] or {}
            table.insert(candidate_claims[cand_low], {
                entity = pinfo.entity,
                category = pinfo.category,
                candidate = cand,
            })
        end
    end

    for cand_low, claims in pairs(candidate_claims) do
        -- A shared given name is still scanned. The current chapter decides
        -- which person it belongs to, or hides it when that stays ambiguous.
        if #claims >= 1 and not explicit_registered[cand_low] then
            local claim = claims[1]
            register_term_variants(claim.candidate, {
                entity = claim.entity,
                category = claim.category,
                canonical = (#claims == 1) and claim.entity.name or claim.candidate,
                is_derived = true,
                ambiguous = #claims > 1,
            })
        end
    end

    -- As the reader selected them in the text, whatever their capitals
    for _, text in ipairs(ReaderWords.selected(self)) do
        text = xray_utils.foldApostrophes(_normalize(text))
        if lookup[text:lower()] then add_term(text) end
    end

    return terms, lookup
end

-- Whether KOReader's search understands the check for another family name. An unknown pattern
-- would find nothing at all. The letters only make the pattern complete: nothing is searched.
local function _canLookAhead(doc)
    if not doc or type(doc.checkRegex) ~= "function" then return false end
    local ok, problem = pcall(doc.checkRegex, doc, "\\b(a|b)\\b" .. OTHER_FAMILY_NAME)
    return ok and problem == 0
end

local function _buildChunks(terms, max_regex_len, look_ahead)
    local limit = max_regex_len or MAX_REGEX_LEN
    table.sort(terms, function(a, b) return #a > #b end)

    local boundary_both = {}
    local boundary_none = {}
    local bare_both, bare_none = {}, {} -- lone first names, which share one check
    for _, t in ipairs(terms) do
        local bare = look_ahead and terms.bare and terms.bare[t]
        local whole = t:match("^[%w]") and t:match("[%w]$")
        table.insert(whole and (bare and bare_both or boundary_both) or (bare and bare_none or boundary_none), escape_pattern(t))
    end

    local function chunk_list(list, wrap_both, after)
        after = after or ""
        local chunks = {}
        local current = {}
        local current_len = 0
        for _, esc in ipairs(list) do
            if current_len + #esc + 1 > limit and #current > 0 then
                table.insert(chunks, current)
                current = {}
                current_len = 0
            end
            table.insert(current, esc)
            current_len = current_len + #esc + 1
        end
        if #current > 0 then table.insert(chunks, current) end

        local patterns = {}
        for _, c in ipairs(chunks) do
            local body = table.concat(c, "|")
            table.insert(patterns, wrap_both and ("\\b(" .. body .. ")\\b" .. after) or ("(" .. body .. ")" .. after))
        end
        return patterns
    end

    local patterns = {}
    for _, p in ipairs(chunk_list(boundary_both, true)) do table.insert(patterns, p) end
    for _, p in ipairs(chunk_list(boundary_none, false)) do table.insert(patterns, p) end
    for _, p in ipairs(chunk_list(bare_both, true, OTHER_FAMILY_NAME)) do table.insert(patterns, p) end
    for _, p in ipairs(chunk_list(bare_none, false, OTHER_FAMILY_NAME)) do table.insert(patterns, p) end
    return patterns
end

M._collectEntityTerms = _collectEntityTerms
M._derivePersonSubNames = _derivePersonSubNames
M.CACHE_LOGIC_VERSION = ENTITY_CACHE_LOGIC_VERSION
M._buildChunks = _buildChunks
M._deduplicateEntityHits = _deduplicateEntityHits
M._isWholeWordHit = _isWholeWordHit

-- ===== Cache Management =====

function M:_getEntityCachePath(resolved_dir)
    if resolved_dir then
        return resolved_dir .. "/xray_entity_cache.cache"
    end
    if not self.ui or not self.ui.document or not self.ui.document.file then return nil end
    local sidecar = DocSettings:getSidecarDir(self.ui.document.file)
    if not sidecar then return nil end
    return sidecar .. "/xray_entity_cache.cache"
end

local function _getEntitySettingsSignature(self, settings)
    local function sig_list(list)
        local parts = {}
        if list then
            for _, e in ipairs(list) do
                local name = e.name or ""
                local alias_str = ""
                if e.aliases and type(e.aliases) == "table" then
                    local al = {}
                    for _, a in ipairs(e.aliases) do
                        if type(a) == "string" and a ~= "" then
                            table.insert(al, a)
                        end
                    end
                    table.sort(al)
                    alias_str = ":" .. table.concat(al, ";")
                end
                table.insert(parts, name .. alias_str)
            end
        end
        return table.concat(parts, ",")
    end

    local cat_c = settings.entity_cat_characters ~= false
    local cat_h = settings.entity_cat_historical_figures ~= false
    local cat_l = settings.entity_cat_locations ~= false
    local cat_t = settings.entity_cat_terms ~= false

    local dom_fp = xray_utils.getDocumentDomFingerprint and xray_utils:getDocumentDomFingerprint(self.ui and self.ui.document) or "nofp"

    return table.concat({
        ENTITY_CACHE_LOGIC_VERSION,
        tostring(cat_c), tostring(cat_h), tostring(cat_l), tostring(cat_t),
        sig_list(self.characters), sig_list(self.historical_figures),
        sig_list(self.locations), sig_list(self.terms),
        dom_fp,
    }, "|")
end

-- Accept current-version caches with a trailing :b0/:b1 bionic fingerprint
-- (older versions are rebuilt: their underlines may include wrongly matched words)
-- when entity lists, categories, and file size/mtime match, so underlines show immediately.
-- Entity lists can be reordered between opens (ties in the sort_order restore are
-- unstable), so compare each |-field's comma-separated parts regardless of order.
local function _canonicalSignature(sig)
    local fields = {}
    for field in (sig .. "|"):gmatch("([^|]*)|") do
        local parts = {}
        for part in (field .. ","):gmatch("([^,]*),") do table.insert(parts, part) end
        table.sort(parts)
        table.insert(fields, table.concat(parts, ","))
    end
    return table.concat(fields, "|")
end

local function _isCompatibleCacheSignature(signature, expected_sig)
    signature, expected_sig = _canonicalSignature(signature), _canonicalSignature(expected_sig)
    if signature == expected_sig then
        return true, false
    end
    local sig_ver, sig_rest = signature:match("^(v%d+)|(.*)$")
    local exp_ver, exp_rest = expected_sig:match("^(v%d+)|(.*)$")
    if sig_ver == ENTITY_CACHE_LOGIC_VERSION and exp_ver == ENTITY_CACHE_LOGIC_VERSION then
        local norm_sig = sig_rest:gsub(":b[01]$", "")
        local norm_exp = exp_rest:gsub(":b[01]$", "")
        if norm_sig == norm_exp then
            return true, true, sig_ver
        end
    end
    return false, false
end

local function _signatureFields(sig)
    local fields = {}
    for field in ((sig or "") .. "|"):gmatch("([^|]*)|") do
        fields[#fields + 1] = field
    end
    return fields
end

local function _signatureTokenSet(field)
    local set = {}
    local flat = tostring(field or ""):gsub("[:;]", ",")
    for token in (flat .. ","):gmatch("([^,]*),") do
        if token ~= "" then set[token] = true end
    end
    return set
end

-- Post-load dedup can drop duplicate names that the saved underline cache already
-- scanned. Those matches stay valid. A new name or alias still needs a rescan.
local function _cacheCoversCurrentEntities(saved_sig, expected_sig)
    saved_sig = tostring(saved_sig or ""):gsub(":b[01]$", "")
    expected_sig = tostring(expected_sig or ""):gsub(":b[01]$", "")
    local saved = _signatureFields(saved_sig)
    local expected = _signatureFields(expected_sig)
    if saved[1] ~= ENTITY_CACHE_LOGIC_VERSION or expected[1] ~= ENTITY_CACHE_LOGIC_VERSION then
        return false
    end
    for i = 2, 5 do
        if saved[i] ~= expected[i] then return false end
    end
    if (saved[10] or "") ~= (expected[10] or "") then return false end
    for i = 6, 9 do
        local saved_tokens = _signatureTokenSet(saved[i])
        local expected_tokens = _signatureTokenSet(expected[i])
        for token in pairs(expected_tokens) do
            if not saved_tokens[token] then return false end
        end
        for token in pairs(saved_tokens) do
            if not expected_tokens[token] then return false end
        end
    end
    return true
end

local function _canonicalScannedName(self, category, name)
    if type(name) ~= "string" or name == "" then return name end
    local lists
    if category == "location" then
        lists = { self.locations }
    elseif category == "term" then
        lists = { self.terms }
    else
        lists = { self.characters, self.historical_figures }
    end
    local needle = name:lower()
    for _, list in ipairs(lists) do
        for _, entity in ipairs(list or {}) do
            if type(entity.name) == "string" and entity.name:lower() == needle then
                return entity.name
            end
            for _, alias in ipairs(entity.aliases or {}) do
                if type(alias) == "string" and alias:lower() == needle then
                    return entity.name
                end
            end
        end
    end
    return name
end

-- Page count and rendering hash of the layout that page numbers belong to.
local function _currentLayout(self)
    local doc = self.ui and self.ui.document
    if not doc then return nil, nil end
    return doc.getPageCount and doc:getPageCount() or nil,
        doc.getDocumentRenderingHash and doc:getDocumentRenderingHash(true) or nil
end

function M:saveEntityCache(resolved_dir, matches, suffix, signature)
    local cache_file = self:_getEntityCachePath(resolved_dir)
    if not cache_file then return false end

    local settings = self.ai_helper and self.ai_helper.settings or {}
    signature = signature or _getEntitySettingsSignature(self, settings)

    local dir = cache_file:match("^(.+)/[^/]+$")
    if dir then
        local ok_util, util = pcall(require, "util")
        if ok_util and util and util.makePath then
            pcall(util.makePath, dir)
        else
            local ok_lfs, lfs = pcall(require, "libs/libkoreader-lfs")
            if not ok_lfs or not lfs then ok_lfs, lfs = pcall(require, "lfs") end
            if ok_lfs and lfs and lfs.attributes and lfs.attributes(dir, "mode") ~= "directory" then
                pcall(lfs.mkdir, dir)
            end
        end
    end

    local tmp_file = cache_file .. ".tmp." .. tostring(suffix or os.time())
    local ok, err = pcall(function()
        local f, open_err = io.open(tmp_file, "w")
        if not f then
            log("saveEntityCache: failed to open temp file: " .. tostring(open_err))
            return false
        end
        f:write(signature .. "\n")
        -- Page numbers are only valid for this layout. A scan often starts while the
        -- book still has its previous layout, so the reader of this file must know.
        if not self._entity_pages_stale and not self._entity_pages_partial then
            local page_count, render_hash = _currentLayout(self)
            f:write(string.format("#layout\t%s\t%s\n", tostring(page_count), tostring(render_hash)))
        end
        for _, m in ipairs(matches or {}) do
            local matched_clean = (m.matched_text or ""):gsub("[\r\n\t]", " ")
            local name_clean = (m.entity_name or ""):gsub("[\r\n\t]", " ")
            local cat_clean = (m.category or ""):gsub("[\r\n\t]", " ")
            local page_str = tostring(m.page or "")
            f:write(string.format("%s\t%s\t%s\t%s\t%s\t%s\n",
                tostring(m.start_xp or ""),
                tostring(m.end_xp or ""),
                matched_clean,
                cat_clean,
                name_clean,
                page_str))
        end
        f:close()

        local renamed, ren_err = os.rename(tmp_file, cache_file)
        if not renamed then
            -- Fallback remove + rename
            pcall(os.remove, cache_file)
            renamed, ren_err = os.rename(tmp_file, cache_file)
        end
        if not renamed then
            log("saveEntityCache: rename failed: " .. tostring(ren_err))
            pcall(os.remove, tmp_file)
            return false
        end
        return true
    end)
    return ok and err == true
end

-- any_names: the underlines of before a name changed will do, until the book is searched again
function M:loadEntityCache(resolved_dir, expected_sig, any_names)
    local cache_file = self:_getEntityCachePath(resolved_dir)
    if not cache_file then return false end

    -- The delayed auto-scan used to re-read thousands of underline rows even
    -- when startup had already loaded the same cache. A changed entity list
    -- still has to invalidate that in-memory copy.
    local settings_now = self.ai_helper and self.ai_helper.settings or {}
    local expected_now = expected_sig or _getEntitySettingsSignature(self, settings_now)
    if self.entity_xp_matches and #self.entity_xp_matches > 0
        and self._entity_cache_path == cache_file
        and self._entity_cache_sig then
        local sig_ok = _isCompatibleCacheSignature(self._entity_cache_sig, expected_now)
        if not sig_ok and _cacheCoversCurrentEntities(self._entity_cache_sig, expected_now) then
            sig_ok = true
        end
        local unchanged = true
        local ok_lfs, lfs = pcall(require, "libs/libkoreader-lfs")
        if not ok_lfs or type(lfs) ~= "table" then
            ok_lfs, lfs = pcall(require, "lfs")
        end
        if ok_lfs and lfs and lfs.attributes then
            local attr = lfs.attributes(cache_file)
            local key = attr and (tostring(attr.modification or 0) .. ":" .. tostring(attr.size or 0)) or nil
            unchanged = key ~= nil and key == self._entity_cache_file_key
        end
        if sig_ok and unchanged then
            return true
        end
    end

    local f = io.open(cache_file, "r")
    if not f then return false end

    local signature = f:read("*l")
    if not signature then
        f:close()
        return false
    end
    signature = signature:gsub("%s+$", "")

    local settings = self.ai_helper and self.ai_helper.settings or {}
    expected_sig = expected_sig or _getEntitySettingsSignature(self, settings)
    local sig_ok, needs_refresh, legacy_ver = _isCompatibleCacheSignature(signature, expected_sig)
    local rewrite_sig = false
    if not sig_ok and _cacheCoversCurrentEntities(signature, expected_sig) then
        sig_ok = true
        needs_refresh = false
        rewrite_sig = true
        log("loadEntityCache: kept underline cache after duplicate names were merged")
    end
    local still_named
    if not sig_ok and any_names then
        local saved, expected = _signatureFields(signature), _signatureFields(expected_sig)
        local same_book = true
        for _, i in ipairs({ 1, 2, 3, 4, 5, 10 }) do same_book = same_book and saved[i] == expected[i] end
        if same_book then
            -- A word that names nobody any more is left out at once
            local _, lookup = _collectEntityTerms(self, settings)
            still_named = function(text) return lookup[xray_utils.foldApostrophes(_normalize(text)):lower()] ~= nil end
            sig_ok, needs_refresh = true, true
            log("loadEntityCache: earlier underlines kept on screen until the book is searched again")
        end
    end
    if not sig_ok then
        f:close()
        log("loadEntityCache: signature mismatch, cache invalidated")
        return false
    end
    self._entity_cache_needs_refresh = needs_refresh
    self._entity_cache_stale_display = needs_refresh
    if needs_refresh then
        log("loadEntityCache: accepted compatible legacy cache (" .. tostring(legacy_ver) .. "), background refresh needed")
    end

    local matches = {}
    local by_page = {}
    local doc = self.ui and self.ui.document

    local saved_layout
    for raw_line in f:lines() do
        local line = raw_line:gsub("\r", "")
        saved_layout = saved_layout or line:match("^#layout\t(.*)$")
        local start_xp, end_xp, matched_text, category, entity_name, page_str =
            line:match("^([^\t]*)\t([^\t]*)\t([^\t]*)\t([^\t]*)\t([^\t]*)\t?([^\t\r\n]*)$")
        if start_xp and start_xp ~= "" and (not still_named or still_named(matched_text)) then
            local pg = tonumber(page_str)
            if not pg and doc and doc.getPageFromXPointer then
                local ok_p, computed_pg = pcall(doc.getPageFromXPointer, doc, start_xp)
                if ok_p and computed_pg then pg = computed_pg end
            end
            entity_name = _canonicalScannedName(self, category, entity_name)
            local match_item = {
                start_xp = start_xp,
                end_xp = end_xp,
                matched_text = matched_text,
                category = category,
                entity_name = entity_name,
                page = pg,
            }
            table.insert(matches, match_item)
            if pg then
                by_page[pg] = by_page[pg] or {}
                table.insert(by_page[pg], match_item)
            end
        end
    end
    f:close()

    self.entity_xp_matches = matches
    self.entity_matches_by_page = by_page
    self._entity_bucket_page_count, self._entity_bucket_render_hash = _currentLayout(self)
    local layout_now = tostring(self._entity_bucket_page_count) .. "\t" .. tostring(self._entity_bucket_render_hash)
    self._entity_pages_stale = (saved_layout ~= layout_now) or nil
    self._entity_pages_partial = nil
    self._entity_chapters_refreshed = nil
    self._entity_box_cache_sig = nil
    self._entity_cache_path = cache_file
    self._entity_cache_sig = not still_named and signature or nil
    self._entity_cache_expected_sig = expected_sig
    do
        local ok_lfs, lfs = pcall(require, "libs/libkoreader-lfs")
        if not ok_lfs or type(lfs) ~= "table" then
            ok_lfs, lfs = pcall(require, "lfs")
        end
        local attr = ok_lfs and lfs and lfs.attributes and lfs.attributes(cache_file)
        self._entity_cache_file_key = attr and (tostring(attr.modification or 0) .. ":" .. tostring(attr.size or 0)) or nil
    end
    log("loadEntityCache: loaded " .. tostring(#matches) .. " matches from cache")
    if #matches > 0 and not still_named and self.companionNamesFound then pcall(function() self:companionNamesFound() end) end
    if #matches > 0 and next(by_page) == nil and doc and doc.getPageFromXPointer then
        self:_scheduleRebuildEntityPageBuckets(self._entity_bucket_page_count, self._entity_bucket_render_hash)
    end
    if rewrite_sig then
        self:saveEntityCache(resolved_dir, matches, nil, expected_sig)
    end
    if self.ui and self.ui.view then
        if self.ui.view.dialog then
            UIManager:setDirty(self.ui.view.dialog, "ui")
        end
        UIManager:setDirty(nil, "ui")
    end
    return true
end

-- Shows what the last search found while a new one is due. False when there is nothing to show.
function M:showEarlierUnderlines()
    local ok, shown = pcall(self.loadEntityCache, self, nil, nil, true)
    if not ok then log("showEarlierUnderlines: " .. tostring(shown)) end
    return ok and shown == true
end

function M:_rebuildEntityPageBuckets(skip_recompute)
    local doc = self.ui and self.ui.document
    if not doc or not self.entity_xp_matches then return end
    local t0 = os.clock()
    local by_page = {}
    for _, hit in ipairs(self.entity_xp_matches) do
        if (not skip_recompute or not hit.page) and doc.getPageFromXPointer then
            local ok, pg = pcall(doc.getPageFromXPointer, doc, hit.start_xp)
            if ok and pg then hit.page = pg end
        end
        if hit.page then
            by_page[hit.page] = by_page[hit.page] or {}
            table.insert(by_page[hit.page], hit)
        end
    end
    self.entity_matches_by_page = by_page
    if not skip_recompute then
        self._entity_pages_stale = nil
        self._entity_pages_partial = nil
    end
    self._entity_bucket_page_count = doc.getPageCount and doc:getPageCount()
    self._entity_bucket_render_hash = doc.getDocumentRenderingHash and doc:getDocumentRenderingHash(true)
    self._entity_box_cache_sig = nil
    log(string.format("_rebuildEntityPageBuckets: rebuilt %d matches in %.2fs", #self.entity_xp_matches, os.clock() - t0))
end

-- Rebuild only the bucket for one page from cached xpointer/page data. The full
-- rebuild walks every xpointer in the book; a sheet edit does not move existing
-- text, so the current page can be refreshed without rescanning the whole book.
function M:_rebuildEntityPageBucketForPage(page)
    page = tonumber(page)
    if not page then return false end
    local doc = self.ui and self.ui.document
    local by_page = self.entity_matches_by_page or {}
    local bucket = {}
    for _, hit in ipairs(self.entity_xp_matches or {}) do
        local hp = tonumber(hit.page)
        if not hp and doc and doc.getPageFromXPointer then
            local ok, pg = pcall(doc.getPageFromXPointer, doc, hit.start_xp)
            if ok and pg then hit.page = pg; hp = pg end
        end
        if hp == page then table.insert(bucket, hit) end
    end
    by_page[page] = bucket
    self.entity_matches_by_page = by_page
    self._entity_box_cache_sig = nil
    log(string.format("_rebuildEntityPageBucketForPage: page=%s matches=%d", page, #bucket))
    return true
end

-- compareXPointers(a, b) returns 1 when b is after a, -1 when b is before a, 0 when equal.
local function _matchInXPointerRange(doc, match, start_xp, end_xp)
    if not doc or type(doc.compareXPointers) ~= "function" or not match or not match.start_xp then
        return nil
    end
    if start_xp then
        local ok, order = pcall(doc.compareXPointers, doc, start_xp, match.start_xp)
        if not ok or order == nil then return nil end
        if order < 0 then return false end
    end
    if end_xp then
        local ok, order = pcall(doc.compareXPointers, doc, match.start_xp, end_xp)
        if not ok or order == nil then return nil end
        if order <= 0 then return false end
    end
    return true
end

local function _entityToc(self)
    if self._getFlatToc then
        local ok, toc = pcall(self._getFlatToc, self)
        if ok and type(toc) == "table" and #toc > 0 then return toc end
    end
    local doc = self.ui and self.ui.document
    if doc and doc.getToc then
        local ok, toc = pcall(doc.getToc, doc)
        if ok and type(toc) == "table" and #toc > 0 then return toc end
    end
    return nil
end

local function _layoutKey(doc)
    local ok_count, count = pcall(function() return doc.getPageCount and doc:getPageCount() end)
    local ok_hash, hash = pcall(function() return doc.getDocumentRenderingHash and doc:getDocumentRenderingHash(true) end)
    return tostring(ok_hash and hash or "") .. ":" .. tostring(ok_count and count or "")
end

-- match -> the page it is on now. `match.page` alone can belong to an earlier layout: only the
-- chapters that were shown since have new numbers, until the whole book has been gone through.
function M:livePagesOfMatches()
    local doc = self.ui and self.ui.document
    local layout = doc and _layoutKey(doc)
    local moved = self._entity_pages_stale or self._entity_pages_partial
        or (layout and self._entity_bucket_render_hash and layout ~= tostring(self._entity_bucket_render_hash) .. ":" .. tostring(self._entity_bucket_page_count or ""))
    if not moved or not doc.getPageFromXPointer then
        self._live_pages = nil
        return function(match) return tonumber(match.page) end
    end
    -- Only until the whole book has new numbers, and only for the names that were asked about
    local kept = self._live_pages
    if not kept or kept.layout ~= layout then
        kept = { layout = layout, pages = {} }
        self._live_pages = kept
    end
    return function(match)
        local page = kept.pages[match]
        if page == nil then
            local ok, found = pcall(doc.getPageFromXPointer, doc, match.start_xp)
            page = ok and tonumber(found) or false
            kept.pages[match] = page
        end
        return page or nil
    end
end

-- Page numbers stored with each underline belong to the pagination that was
-- current when they were saved. After a font or layout change, only the
-- chapters touching the visible page need fresh page numbers.
function M:_refreshVisibleChapterEntityPages(current_page)
    local doc = self.ui and self.ui.document
    local matches = self.entity_xp_matches
    if not doc or not matches or #matches == 0 then return false end
    current_page = tonumber(current_page) or _getCurrentPage(self)
    local page_count = doc.getPageCount and doc:getPageCount()
    local render_hash = doc.getDocumentRenderingHash and doc:getDocumentRenderingHash(true)
    local stale = self._entity_pages_stale or self._entity_pages_partial
        or (page_count and self._entity_bucket_page_count and page_count ~= self._entity_bucket_page_count)
        or (render_hash and self._entity_bucket_render_hash and render_hash ~= self._entity_bucket_render_hash)
    if not stale then return false end

    local toc = _entityToc(self)
    if not toc then
        self:_scheduleRebuildEntityPageBuckets(page_count, render_hash)
        return false
    end

    local window_start = math.max(1, (current_page or 1) - 1)
    local window_end = (current_page or 1) + 1
    local chapters = {}
    for i, chapter in ipairs(toc) do
        local start_page = tonumber(chapter.page)
        if start_page then
            local end_page = page_count or start_page
            for j = i + 1, #toc do
                local next_page = tonumber(toc[j].page)
                if next_page then
                    end_page = math.max(start_page, next_page - 1)
                    break
                end
            end
            if end_page >= window_start and start_page <= window_end then
                local next_xp = nil
                for j = i + 1, #toc do
                    if toc[j].xpointer then
                        next_xp = toc[j].xpointer
                        break
                    end
                end
                table.insert(chapters, {
                    index = i,
                    start_page = start_page,
                    end_page = end_page,
                    start_xp = chapter.xpointer,
                    end_xp = next_xp,
                })
            end
        end
    end
    if #chapters == 0 then
        self:_scheduleRebuildEntityPageBuckets(page_count, render_hash)
        return false
    end

    self._entity_chapters_refreshed = self._entity_chapters_refreshed or {}
    local hash_key = tostring(render_hash or "") .. ":" .. tostring(page_count or "")
    if self._entity_chapter_refresh_hash ~= hash_key then
        self._entity_chapters_refreshed = {}
        self._entity_chapter_refresh_hash = hash_key
    end

    local pending = false
    for _, chapter in ipairs(chapters) do
        if not self._entity_chapters_refreshed[tostring(chapter.index)] then pending = true end
    end
    if not pending and not self._entity_pages_stale then return false end

    local refreshed = 0
    local used_xpointers = false
    for _, chapter in ipairs(chapters) do
        local chapter_key = tostring(chapter.index)
        if not self._entity_chapters_refreshed[chapter_key] then
            local chapter_used_xp = chapter.start_xp and type(doc.compareXPointers) == "function"
            for _, hit in ipairs(matches) do
                local in_chapter
                if chapter_used_xp then
                    in_chapter = _matchInXPointerRange(doc, hit, chapter.start_xp, chapter.end_xp)
                end
                if in_chapter == nil then
                    local cached_page = tonumber(hit.page)
                    in_chapter = cached_page and cached_page >= chapter.start_page and cached_page <= chapter.end_page
                else
                    used_xpointers = true
                end
                if in_chapter and doc.getPageFromXPointer then
                    local ok, pg = pcall(doc.getPageFromXPointer, doc, hit.start_xp)
                    if ok and pg then
                        hit.page = pg
                        refreshed = refreshed + 1
                    end
                end
            end
            self._entity_chapters_refreshed[chapter_key] = true
        end
    end

    self:_rebuildEntityPageBuckets(true)
    self._entity_bucket_page_count = page_count
    self._entity_bucket_render_hash = render_hash
    self._entity_pages_stale = nil
    -- The other chapters still carry pages of the old layout. They get theirs in small slices once
    -- the reader has settled: a stale page would lend its names to the page being read.
    self._entity_pages_partial = true
    UIManager:scheduleIn(4, function()
        if self.destroyed or not self._entity_pages_partial or not self.ui or self.ui.document ~= doc
            or _layoutKey(doc) ~= hash_key then return end
        self:_scheduleRebuildEntityPageBuckets(page_count, render_hash)
    end)
    self._entity_box_cache_sig = nil
    log(string.format("visible chapter underlines refreshed: %d matches, xpointers=%s", refreshed, tostring(used_xpointers)))
    return true
end

function M:_scheduleRebuildEntityPageBuckets(target_page_count, target_render_hash)
    if self._entity_bucket_rebuilding then return end
    local doc = self.ui and self.ui.document
    local matches = self.entity_xp_matches
    if not doc or not matches or #matches == 0 then return end
    if not self._entity_pages_stale and not self._entity_pages_partial
        and target_page_count and self._entity_bucket_page_count == target_page_count
        and target_render_hash and self._entity_bucket_render_hash == target_render_hash
        and self.entity_matches_by_page and next(self.entity_matches_by_page) ~= nil then
        return
    end

    self._entity_bucket_rebuilding = true
    local t0 = os.clock()
    local idx = 1
    local total = #matches
    local new_by_page = {}

    local function step()
        if self.destroyed or not self.ui or not self.ui.document or self.entity_xp_matches ~= matches then
            self._entity_bucket_rebuilding = nil
            return
        end
        local d = self.ui.document
        local stop_idx = math.min(total, idx + ENTITY_BUCKET_SLICE_SIZE - 1)
        for i = idx, stop_idx do
            local hit = matches[i]
            if d.getPageFromXPointer then
                local ok, pg = pcall(d.getPageFromXPointer, d, hit.start_xp)
                if ok and pg then hit.page = pg end
            end
            if hit.page then
                new_by_page[hit.page] = new_by_page[hit.page] or {}
                table.insert(new_by_page[hit.page], hit)
            end
        end
        idx = stop_idx + 1
        if idx <= total then
            UIManager:scheduleIn(0.02, step)
            return
        end

        -- Laid out again meanwhile: these numbers are already old
        if target_render_hash and _layoutKey(d) ~= tostring(target_render_hash) .. ":" .. tostring(target_page_count or "") then
            self._entity_bucket_rebuilding = nil
            self._entity_pages_stale = true
            self._entity_box_cache_sig = nil
            return
        end
        self.entity_matches_by_page = new_by_page
        self._entity_bucket_page_count = target_page_count or (d.getPageCount and d:getPageCount())
        self._entity_bucket_render_hash = target_render_hash or (d.getDocumentRenderingHash and d:getDocumentRenderingHash(true))
        self._entity_box_cache_sig = nil
        self._entity_bucket_rebuilding = nil
        self._entity_pages_stale = nil
        self._entity_pages_partial = nil
        self._live_pages = nil
        log(string.format("_scheduleRebuildEntityPageBuckets: rebuilt %d matches in %.2fs", total, os.clock() - t0))
        if self.ui.view and self.ui.view.dialog then
            UIManager:setDirty(self.ui.view.dialog, "ui")
        end
        UIManager:setDirty(nil, "ui")
    end

    UIManager:scheduleIn(0, step)
end

-- ===== Pure Computation (Child-Safe) =====

-- An everyday word joined to another by a hyphen is a word of its own: "bas" in "là-bas" is no
-- stocking. Only for terms in lower case, and "demi-lieue" is still a league.
local HYPHENS = { "-", "\226\128\144", "\226\128\145" }
local OPEN_PREFIX = { demi = true, semi = true, ex = true, vice = true, sous = true, mi = true, non = true, half = true }
local LOOSE_ENDING = { ["là"] = true, ci = true }

local function _isPartOfCompound(doc, hit)
    if hit.category ~= "term" or not hit.matched_text:find("^[%l\195]") or not doc.getTextFromXPointers then return false end
    local node, at = hit.start_xp:match("^(.*%.)(%d+)$")
    at = tonumber(at)
    if at and at > 1 then
        local ok, before = pcall(doc.getTextFromXPointers, doc, node .. math.max(0, at - 12), hit.start_xp)
        for _, hyphen in ipairs(ok and type(before) == "string" and HYPHENS or {}) do
            if before:sub(-#hyphen) == hyphen then
                local word = before:sub(1, -#hyphen - 1):match("[%a\128-\255]+$")
                if word and not OPEN_PREFIX[word:lower()] then return true end
            end
        end
    end
    if not doc.getNextVisibleChar then return false end
    local after_xp = hit.end_xp
    local text = ""
    for step = 1, 4 do
        local ok, next_xp = pcall(doc.getNextVisibleChar, doc, after_xp)
        if not ok or not next_xp or next_xp == after_xp or next_xp:gsub("%.%d+$", "") ~= hit.end_xp:gsub("%.%d+$", "") then break end
        after_xp = next_xp
        local ok_text, there = pcall(doc.getTextFromXPointers, doc, hit.end_xp, after_xp)
        text = ok_text and type(there) == "string" and there or ""
        if step == 1 then
            local joined = false
            for _, hyphen in ipairs(HYPHENS) do joined = joined or text == hyphen end
            if not joined then return false end
        end
    end
    local word = text:gsub("^\226\128[\144\145]", "-"):match("^%-([%a\128-\255]+)")
    return word ~= nil and not LOOSE_ENDING[word]
end

function M:_computeEntityMatches(settings, opts)
    opts = opts or {}
    if self.destroyed or not self.ui or not self.ui.document then return {} end
    local t_total = os.clock()
    log("scanBookForEntities: starting whole book entity scan")

    local t_terms = os.clock()
    local terms, lookup = _collectEntityTerms(self, settings)
    if #terms == 0 then
        log("scanBookForEntities: no terms to scan")
        return {}
    end

    local patterns = _buildChunks(terms, opts.max_regex_len, _canLookAhead(self.ui.document))
    local total_patterns = math.max(1, #patterns)
    log(string.format("scanBookForEntities: collected %d terms into %d regex chunk(s) in %.2fs",
        #terms, #patterns, os.clock() - t_terms))

    local hits = {}
    local doc = self.ui.document

    for idx, pattern in ipairs(patterns) do
        if opts.yield_fn then opts.yield_fn(true) end
        if opts.on_progress then
            opts.on_progress(math.floor(((idx - 1) / total_patterns) * 100))
        end

        local t_chunk = os.clock()
        local ok, chunk_hits = pcall(function()
            -- CreDocument:findAllText(pattern, case_insensitive, nb_context_words, max_hits, regex)
            return doc:findAllText(pattern, false, 0, 50000, true)
        end)
        local dt_chunk = os.clock() - t_chunk

        if not ok then
            log(string.format("scanBookForEntities: chunk %d/%d findAllText failed in %.2fs: %s",
                idx, total_patterns, dt_chunk, tostring(chunk_hits)))
        elseif chunk_hits and type(chunk_hits) == "table" then
            log(string.format("scanBookForEntities: chunk %d/%d returned %d raw hits in %.2fs",
                idx, total_patterns, #chunk_hits, dt_chunk))
            for _, hit in ipairs(chunk_hits) do
                local start_xp = hit.start or hit.start0
                local end_xp = hit["end"]
                local raw_text = hit.matched_text or hit.text
                if start_xp and end_xp and raw_text then
                    local matched_text = _normalize(raw_text)
                    local info = lookup[xray_utils.foldApostrophes(matched_text):lower()]
                    if info and _isWholeWordHit(hit) then
                        table.insert(hits, {
                            start_xp = start_xp,
                            end_xp = end_xp,
                            matched_text = matched_text,
                            category = info.category,
                            entity_name = info.canonical or matched_text,
                        })
                    end
                end
            end
        end
    end

    -- Deduplicate overlapping hits by end/start and interval overlap, keeping longest match
    local t_dedup = os.clock()
    local deduped_hits = _deduplicateEntityHits(hits)
    local dt_dedup = os.clock() - t_dedup

    local t_pages = os.clock()
    local final_matches = {}
    for i, hit in ipairs(deduped_hits) do
        if opts.yield_fn and (i % 50 == 0) then opts.yield_fn(false) end
        -- Pre-compute page number in child process so UI thread never needs to compute it
        if not _isPartOfCompound(doc, hit) then
            local page = nil
            if doc.getPageFromXPointer then
                local ok_p, pg = pcall(doc.getPageFromXPointer, doc, hit.start_xp)
                if ok_p and pg then page = pg end
            end
            hit.page = page
            table.insert(final_matches, hit)
        end
    end
    local dt_pages = os.clock() - t_pages

    if opts.on_progress then opts.on_progress(100) end
    log(string.format("scanBookForEntities: finished scan, %d unique matches (dedup=%.2fs, pages=%.2fs, total=%.2fs)",
        #final_matches, dt_dedup, dt_pages, os.clock() - t_total))
    return final_matches
end

-- ===== Subprocess & Async Management =====

local function _releaseEntityScanSlot(self)
    local done_cb = self._entity_scan_slot_done
    self._entity_scan_slot_done = nil
    if type(done_cb) == "function" then
        pcall(done_cb)
    end
end

local function _closeEntityScanDialogSafely(self, report_done)
    local dialog = self.active_entity_scan_dialog
    self.active_entity_scan_dialog = nil
    if not dialog then return end
    dialog.dismiss_callback = nil
    pcall(function()
        if report_done and dialog.reportProgress then
            dialog:reportProgress(100)
        end
        dialog:close()
    end)
end

function M:_cancelEntityScanChild(reason)
    if self._entity_scan_poll_fn then
        UIManager:unschedule(self._entity_scan_poll_fn)
        self._entity_scan_poll_fn = nil
    end
    if self._entity_inproc_step_fn then
        UIManager:unschedule(self._entity_inproc_step_fn)
        self._entity_inproc_step_fn = nil
    end
    _closeEntityScanDialogSafely(self, false)
    local pid, fd = self._entity_scan_pid, self._entity_scan_read_fd
    self._entity_scan_pid = nil
    self._entity_scan_read_fd = nil
    self._entity_scan_started_at = nil
    self._entity_scan_in_progress = nil
    self._entity_scan_manual = nil
    pcall(function() require("device"):enableCPUCores(1) end)
    _releaseEntityScanSlot(self)
    if pid then
        local ffiutil = _getFFIUtil()
        if ffiutil and ffiutil.terminateSubProcess then
            pcall(ffiutil.terminateSubProcess, pid)
            local function reap()
                local ok, done = pcall(ffiutil.isSubProcessDone, pid)
                if not ok or done then
                    if fd and ffiutil.readAllFromFD then
                        pcall(ffiutil.readAllFromFD, fd)
                    end
                else
                    UIManager:scheduleIn(5, reap)
                end
            end
            UIManager:scheduleIn(1, reap)
        end
    end
    log("Subprocess cancelled: " .. tostring(reason))
end

function M:_onEntityScanFinished(resolved_dir, ok, manual)
    self._entity_scan_in_progress = nil
    self._entity_scan_manual = nil
    self._entity_scan_pid = nil
    self._entity_scan_read_fd = nil
    self._entity_scan_poll_fn = nil
    self._entity_inproc_step_fn = nil

    _closeEntityScanDialogSafely(self, ok)

    local loaded = false
    if ok then
        loaded = self:loadEntityCache(resolved_dir)
        if loaded then
            self._entity_cache_needs_refresh = false
            self._entity_cache_stale_display = false
            self._entity_auto_retry_used = false
            log("Entity scan finished successfully")
            if manual then
                local Notification = require("ui/widget/notification")
                local count = self.entity_xp_matches and #self.entity_xp_matches or 0
                UIManager:show(Notification:new{
                    text = string.format("X-Ray: Found %d entity underline(s).", count),
                    timeout = 3
                })
            end
        end
    end

    if not loaded then
        -- A name changed during the search: what it found is right for all the others
        if ok and not self.destroyed then self:showEarlierUnderlines() end
        log("Entity scan failed or was cancelled (manual=" .. tostring(manual) .. ")")
        if manual and not self._entity_scan_fallback_used and not self.destroyed and self.ui and self.ui.document then
            self._entity_scan_fallback_used = true
            log("Entity scan: manual scan attempting in-process fallback")
            local settings = self.ai_helper and self.ai_helper.settings or {}
            self:_runEntityScanInProcess(resolved_dir, settings, manual)
            return
        elseif not manual and _getFFIUtil() and not self._entity_auto_retry_used and not self.destroyed and self.ui and self.ui.document then
            self._entity_auto_retry_used = true
            log(string.format("Entity scan: scheduling single background subprocess retry in %ds", ENTITY_AUTO_RETRY_DELAY))
            UIManager:scheduleIn(ENTITY_AUTO_RETRY_DELAY, function()
                if self.destroyed or not self.ui or not self.ui.document or self._entity_scan_in_progress then return end
                self:scanBookForEntities(false)
            end)
        end
    end

    _releaseEntityScanSlot(self)

    if self.ui and self.ui.view and self.ui.view.dialog then
        UIManager:setDirty(self.ui.view.dialog, "ui")
    end
    UIManager:setDirty(nil, "ui")
end

function M:_startEntityScanSubprocess(resolved_dir, settings, manual)
    local ffiutil = _getFFIUtil()
    if not ffiutil then return false end
    pcall(function() XRayLogger:flush() end)

    local plugin = self
    local pid, read_fd = ffiutil.runInSubProcess(function(_child_pid, write_fd)
        XRayLogger._buf, XRayLogger._buf_count = {}, 0
        pcall(function()
            if plugin.ui and plugin.ui.document and plugin.ui.document.setCallback then
                plugin.ui.document:setCallback()
            end
        end)
        local result = "err"
        local ok, err = pcall(function()
            local matches = plugin:_computeEntityMatches(settings, {
                on_progress = function(pct)
                    if write_fd then
                        ffiutil.writeToFD(write_fd, string.format("p:%d\n", math.floor(pct or 0)))
                    end
                end,
            })
            local saved = plugin:saveEntityCache(resolved_dir, matches, "child_" .. tostring(_child_pid))
            if saved then
                result = "ok:" .. tostring(#matches) .. "\n"
            end
        end)
        if not ok then
            log("child scan error: " .. tostring(err))
        end
        pcall(function() XRayLogger:flush() end)
        if write_fd then
            ffiutil.writeToFD(write_fd, result, true)
        end
    end, true)

    if not pid then
        log("runInSubProcess failed: " .. tostring(read_fd))
        return false
    end

    self._entity_scan_pid = pid
    self._entity_scan_read_fd = read_fd
    self._entity_scan_started_at = os.time()
    pcall(function()
        require(plugin_path .. "xray_keep_awake").whileBusy("scan", function() return self._entity_scan_pid == pid end)
    end)
    log(string.format("_startEntityScanSubprocess: started pid=%s manual=%s", tostring(pid), tostring(manual)))
    pcall(function() require("device"):enableCPUCores(2) end)

    local progress_buf, last_pct = "", nil
    local function poll()
        self._entity_scan_poll_fn = nil
        if self.destroyed or not self.ui or not self.ui.document then
            self:_cancelEntityScanChild("document closed")
            return
        end
        if not self._entity_scan_pid or not self._entity_scan_started_at then
            return
        end
        if os.time() - self._entity_scan_started_at > ENTITY_SCAN_TIMEOUT then
            self:_cancelEntityScanChild("timeout")
            return
        end

        local pct
        progress_buf, pct = xray_utils:readChildProgress(ffiutil, read_fd, progress_buf)
        if pct and pct ~= last_pct then
            last_pct = pct
            if self.active_entity_scan_dialog and self.active_entity_scan_dialog.reportProgress then
                self.active_entity_scan_dialog:reportProgress(pct)
            end
        end

        local ok_done, done = pcall(ffiutil.isSubProcessDone, pid)
        if ok_done and not done then
            self._entity_scan_poll_fn = poll
            UIManager:scheduleIn(ENTITY_SCAN_POLL_INTERVAL, poll)
            return
        end

        local out = progress_buf
        if read_fd then
            local ok_r, s = pcall(ffiutil.readAllFromFD, read_fd)
            if ok_r and type(s) == "string" then out = out .. s end
        end
        self._entity_scan_pid, self._entity_scan_read_fd = nil, nil
        pcall(function() require("device"):enableCPUCores(1) end)

        local success = out:find("ok:") ~= nil
        self:_onEntityScanFinished(resolved_dir, success, manual)
    end

    self._entity_scan_poll_fn = poll
    UIManager:scheduleIn(ENTITY_SCAN_POLL_INTERVAL, poll)
    return true
end

function M:_runEntityScanInProcess(resolved_dir, settings, manual)
    local t_start = os.clock()
    log(string.format("_runEntityScanInProcess: starting (manual=%s, max_regex_len=%d)", tostring(manual), MAX_REGEX_LEN))
    local co
    local last_yield = os.clock()
    local function yield_fn(force_yield)
        if force_yield or (os.clock() - last_yield > ENTITY_SCAN_SLICE) then
            coroutine.yield()
            last_yield = os.clock()
        end
    end

    local function step()
        self._entity_inproc_step_fn = nil
        if self.destroyed or not self._entity_scan_in_progress or not self.ui or not self.ui.document then
            self._entity_scan_in_progress = nil
            self._entity_scan_manual = nil
            _closeEntityScanDialogSafely(self, false)
            _releaseEntityScanSlot(self)
            return
        end
        local ok, res = coroutine.resume(co)
        if not ok then
            log("In-process scan error: " .. tostring(res))
            self:_onEntityScanFinished(resolved_dir, false, manual)
        elseif coroutine.status(co) == "suspended" then
            self._entity_inproc_step_fn = step
            UIManager:scheduleIn(ENTITY_SCAN_STEP_DELAY, step)
        else
            local matches = res or {}
            log(string.format("_runEntityScanInProcess: completed in %.2fs", os.clock() - t_start))
            self:saveEntityCache(resolved_dir, matches, "inproc")
            self:_onEntityScanFinished(resolved_dir, true, manual)
        end
    end

    co = coroutine.create(function()
        return self:_computeEntityMatches(settings, {
            yield_fn = yield_fn,
            on_progress = function(pct)
                if self.active_entity_scan_dialog and self.active_entity_scan_dialog.reportProgress then
                    self.active_entity_scan_dialog:reportProgress(pct)
                end
            end
        })
    end)

    self._entity_inproc_step_fn = step
    UIManager:scheduleIn(ENTITY_SCAN_STEP_DELAY, step)
end

function M:scanBookForEntities(force)
    if self.destroyed or not self.ui or not self.ui.document then return end

    local settings = self.ai_helper and self.ai_helper.settings or {}
    if settings.entity_footnotes_enabled ~= true then
        self:clearEntityUnderlines()
        return
    end

    local terms, _ = _collectEntityTerms(self, settings)
    if #terms == 0 then
        log("scanBookForEntities: no terms to scan, clearing entity matches")
        self.entity_xp_matches = {}
        self.entity_matches_by_page = {}
        self._entity_box_cache_sig = nil
        return
    end

    self._entity_scan_attempted = true

    if self._entity_scan_in_progress then
        log("scanBookForEntities: scan already in progress")
        return
    end

    -- Process coordination: defer if unit scanner (subprocess or in-process) or AI helper child is active
    if (self._unit_scan_in_progress) or
       (self._unit_scan_pid and self._unit_scan_pid > 0) or
       self._gate_refine_pid or
       self._mention_scan_pid or
       (self.ai_helper and self.ai_helper._async_child_pid and self.ai_helper._async_child_pid > 0) then
        log("scanBookForEntities: active scan/AI process detected, deferring entity scan")
        UIManager:scheduleIn(5, function()
            if not self.destroyed and not self._entity_scan_in_progress then
                self:scanBookForEntities(force)
            end
        end)
        return
    end

    local sidecar = DocSettings:getSidecarDir(self.ui.document.file)
    if not sidecar then return end

    local expected_sig = _getEntitySettingsSignature(self, settings)
    if not force then
        local cache_loaded = self:loadEntityCache(sidecar, expected_sig)
        if cache_loaded then
            if not self._entity_cache_needs_refresh then
                local match_count = #(self.entity_xp_matches or {})
                if match_count > 0 then
                    log("scanBookForEntities: cache is up-to-date, skipping scan")
                    return
                end
                log("scanBookForEntities: cache has no matches, rescanning")
            end
            if not _getFFIUtil() or (xray_utils.isLowMemory and xray_utils:isLowMemory()) then
                log("scanBookForEntities: compatible legacy cache loaded, skipping background refresh (no fork or low memory)")
                return
            end
            log("scanBookForEntities: compatible legacy cache loaded, scheduling silent background refresh")
        end
    end

    -- The whole book is searched again: once done, the website gets who is named in the chapters again
    self._companion_names_stale = true

    -- Memory safety guard on Kindle hardware (device-aware threshold via xray_utils)
    if xray_utils.isLowMemory and xray_utils:isLowMemory() and not force then
        self._entity_low_mem_retries = (self._entity_low_mem_retries or 0) + 1
        if self._entity_low_mem_retries <= ENTITY_LOW_MEM_MAX_RETRIES then
            self._entity_scan_attempted = false
            log(string.format("scanBookForEntities: low memory, scheduling retry %d/%d in %ds",
                self._entity_low_mem_retries, ENTITY_LOW_MEM_MAX_RETRIES, ENTITY_LOW_MEM_RETRY_DELAY))
            UIManager:scheduleIn(ENTITY_LOW_MEM_RETRY_DELAY, function()
                if self.destroyed or not self.ui or not self.ui.document or self._entity_scan_in_progress then return end
                self:scanBookForEntities(false)
            end)
        else
            log("scanBookForEntities: low memory persisted after max retries, skipping auto scan")
        end
        return
    end

    local manual = force and true or false
    local doc = self.ui and self.ui.document
    conductor.runSlot(self, {
        task = manual and "entity_scan_manual" or "entity_scan_auto",
        priority = manual and "foreground" or "idle_bg",
        dedupe_key = (not manual) and "xray:entity_scan_auto" or nil,
        lease_s = 120,
        subprocess = true,
        document = doc,
        run = function(done)
            if self.destroyed or not self.ui or self.ui.document ~= doc or self._entity_scan_in_progress then
                done()
                return
            end
            self._entity_scan_slot_done = done
            self._entity_scan_in_progress = true
            self._entity_scan_manual = manual
            if self.ui and self.ui.doc_settings and self.ui.doc_settings.flush then
                pcall(function() self.ui.doc_settings:flush() end)
            end

            if manual then
                local progress_msg = ProgressBarDialog:new{
                    title = self.loc:t("entity_scanning_title") or "X-Ray: Entity Underlining",
                    subtitle = self.loc:t("entity_scanning_book") or "Scanning book for underlines...",
                    progress_max = 100,
                    dismissable = true,
                    refresh_time_seconds = 0.05,
                }
                local plugin_self = self
                progress_msg.dismiss_callback = function()
                    progress_msg.dismiss_callback = nil
                    if plugin_self.active_entity_scan_dialog == progress_msg then
                        plugin_self.active_entity_scan_dialog = nil
                    end
                    plugin_self:_cancelEntityScanChild("user dismissed")
                end
                self.active_entity_scan_dialog = progress_msg
                progress_msg:show()
                UIManager:forceRePaint()
            end

            if self:_startEntityScanSubprocess(sidecar, settings, manual) then
                return
            end

            if _getFFIUtil() and not manual then
                -- Fork failed at runtime on auto scan: skip silently without blocking UI
                log("scanBookForEntities: subprocess fork failed, deferring auto scan")
                self._entity_scan_in_progress = nil
                self._entity_scan_manual = nil
                _releaseEntityScanSlot(self)
                return
            end

            self:_runEntityScanInProcess(sidecar, settings, manual)
        end,
        cancel = function()
            self:_cancelEntityScanChild("conductor cancelled")
        end,
        on_rejected = function(reason)
            log("scanBookForEntities: deferred by Conductor (" .. tostring(reason) .. ")")
            if not manual and reason == "low_memory" then
                self._entity_scan_attempted = false
            end
        end,
    })
end

-- ===== Box Resolution & Dynamic Visibility =====

local function _getEntityCacheSig(self, forced_page)
    local doc = self.ui and self.ui.document
    if not doc then return "" end
    local page = tonumber(forced_page) or _getCurrentPage(self)
    local pos = ""
    if doc.getCurrentPos then
        pcall(function() pos = doc:getCurrentPos() end)
    end
    local hash = ""
    if doc.getDocumentRenderingHash then
        pcall(function() hash = doc:getDocumentRenderingHash(true) end)
    end
    local sw = Screen:getWidth()
    local sh = Screen:getHeight()
    return table.concat({ tostring(page), tostring(pos), tostring(hash), tostring(sw), tostring(sh) }, "|")
end

local function _bareName(text)
    local clean = _normalize(text or "")
    if clean == "" or clean:find("%s") then return nil end
    return clean
end

local function _sameTitle(a, b)
    if not a or not b or a == "" or b == "" then return false end
    return tostring(a):lower() == tostring(b):lower()
end

-- lone word -> who can be called so: { { entity, category }, ... }. Taking the names of everybody
-- apart for each name of each page was most of the time a page turn took. Made again when somebody
-- is added, renamed, or gets another name; it grows with the people of the book, not its pages.
function M:_bareNameClaims(bare)
    local lists = { self.characters or {}, self.historical_figures or {} }
    local people, letters = 0, 0
    for _, list in ipairs(lists) do
        for _, entity in ipairs(list) do
            people = people + 1
            letters = letters + #tostring(entity.name or "")
            local aliases = entity.aliases
            if type(aliases) == "table" then
                for i = 1, #aliases do letters = letters + 100 + #tostring(aliases[i]) end
            end
        end
    end
    local index = self._bare_name_index
    if not index or index.people ~= people or index.letters ~= letters
        or index.characters ~= self.characters or index.figures ~= self.historical_figures then
        index = { people = people, letters = letters, characters = self.characters, figures = self.historical_figures, words = {} }
        for i, list in ipairs(lists) do
            for _, entity in ipairs(list) do
                local claim
                local function add(word)
                    word = word:lower()
                    if word == "" or word:find("%s") then return end
                    claim = claim or { entity = entity, category = i == 1 and "character" or "historical_figure" }
                    local claims = index.words[word]
                    if not claims then
                        index.words[word] = { claim }
                    elseif claims[#claims] ~= claim then
                        claims[#claims + 1] = claim
                    end
                end
                local function add_name(name)
                    if type(name) ~= "string" then return end
                    add(_normalize(name))
                    for _, part in ipairs(_derivePersonSubNames(name)) do add(part) end
                end
                add_name(entity.name)
                if type(entity.aliases) == "table" then for _, alias in ipairs(entity.aliases) do add_name(alias) end end
            end
        end
        self._bare_name_index = index
    end
    return index.words[bare:lower()] or {}
end

function M:personAppearsInChapter(entity, chapter, page)
    if type(entity) ~= "table" then return false end
    chapter = tonumber(chapter)
    local title = nil
    if chapter and self.titleForNarrativeChapter then
        title = self:titleForNarrativeChapter(chapter)
    end
    local start_page, end_page = nil, nil
    if chapter and self.getChapterPageBounds then
        start_page, end_page = self:getChapterPageBounds(chapter)
    end
    local function page_in_chapter(value)
        local n = tonumber(value)
        return n and start_page and end_page and n >= start_page and n <= end_page
    end
    for _, state in ipairs(entity.states or {}) do
        if _sameTitle(state.chapter_title, title) or page_in_chapter(state.page_hint) or page_in_chapter(state.ch_start_page) then
            return true
        end
    end
    for _, item in ipairs(entity.history or {}) do
        if _sameTitle(item.chapter, title) or page_in_chapter(item.page) or page_in_chapter(item.page_hint) then
            return true
        end
    end
    return false
end

-- One bare given name, resolved for this page: the one rule for the underlines, for a tap, and for
-- the people of the page sent to the website. The reader's own choice comes first, then the only
-- one who can be meant here, then the one a reader would understand (personBehindName).
-- ambiguous means several people still fit.
local SPOKEN_OF_OFTEN = 5

function M:resolveBarePersonMatch(text, page, start_xp)
    local bare = _bareName(text)
    if not bare then return nil, false end
    if self.mentionBindingFor then
        local bound = self:mentionBindingFor(bare, { page = page, start_xp = start_xp })
        if bound and bound.item then return bound.item, false, bound.item_type or "character" end
    end
    local blocked = {}
    if self.mentionBlockedNames then
        blocked = self:mentionBlockedNames(bare, { page = page, start_xp = start_xp }) or {}
    end
    -- The same name comes back many times on a page, and this walks every person of the book
    local cache, plain = self._bare_claims, next(blocked) == nil
    if not cache or cache.characters ~= self.characters or cache.count ~= #(self.characters or {})
        or os.time() - cache.at > 5 then
        cache = { characters = self.characters, count = #(self.characters or {}), at = os.time(), names = {} }
        self._bare_claims = cache
    end
    local place = tostring(page) .. "|" .. bare
    -- `only`: the one of them who has something written for this chapter. That may be a line said in
    -- passing, so the text must not point to somebody else.
    local function several(list, only)
        local bearers, category_of = {}, {}
        for _, claim in ipairs(list) do
            table.insert(bearers, claim.entity)
            category_of[claim.entity] = claim.category
        end
        local meant, named_here, counts
        if self.personBehindName then meant, named_here, counts = self:personBehindName(bare, page, start_xp, bearers) end
        if only and meant ~= only and not named_here then
            -- Somebody never named in full is the one a book calls by the first name alone, unless
            -- it has spoken of another one again and again
            local own = counts and counts[only] or 0
            for _, count in pairs(counts or {}) do
                if count >= (own > 0 and 2 * own or SPOKEN_OF_OFTEN) then return nil, true end
            end
            meant = only
        end
        if meant then return meant, false, category_of[meant] end
        return nil, true
    end
    local known = plain and cache.names[place]
    if known then
        if known.several then return several(known.several, known.only) end
        return known.entity, false, known.category
    end
    local function remember(answer)
        if plain then cache.names[place] = answer end
        if answer.several then return several(answer.several, answer.only) end
        return answer.entity, false, answer.category
    end
    local claimants = {}
    for _, claim in ipairs(self:_bareNameClaims(bare)) do
        local name = claim.entity.name
        -- What the reader knows where they are, whatever the page of the name: one position for all
        -- the checks of a page, else the answers already given are thrown away each time
        if name and not blocked[tostring(name):lower()]
            and (not self.isEntityVisibleAtCurrentPosition or self:isEntityVisibleAtCurrentPosition(claim.entity)) then
            table.insert(claimants, claim)
        end
    end
    if #claimants == 0 then return remember({}) end

    local chapter = self.getCurrentChapterIndex and self:getCurrentChapterIndex(page) or nil
    local in_chapter = {}
    for _, claim in ipairs(claimants) do
        if self:personAppearsInChapter(claim.entity, chapter, page) then
            table.insert(in_chapter, claim)
        end
    end
    if #in_chapter == 1 and #claimants > 1 then
        return remember({ several = claimants, only = in_chapter[1].entity })
    elseif #in_chapter == 1 then
        return remember({ entity = in_chapter[1].entity, category = in_chapter[1].category })
    end
    if #in_chapter == 0 and #claimants == 1 then
        return remember({ entity = claimants[1].entity, category = claimants[1].category })
    end
    return remember({ several = claimants })
end

function M:_isEntityAllowedByVisibility(entity, category, matched_text)
    if not entity then return false end
    matched_text = xray_utils.foldApostrophes(matched_text)
    -- 1. Check if category is enabled in settings
    local settings = self.ai_helper and self.ai_helper.settings or {}
    if category == "character" and settings.entity_cat_characters == false then return false end
    if category == "historical_figure" and settings.entity_cat_historical_figures == false then return false end
    if category == "location" and settings.entity_cat_locations == false then return false end
    if category == "term" and settings.entity_cat_terms == false then return false end

    -- 2. Progressive Spoiler & Horizon Gate
    local spoiler_setting = settings.spoiler_setting or "spoiler_free"
    if spoiler_setting ~= "full_book" then
        if self.isEntityVisibleAtCurrentPosition and not self:isEntityVisibleAtCurrentPosition(entity) then
            return false
        end
        if matched_text and self.isNameValidHere and (entity.name_history or entity.alias_hidden_from) then
            if not self:isNameValidHere(entity, matched_text) then return false end
        end
        if matched_text and self.getUnlockedAliases and entity.alias_visible_from and next(entity.alias_visible_from) then
            local n_match = matched_text:lower()
            if entity.alias_visible_from[n_match] then
                local unlocked_aliases = self:getUnlockedAliases(entity)
                local is_alias_unlocked = false
                for _, a in ipairs(unlocked_aliases) do
                    if a:lower() == n_match then
                        is_alias_unlocked = true
                        break
                    end
                end
                if not is_alias_unlocked then
                    return false
                end
            end
        end
    end

    -- 3. Anthology Mode Scoping
    if self.isAnthologyMode and self:isAnthologyMode() then
        if self.isEntityInCurrentStory and not self:isEntityInCurrentStory(entity) then
            return false
        end
    end

    return true
end

-- The bottom sheet sets _details_sheet_open, but only its onCloseWidget clears it.
-- If a close/freeze skipped that, the flag sticks and pauses underline painting
-- forever. Clear it here when it is set but no dialog is actually open.
local function clear_stale_details_flag(self)
    if self._details_sheet_open and not self.active_details_dialog then
        self._details_sheet_open = false
        self._underline_pause_logged = nil
        log("EntityScanner: cleared stale _details_sheet_open flag (no active dialog); resuming underline painting")
    end
end

local RESOLVE_SLICE = 0.06 -- seconds of work before the page is shown without waiting any longer

function M:_resolveEntityHighlightBoxes(forced_page)
    local t_resolve_start = os.clock()
    clear_stale_details_flag(self)
    if self.destroyed or not self.ui or not self.ui.document then
        self.entity_boxes = {}
        return
    end

    if self._details_sheet_open then
        self._entity_resolve_gen = (self._entity_resolve_gen or 0) + 1
        self._entity_resolving = false
        self.entity_boxes = {}
        self._entity_boxes_page = nil
        self._entity_boxes_count = 0
        self._entity_box_cache_sig = nil
        if not self._underline_pause_logged then
            self._underline_pause_logged = true
            log("EntityScanner: underline resolution paused while details sheet is open")
        end
        return
    end

    local current_page = tonumber(forced_page) or _getCurrentPage(self)
    local sig = _getEntityCacheSig(self, current_page)
    if self._entity_box_cache_sig == sig and self.entity_boxes then
        local cached_count = #self.entity_boxes
        local pending = self.entity_xp_matches and #self.entity_xp_matches > 0 and cached_count == 0
        if not pending and not self._entity_bucket_rebuilding then
            return
        end
    end
    if self._entity_resolving and self._entity_resolve_page == current_page
        and self._entity_resolve_sig == sig then
        return
    end
    if self._entity_empty_sig == sig and self._entity_empty_page == current_page
        and (os.time() - (self._entity_empty_ts or 0)) < 3 then
        self.entity_boxes = {}
        return
    end

    local doc = self.ui.document
    if not self.entity_xp_matches or #self.entity_xp_matches == 0 then
        self.entity_boxes = {}
        self._entity_box_cache_sig = sig
        return
    end

    local settings = self.ai_helper and self.ai_helper.settings or {}
    -- A layout change used to remap every underline in the book. The page only
    -- draws the current chapter, so refresh that chapter and leave the rest.
    if self._refreshVisibleChapterEntityPages then
        self:_refreshVisibleChapterEntityPages(current_page)
    end

    -- Page window: resolve only matches near current page
    local matches_to_resolve = {}
    local by_page = self.entity_matches_by_page or {}
    local has_buckets = next(by_page) ~= nil
    local has_xp_page_api = type(doc.getPageFromXPointer) == "function"
    if has_buckets or has_xp_page_api then
        local view = self.ui.view
        if has_xp_page_api and view and view.view_mode == "page" then
            -- Only what is on the screen: one page or two, and a name that began on the page before
            local ok_count, shown = pcall(function() return tonumber(doc:getVisiblePageCount()) end)
            local last_page = current_page + math.max(1, ok_count and shown or 1) - 1
            local page_of = self:livePagesOfMatches()
            for pg = current_page - 1, last_page do
                for _, m in ipairs(by_page[pg] or {}) do
                    local at = page_of(m)
                    if at and at >= current_page and at <= last_page then
                        table.insert(matches_to_resolve, m)
                    elseif at == current_page - 1 and m.end_xp then
                        local ok_end, ends = pcall(doc.getPageFromXPointer, doc, m.end_xp)
                        if ok_end and tonumber(ends) and ends >= current_page then table.insert(matches_to_resolve, m) end
                    end
                end
            end
        else
            for pg = current_page - 1, current_page + 1 do
                for _, m in ipairs(by_page[pg] or {}) do table.insert(matches_to_resolve, m) end
            end
        end
        matches_to_resolve = ReaderWords.filter(self, matches_to_resolve)
        if #matches_to_resolve == 0 and self.entity_xp_matches and #self.entity_xp_matches > 0 then
            -- A page with no underline is normal. Walking every xpointer here
            -- blocked the page turn. Hash changes already schedule a sliced rebuild.
            self.entity_boxes = {}
            self._entity_box_cache_sig = sig
            return
        end
        if #matches_to_resolve == 0 then
            self.entity_boxes = {}
            self._entity_box_cache_sig = sig
            return
        end
    else
        matches_to_resolve = ReaderWords.filter(self, self.entity_xp_matches)
    end

    local groups = {}
    local resolve_stats = { total = #matches_to_resolve, entity = 0, boxes = 0, visible = 0,
        lookups = 0, lookup_ms = 0, box_ms = 0, max_lookup_ms = 0 }
    local resolve_idx = 1
    local resolve_gen = (self._entity_resolve_gen or 0) + 1
    self._entity_resolve_gen = resolve_gen
    self._entity_resolving = true
    self._entity_resolve_late = nil
    self._entity_resolve_page = current_page
    self._entity_resolve_sig = sig

    local function finalize_resolution()
        if self._entity_resolve_gen ~= resolve_gen then return end
        table.sort(groups, function(a, b)
            if a.sort_y ~= b.sort_y then return a.sort_y < b.sort_y end
            if a.sort_x ~= b.sort_x then return a.sort_x < b.sort_x end
            return (a.matched_len or 0) > (b.matched_len or 0)
        end)

        local mention_mode = settings.entity_mention_mode or "all"
        local seen = {}
        local resolved = {}
        for _, group in ipairs(groups) do
            local suppressed = false
            for _, other in ipairs(resolved) do
                if (other.start_xp ~= group.start_xp or other.end_xp ~= group.end_xp)
                    and #(other.matched_text or "") > (group.matched_len or 0) then
                    for _, gbox in ipairs(group.boxes) do
                        if gbox.x < other.x + other.w and other.x < gbox.x + gbox.w
                            and gbox.y < other.y + other.h and other.y < gbox.y + gbox.h then
                            suppressed = true
                            break
                        end
                    end
                end
                if suppressed then break end
            end
            if not suppressed and (mention_mode ~= "first" or not seen[group.key]) then
                seen[group.key] = true
                for _, box in ipairs(group.boxes) do
                    table.insert(resolved, box)
                end
            end
        end

        if #resolved == 0 and self.entity_xp_matches and #self.entity_xp_matches > 0 then
            local stash = self._entity_underline_page_stash and self._entity_underline_page_stash[current_page]
            if stash and #stash > 0 then
                resolved = stash
            end
        elseif #resolved > 0 then
            self._entity_underline_page_stash = { [current_page] = resolved }
        end

        local had_boxes = self.entity_boxes and #self.entity_boxes > 0
        self.entity_boxes = resolved
        self._entity_boxes_page = #resolved > 0 and current_page or nil
        self._entity_boxes_count = #resolved
        if self._entity_resolve_late then
            -- The page is on the screen already: refresh only where the underlines go
            self._entity_resolve_late = nil
            if #resolved > 0 and self.ui and self.ui.view then
                local x0, y0, x1, y1 = math.huge, math.huge, 0, 0
                for _, box in ipairs(resolved) do
                    x0, y0 = math.min(x0, box.x), math.min(y0, box.y)
                    x1, y1 = math.max(x1, box.x + box.w), math.max(y1, box.y + box.h)
                end
                local margin = Screen:scaleBySize(6)
                local Geom = require("ui/geometry")
                UIManager:setDirty(self.ui.view.dialog or self.ui, function()
                    return "ui", Geom:new{ x = math.max(0, x0 - margin), y = math.max(0, y0 - margin),
                        w = x1 - x0 + 2 * margin, h = y1 - y0 + 2 * margin }
                end)
            end
        elseif not self._entity_painting and (#resolved > 0 or had_boxes) then
            UIManager:setDirty(nil, "ui")
        end -- inside a paint they are drawn right away, with the page itself
        if #resolved > 0 or not self.entity_xp_matches or #self.entity_xp_matches == 0 then
            self._entity_box_cache_sig = sig
            self._entity_empty_sig = nil
        else
            self._entity_box_cache_sig = nil
            self._entity_empty_sig = sig
            self._entity_empty_page = current_page
            self._entity_empty_ts = os.time()
        end
        self._entity_resolving = false
        log(string.format("_resolveEntityHighlightBoxes: page=%s, candidates=%d, resolved_boxes=%d, entity=%d boxes=%d visible=%d, lookup_ms=%.1f box_ms=%.1f lookups=%d max_lookup_ms=%.2f total_ms=%.1f",
            tostring(current_page), #matches_to_resolve, #resolved, resolve_stats.entity, resolve_stats.boxes, resolve_stats.visible,
            resolve_stats.lookup_ms * 1000, resolve_stats.box_ms * 1000, resolve_stats.lookups, resolve_stats.max_lookup_ms * 1000,
            (os.clock() - t_resolve_start) * 1000))
    end

    local resolve_step
    resolve_step = function()
        if self.destroyed then
            self._entity_resolving = false
            return
        end
        if self._entity_resolve_gen ~= resolve_gen then return end
        local t0 = os.clock()
        while resolve_idx <= #matches_to_resolve do
            -- The page does not wait: what is not ready in time comes just after it
            if self._entity_painting or self._entity_resolve_late then
                if os.clock() - t0 > RESOLVE_SLICE and UIManager.scheduleIn then
                    self._entity_resolve_late = true
                    UIManager:scheduleIn(0.01, resolve_step)
                    return
                end
            end
            local match = matches_to_resolve[resolve_idx]
            local t_lookup = os.clock()
            local entity = self:_findEntityByNameAndCategory(match.entity_name, match.category)
            if not entity and match.matched_text and match.matched_text ~= match.entity_name then
                entity = self:_findEntityByNameAndCategory(match.matched_text, match.category)
            end
            resolve_stats.lookup_ms = resolve_stats.lookup_ms + (os.clock() - t_lookup)
            resolve_stats.lookups = resolve_stats.lookups + 1
            resolve_stats.max_lookup_ms = math.max(resolve_stats.max_lookup_ms, os.clock() - t_lookup)
            if entity then resolve_stats.entity = resolve_stats.entity + 1 end
            local box_category = match.category
            local box_name = match.entity_name
            local bare = match.matched_text and not tostring(match.matched_text):find("%s")
            if bare and (match.category == "character" or match.category == "historical_figure") then
                local owner, ambiguous, owner_category = self:resolveBarePersonMatch(
                    match.matched_text, match.page or current_page, match.start_xp)
                if ambiguous then
                    entity = nil
                elseif owner then
                    entity = owner
                    box_category = owner_category or box_category
                    box_name = owner.name
                end
            end
            if entity and self:_isEntityAllowedByVisibility(entity, box_category, match.matched_text) then
                resolve_stats.visible = resolve_stats.visible + 1
                local t_box = os.clock()
                local ok, boxes = pcall(doc.getScreenBoxesFromPositions, doc, match.start_xp, match.end_xp, true)
                resolve_stats.box_ms = resolve_stats.box_ms + (os.clock() - t_box)
                if ok and boxes and #boxes > 0 then
                    resolve_stats.boxes = resolve_stats.boxes + 1
                    local group_boxes = {}
                    local top_y, top_x = nil, nil
                    for _, box in ipairs(boxes) do
                        table.insert(group_boxes, {
                            x = box.x,
                            y = box.y,
                            w = box.w,
                            h = box.h,
                            matched_text = match.matched_text,
                            category = box_category,
                            entity_name = box_name,
                            start_xp = match.start_xp,
                            end_xp = match.end_xp,
                        })
                        if not top_y or box.y < top_y or (box.y == top_y and box.x < top_x) then
                            top_y, top_x = box.y, box.x
                        end
                    end
                    table.insert(groups, {
                        key = (box_category or "") .. "|" .. (box_name or ""),
                        sort_y = top_y or 0,
                        sort_x = top_x or 0,
                        matched_len = #(match.matched_text or ""),
                        start_xp = match.start_xp,
                        end_xp = match.end_xp,
                        boxes = group_boxes,
                    })
                end
            end
            resolve_idx = resolve_idx + 1
        end
        if self._entity_resolve_gen ~= resolve_gen then return end
        finalize_resolution()
    end

    resolve_step()
end

function M:_clearWrongEntityMention(selected, rejected_names, page, opts)
    if not self.entity_xp_matches or selected == "" then return end
    opts = opts or {}
    local function is_rejected(name)
        for _, rejected in ipairs(rejected_names or {}) do
            if tostring(rejected or ""):lower() == tostring(name or ""):lower() then return true end
        end
        return false
    end
    page = tonumber(page)
    local want = tostring(selected):lower()
    local start_xp = opts.start_xp
    local kept = {}
  local dropped = false
    for _, match in ipairs(self.entity_xp_matches) do
        local text_ok = tostring(match.matched_text or ""):lower() == want
        local page_ok = not page or tonumber(match.page) == page
        local xp_ok = not start_xp or start_xp == "" or match.start_xp == start_xp
        if text_ok and page_ok and xp_ok and is_rejected(match.entity_name) then
            dropped = true
        else
            table.insert(kept, match)
        end
    end
    if not dropped then return end
    self.entity_xp_matches = kept
    self:_rebuildEntityPageBuckets(true)
    self._entity_box_cache_sig = nil
    local sidecar = self.ui and self.ui.document and DocSettings:getSidecarDir(self.ui.document.file)
    if sidecar then
        local settings = self.ai_helper and self.ai_helper.settings or {}
        self:saveEntityCache(sidecar, self.entity_xp_matches, nil, _getEntitySettingsSignature(self, settings))
    end
end

function M:_retargetEntityMentionOnPage(selected, entity_name, page, opts, category)
    if not self.entity_xp_matches or selected == "" or entity_name == "" then return end
    page = tonumber(page)
    local want = tostring(selected):lower()
    local start_xp = opts and opts.start_xp
    local changed = false
    for _, match in ipairs(self.entity_xp_matches) do
        local text_ok = tostring(match.matched_text or ""):lower() == want
        local page_ok = not page or tonumber(match.page) == page
        local xp_ok = not start_xp or start_xp == "" or match.start_xp == start_xp
        if text_ok and page_ok and xp_ok then
            match.entity_name = entity_name
            match.category = category or match.category or "character"
            changed = true
        end
    end
    if not changed then return end
    self:_rebuildEntityPageBuckets(true)
    self._entity_box_cache_sig = nil
    local sidecar = self.ui and self.ui.document and DocSettings:getSidecarDir(self.ui.document.file)
    if sidecar then
        local settings = self.ai_helper and self.ai_helper.settings or {}
        local expected_sig = _getEntitySettingsSignature(self, settings)
        self:saveEntityCache(sidecar, self.entity_xp_matches, nil, expected_sig)
    end
end

-- selected: a name of this entry as the reader selected it in the text, whatever its capitals
function M:addEntityToUnderlines(entity, category, selected)
    if self.destroyed or not self.ui or not self.ui.document then return end
    if not entity or not entity.name or entity.name == "" then return end

    local settings = self.ai_helper and self.ai_helper.settings or {}
    if settings.entity_footnotes_enabled ~= true then return end

    -- Check if this category is enabled in settings
    local cat_enabled = true
    if category == "character" and settings.entity_cat_characters == false then cat_enabled = false
    elseif category == "historical_figure" and settings.entity_cat_historical_figures == false then cat_enabled = false
    elseif category == "location" and settings.entity_cat_locations == false then cat_enabled = false
    elseif category == "term" and settings.entity_cat_terms == false then cat_enabled = false
    end
    if not cat_enabled then return end

    -- If no matches exist yet, trigger full scan
    if not self.entity_xp_matches then
        if self.scanBookForEntities then
            self:scanBookForEntities()
        end
        return
    end

    local doc = self.ui.document

    -- Collect all name/alias variants for this entity
    local names = { entity.name }
    if entity.aliases and type(entity.aliases) == "table" then
        for _, a in ipairs(entity.aliases) do
            if type(a) == "string" and a ~= "" then
                table.insert(names, a)
            end
        end
    end

    local is_person = (category == "character" or category == "historical_figure")
    if is_person then
        local sub_names = _derivePersonSubNames(entity.name)
        for _, a in ipairs(entity.aliases or {}) do
            for _, sn in ipairs(_derivePersonSubNames(a)) do
                table.insert(sub_names, sn)
            end
        end
        for _, cand in ipairs(sub_names) do
            local cand_low = cand:lower()
            local conflict = false
            local check_lists = { self.characters, self.historical_figures }
            for _, list in ipairs(check_lists) do
                if list then
                    for _, other in ipairs(list) do
                        if other ~= entity then
                            if (other.name and other.name:lower() == cand_low) then
                                conflict = true
                                break
                            end
                            for _, oa in ipairs(other.aliases or {}) do
                                if oa:lower() == cand_low then
                                    conflict = true
                                    break
                                end
                            end
                        end
                    end
                end
                if conflict then break end
            end
            if not conflict then
                table.insert(names, cand)
            end
        end
    end

    local terms = {}
    local seen_terms = {}
    local function add_term(t)
        if t and #t >= MIN_TERM_LEN and not seen_terms[t] then
            seen_terms[t] = true
            table.insert(terms, t)
        end
    end

    for _, n in ipairs(names) do
        local clean = xray_utils.foldApostrophes(_normalize(n))
        if #clean >= MIN_TERM_LEN then
            add_term(clean)
            local upper = clean:upper()
            if upper ~= clean then
                add_term(upper)
            end
            local title = clean:gsub("(%a)([%w_']*)", function(first, rest)
                return first:upper() .. rest
            end)
            if title ~= clean and title ~= upper then
                add_term(title)
            end
            if category == "term" then
                for _, variant in ipairs(_lowerCaseTermVariants(clean)) do add_term(variant) end
            elseif is_person then
                add_term(_lowerCaseTitleVariant(clean))
            end
        end
    end

    if selected then add_term(xray_utils.foldApostrophes(_normalize(selected))) end

    if #terms == 0 then return end

    if category == "character" or category == "historical_figure" then
        terms.bare = {}
        for _, term in ipairs(terms) do if not term:find("%s") then terms.bare[term] = true end end
    end
    local patterns = _buildChunks(terms, nil, _canLookAhead(doc))
    -- Looking through a whole book takes seconds, and the reader is waiting for the sheet
    if self:_findInBackground(function() return self:_findEntityHits(patterns, entity.name, category) end,
        function(hits) self:_addEntityHits(entity, hits) end) then return end
    self:_addEntityHits(entity, self:_findEntityHits(patterns, entity.name, category))
end

-- find() in a process of its own, then done(hits) here. False when that is not possible.
local finds = 0
function M:_findInBackground(find, done)
    local ffiutil = _getFFIUtil()
    if not ffiutil or not ffiutil.runInSubProcess or not ffiutil.isSubProcessDone then return false end
    finds = finds + 1
    local file = require("datastorage"):getSettingsDir() .. "/xray/found_" .. finds .. ".tsv"
    os.remove(file)
    local document = self.ui.document
    local pid = ffiutil.runInSubProcess(function()
        XRayLogger._buf, XRayLogger._buf_count = {}, 0
        pcall(function() document:setCallback() end)
        local ok, hits = pcall(find)
        local out = ok and io.open(file .. ".tmp", "w")
        if not out then return end
        for _, hit in ipairs(hits) do
            out:write(table.concat({ hit.start_xp, hit.end_xp, tostring(hit.page or ""), hit.category, hit.entity_name, hit.matched_text }, "\t"), "\n")
        end
        out:close()
        os.rename(file .. ".tmp", file)
    end)
    if not pid then return false end
    local running, started = true, os.time()
    pcall(function() require(plugin_path .. "xray_keep_awake").whileBusy("find", function() return running end, 60) end)
    local function poll()
        local over = ffiutil.isSubProcessDone(pid)
        if not over and os.time() - started < 60 then
            UIManager:scheduleIn(ENTITY_SCAN_POLL_INTERVAL, poll)
            return
        end
        running = false
        local input = io.open(file, "r")
        local hits = {}
        for line in input and input:lines() or function() end do
            local start_xp, end_xp, page, category, name, text = line:match("^([^\t]*)\t([^\t]*)\t(%d*)\t([^\t]*)\t([^\t]*)\t(.*)$")
            if start_xp then
                hits[#hits + 1] = { start_xp = start_xp, end_xp = end_xp, page = tonumber(page), category = category, entity_name = name, matched_text = text }
            end
        end
        if input then input:close() end
        os.remove(file)
        if self.destroyed or not self.ui or self.ui.document ~= document then return end
        if not over then
            pcall(ffiutil.terminateSubProcess, pid)
        elseif not input then
            log("background search failed, searching here")
            hits = find()
        end
        done(hits)
    end
    UIManager:scheduleIn(ENTITY_SCAN_POLL_INTERVAL, poll)
    return true
end

function M:_findEntityHits(patterns, entity_name, category)
    local doc = self.ui.document
    local new_hits = {}
    for _, pattern in ipairs(patterns) do
        local ok, chunk_hits = pcall(function()
            return doc:findAllText(pattern, false, 0, 50000, true, 1)
        end)
        if ok and chunk_hits and type(chunk_hits) == "table" then
            for _, hit in ipairs(chunk_hits) do
                local start_xp = hit.start or hit.start0
                local end_xp = hit["end"]
                local raw_text = hit.matched_text or hit.text
                if start_xp and end_xp and raw_text then
                    local matched_text = _normalize(raw_text)
                    if _isWholeWordHit(hit) and not _isPartOfCompound(doc, { category = category, matched_text = matched_text, start_xp = start_xp, end_xp = end_xp }) then
                        local page = nil
                        if doc.getPageFromXPointer then
                            local ok_p, pg = pcall(doc.getPageFromXPointer, doc, start_xp)
                            if ok_p and pg then page = pg end
                        end
                        table.insert(new_hits, {
                            start_xp = start_xp,
                            end_xp = end_xp,
                            matched_text = matched_text,
                            category = category,
                            entity_name = entity_name,
                            page = page,
                        })
                    end
                end
            end
        end
    end
    return new_hits
end

function M:_addEntityHits(entity, new_hits)
    if self.destroyed or not self.ui or not self.ui.document or not self.entity_xp_matches then return end
    local doc = self.ui.document
    local settings = self.ai_helper and self.ai_helper.settings or {}

    if #new_hits == 0 then return end

    -- The same words can already belong to somebody the reader has not met: that entry is not
    -- drawn, and would keep the new one from being drawn too.
    local taken = {}
    for _, m in ipairs(new_hits) do taken[tostring(m.start_xp) .. "|" .. tostring(m.end_xp)] = true end
    local combined = {}
    for _, m in ipairs(self.entity_xp_matches or {}) do
        local owner = taken[tostring(m.start_xp) .. "|" .. tostring(m.end_xp)] and m.entity_name ~= entity.name
            and self._findEntityByNameAndCategory and self:_findEntityByNameAndCategory(m.entity_name, m.category)
        if not owner or self:_isEntityAllowedByVisibility(owner, m.category, m.matched_text) then
            table.insert(combined, m)
        end
    end
    for _, m in ipairs(new_hits) do
        table.insert(combined, m)
    end
    self.entity_xp_matches = _deduplicateEntityHits(combined)
    self:_rebuildEntityPageBuckets(true)

    -- Invalidate bounding box cache so current page immediately recalculates
    self._entity_box_cache_sig = nil
    self:_resolveEntityHighlightBoxes()

    -- Save updated cache to disk with updated signature
    local sidecar = DocSettings:getSidecarDir(doc.file)
    if sidecar then
        local expected_sig = _getEntitySettingsSignature(self, settings)
        self:saveEntityCache(sidecar, self.entity_xp_matches, nil, expected_sig)
    end

    -- Refresh view
    if self.ui and self.ui.view then
        if self.ui.view.dialog then
            UIManager:setDirty(self.ui.view.dialog, "ui")
        end
        UIManager:setDirty(nil, "ui")
    end
    log(string.format("addEntityToUnderlines: added matches for '%s'", entity.name))
    if self.companionNamesChanged then pcall(function() self:companionNamesChanged() end) end
end

-- ===== Overlay Underline Drawing =====

function M:stashEntityUnderlineBoxes()
    local page = _getCurrentPage(self)
    if self.entity_boxes and #self.entity_boxes > 0 and page then
        self._entity_underline_page_stash = { [page] = self.entity_boxes }
    end
end

function M:refreshEntityUnderlinesAfterSheet()
    if self.destroyed or not self.ui or not self.ui.document then return end
    self._underline_pause_logged = nil
    local page = tonumber(_getCurrentPage(self))
    self._entity_box_cache_sig = nil
    if self.entity_xp_matches and #self.entity_xp_matches > 0 then
        self:_rebuildEntityPageBucketForPage(page)
    else
        local sidecar = DocSettings:getSidecarDir(self.ui.document.file)
        if sidecar and self.loadEntityCache then
            pcall(function() self:loadEntityCache(sidecar) end)
        end
    end
    local UIManager = require("ui/uimanager")
    UIManager:nextTick(function()
        if self.destroyed or not self.ui or not self.ui.document then return end
        self._entity_box_cache_sig = nil
        if self.ui.view and self.ui.view.dialog then
            UIManager:setDirty(self.ui.view.dialog, "ui")
        end
        UIManager:setDirty(nil, "ui")
        if page then
            self:_resolveEntityHighlightBoxes(page)
        end
    end)
end

-- Remove the underlines of one deleted entry without scanning the book again.
-- Returns false when there is nothing loaded to filter, so the caller rescans.
function M:dropEntityUnderlines(entity, category)
    if not self.entity_xp_matches or #self.entity_xp_matches == 0 or self._entity_scan_in_progress then return false end
    local kinds = { characters = "character", historical_figures = "historical_figure", locations = "location", terms = "term" }
    local kind, name = kinds[category], tostring(entity and entity.name or ""):lower()
    if not kind or name == "" then return false end
    local kept = {}
    for _, match in ipairs(self.entity_xp_matches) do
        if match.category ~= kind or tostring(match.entity_name or ""):lower() ~= name then
            table.insert(kept, match)
        end
    end
    self.entity_xp_matches = kept
    self._entity_underline_page_stash = nil
    self:_rebuildEntityPageBuckets(true)
    self.entity_boxes = nil
    local sidecar = self.ui and self.ui.document and DocSettings:getSidecarDir(self.ui.document.file)
    if sidecar then
        local settings = self.ai_helper and self.ai_helper.settings or {}
        local signature = _getEntitySettingsSignature(self, settings)
        self:saveEntityCache(sidecar, kept, nil, signature)
        self._entity_cache_sig = nil -- read the saved file again next time
    end
    UIManager:setDirty(nil, "ui")
    return true
end

-- One name taken away from an entry: its other names stay underlined. `word` as made by key_of
function M:dropWordUnderlines(word, entity_name, group, key_of)
    if not self.entity_xp_matches then return end
    local kinds = group == "person" and { character = true, historical_figure = true } or { [group] = true }
    local kept = {}
    for _, match in ipairs(self.entity_xp_matches) do
        if not (kinds[match.category] and match.entity_name == entity_name and key_of(match.matched_text) == word) then table.insert(kept, match) end
    end
    self.entity_xp_matches = kept
    self:_rebuildEntityPageBuckets(true)
    local sidecar = self.ui and self.ui.document and DocSettings:getSidecarDir(self.ui.document.file)
    if sidecar then
        local settings = self.ai_helper and self.ai_helper.settings or {}
        self:saveEntityCache(sidecar, kept, nil, _getEntitySettingsSignature(self, settings))
        self._entity_cache_sig = nil -- read the saved file again next time
    end
end

function M:clearEntityUnderlines()
    if self.entity_xp_matches then self._companion_names_stale = true end
    self.entity_boxes = nil
    self.entity_xp_matches = nil
    self.entity_matches_by_page = nil
    self._entity_box_cache_sig = nil
    self._entity_underline_page_stash = nil
    -- Everything made to answer quickly goes with them
    for _, key in ipairs({ "_bare_name_index", "_bare_claims", "_full_names", "_first_pages", "_known_on_page", "_visibility_cache",
        "_visibility_cache_key", "_live_pages", "_entity_name_index" }) do self[key] = nil end
    if self.ui and self.ui.view and self.ui.view.dialog then
        UIManager:setDirty(self.ui.view.dialog, "ui")
    end
end

function M:mountEntityUnderlineOverlay()
    local view = self.ui and self.ui.view
    if not view then return end

    local plugin = self
    if view.registerViewModule then
        view:registerViewModule("xray_entity_underlines", {
            paintTo = function(_this, bb, _x, _y)
                if plugin.destroyed or not plugin.ui or not plugin.ui.document then return end
                local ok, err = pcall(function() plugin:_drawEntityUnderlines(bb) end)
                if not ok then
                    log("Entity draw error: " .. tostring(err))
                end
            end
        })
        log("mountEntityUnderlineOverlay: registered view module xray_entity_underlines")
        return
    end

    if self._entity_paintTo_wrapped then return end
    local orig = view.paintTo
    view.paintTo = function(view_self, bb, x, y)
        orig(view_self, bb, x, y)
        if plugin.destroyed or not plugin.ui or not plugin.ui.document then return end
        local ok, err = pcall(function() plugin:_drawEntityUnderlines(bb) end)
        if not ok then
            log("Entity draw error: " .. tostring(err))
        end
    end
    self._entity_paintTo_wrapped = true
    log("mountEntityUnderlineOverlay: wrapped view.paintTo")
end

function M:_drawEntityUnderlines(bb)
    clear_stale_details_flag(self)
    local settings = self.ai_helper and self.ai_helper.settings or {}
    if settings.entity_footnotes_enabled ~= true then return end

    if self._details_sheet_open then
        clear_stale_details_flag(self)
        if self._details_sheet_open then
            self._entity_resolve_gen = (self._entity_resolve_gen or 0) + 1
            self._entity_resolving = false
            self.entity_boxes = {}
            self._entity_boxes_page = nil
            self._entity_boxes_count = 0
            self._entity_box_cache_sig = nil
            if not self._underline_pause_logged then
                self._underline_pause_logged = true
                log("EntityScanner: underline painting paused while details sheet is open")
            end
            return
        end
    end

    if not self.entity_xp_matches and not self._entity_scan_in_progress and not self._entity_scan_attempted then
        local sidecar = DocSettings:getSidecarDir(self.ui.document.file)
        if sidecar and not self:loadEntityCache(sidecar) then
            if self:showEarlierUnderlines() then
                -- Not now: names still change while a book opens, and the search would be made twice
                UIManager:scheduleIn(16, function()
                    if not self.destroyed and self.ui and self.ui.document then self:scanBookForEntities() end
                end)
            else
                self:scanBookForEntities()
            end
        end
    end

    local paint_page = _getCurrentPage(self)
    local resolving_page = self._entity_resolve_page
    if self._entity_resolving and resolving_page ~= paint_page then
        self._entity_resolve_gen = (self._entity_resolve_gen or 0) + 1
        self._entity_resolve_page = nil
        self.entity_boxes = {}
        self._entity_boxes_page = nil
        self._entity_boxes_count = 0
        self._entity_resolving = false
        self._entity_box_cache_sig = nil
        self._entity_empty_sig = nil
        self._entity_empty_page = nil
    elseif not self._entity_resolving and self._entity_boxes_page and self._entity_boxes_page ~= paint_page then
        self._entity_box_cache_sig = nil
        self._entity_empty_sig = nil
        self._entity_empty_page = nil
    elseif self._entity_resolving and resolving_page == paint_page then
        return
    end
    self._entity_painting = true
    local ok_boxes, err_boxes = pcall(self._resolveEntityHighlightBoxes, self, paint_page)
    self._entity_painting = nil
    if not ok_boxes then
        self._entity_resolving = false
        error(err_boxes, 0)
    end
    if self._entity_last_paint_page ~= paint_page then
        self._entity_last_paint_page = paint_page
        log(string.format("underline paint page=%s boxes=%s box_page=%s resolving=%s resolving_page=%s",
            tostring(paint_page), tostring(self._entity_boxes_count),
            tostring(self._entity_boxes_page), tostring(self._entity_resolving), tostring(resolving_page)))
    end
    if self._entity_boxes_page and self._entity_boxes_page ~= paint_page
        and not self._entity_resolving then
        log(string.format("underline page mismatch: painting page %s with boxes from page %s",
            tostring(paint_page), tostring(self._entity_boxes_page)))
        local stash = self._entity_underline_page_stash and self._entity_underline_page_stash[paint_page]
        if stash and #stash > 0 then
            self.entity_boxes = stash
            self._entity_boxes_page = paint_page
            self._entity_boxes_count = #stash
        end
    end
    if self._entity_boxes_page ~= paint_page
        or (self._entity_resolving and self._entity_resolve_page ~= paint_page) then
        return
    end
    if not self.entity_boxes or #self.entity_boxes == 0 then return end

    local underline_style = settings.entity_underline_style or "wavy"
    if underline_style == "invisible" then return end

    local raw_thickness = tonumber(settings.entity_underline_thickness) or 2
    local thickness = Screen:scaleBySize(raw_thickness)
    local intensity = settings.entity_underline_intensity or "light"

    local grey = 150
    if intensity == "light" then
        grey = 200
    elseif intensity == "dark" then
        grey = 30
    end

    local draw_fn = self._draw_underline or (require(plugin_path .. "xray_unitscanner")._draw_underline)
    if draw_fn then
        for _, box in ipairs(self.entity_boxes) do
            if box.x and box.y and box.w and box.h then
                draw_fn(bb, box, underline_style, grey, thickness, raw_thickness, self.path)
            end
        end
    end
end

-- ===== Tap Handling & Tooltips =====

local function _entity_list_counts_key(self)
    return table.concat({
        tostring(self.characters and #self.characters or 0),
        tostring(self.historical_figures and #self.historical_figures or 0),
        tostring(self.locations and #self.locations or 0),
        tostring(self.terms and #self.terms or 0),
    }, "|")
end

-- O(1) name -> entity lookup. Built lazily and rebuilt whenever any entity
-- list length changes (or explicitly after a merge/dedup pass).
function M:_rebuildEntityNameIndex()
    local index = { character = {}, historical_figure = {}, location = {}, term = {} }
    local function add(list, category)
        if type(list) ~= "table" then return end
        for _, entity in ipairs(list) do
            if entity and entity.name then
                local keys = { entity.name }
                if type(entity.aliases) == "table" then
                    for _, alias in ipairs(entity.aliases) do
                        if type(alias) == "string" and alias ~= "" then
                            table.insert(keys, alias)
                        end
                    end
                end
                for _, key in ipairs(keys) do
                    local norm = key:lower()
                    if norm ~= "" and not index[category][norm] then
                        index[category][norm] = entity
                    end
                end
            end
        end
    end
    add(self.characters, "character")
    add(self.historical_figures, "historical_figure")
    add(self.locations, "location")
    add(self.terms, "term")
    self._entity_name_index = index
    self._entity_name_counts_key = _entity_list_counts_key(self)
    self._entity_lists_rev = (self._entity_lists_rev or 0) + 1
    return index
end

function M:_ensureEntityNameIndex()
    local counts = _entity_list_counts_key(self)
    if not self._entity_name_index or self._entity_name_counts_key ~= counts then
        return self:_rebuildEntityNameIndex()
    end
    return self._entity_name_index
end

function M:_findEntityByNameAndCategory(name, category)
    local index = self:_ensureEntityNameIndex()
    local bucket = index and index[category]
    if not bucket then return nil end
    local key = tostring(name or ""):lower()
    if key == "" then return nil end
    return bucket[key]
end

local EntityTooltip = InputContainer:extend{
    box = nil,
    entity = nil,
    category = nil,
    title_text = nil,
    description_text = nil,
    plugin = nil,
    timeout = 8,
}

function EntityTooltip:init()
    local sc = function(val) return Screen:scaleBySize(val) end
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    local pad_v = sc(8)
    local pad_h = sc(12)
    local card_w = math.min(sw - sc(30), sc(340))

    local fs = 20
    if G_reader_settings then
        fs = G_reader_settings:readSetting("cre_font_size") or 20
    end
    local title_fs = math.max(14, math.min(fs + 2, 22))
    local body_fs = math.max(12, math.min(fs - 2, 17))
    local cat_fs = math.max(10, math.min(fs - 5, 14))

    local category_label = CATEGORY_LABELS[self.category] or self.category or "Entity"

    local vg = VerticalGroup:new{ align = "left", width = card_w - pad_h * 2 }
    table.insert(vg, TextBoxWidget:new{
        text = self.title_text or "",
        face = Font:getFace("cfont", title_fs),
        bold = true,
        width = card_w - pad_h * 2,
    })
    table.insert(vg, VerticalSpan:new{ width = sc(2) })
    table.insert(vg, TextBoxWidget:new{
        text = category_label:upper(),
        face = Font:getFace("infofont", cat_fs),
        fgcolor = Blitbuffer.Color8(120),
        width = card_w - pad_h * 2,
    })
    table.insert(vg, VerticalSpan:new{ width = sc(6) })
    local body_args = {
        text = self.description_text or "",
        face = Font:getFace("cfont", body_fs),
        width = card_w - pad_h * 2,
    }
    local body = TextBoxWidget:new(body_args)

    -- Long entries (series history) are cut off so the bubble fits beside the tapped word
    local box = self.box
    local space = math.max(sh - (box.y + box.h), box.y) - sc(24)
    local max_card_h = math.min(math.floor(sh * 0.5), space)
    local header_h = 0
    for _, widget in ipairs(vg) do
        local size = widget.getSize and widget:getSize()
        header_h = header_h + ((size and size.h) or 0)
    end
    local max_body_h = math.max(sc(60), max_card_h - header_h - pad_v * 2 - sc(4))
    local body_size = body.getSize and body:getSize()
    if body_size and body_size.h > max_body_h then
        if body.free then body:free() end
        body = TextBoxWidget:new{
            text = body_args.text,
            face = body_args.face,
            width = body_args.width,
            height = max_body_h,
            height_adjust = true,
            height_overflow_show_ellipsis = true,
        }
    end
    table.insert(vg, body)

    local card = FrameContainer:new{
        background = Blitbuffer.COLOR_WHITE,
        bordersize = sc(2),
        color = Blitbuffer.COLOR_BLACK,
        radius = sc(4),
        padding_top = pad_v,
        padding_bottom = pad_v,
        padding_left = pad_h,
        padding_right = pad_h,
        width = card_w,
        vg,
    }

    local card_size = card:getSize()
    card_w = card_size.w
    local card_h = math.min(card_size.h, sh - sc(40))

    local margin = sc(10)
    local ref_x = box.x + box.w / 2
    local ref_bottom = box.y + box.h
    local ref_top = box.y

    local arrow_w = sc(16)
    local arrow_h = sc(8)
    local border_px = sc(2)

    local popup_x = math.max(0, math.min(sw - card_w, math.floor(ref_x - card_w / 2)))
    local popup_y
    local popup_below_word
    if ref_bottom + margin + card_h <= sh then
        popup_y = ref_bottom + margin
        popup_below_word = true
    else
        popup_y = ref_top - margin - card_h - arrow_h + border_px
        popup_below_word = false
    end

    if popup_below_word then
        popup_y = math.max(arrow_h - border_px, math.min(sh - card_h, popup_y))
    else
        popup_y = math.max(0, math.min(sh - card_h - arrow_h + border_px, popup_y))
    end
    card.overlap_offset = { popup_x, popup_y }

    local apex_min = popup_x + arrow_w / 2 + sc(4)
    local apex_max = popup_x + card_w - arrow_w / 2 - sc(4)
    local apex_x = (apex_min <= apex_max) and math.max(apex_min, math.min(apex_max, ref_x)) or (popup_x + card_w / 2)

    local arrow_x = math.floor(apex_x - arrow_w / 2)
    local arrow_y = popup_below_word and (popup_y - arrow_h + border_px) or (popup_y + card_h - border_px)
    local arrow_dir = popup_below_word and "up" or "down"

    local PointerArrowClass = self.plugin and self.plugin._PointerArrow or (require(plugin_path .. "xray_unitscanner")._PointerArrow)
    local arrow
    if PointerArrowClass then
        arrow = PointerArrowClass:new{
            width = arrow_w,
            height = arrow_h,
            direction = arrow_dir,
            apex_offset = arrow_w / 2,
            border_size = border_px,
            border_color = Blitbuffer.COLOR_DARK_GRAY,
            fill_color = Blitbuffer.COLOR_WHITE,
        }
        arrow.overlap_offset = { arrow_x, arrow_y }
    end

    self.dimen = Geom:new{ x = 0, y = 0, w = sw, h = sh }
    self.ges_events = {
        TapOutside = {
            GestureRange:new{
                ges = "tap",
                range = Geom:new{ x = 0, y = 0, w = sw, h = sh }
            }
        }
    }

    local children = { dimen = Geom:new{ w = sw, h = sh }, card }
    if arrow then table.insert(children, arrow) end
    self[1] = OverlapGroup:new(children)
end

function EntityTooltip:onTapOutside()
    self:dismiss()
    return true
end

function EntityTooltip:onClose()
    self:dismiss()
    return true
end

function EntityTooltip:dismiss()
    if self.timer_handle then
        pcall(function() UIManager:unschedule(self.timer_handle) end)
        self.timer_handle = nil
    end
    if not self._closed then
        self._closed = true
        UIManager:close(self)
    end
end

function EntityTooltip:onShow()
    if self.timeout and self.timeout > 0 then
        local this = self
        self.timer_handle = UIManager:scheduleIn(self.timeout, function()
            if not this._closed then
                this:dismiss()
            end
        end)
    end
    UIManager:setDirty(self, "ui")
    return true
end

-- Non-touch hardware key dismissal (per ui_style_guide.md)
function EntityTooltip:handleEvent(ev)
    if ev.action == "press" then
        local key = ev.key
        if key == "Back" or key == "Escape" or key == "Select" or key == "Return" or key == "Press" or key == "Space" then
            self:dismiss()
            return true
        end
    end
    return InputContainer.handleEvent(self, ev)
end

function M:showEntityFootnote(box)
    if not box then return end
    local entity = self:_findEntityByNameAndCategory(box.entity_name, box.category)
    if not entity then return end

    local settings = self.ai_helper and self.ai_helper.settings or {}
    local popup_style = settings.entity_popup_style or "footnote"

    if popup_style == "footnote" then
        -- The underline already chose the person. Asking again from the bare
        -- first name would ignore that choice and reopen the same question.
        if self.lookup_manager and self.lookup_manager.showResult then
            local item_type = box.category
            if item_type == "historical_figure" then item_type = "historical" end
            self.lookup_manager:showResult(entity, item_type, {
                source = "in_text",
                lookup_text = box.matched_text or box.entity_name,
                start_xp = box.start_xp,
                end_xp = box.end_xp,
                pos0 = box.start_xp,
                pos1 = box.end_xp,
                conversion = box.conversion,
            })
            return
        end
        if box.category == "character" and self.showCharacterDetails then
            self:showCharacterDetails(entity)
            return
        elseif box.category == "location" and self.showLocationDetails then
            self:showLocationDetails(entity)
            return
        elseif box.category == "term" and self.showTermDetails then
            self:showTermDetails(entity)
            return
        elseif box.category == "historical_figure" and self.showHistoricalFigureDetails then
            self:showHistoricalFigureDetails(entity)
            return
        end
    end

    -- Compact tooltip bubble
    local desc
    if box.category == "term" then
        if self.resolveDescriptionForPage then
            local current_page = _getCurrentPage(self)
            desc = self:resolveDescriptionForPage(entity, current_page)
        end
        if not desc or desc == "" or desc == "---" then
            if self.readableText then
                desc = self:readableText(entity) or entity.expanded
            else
                desc = entity.definition or entity.expanded or entity.description
            end
        end
    else
        if self.resolveDescriptionForPage then
            local current_page = _getCurrentPage(self)
            desc = self:resolveDescriptionForPage(entity, current_page)
        end
        if not desc or desc == "" or desc == "---" then
            local desc_key = (box.category == "historical_figure") and "biography" or "description"
            local first_hist = entity.history and entity.history[1]
            if self.readableText then
                desc = self:readableText(entity)
            else
                desc = (first_hist and (first_hist[desc_key] or first_hist.description))
                    or entity.description or entity.biography
            end
        end
    end
    if not desc or desc == "" or desc == "---" then
        desc = self.loc:t("entity_no_description") or "No description available yet."
    else
        local SeriesManager = require(plugin_path .. "xray_seriesmanager")
        desc = SeriesManager.displaySeriesDescription(desc, self.loc)
    end
    if box.conversion then desc = box.conversion .. "\n\n" .. desc end

    local timeout = tonumber(settings.entity_tooltip_timeout) or 8
    local tooltip = EntityTooltip:new{
        box = box,
        entity = entity,
        category = box.category,
        title_text = (self.getDisplayName and self:getDisplayName(entity)) or entity.name or box.matched_text or "",
        description_text = desc,
        plugin = self,
        timeout = timeout,
    }
    UIManager:show(tooltip)
end

function M:mountEntityTapHandler()
    if self._entityTapHandler_wrapped then return end
    local plugin = self
    local hl = self.ui and self.ui.highlight
    if not hl then return end
    local orig_tap = hl.onTap
    hl.onTap = function(hl_self, _, ges)
        if ges and plugin:_handleEntityTap(ges) then return true end
        if orig_tap then return orig_tap(hl_self, _, ges) end
    end
    self._entityTapHandler_wrapped = true
    log("mountEntityTapHandler: wrapped hl.onTap")
end

function M:_handleEntityTap(ges)
    local settings = self.ai_helper and self.ai_helper.settings or {}
    if settings.entity_footnotes_enabled ~= true then return false end

    if not self.entity_boxes or #self.entity_boxes == 0 then
        return false
    end

    local tx, ty = ges.pos.x, ges.pos.y
    for _, box in ipairs(self.entity_boxes) do
        if tx >= box.x and tx <= box.x + box.w
           and ty >= box.y - 6 and ty <= box.y + box.h + 6 then
            local captured_box = box
            -- "deux toises" where Toise has a sheet: the sheet also says what this measure is worth
            local unit = box.category == "term" and self.unitBoxAt and self:unitBoxAt(tx, ty)
            if unit then
                captured_box = {}
                for k, v in pairs(box) do captured_box[k] = v end
                captured_box.conversion = self:conversionText(unit)
            end
            UIManager:scheduleIn(0, function()
                if self.destroyed then return end
                self:showEntityFootnote(captured_box)
            end)
            return true
        end
    end
    return false
end

-- Friendly check for legacy patch in patches/
pcall(function()
    local ok_lfs, lfs = pcall(require, "libs/libkoreader-lfs")
    if ok_lfs and lfs and lfs.attributes and lfs.attributes("patches/2-xray-entity-footnotes.lua", "mode") == "file" then
        log("Notice: Legacy 2-xray-entity-footnotes.lua patch detected in patches/. Native Entity Footnotes is active; the patch file can now be safely removed.")
    end
end)

M.EntityTooltip = EntityTooltip
return M
