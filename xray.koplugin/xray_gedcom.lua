--[[
    xray_gedcom.lua
    GEDCOM 5.5 writer and reader for the character-map website dialect
    (QUOT, FAM vs ASSO, Première mention / First mention).
]]

local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
local SeriesGraph = require(plugin_path .. "xray_series_graph")
local RichFields = require(plugin_path .. "xray_rich_fields")
local utils = require(plugin_path .. "xray_utils")

local Gedcom = {}

local function trim(s)
    if type(s) ~= "string" then return "" end
    return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function present(val)
    if type(val) ~= "string" then return false end
    local t = trim(val)
    return t ~= "" and t ~= "---"
end

local function ged_escape(s)
    s = tostring(s or "")
    s = s:gsub("\r\n", "\n"):gsub("\r", "\n")
    return s
end

local function quote_text(s)
    s = ged_escape(trim(s)):gsub('"', "'")
    s = s:gsub("\n", " ")
    return '"' .. s .. '"'
end

local function split_lines(s)
    local lines = {}
    s = ged_escape(s or "")
    for line in (s .. "\n"):gmatch("(.-)\n") do
        table.insert(lines, line)
    end
    if #lines == 0 then table.insert(lines, "") end
    return lines
end

local function write_headed_text(lines, level, tag, text)
    local parts = split_lines(text)
    table.insert(lines, string.format("%d %s %s", level, tag, parts[1] or ""))
    for i = 2, #parts do
        table.insert(lines, string.format("%d CONT %s", level + 1, parts[i]))
    end
end

function Gedcom.formatName(name)
    name = trim(name)
    if name == "" then return "Unknown //" end
    if name:find("/", 1, true) then return name end
    local first, last = name:match("^(.-)%s+([^%s]+)$")
    if first and last then
        return first .. " /" .. last .. "/"
    end
    return name .. " //"
end

function Gedcom.pointer(id)
    if not id then return nil end
    id = tostring(id):gsub("@", "")
    return "@" .. id .. "@"
end

local function child_id(child)
    if type(child) == "table" then return child.id end
    return child
end

function Gedcom.write(snapshot, opts)
    opts = opts or {}
    snapshot = snapshot or {}
    local lines = {}
    local source = opts.source or snapshot.series_name or "X-Ray"
    table.insert(lines, "0 HEAD")
    table.insert(lines, "1 SOUR " .. ged_escape(source))
    table.insert(lines, "1 GEDC")
    table.insert(lines, "2 VERS 5.5")
    table.insert(lines, "1 CHAR UTF-8")
    if opts.note then
        write_headed_text(lines, 1, "NOTE", opts.note)
    end
    table.insert(lines, "")

    local people_ids = {}
    for id in pairs(snapshot.people or {}) do
        table.insert(people_ids, id)
    end
    table.sort(people_ids)

    local fam_ids = {}
    for id in pairs(snapshot.families or {}) do
        table.insert(fam_ids, id)
    end
    table.sort(fam_ids)

    local fams_of = {}
    local famc_of = {}
    for _, fid in ipairs(fam_ids) do
        local fam = snapshot.families[fid]
        if fam.husb then
            fams_of[fam.husb] = fams_of[fam.husb] or {}
            table.insert(fams_of[fam.husb], fid)
        end
        if fam.wife then
            fams_of[fam.wife] = fams_of[fam.wife] or {}
            table.insert(fams_of[fam.wife], fid)
        end
        for _, child in ipairs(fam.children or {}) do
            local cid = child_id(child)
            if cid then
                famc_of[cid] = famc_of[cid] or {}
                table.insert(famc_of[cid], fid)
            end
        end
    end

    local asso_of = {}
    for _, asso in ipairs(snapshot.associations or {}) do
        if asso.from and asso.to then
            asso_of[asso.from] = asso_of[asso.from] or {}
            table.insert(asso_of[asso.from], asso)
        end
    end

    local mention_type = opts.first_mention_type or "First mention"

    for _, id in ipairs(people_ids) do
        local p = snapshot.people[id]
        table.insert(lines, "0 " .. Gedcom.pointer(id) .. " INDI")
        table.insert(lines, "1 NAME " .. Gedcom.formatName(p.name))
        for _, alias in ipairs(p.aliases or {}) do
            if present(alias) and trim(alias):lower() ~= trim(p.name or ""):lower() then
                table.insert(lines, "2 NICK " .. ged_escape(alias))
            end
        end
        local sex = p.sex or SeriesGraph.mapSex(p.gender)
        if sex == "M" or sex == "F" then
            table.insert(lines, "1 SEX " .. sex)
        end
        if present(p.birth_date) or present(p.birth_place) then
            table.insert(lines, "1 BIRT")
            if present(p.birth_date) then table.insert(lines, "2 DATE " .. ged_escape(p.birth_date)) end
            if present(p.birth_place) then table.insert(lines, "2 PLAC " .. ged_escape(p.birth_place)) end
        end
        if present(p.death_date) or present(p.death_place) or p.deceased or utils.statusKey(p.status) == "dead" then
            table.insert(lines, "1 DEAT")
            if present(p.death_date) then table.insert(lines, "2 DATE " .. ged_escape(p.death_date)) end
            if present(p.death_place) then table.insert(lines, "2 PLAC " .. ged_escape(p.death_place)) end
        end
        if present(p.occupation) then
            table.insert(lines, "1 OCCU " .. ged_escape(p.occupation))
        elseif present(p.role) then
            table.insert(lines, "1 OCCU " .. ged_escape(p.role))
        end
        local mention_quote = present(p.first_mention) and p.first_mention or (present(p.description) and p.description:sub(1, 240) or nil)
        if present(mention_quote) then
            table.insert(lines, "1 QUOT " .. quote_text(mention_quote))
            table.insert(lines, "2 TYPE " .. mention_type)
        end
        local note_lines = RichFields.gedcomNoteLines(p)
        if #note_lines > 0 then
            write_headed_text(lines, 1, "NOTE", table.concat(note_lines, "\n"))
        end
        for _, quote in ipairs(p.quotes or {}) do
            if present(quote) then
                table.insert(lines, "1 QUOT " .. quote_text(quote))
            end
        end
        for _, ev in ipairs(p.events or {}) do
            if type(ev) == "table" then
                table.insert(lines, "1 EVEN")
                if present(ev.type) then table.insert(lines, "2 TYPE " .. ged_escape(ev.type)) end
                if present(ev.date) then table.insert(lines, "2 DATE " .. ged_escape(ev.date)) end
                if present(ev.place) then table.insert(lines, "2 PLAC " .. ged_escape(ev.place)) end
                if present(ev.note) then write_headed_text(lines, 2, "NOTE", ev.note) end
                if present(ev.quote) then table.insert(lines, "2 QUOT " .. quote_text(ev.quote)) end
            end
        end
        for _, asso in ipairs(asso_of[id] or {}) do
            table.insert(lines, "1 ASSO " .. Gedcom.pointer(asso.to))
            table.insert(lines, "2 RELA " .. ged_escape(asso.rela or "Associated"))
            if present(asso.from_role) then
                table.insert(lines, "2 FROM " .. ged_escape(asso.from_role))
            end
            if present(asso.to_role) then
                table.insert(lines, "2 TO " .. ged_escape(asso.to_role))
            end
            if present(asso.between_label) then
                table.insert(lines, "2 BETW " .. ged_escape(asso.between_label))
            end
            if present(asso.label) then
                table.insert(lines, "2 _LABL " .. ged_escape(asso.label))
            end
            if present(asso.note) then
                write_headed_text(lines, 2, "NOTE", asso.note)
            end
            if present(asso.quote) then
                table.insert(lines, "2 QUOT " .. quote_text(asso.quote))
            end
        end
        for _, fid in ipairs(fams_of[id] or {}) do
            table.insert(lines, "1 FAMS " .. Gedcom.pointer(fid))
        end
        for _, fid in ipairs(famc_of[id] or {}) do
            table.insert(lines, "1 FAMC " .. Gedcom.pointer(fid))
        end
        table.insert(lines, "")
    end

    for _, fid in ipairs(fam_ids) do
        local fam = snapshot.families[fid]
        table.insert(lines, "0 " .. Gedcom.pointer(fid) .. " FAM")
        if fam.husb and snapshot.people[fam.husb] then
            table.insert(lines, "1 HUSB " .. Gedcom.pointer(fam.husb))
        end
        if fam.wife and snapshot.people[fam.wife] then
            table.insert(lines, "1 WIFE " .. Gedcom.pointer(fam.wife))
        end
        if present(fam.note) then
            write_headed_text(lines, 1, "NOTE", fam.note)
        end
        if present(fam.quote) then
            table.insert(lines, "1 QUOT " .. quote_text(fam.quote))
        end
        for _, child in ipairs(fam.children or {}) do
            local cid = child_id(child)
            if cid and snapshot.people[cid] then
                table.insert(lines, "1 CHIL " .. Gedcom.pointer(cid))
                if type(child) == "table" then
                    if present(child.note) then
                        write_headed_text(lines, 2, "NOTE", child.note)
                    end
                    if present(child.quote) then
                        table.insert(lines, "2 QUOT " .. quote_text(child.quote))
                    end
                end
            end
        end
        table.insert(lines, "")
    end

    local pair_index = 0
    for _, pair in ipairs(snapshot.pair_labels or {}) do
        if pair.a and pair.b and present(pair.label) and snapshot.people[pair.a] and snapshot.people[pair.b] then
            pair_index = pair_index + 1
            table.insert(lines, string.format("0 @P%04d@ _PAIR", pair_index))
            table.insert(lines, "1 FROM " .. Gedcom.pointer(pair.a))
            table.insert(lines, "1 TO " .. Gedcom.pointer(pair.b))
            if present(pair.between) then
                table.insert(lines, "1 BETW " .. ged_escape(pair.between))
            end
            table.insert(lines, "1 LABL " .. ged_escape(pair.label))
            table.insert(lines, "")
        end
    end

    table.insert(lines, "0 TRLR")
    table.insert(lines, "")
    return table.concat(lines, "\n")
end

function Gedcom.writeFile(path, snapshot, opts)
    if not path then return false, "missing path" end
    local content = Gedcom.write(snapshot, opts)
    if utils and utils.atomicWriteFile then
        local ok, err = utils:atomicWriteFile(path, content)
        return ok, err
    end
    local f, open_err = io.open(path, "w")
    if not f then return false, open_err end
    f:write(content)
    f:close()
    return true
end

function Gedcom.parseName(raw)
    raw = trim(raw)
    if raw == "" then return "" end
    local display = raw:gsub("/([^/]*)/", "%1"):gsub("%s+", " ")
    return trim(display)
end

function Gedcom.pointerId(token)
    if type(token) ~= "string" then return nil end
    return token:match("@([^@]+)@")
end

function Gedcom.chapterFromPath(path)
    if type(path) ~= "string" then return nil end
    local n = path:match("[Uu]p%-to%-[Cc]hapter%-(%d+)")
    return n and tonumber(n) or nil
end

local function append_text(current, extra, concat)
    extra = extra or ""
    if not current or current == "" then return extra end
    if concat then return current .. extra end
    return current .. "\n" .. extra
end

local function note_role(note)
    if type(note) ~= "string" then return nil end
    local role = note:match("[Rr]ôle%s*:%s*([^\n]+)") or note:match("[Rr]ole%s*:%s*([^\n]+)")
    role = trim(role or "")
    if role == "" then return nil end
    return role
end

local function present_note(note)
    note = trim(note or "")
    if note == "" then return nil end
    return note
end

function Gedcom.parse(text)
    if type(text) ~= "string" or trim(text) == "" then
        return nil, "empty GEDCOM"
    end
    text = text:gsub("^\239\187\191", ""):gsub("\r\n", "\n"):gsub("\r", "\n")

    local parsed = {
        source = nil,
        people = {},
        families = {},
        associations = {},
        pair_labels = {},
    }

    local record, sub, last_field
    local function start_record(kind, id)
        record = { kind = kind, id = id, aliases = {}, associations = {}, children = {}, notes = {}, quotes = {}, events = {} }
        sub = nil
        last_field = nil
        if kind == "INDI" and id then
            parsed.people[id] = record
        elseif kind == "FAM" and id then
            parsed.families[id] = record
        end
    end

    for line in (text .. "\n"):gmatch("(.-)\n") do
        local level, xref, tag, value = line:match("^(%d+)%s+(@[^@]+@)%s+(%S+)%s*(.*)$")
        if not level then
            level, tag, value = line:match("^(%d+)%s+(%S+)%s*(.*)$")
            xref = nil
        end
        if level then
            level = tonumber(level)
            value = value or ""
            if level == 0 then
                local id = Gedcom.pointerId(xref) or Gedcom.pointerId(tag)
                local kind = (xref and tag) or value
                if kind == "INDI" or kind == "FAM" then
                    start_record(kind, id)
                else
                    record = { kind = kind or tag }
                    sub = nil
                    last_field = nil
                    if (kind == "HEAD" or tag == "HEAD") then
                        record.kind = "HEAD"
                    elseif kind == "_PAIR" or tag == "_PAIR" then
                        record = { kind = "_PAIR", id = id }
                        table.insert(parsed.pair_labels, record)
                    end
                end
            elseif record then
                if tag == "CONT" or tag == "CONC" then
                    if last_field and last_field.obj then
                        last_field.obj[last_field.key] = append_text(last_field.obj[last_field.key], value, tag == "CONC")
                    end
                elseif record.kind == "HEAD" and level == 1 and tag == "SOUR" then
                    parsed.source = trim(value)
                elseif record.kind == "INDI" then
                    if level == 1 then
                        sub = nil
                        if tag == "NAME" then
                            record.raw_name = value
                            record.name = Gedcom.parseName(value)
                            last_field = { obj = record, key = "name" }
                        elseif tag == "SEX" then
                            record.sex = trim(value)
                        elseif tag == "OCCU" then
                            record.occupation = trim(value)
                            last_field = { obj = record, key = "occupation" }
                        elseif tag == "BIRT" then
                            record.birth = record.birth or {}
                            sub = record.birth
                            last_field = nil
                        elseif tag == "DEAT" then
                            record.death = record.death or {}
                            sub = record.death
                            last_field = nil
                        elseif tag == "EVEN" then
                            local ev = { notes = {} }
                            record.events = record.events or {}
                            table.insert(record.events, ev)
                            sub = ev
                            last_field = nil
                        elseif tag == "NOTE" then
                            record.note = value
                            last_field = { obj = record, key = "note" }
                        elseif tag == "QUOT" then
                            local q = { text = value:gsub('^"(.*)"$', "%1") }
                            table.insert(record.quotes, q)
                            sub = q
                            last_field = { obj = q, key = "text" }
                        elseif tag == "ASSO" then
                            local asso = { to = Gedcom.pointerId(value), notes = {} }
                            table.insert(record.associations, asso)
                            sub = asso
                            last_field = nil
                        elseif tag == "FAMS" or tag == "FAMC" then
                            last_field = nil
                        else
                            last_field = nil
                        end
                    elseif level == 2 and tag == "NICK" then
                        local nick = trim(value)
                        if nick ~= "" then table.insert(record.aliases, nick) end
                    elseif level == 2 and sub and record.quotes and sub.text and tag == "TYPE" then
                        sub.type = trim(value)
                    elseif level == 2 and sub and not sub.to and not sub.text and (sub == record.birth or sub == record.death or sub.notes) then
                        if tag == "DATE" then
                            sub.date = trim(value)
                        elseif tag == "PLAC" then
                            sub.place = trim(value)
                        elseif tag == "TYPE" then
                            sub.type = trim(value)
                        elseif tag == "NOTE" then
                            sub.note = value
                            last_field = { obj = sub, key = "note" }
                        elseif tag == "QUOT" then
                            sub.quote = value:gsub('^"(.*)"$', "%1")
                        end
                    elseif sub and sub.to then
                        if level == 2 and tag == "RELA" then
                            sub.rela = trim(value)
                        elseif level == 2 and tag == "FROM" then
                            sub.from_role = trim(value)
                        elseif level == 2 and tag == "TO" then
                            sub.to_role = trim(value)
                        elseif level == 2 and tag == "BETW" then
                            sub.between_label = trim(value)
                        elseif level == 2 and tag == "_LABL" then
                            sub.label = trim(value)
                        elseif level == 2 and tag == "NOTE" then
                            table.insert(sub.notes, value)
                            last_field = { obj = sub.notes, key = #sub.notes }
                        elseif level == 2 and tag == "QUOT" then
                            sub.quote = value:gsub('^"(.*)"$', "%1")
                            last_field = { obj = sub, key = "quote" }
                        end
                    end
                elseif record.kind == "_PAIR" then
                    if level == 1 and tag == "FROM" then
                        record.a = Gedcom.pointerId(value)
                    elseif level == 1 and tag == "TO" then
                        record.b = Gedcom.pointerId(value)
                    elseif level == 1 and tag == "BETW" then
                        record.between = trim(value)
                    elseif level == 1 and tag == "LABL" then
                        record.label = trim(value)
                    end
                elseif record.kind == "FAM" then
                    if level == 1 then
                        sub = nil
                        if tag == "HUSB" then
                            record.husb = Gedcom.pointerId(value)
                        elseif tag == "WIFE" then
                            record.wife = Gedcom.pointerId(value)
                        elseif tag == "NOTE" then
                            record.note = value
                            last_field = { obj = record, key = "note" }
                        elseif tag == "QUOT" then
                            record.quote = value:gsub('^"(.*)"$', "%1")
                            last_field = { obj = record, key = "quote" }
                        elseif tag == "CHIL" then
                            local child = { id = Gedcom.pointerId(value) }
                            table.insert(record.children, child)
                            sub = child
                            last_field = nil
                        else
                            last_field = nil
                        end
                    elseif sub and sub.id then
                        if level == 2 and tag == "NOTE" then
                            sub.note = value
                            last_field = { obj = sub, key = "note" }
                        elseif level == 2 and tag == "QUOT" then
                            sub.quote = value:gsub('^"(.*)"$', "%1")
                            last_field = { obj = sub, key = "quote" }
                        end
                    end
                end
            end
        end
    end

    for id, person in pairs(parsed.people) do
        person.id = id
        person.description = present_note(RichFields.descriptionOfNote(person.note))
        person.role = note_role(person.note)
        local parsed_fields = RichFields.parseNoteFields(person.note)
        for k, v in pairs(parsed_fields) do
            if k == "role" then
                person.role = person.role or v
            else
                person[k] = v
            end
        end
        if person.birth then
            person.birth_date = person.birth.date
            person.birth_place = person.birth.place
        end
        if person.death then
            person.death_date = person.death.date
            person.death_place = person.death.place
        end
        local spoken = {}
        local first_mention
        for _, q in ipairs(person.quotes or {}) do
            local typ = (q.type or ""):lower()
            if typ:find("mention", 1, true) or typ:find("premi", 1, true) then
                first_mention = first_mention or trim(q.text)
            elseif present(q.text) then
                table.insert(spoken, trim(q.text))
            end
        end
        person.first_mention = first_mention
        person.quotes = spoken
        if (not person.description or person.description == "") then
            for _, q in ipairs(person.quotes or {}) do
                local typ = (q.type or ""):lower()
                if typ:find("mention", 1, true) or typ:find("premi", 1, true) then
                    person.description = trim(q.text)
                    break
                end
            end
        end
        if person.sex == "M" then
            person.gender = "Male"
        elseif person.sex == "F" then
            person.gender = "Female"
        end
        for _, asso in ipairs(person.associations or {}) do
            if asso.to then
                table.insert(parsed.associations, {
                    from = id,
                    to = asso.to,
                    rela = asso.rela or "Associated",
                    from_role = asso.from_role,
                    to_role = asso.to_role,
                    between_label = asso.between_label,
                    label = asso.label,
                    note = (#(asso.notes or {}) > 0) and table.concat(asso.notes, "\n") or nil,
                    quote = asso.quote,
                })
            end
        end
    end

    return parsed
end

function Gedcom.parseFile(path)
    if not path then return nil, "missing path" end
    local f, err = io.open(path, "r")
    if not f then return nil, err or "cannot open file" end
    local text = f:read("*a")
    f:close()
    local parsed, parse_err = Gedcom.parse(text)
    if not parsed then return nil, parse_err end
    parsed.path = path
    parsed.chapter_index = Gedcom.chapterFromPath(path)
    return parsed
end

function Gedcom.listChapterSnapshots(path)
    local list = {}
    if type(path) ~= "string" then return list end
    local dir, file = path:match("^(.*)/([^/]+)$")
    if not dir then
        dir, file = ".", path
    end
    local chapter = Gedcom.chapterFromPath(file) or Gedcom.chapterFromPath(path)
    if not chapter then
        table.insert(list, path)
        return list
    end
    for n = 1, chapter do
        local candidate = string.format("%s/up-to-chapter-%d.ged", dir, n)
        local f = io.open(candidate, "r")
        if f then
            f:close()
            table.insert(list, candidate)
        end
    end
    if #list == 0 then table.insert(list, path) end
    return list
end

return Gedcom
