-- Turns a Home Assistant dashboard into sections and cards.
--
-- It takes the dashboard as it is: its tabs, its order, its names, what each card
-- says and one row for each card. The rules for names and states are the ones in
-- Home Assistant's own frontend. This file only translates: init.lua adds
-- batteries to rows, and leaves out the cards that people hid.

local confirm, util, weather = require("rex-ha.confirm"), require("rex-ha.util"), require("rex-ha.weather")
local entity_id, one_line, text_of = util.entity_id, util.one_line, util.text

local dashboard = {}

local STACKS = { ["vertical-stack"] = true, ["horizontal-stack"] = true, grid = true }
local GRAPHS = { ["history-graph"] = true, ["statistics-graph"] = true, sensor = true }

local function list(value) return type(value) == "table" and value or {} end

-- A card, line or badge, which can be only an entity's ID.
local function as_card(value) return type(value) == "string" and { entity = value } or list(value) end

-- The same text for the same settings, whatever their order.
local function signature(value)
  if type(value) ~= "table" then return tostring(value) end
  local names, out = {}, {}
  for name in pairs(value) do names[#names + 1] = name end
  table.sort(names, function(a, b) return tostring(a) < tostring(b) end)
  for i, name in ipairs(names) do out[i] = name .. "=" .. signature(value[name]) end
  return "(" .. table.concat(out, ",") .. ")"
end

local LONGEST_RAW = 72 -- hours. A longer graph uses hourly averages, which Home Assistant keeps

local function control(card, name)
  for _, feature in ipairs(list(card.features)) do
    if type(feature) == "table" and type(feature.type) == "string" and feature.type:find(name, 1, true) then return feature end
  end
end

-- What a card says under its name, if it isn't only the state.
local CONTENT = {
  climate = { "state", "current_temperature" }, cover = { "state", "current_position" }, fan = { "percentage" },
  humidifier = { "state", "current_humidity" }, light = { "brightness" }, valve = { "state", "current_position" },
}
local HIDE_ZERO = { cover = "current_position", valve = "current_position", fan = "percentage", light = "brightness" }
local PERCENT = {
  current_position = true, current_tilt_position = true, percentage = true, battery_level = true, current_humidity = true, humidity = true,
}
local TIMES = { last_changed = "changed", last_updated = "updated", ["last-changed"] = "changed", ["last-updated"] = "updated" }
local NAMES = { device_name = "device", area_name = "area", floor_name = "floor" }

local function content_for(card, domain)
  local content = card.state_content
  if type(content) == "string" then content = { content } end
  return type(content) == "table" and content or CONTENT[domain] or { "state" }
end

-- The kind of card for one entity. Anything that isn't known is only shown.
local function kind_for(card, domain)
  if domain == "light" then return (card.type == "light" or control(card, "light-brightness")) and "slider" or "toggle" end
  if domain == "climate" and card.type == "thermostat" then return "climate" end
  if (domain == "climate" or domain == "water_heater") and control(card, "target-temperature") then return "climate" end
  if domain == "weather" and card.type == "weather-forecast" then return "weather" end
  if domain == "switch" or domain == "input_boolean" then return "toggle" end
  if domain == "cover" then return control(card, "cover-position-favorite") and "preset" or "toggle" end
  if domain == "lock" then return "lock" end
  if util.RUNS[domain] then return "run" end
  if domain == "alarm_control_panel" then return "alarm" end
  if domain == "media_player" then
    if card.type == "media-control" or control(card, "media-player-playback") then return "player" end
    return control(card, "media-player-volume") and "volume" or "reading"
  end
  return "reading"
end

-- A tab's name: its title, or else its path, its icon or its number.
local function tab_name(view, number)
  if type(view.title) == "string" and view.title:find("%S") then return one_line(view.title) end
  local other = type(view.path) == "string" and view.path or type(view.icon) == "string" and view.icon:gsub("^.-:", "") or nil
  if not other or not other:find("%w") then return tostring(number) end
  return (one_line(other):gsub("[-_]+", " "):gsub("^%l", string.upper))
end

-- Views that open from a card aren't tabs, and a view can be for some users only.
local function is_tab(view, user)
  if type(view) ~= "table" or view.subview == true then return false end
  if type(view.visible) ~= "table" then return view.visible ~= false end
  for _, one in ipairs(view.visible) do if type(one) == "table" and user and one.user == user then return true end end
  return false
end

-- The dashboards to try, best first: what Home Assistant opens for this user, for
-- everyone, and then the others. The arguments are its answers about those.
function dashboard.candidates(user_data, system_data, others)
  local out, seen = {}, {}
  local function add(name)
    if type(name) == "string" and name:match("^[%w_-]+$") and not seen[name] then out[#out + 1], seen[name] = name, true end
  end
  for _, data in ipairs{ list(user_data), list(system_data) } do add(list(data.value).default_panel) end
  add("lovelace")
  for _, one in ipairs(list(others)) do if type(one) == "table" then add(one.url_path) end end
  return out
end

-- What asks for a dashboard. Home Assistant's first one, Overview, has no name there.
function dashboard.request(name) return { type = "lovelace/config", url_path = name ~= "lovelace" and name or nil } end

-- A dashboard's title, as in Home Assistant's sidebar. `all` is its list of them,
-- which can be without the first one.
function dashboard.title(name, all)
  for _, one in ipairs(list(all)) do
    local title = type(one) == "table" and one.url_path == name and util.text(one.title)
    if title and title ~= "" then return title end
  end
  return name == "lovelace" and "Overview" or name
end

-- Home Assistant can also make a dashboard itself, each time it opens. Then there
-- is a `strategy` instead of cards.
function dashboard.is_readable(config) return type(config) == "table" and type(config.views) == "table" end

-- Returns the sections, the covers that need their favourite positions, and the
-- tabs. Each section has the key of its tab. `shown` says if a card with these
-- conditions shows now; without it, they all do.
--
-- A row's `key` has its entity in it, so that a row that moves or changes can
-- never pass its focus or an open question on to another device. Hidden cards
-- get a key too, so that the keys of the others stay the same.
function dashboard.sections(config, user, shown, every_view)
  local sections, covers, tabs, used = {}, {}, {}, {}
  local section, prefix, tab, untitled
  local hidden = false -- inside a card that doesn't show

  local function is_shown(item, host)
    if item.disabled == true then return false end
    return item.visibility == nil or not shown or shown(item.visibility, host)
  end

  local function unique(key)
    used[key] = (used[key] or 0) + 1
    return used[key] == 1 and key or key .. "#" .. used[key]
  end
  local function start(name, key)
    section = { name = name, key = key, tab = tab, badges = {} }
    sections[#sections + 1] = section
  end
  -- The section for the next card. Without a heading that shows, it gets one.
  local function add_row(row)
    if hidden then return end
    if not section then start(untitled, prefix) end
    section[#section + 1] = row
  end

  -- A heading starts a section. Its badges are entities, shown next to it.
  local function add_heading(card)
    local name = text_of(card.heading) or ""
    prefix = unique("section:" .. name:lower())
    if hidden then return end
    start(name, prefix)
    for _, badge in ipairs(list(card.badges or card.entities)) do
      badge = as_card(badge)
      local id = entity_id(badge.entity)
      if id and (badge.type or "entity") == "entity" and is_shown(badge, id) then
        section.badges[#section.badges + 1] = {
          entity = id, title = badge.name, content = content_for(badge, id:match("^[^.]+")), silent = badge.show_state == false,
        }
      end
    end
  end

  local function add_entity(card, id)
    id = entity_id(id)
    if not id then return end
    local domain = id:match("^[^.]+")
    local kind = kind_for(card, domain)
    if kind == "preset" and not hidden then covers[#covers + 1] = id end
    local buttons = control(card, "media-player-volume-buttons")
    add_row{
      card = kind, entity = id, title = card.name, key = unique(prefix .. ":card:" .. kind .. ":" .. id),
      content = card.hide_state ~= true and content_for(card, domain) or nil, own_content = card.state_content ~= nil,
      buttons = buttons and (tonumber(buttons.step) or 5) or nil, confirmation = confirm.of(card, id, user),
      thermostat = card.type == "thermostat", weather = kind == "weather" and weather.options(card) or nil,
    }
  end

  local function add_graph(card)
    -- A section has room for one graph, so another one gets its own.
    local key, title = unique(prefix .. ":graph"), text_of(card.title)
    for _, other in ipairs(not hidden and section or {}) do
      if other.card == "graph" then start(title or section.name, key) break end
    end
    local graph = { card = "graph", title = title, lines = {} }
    if card.type == "statistics-graph" then
      graph.hours, graph.period = 24 * (tonumber(card.days_to_show) or 30), type(card.period) == "string" and card.period or "hour"
      if graph.period == "auto" then graph.period = "hour" end
      local kinds, has = type(card.stat_types) == "table" and card.stat_types or { card.stat_types or "mean" }, {}
      for _, kind in ipairs(kinds) do has[kind] = true end
      graph.stat = has.mean and "mean" or type(kinds[1]) == "string" and kinds[1] or "mean"
    else
      graph.hours, graph.by_unit = tonumber(card.hours_to_show) or 24, true
      if graph.hours > LONGEST_RAW then graph.period, graph.stat = "hour", "mean" end
    end
    graph.hours = math.max(1, graph.hours)
    -- Known by its entities, and not by its place among the graphs. That includes
    -- the ones that an entity filter leaves out now.
    local ids = {}
    for _, line in ipairs(card.entity and { card } or list(card.entities)) do
      line = as_card(line)
      local id = entity_id(line.entity)
      if id then
        local key = unique(prefix .. ":line:" .. id)
        ids[#ids + 1] = id
        if not (card.left_out and card.left_out[line]) then graph.lines[#graph.lines + 1] = { entity = id, title = line.name, key = key } end
      end
    end
    graph.key = unique(prefix .. ":graph:" .. table.concat(ids, ","))
    if #graph.lines > 0 then add_row(graph) end
  end

  -- One number about a period, such as the average of this month. The ID can also
  -- be of a statistic without an entity, which has a colon.
  local function add_statistic(card)
    local id, period, kind = card.entity, list(card.period), card.stat_type
    local outside = type(id) == "string" and id:match("^[%w_]+:[%w_]+$")
    if not entity_id(id) and not outside then return end
    local row = { card = "reading", title = card.name or outside, key = unique(prefix .. ":statistic:" .. signature{ id, kind, period }) }
    -- The date picker of the energy dashboard isn't here.
    if type(kind) ~= "string" or period.energy_date_selection or type(card.period) ~= "table" then row.note = "can't show this period"
    else
      local fixed = list(period.fixed_period)
      row.statistic = {
        kind = kind, unit = type(card.unit) == "string" and card.unit or nil, id = signature{ id, period },
        request = {
          type = "recorder/statistic_during_period", statistic_id = id, calendar = period.calendar, rolling_window = period.rolling_window,
          fixed_period = next(fixed) ~= nil and { start_time = fixed.start, end_time = fixed["end"] } or nil,
        },
      }
    end
    row.entity = entity_id(id)
    add_row(row)
  end

  local add
  -- The entities that pass, as the card inside shows them, which is a list by default.
  -- An entity can have a filter of its own.
  local function add_filtered(card)
    local inner, left_out, lines = {}, {}, {}
    for name, value in pairs(list(card.card)) do inner[name] = value end
    for i, line in ipairs(list(card.entities)) do
      line = as_card(line)
      lines[i] = line
      local all, any = line.conditions or card.conditions, line.state_filter
      if line.conditions == nil and any ~= nil then all = nil end
      if all == nil then any = any or card.state_filter else any = nil end
      local id = entity_id(line.entity)
      if shown and id and not shown({ { condition = "entity_filter", conditions = all, filters = any } }, id) then left_out[line] = true end
    end
    inner.type, inner.entities, inner.entity, inner.left_out = inner.type or "entities", lines, nil, left_out
    add(inner)
  end

  local function add_known(card)
    if card.type == "heading" then return add_heading(card) end
    if card.type == "conditional" then
      hidden = hidden or shown ~= nil and not shown(card.conditions)
      add(card.card or card.row)
    elseif STACKS[card.type] then
      for _, inner in ipairs(list(card.cards)) do add(inner) end
    elseif GRAPHS[card.type] and (card.type ~= "sensor" or card.graph == "line") then add_graph(card)
    elseif card.type == "entity-filter" then add_filtered(card)
    elseif card.type == "statistic" then add_statistic(card)
    elseif card.entity then add_entity(card, card.entity)
    elseif card.entities then
      for _, line in ipairs(list(card.entities)) do
        line = as_card(line)
        local was = hidden
        hidden = hidden or card.left_out ~= nil and card.left_out[line] == true
        if line.type == "conditional" then add(line) else add_entity(line, line.entity) end
        hidden = was
      end
    else
      local kind = one_line(card.type or "card")
      add_row{ card = "reading", name = kind, note = "can't show this card", key = unique(prefix .. ":other:" .. kind) }
    end
  end
  function add(card) -- also puts `hidden` back after it
    if type(card) ~= "table" then return end
    local was = hidden
    hidden = hidden or not is_shown(card, entity_id(card.entity))
    add_known(card)
    hidden = was
  end

  for number, view in ipairs(list(config.views)) do
    if is_tab(view, user) or every_view and type(view) == "table" then
      tab = "tab:" .. (type(view.path) == "string" and view.path or number)
      tabs[#tabs + 1] = { key = tab, name = tab_name(view, number) }
      local view_name = text_of(view.title) or "Home"
      for _, group in ipairs(list(view.sections or { { cards = view.cards } })) do
        local cards = type(group) == "table" and list(group.cards) or {}
        if #cards > 0 then
          section, hidden = nil, not is_shown(group)
          untitled = text_of(group.title) or view_name
          if type(cards[1]) ~= "table" or cards[1].type ~= "heading" then prefix = unique("section:" .. untitled:lower()) end
          for _, card in ipairs(cards) do add(card) end
          hidden = false
        end
      end
    end
  end
  return sections, covers, tabs, used
end

-- The keys of every card on the dashboard, also of those that don't show now
-- because of a condition, the user, or a view that isn't a tab.
function dashboard.keys(config, user)
  local _, _, _, keys = dashboard.sections(config, user)
  local _, _, _, more = dashboard.sections(config, user, nil, true)
  for key in pairs(more) do keys[key] = true end
  return keys
end

-- A name from the dashboard is text, or parts such as the area and the entity.
-- Without one, it's the name that Home Assistant shows for the entity.
function dashboard.name(title, item, id)
  if type(title) == "string" and title ~= "" then return one_line(title) end
  if not item then return id end
  local names = {}
  local parts = type(title) == "table" and (title.type and { title } or title) or {}
  -- An entity without a name of its own goes by its device's.
  local known, has_device = list(item.names), false
  for _, part in ipairs(parts) do if type(part) == "table" and part.type == "device" then has_device = true end end
  for _, part in ipairs(parts) do
    local text = type(part) == "table" and (part.type == "text" and part.text or known[part.type])
    if text == "" and part.type == "entity" and not has_device then text = known.device end
    if type(text) == "string" and text ~= "" then names[#names + 1] = one_line(text) end
  end
  if #names > 0 then return table.concat(names, " ") end
  return type(item.name) == "string" and one_line(item.name) or id
end

-- "5 minutes ago", or "In 5 minutes".
local function relative(time, now)
  if type(time) ~= "number" then return nil end
  local away = math.abs(now - time)
  if away < 45 then return "Now" end
  local count, unit = away / 60, "minute"
  if count >= 60 * 24 then count, unit = count / 60 / 24, "day" elseif count >= 60 then count, unit = count / 60, "hour" end
  count = math.max(1, util.round(count))
  local text = count .. " " .. unit .. (count == 1 and "" or "s")
  return time > now and "In " .. text or text .. " ago"
end

-- What a card says about its entity's state, as in Home Assistant: "Open · 100%".
function dashboard.state(content, item, now)
  local domain, attributes, parts = item.domain, list(item.attributes), {}
  local function state()
    if item.time then return relative(item.time, now) end
    return one_line(item.text or item.state or "")
  end
  for _, name in ipairs(content) do
    local value, text = attributes[name], nil
    if name == "state" then text = state()
    elseif TIMES[name] then text = relative(item[TIMES[name]], now)
    elseif NAMES[name] then text = list(item.names)[NAMES[name]]
    elseif name == "name" then text = item.name
    elseif value ~= nil and type(value) ~= "table" and not (HIDE_ZERO[domain] == name and tonumber(value) == 0) then
      if name == "brightness" and tonumber(value) then text = util.brightness(value) .. "%"
      elseif PERCENT[name] and tonumber(value) then text = util.round(value) .. "%"
      elseif name:find("temperature") and tonumber(value) then text = value .. "°"
      else text = one_line(value) end
    end
    if type(text) == "string" and text ~= "" then parts[#parts + 1] = text end
  end
  return #parts > 0 and table.concat(parts, " · ") or state()
end

-- What a statistic card says. `answer` has its numbers, or is false if there are
-- none. It gets as many decimals as the entity has, and two at the most.
function dashboard.statistic(card, answer, item)
  if type(answer) ~= "table" then return "unavailable" end
  local value = tonumber(answer[card.statistic.kind])
  if not value then return "?" end
  local shown = item and tostring(item.text or item.state) or ""
  local decimals = shown:match("^%-?%d+%.(%d+)")
  local count = decimals and math.min(2, #decimals) or shown:find("^%-?%d") and 0 or 2
  local text = ("%." .. count .. "f"):format(value)
  if not decimals and count == 2 then text = text:gsub("%.?0+$", "") end
  local unit = one_line(card.statistic.unit or item and item.unit or "")
  return unit ~= "" and text .. " " .. unit or text
end

-- Whether a card says a cover's state and position, which it does by itself.
function dashboard.is_position(content)
  if not content or #content ~= 2 then return false end
  local first, second = content[1], content[2]
  return first == "state" and second == "current_position" or first == "current_position" and second == "state"
end

-- The attributes that a card's text needs.
function dashboard.attributes(content)
  local out = {}
  for _, name in ipairs(content or {}) do
    if type(name) == "string" and name:match("^[%w_]+$") and name ~= "state" and name ~= "name" and not TIMES[name] and not NAMES[name] then
      out[#out + 1] = name
    end
  end
  return out
end

-- The line under a title on a media card.
function dashboard.media_text(item)
  local kind, text = item.type, item.app
  if kind == "music" or kind == "image" then text = item.artist
  elseif kind == "playlist" then text = item.playlist or item.artist
  elseif kind == "channel" then text = item.channel
  elseif kind == "tvshow" then
    text = item.series
    if text and item.season then text = text .. " S" .. item.season .. (item.episode and "E" .. item.episode or "") end
  end
  return text_of(text)
end

-- Lines with different units: a history graph has a chart for each unit, and a
-- statistics graph has them all on one scale, which can be split here.
function dashboard.set_strips(card, items)
  local units, count = {}, 0
  for _, line in ipairs(card.lines) do
    local unit = items[line.entity] and one_line(items[line.entity].unit or "") or ""
    line.strip = unit ~= "" and unit or "no unit"
    if not units[line.strip] then units[line.strip], count = true, count + 1 end
  end
  if count < 2 then for _, line in ipairs(card.lines) do line.strip = nil end end
  card.fixed = count < 2 or card.by_unit == true -- there is nothing to choose
  card.split = count > 1 and card.by_unit == true
end

-- The favourite positions, from the entity registry. Home Assistant's own
-- default is used when they were never changed.
function dashboard.favourites(entry)
  local options = list(list(list(entry).options).cover)
  local found = {}
  for _, position in ipairs(list(options.favorite_positions)) do
    position = tonumber(position)
    if position and position >= 0 and position <= 100 and #found < 4 then found[#found + 1] = util.round(position) end
  end
  return #found > 0 and found or nil
end

return dashboard
