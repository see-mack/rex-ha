-- Decides if a card shows, from the conditions that a dashboard gives it.
--
-- The rules are the ones in Home Assistant's own frontend. An answer is true,
-- false, or nil when it can't be known. A card only shows if it is true. Some
-- conditions, such as templates and the sun, are checked by Home Assistant.

local util = require("rex-ha.util")
local entity_id = util.entity_id

local conditions = {}

local COLUMN = 8 -- pixels, for conditions on the width of the screen
local DAYS = { "sun", "mon", "tue", "wed", "thu", "fri", "sat" }

local function list(value)
  if value == nil then return {} end
  if type(value) ~= "table" or next(value) ~= nil and value[1] == nil then return { value } end
  return value
end

local function kind_of(one) return one.condition or "state" end

local function number(value)
  value = tonumber(value)
  return value and value == value and value or nil
end

-- An entity to compare with, and not a number such as 10.5.
local function reference(value) return not tonumber(value) and entity_id(value) or nil end

local function named_entity(one, host)
  local id = one.entity_id or one.entity
  if id == nil or id == "" then id = host end
  return entity_id(id)
end

local CHECKS = {} -- the kinds that this file can check

-- Whether Home Assistant has to check it, instead of this file.
local function is_remote(one)
  local kind = kind_of(one)
  if not CHECKS[kind] then return true end
  if kind ~= "state" and kind ~= "numeric_state" then return false end
  if one.entity_id == nil then return false end
  if type(one.entity_id) ~= "string" or one.attribute ~= nil or one["for"] ~= nil or one.match ~= nil or one.value_template ~= nil then return true end
  if kind == "numeric_state" then
    return one.above == nil and one.below == nil or one.above ~= nil and type(one.above) ~= "number" or one.below ~= nil and type(one.below) ~= "number"
  end
  for _, value in ipairs(list(one.state)) do if reference(value) then return true end end
  return one.state == nil
end

function CHECKS.state(one, about, host)
  local id = named_entity(one, host)
  local item, wanted, legacy = about.items[id or ""], one.state, one.attribute ~= nil
  if wanted == nil then wanted = one.state_not end
  if wanted == nil then return false end
  local state = item and tostring(item.state) or "unknown"
  if item and one.attribute ~= nil then
    local value = type(item.attributes) == "table" and item.attributes[one.attribute]
    if value == nil or type(item.attributes) ~= "table" then value = "unknown" end
    state = tostring(value)
  end
  local found = false
  for _, value in ipairs(list(wanted)) do
    local other = about.items[reference(value) or ""]
    if reference(value) then legacy = true end
    if tostring(value) == state or other and tostring(other.state) == state then found = true end
  end
  if not item and not legacy then return nil end
  if one.state ~= nil then return found end
  return not found
end

function CHECKS.numeric_state(one, about, host)
  local item = about.items[named_entity(one, host) or ""]
  if not item then
    if reference(one.above) or reference(one.below) then return false end
    return nil
  end
  local value = item.state
  if one.attribute ~= nil then value = type(item.attributes) == "table" and item.attributes[one.attribute] end
  value = number(value)
  if not value then return false end
  local function bound(limit)
    local other = about.items[reference(limit) or ""]
    return number(other and other.state or limit)
  end
  local above, below = bound(one.above), bound(one.below)
  return (not above or above < value) and (not below or below > value)
end

function CHECKS.user(one, about)
  for _, user in ipairs(list(one.users)) do if about.user and user == about.user then return true end end
  return false
end

-- Everything here is in one column.
function CHECKS.view_columns(one)
  return (number(one.min) or 1) <= 1 and (number(one.max) or 1) >= 1
end

-- Only the width, which is all that Home Assistant's own editor uses.
function CHECKS.screen(one, about)
  if type(one.media_query) ~= "string" then return false end
  local width = about.columns * COLUMN
  for query in (one.media_query:lower():gsub("%s+or%s+", ",") .. ","):gmatch("([^,]*),") do
    local rest, fits = " " .. query .. " ", query:find("%S") ~= nil
    rest = rest:gsub("%(%s*(m[inax]+)%-width%s*:%s*([%d%.]+)px%s*%)", function(side, size)
      size = tonumber(size)
      if not size or side == "min" and width < size or side == "max" and width > size or side ~= "min" and side ~= "max" then fits = false end
      return " "
    end)
    for word in rest:gmatch("%S+") do
      if word ~= "and" and word ~= "only" and word ~= "screen" and word ~= "all" then fits = false end
    end
    if fits then return true end
  end
  return false
end

local function seconds(text)
  local hour, minute, second = tostring(text):match("^(%d+):(%d+):?(%d*)$")
  return hour and tonumber(hour) * 3600 + tonumber(minute) * 60 + (tonumber(second) or 0) or nil
end

-- The computer's own time, as in a browser. A range can go past midnight.
function CHECKS.time(one, about)
  local now, days = os.date("*t", about.now), list(one.weekdays)
  if #days > 0 then
    local today = false
    for _, day in ipairs(days) do if day == DAYS[now.wday] then today = true end end
    if not today then return false end
  end
  local at = now.hour * 3600 + now.min * 60 + now.sec
  local after, before = seconds(one.after or ""), seconds(one.before or "")
  if after and before and before < after then return at >= after or at <= before end
  return (not after or at >= after) and (not before or at <= before)
end

-- Where the token's user is. Zones chosen by area, floor or label aren't known.
function CHECKS.location(one, about)
  local person = about.items[about.person or ""]
  if not person then return false end
  for _, name in ipairs(list(one.locations)) do if name == person.state then return true end end
  if one.away == true and person.state == "not_home" then return true end
  if type(one.target) ~= "table" then return false end
  for name in pairs(one.target) do if name ~= "entity_id" then return nil end end
  if one.match_mode == "active_zone" then return nil end
  local zones = type(person.attributes) == "table" and person.attributes.in_zones
  if type(zones) ~= "table" or #zones == 0 then return nil end
  for _, zone in ipairs(zones) do
    for _, id in ipairs(list(one.target.entity_id)) do if id == zone then return true end end
  end
  return false
end

-- The older filters of an entity filter card. They compare more loosely than
-- conditions: "90" is 90.0, and one that passes is enough.
local COMPARE = {
  ["<"] = function(a, b) return a < b end, ["<="] = function(a, b) return a <= b end,
  [">"] = function(a, b) return a > b end, [">="] = function(a, b) return a >= b end,
}
local function is_same(value, wanted)
  if number(value) and number(wanted) then return number(value) == number(wanted) end
  return value == wanted
end

-- Lua has no regular expressions, so Home Assistant checks those. They are kept,
-- because an answer belongs to one condition.
local expressions = setmetatable({}, { __mode = "k" })
local function expression(filter, id)
  local attribute = filter.attribute
  if type(filter.value) ~= "string" or attribute ~= nil and not tostring(attribute):match("^[%w_]+$") then return nil end
  expressions[filter] = expressions[filter] or {}
  local value = attribute and "state_attr('" .. id .. "', '" .. attribute .. "')" or "states('" .. id .. "')"
  expressions[filter][id] = expressions[filter][id]
    or { condition = "template", value_template = "{{ (" .. value .. " | string) is search(" .. rex.json.encode(filter.value) .. ") }}" }
  return expressions[filter][id]
end

local function passes(filter, item, about, id)
  if type(filter) ~= "table" then return is_same(item.state, filter) end
  local value, wanted, operator = item.state, filter.value, filter.operator
  if filter.attribute ~= nil and filter.attribute ~= "" then value = list(item.attributes)[filter.attribute] end
  if operator == "==" then return is_same(value, wanted) end
  if operator == "!=" then return not is_same(value, wanted) end
  if operator == "regex" then
    local one = expression(filter, id)
    return one ~= nil and about.answers[one] == true
  end
  if operator == "in" or operator == "not in" then
    local found = false
    if type(wanted) == "string" then found = wanted:find(tostring(value), 1, true) ~= nil
    elseif type(wanted) == "table" then for _, one in ipairs(wanted) do found = found or tostring(one) == value end
    else return false end
    return found == (operator == "in")
  end
  if not COMPARE[operator] then return false end
  if type(value) == "number" or type(wanted) == "number" then value, wanted = number(value), number(wanted) end
  return value ~= nil and type(value) == type(wanted) and (type(value) == "number" or type(value) == "string") and COMPARE[operator](value, wanted)
end

local check, combine

-- Made by dashboard.lua for each entity of an entity filter card. One that Home
-- Assistant doesn't have never passes.
function CHECKS.entity_filter(one, about, host)
  local item = about.items[host]
  if not item then return false end
  if one.conditions ~= nil then return combine(one.conditions, about, host) end
  if one.filters == nil then return true end
  for _, filter in ipairs(list(one.filters)) do if passes(filter, item, about, host) then return true end end
  return false
end

-- True if all are, false if any isn't. The other way round for `any`.
function combine(all, about, host, any)
  local unknown = false
  for _, one in ipairs(list(all)) do
    if type(one) == "table" and one.enabled ~= false then
      local answer = check(one, about, host)
      if answer == nil then unknown = true
      elseif answer == (any == true) then return answer end
    end
  end
  if unknown then return nil end
  return not any
end

function check(one, about, host)
  if one.enabled ~= nil and type(one.enabled) ~= "boolean" then return nil end
  local kind = kind_of(one)
  if kind == "and" or kind == "or" or kind == "not" then
    if one.conditions == nil then return true end
    local answer = combine(one.conditions, about, host, kind == "or")
    if kind ~= "not" or answer == nil then return answer end
    return not answer
  end
  if is_remote(one) then return about.answers[one] end
  return CHECKS[kind](one, about, host)
end

-- `about` has the items by ID, the user, their person, the number of columns,
-- the time, and Home Assistant's own answers. `host` is the card's entity.
function conditions.met(all, about, host)
  if all == nil then return true end
  return combine(all, about, host) == true
end

-- Adds what the conditions need to `needs`: entities, with an attribute or
-- not, the conditions to send to Home Assistant, and whether a person is used.
function conditions.collect(all, needs, host)
  for _, one in ipairs(list(all)) do
    if type(one) == "table" then
      local kind = kind_of(one)
      if kind == "and" or kind == "or" or kind == "not" then conditions.collect(one.conditions, needs, host)
      elseif kind == "entity_filter" then
        conditions.collect(one.conditions, needs, host)
        for _, filter in ipairs(one.conditions == nil and list(one.filters) or {}) do
          if type(filter) == "table" then
            needs.entities[#needs.entities + 1] = { entity = host, attribute = filter.attribute ~= "" and filter.attribute or nil }
            if filter.operator == "regex" then needs.remote[#needs.remote + 1] = expression(filter, host) end
          end
        end
      elseif kind == "location" then needs.person = true
      elseif is_remote(one) then needs.remote[#needs.remote + 1] = one
      elseif kind == "state" or kind == "numeric_state" then
        local id = named_entity(one, host)
        if id then needs.entities[#needs.entities + 1] = { entity = id, attribute = one.attribute } end
        for _, values in ipairs{ list(one.state), list(one.state_not), list(one.above), list(one.below) } do
          for _, value in ipairs(values) do
            if reference(value) then needs.entities[#needs.entities + 1] = { entity = value } end
          end
        end
      end
    end
  end
end

return conditions
