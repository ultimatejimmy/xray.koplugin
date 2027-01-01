--[[
    xray_model_rules.lua
    What kinds of things and links exist, and what each allows. The rules are data, in
    model_rules.json, so that the plugin and the website read the same file.

    check() is for what is typed or read from an AI answer. A row received from another device is
    never refused: the devices would then hold different rows.
]]

local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""

local M = {}

local function load()
    local folder = debug.getinfo(1, "S").source:match("^@(.*)xray_model_rules%.lua$") or ""
    local file = assert(io.open(folder .. "model_rules.json", "rb"))
    local text = file:read("*a")
    file:close()
    local ok, json = pcall(require, "json")
    if not ok then json = require("rapidjson") end
    return json.decode(text)
end

local rules = load()
local function set(list)
    local out = {}
    for i, value in ipairs(list or {}) do out[value] = i end
    return out
end

M.data = rules
M.kinds = set(rules.kinds)
M.fixed = set(rules.fixed_fields)
M.source_rank = set(rules.sources)

local links = {}
for kind, rule in pairs(rules.links) do
    links[kind] = {
        from = rule.from and set(rule.from), to = rule.to and set(rule.to),
        natures = rule.natures and set(rule.natures), most = rule.most or {},
        no_circle = set(rule.no_circle), needs = rule.needs or {},
        same_kind = rule.same_kind, both_ways = rule.both_ways,
    }
end
M.links = links

--[[
    link: kind, from_id, to_id, nature, degree.
    view: anything with kindOf(id) and links(kind). Returns true, or false and a reason (a code).
]]
function M.check(link, view)
    local rule = links[link.kind]
    if not rule then return false, "unknown_link" end
    if link.from_id == link.to_id then return false, "to_itself" end
    if link.nature and rule.natures and not rule.natures[link.nature] then return false, "unknown_nature" end
    for _, column in ipairs(rule.needs) do
        if not link[column] or link[column] == "" then return false, "missing_" .. column end
    end
    local from, to = view:kindOf(link.from_id), view:kindOf(link.to_id)
    if not from or not to then return false, "unknown_entity" end
    if rule.from and not rule.from[from] or rule.to and not rule.to[to] then return false, "wrong_kind" end
    if rule.same_kind and link.nature ~= "not" and from ~= to then return false, "different_kinds" end

    local nature = link.nature
    if nature and (rule.most[nature] or rule.no_circle[nature]) then
        local up = {}
        for _, other in ipairs(view:links(link.kind)) do
            if other.nature == nature and other.id ~= link.replaces then
                if other.from_id == link.from_id and other.to_id == link.to_id then return false, "already_there" end
                up[other.from_id] = up[other.from_id] or {}
                table.insert(up[other.from_id], other.to_id)
            end
        end
        if rule.most[nature] and #(up[link.from_id] or {}) >= rule.most[nature] then return false, "too_many" end
        if rule.no_circle[nature] then
            local seen, waiting = {}, { link.to_id }
            while #waiting > 0 do
                local id = table.remove(waiting)
                if id == link.from_id then return false, "circle" end
                if not seen[id] then
                    seen[id] = true
                    for _, above in ipairs(up[id] or {}) do waiting[#waiting + 1] = above end
                end
            end
        end
    end
    return true
end

return M
