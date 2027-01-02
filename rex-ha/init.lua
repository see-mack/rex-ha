-- rex-ha: a Home Assistant block for Rex. See README.md.
--
-- It shows a Home Assistant dashboard. It asks for the address and the
-- token if it has none, or shows a made-up dashboard. This file has the devices, actions, keys and screen. The rest:
--
--   dashboard.lua     makes sections and cards from the dashboard
--   conditions.lua    says which of its cards show now
--   settings.lua      the cards that people hid or kept here, and the tips they saw
--   setup.lua         asks for the address and the token
--   filter.lua        only leaves the rows that match what is typed
--   tips.lua          tips that show once, in a corner
--   dashboard.py      reads the dashboard
--   client.lua        Home Assistant, the token, and whether anyone is watching
--   climate.lua       thermostats
--   weather.lua       the weather and its forecast
--   graph.lua         histories and braille lines
--   demo.lua          the made-up dashboard
--   util.lua          small helpers

local client, demo, graph = require("rex-ha.client"), require("rex-ha.demo"), require("rex-ha.graph")
local dashboard, conditions, filter = require("rex-ha.dashboard"), require("rex-ha.conditions"), require("rex-ha.filter")
local confirm, climate, weather = require("rex-ha.confirm"), require("rex-ha.climate"), require("rex-ha.weather")
local settings, tips, setup = require("rex-ha.settings"), require("rex-ha.tips"), require("rex-ha.setup")
local util = require("rex-ha.util")
local clamp, round, trim, one_line, has_bit = util.clamp, util.round, util.trim, util.one_line, util.has_bit

-- In one table, because Lua limits how many names a file can have.
local SECONDS = {
  day = 24 * 60 * 60, poll = 10, history = 600, history_retry = 60,
  dashboard = 60, -- how often to look for changes to the dashboard
  confirm = 30,   -- how long a question waits for an answer
  woke = 5,       -- a longer gap than this between two ticks means that the computer slept
  settle = 0.3,   -- wait for more key presses before sending a level
  arrive = 15,    -- how long a cover can take to say that it moves to its preset
  message = 4,    -- how long a message stays, such as that something was sent
  hold = 2,       -- then trust the new level over an older answer
}
local INDENT = 5         -- the column where cards, graphs and their title lines start
local AXIS = INDENT + 6  -- the column of a graph's axis, after its labels

-- How sliders move.
local STEP = 5
local RAISING_TURNS_ON = true -- raising a light that is off turns it on at STEP, and unmutes a speaker
local PRESETS = { 0, 25, 50, 100 } -- Home Assistant's own, for covers without favourite positions
local LOW_BATTERY = 20         -- percent, shown as a warning

-- While this is true, everything is drawn dark on light: the focused row.
local reversed = false
local FOCUS = rex.tui.style{
  fg = { light = "#f4f2fa", dark = "#14121c" }, bg = { light = "#2b2740", dark = "#dcd5ee" },
}

local function style(light, dark, more)
  local fields = more or {}
  fields.fg = { light = light, dark = dark }
  local look = rex.tui.style(fields)
  return function(text) return (reversed and FOCUS or look)(text) end
end
local S = {
  title    = style("#1f2430", "#f0f2f8", { bold = true }),
  text     = style("#1f2430", "#d5d9e4"),
  key      = style("#1f2430", "#d5d9e4", { bold = true }),
  dim      = style("#6d7488", "#7d8598"),
  good     = style("#1b7a3d", "#7fd495"),
  warn     = style("#a85a00", "#ffbe5c", { bold = true }),
  error    = style("#b3261e", "#ff7b72", { bold = true }),
  active   = style("#1a56c4", "#7fb0ff", { bold = true }),
  chosen   = style("#0d1b3d", "#ffffff", { bg = { light = "#cfe0ff", dark = "#33415f" }, bold = true }),
  ask      = style("#3d2000", "#ffe9c7", { bg = { light = "#ffe2b8", dark = "#5a3a08" }, bold = true }),
  button   = style("#ffffff", "#1c1206", { bg = { light = "#a85a00", dark = "#ffbe5c" }, bold = true }),
}
-- Halfway from a colour to the background, which is a guess: Rex doesn't say what it is.
local function mute(color, background)
  local out = "#"
  for at = 2, 6, 2 do
    local from, to = tonumber(color:sub(at, at + 1), 16), tonumber(background:sub(at, at + 1), 16)
    out = out .. string.format("%02x", round(from + (to - from) * 0.55))
  end
  return out
end
-- One colour for each line in a graph, in order. While the row of one line has
-- the focus, the other lines are muted. That one isn't bold, because some fonts
-- have bold braille that is hard to read.
local function line_color(light, dark)
  return { plain = style(light, dark), muted = style(mute(light, "#ffffff"), mute(dark, "#14161d")) }
end
local SHARED = line_color("#6d7488", "#7d8598") -- where lines meet
local LINES = {
  line_color("#0b7f77", "#4fd1c5"), line_color("#b5530a", "#ff9d57"), line_color("#1a56c4", "#6ea8ff"), line_color("#9333a8", "#d68cf0"),
  line_color("#8a6d00", "#e6cf5c"), line_color("#c2255c", "#ff7fa8"), line_color("#3f7d20", "#93d36b"), line_color("#5b5bd6", "#a99cff"),
}

-- Devices ---------------------------------------------------------------------

-- What opens or secures the house has a colour for its state. A cover is only
-- exempt if Home Assistant says it is one of these.
local HARMLESS_COVERS = { blind = true, shade = true, curtain = true, shutter = true, awning = true }

local function is_security(device)
  if device.kind == "cover" then return not HARMLESS_COVERS[device.class or ""] end
  return device.kind == "lock" or device.kind == "alarm"
end

local NOT_FOUND = "not found" -- instead of a state, for a card with no device
local DEAD = { unavailable = true, unknown = true, [""] = true, [NOT_FOUND] = true }

local function choice(key, label, domain, service)
  return { key = key, label = label, domain = domain, service = service }
end

-- What can be done with a device now: a list of choices, or nil and why not.
local function choices_for(device)
  local state = device.state
  if DEAD[state] then return nil, device.name .. " is unavailable" end
  if device.kind == "light" then
    local to = state == "on" and "off" or "on"
    return { choice("y", "Turn " .. to, device.domain, "turn_" .. to) }
  end
  if device.kind == "run" then
    if state == "running" and not device.again then return nil, device.name .. " is still running" end
    return { choice("y", util.RUNS[device.domain][1], device.domain, util.RUNS[device.domain][2]) }
  end
  if device.kind == "lock" then
    if device.code then return nil, device.name .. " needs a code. Use Home Assistant" end
    if state == "locked" then return { choice("y", "Unlock", "lock", "unlock") } end
    if state == "unlocked" or state == "open" then return { choice("y", "Lock", "lock", "lock") } end
  elseif device.kind == "cover" then
    if state == "closed" then return { choice("y", "Open", "cover", "open_cover") } end
    if state == "open" then return { choice("y", "Close", "cover", "close_cover") } end
    if state == "opening" or state == "closing" then return { choice("y", "Stop", "cover", "stop_cover") } end
  elseif device.kind == "alarm" then
    if device.code then return nil, device.name .. " needs a code. Use Home Assistant" end
    if state == "disarmed" then
      return {
        choice("h", "Arm home", "alarm_control_panel", "alarm_arm_home"),
        choice("a", "Arm away", "alarm_control_panel", "alarm_arm_away"),
      }
    end
    return { choice("y", "Disarm", "alarm_control_panel", "alarm_disarm") }
  end
  return nil, device.name .. " is " .. state .. ", so nothing was sent"
end

-- The preset a cover is at, if any. Motors can stop a percent off.
local function preset_at(device)
  if not device.position or device.state == "opening" or device.state == "closing" then return nil end
  local best
  for i, preset in ipairs(device.presets) do
    local off = math.abs(preset - device.position)
    if off <= 1 and (not best or off < math.abs(device.presets[best] - device.position)) then best = i end
  end
  return best
end

-- The move to a preset that a cover was told to make here, while that still says
-- where it is going. It has the preset's `index` and `position`, and `sent`, the
-- time that it went out. An arrow key waits a moment before that.
local function heading_of(self, device)
  local heading = self.cache.headings[device.key]
  if not heading then return nil end
  local position, state = device.position, device.state
  local over = heading.id ~= device.id or not position or DEAD[state] or (device.presets or {})[heading.index] ~= heading.position
  if heading.sent and not over then
    -- Some covers only say that they moved once they are there, so give it time.
    local late, off = os.time() - heading.sent > SECONDS.arrive, heading.position - position
    if state == "opening" then over = late and off < -1
    elseif state == "closing" then over = late and off > 1
    else over = late or not heading.turned and math.abs(off) <= 1 end
  end
  if over then self.cache.headings[device.key] = nil return nil end
  return heading
end

local function is_on(device) return device.kind == "light" and device.state == "on" end

-- A light that is on, a speaker that isn't muted, or a toggle's cover that isn't closed.
local function is_active(device)
  if util.is_toggle_cover(device) then return not DEAD[device.state] and device.state ~= "closed" end
  return is_on(device) or device.kind == "speaker" and device.state == "on"
end

-- The level after moving by `step`, or nil if it can't move.
local function next_level(device, step)
  if DEAD[device.state] then return nil end
  if device.kind == "speaker" then
    if not device.level then return nil end
    if not is_active(device) and (step < 0 or not RAISING_TURNS_ON) then return nil end
    return clamp(device.level + step, 0, 100)
  end
  if not device.dimmable then return nil end
  if not is_on(device) then
    if step > 0 and RAISING_TURNS_ON then return step end
    return nil
  end
  return clamp((device.level or 0) + step, 0, 100)
end

-- A card says what it says on the dashboard, until its state changes here.
local function device_value(device)
  local text = device.state == "" and "unknown" or device.state:gsub("_", " ")
  if not device.said then return text end
  if device.state == device.said.state and device.said.text then return device.said.text end
  return text:sub(1, 1):upper() .. text:sub(2)
end

-- A battery is a percentage, or "ok" or "low" when that is all it reports.
local function battery_text(battery) return type(battery) == "number" and battery .. "%" or battery end

local function is_battery_low(battery)
  return battery == "low" or type(battery) == "number" and battery <= LOW_BATTERY
end

local function device_text(device)
  if device.kind == "player" then
    return device.name .. " " .. device_value(device) .. (device.title and ", " .. device.title or "")
  end
  local text = device.name .. " " .. device_value(device)
  if device.presets and device.position then text = text .. " " .. device.position .. "%" end
  if device.battery then text = text .. ", battery " .. battery_text(device.battery) end
  if device.kind == "climate" and climate.targets(device) then text = text .. ", target " .. climate.targets(device) end
  if is_active(device) and device.level then text = text .. " " .. device.level .. "%" end
  return text
end

-- What a row shows of that. A dashboard can hide a state, unless there is something wrong.
local function shown_value(device)
  if device.said and not device.said.text and not DEAD[device.state] then return "" end
  return device_value(device)
end

local function device_look(device)
  local state = device.state
  if device.kind == "reading" then return DEAD[state] and S.dim or device.low and S.warn or S.text end
  if device.kind == "light" or device.kind == "speaker" then return is_active(device) and S.text or S.dim end
  if device.kind == "player" then return device.title and S.text or S.dim end
  if device.kind == "run" or device.kind == "weather" then return DEAD[state] and S.dim or S.text end
  if device.kind == "climate" then return (DEAD[state] or state == "off") and S.dim or S.text end
  if util.is_toggle_cover(device) and not is_security(device) then return is_active(device) and S.text or S.dim end
  if state == "triggered" or state == "jammed" then return S.error end
  if DEAD[state] then return S.dim end
  if device.kind == "alarm" then return state:match("^armed") and S.good or S.text end
  if device.kind == "lock" then return state == "locked" and S.good or S.warn end
  if not is_security(device) then return S.text end
  return state == "closed" and S.good or S.warn
end

-- Sections ---------------------------------------------------------------------

-- Makes the sections on the screen from the dashboard's. The two functions say
-- what each card's device and each line's reading are now.
local function make_rooms(layout, device_for, series_for)
  local rooms = {}
  for _, section in ipairs(layout) do
    local room = { name = section.name, key = section.key, devices = {}, lines = {}, badges = section.badges, tab = section.tab }
    for _, card in ipairs(section) do
      if card.card == "graph" then
        room.graph = card
        for i, line in ipairs(card.lines) do
          local series = series_for(line)
          series.key, series.strip, series.look = line.key, line.strip, LINES[(i - 1) % #LINES + 1]
          series.hours, series.period, series.stat = card.hours, card.period, card.stat
          -- Graphs of the same entity can cover different times.
          series.group = table.concat({ series.hours, series.period or "", series.stat or "" }, " ")
          series.slot = series.id and series.id .. " " .. series.group
          series.unit, series.history = series.unit or "", graph.new_history()
          room.lines[i] = series
        end
      else
        local device = device_for(card)
        device.key, device.card = card.key, device.card or card.card
        device.id = device.id or device.key
        room.devices[#room.devices + 1] = device
      end
    end
    rooms[#rooms + 1] = room
  end
  return rooms
end

-- The list on the screen. A collapsed section only has its first row. A
-- graph's rows are its legend, and the graph is drawn under the last one. With a
-- filter, a card that matches can also be there without its section.
local function build_rows(self)
  local rows = {}
  local function add(row) rows[#rows + 1] = row end
  for _, room in ipairs(self.cache.rooms) do
    local shows, open, matches = filter.section(self, room)
    if shows then add{ key = room.key, section = room.key, room = room } end
    for _, device in ipairs(room.devices) do
      if open or matches and not device.hidden and matches(device) then
        add{ key = device.key, section = room.key, room = room, device = device, loose = not open }
      end
    end
    for i, series in ipairs(room.lines) do
      if open or matches and not room.graph_hidden and matches(series) then
        add{ key = series.key, section = room.key, room = room, series = series, number = i, last = open and i == #room.lines, loose = not open }
      end
    end
  end
  self.cache.rows = rows
end

-- The row with the focus, and its number. While someone types a filter, there is none.
local function focused(self)
  local rows, filtering = self.cache.rows, self.cache.filter
  if filtering and filtering.line then return nil, 0 end
  for i, row in ipairs(rows) do
    if row.key == self.state.focus then return row, i end
  end
  if filtering then return nil, 0 end
  return rows[1], 1
end

-- By its row, because a dashboard can have several cards for one entity.
local function find_device(self, key)
  for _, room in ipairs(self.cache.rooms) do
    for _, device in ipairs(room.devices) do
      if device.key == key then return device, room end
    end
  end
end

-- The device as it is now. A poll may have replaced it since it was drawn.
local function latest(self, device) return find_device(self, device.key) or device end

-- Takes the cards that were hidden here out of a section, unless they are being
-- looked at. The section still has them all, to show them again.
local function leave_out_hidden(self, room, covered)
  local c = self.cache
  room.all = room.all or { devices = room.devices, lines = room.lines, graph = room.graph }
  local count, devices, revealed = 0, {}, c.revealed[room.key]
  for _, device in ipairs(room.all.devices) do
    -- A battery's own row says nothing new when its device says it.
    device.spare = device.is_battery and covered[device.id] == true
    device.hidden = settings.is("hidden", c.place, device.key) or device.spare and not settings.is("shown", c.place, device.key)
    if device.hidden then count = count + 1 end
    if revealed or not device.hidden then devices[#devices + 1] = device end
  end
  local graph = room.all.graph
  room.graph_hidden = graph ~= nil and settings.is("hidden", c.place, graph.key)
  if room.graph_hidden then count = count + 1 end
  local shows = graph and (revealed or not room.graph_hidden)
  room.devices, room.graph, room.lines, room.hidden = devices, shows and graph or nil, shows and room.all.lines or {}, count
  if count == 0 then c.revealed[room.key] = nil end
end

-- The focus is kept by name, so it stays put when the list changes. If its row
-- is gone, it goes to the nearest section title above, and never to another
-- device: a row can go away just as someone presses Enter.
local function set_rooms(self, rooms)
  local c = self.cache
  -- The batteries that another row on this tab shows, if that row isn't hidden.
  local covered = {}
  for _, room in ipairs(rooms) do
    for _, device in ipairs((room.all or room).devices) do
      if device.battery_id and not settings.is("hidden", c.place, device.key) then covered[device.battery_id] = true end
    end
  end
  for _, room in ipairs(rooms) do leave_out_hidden(self, room, covered) end
  local last, before = focused(self)
  c.rooms = rooms
  build_rows(self)
  local row = focused(self)
  if c.filter then
    if not row and not c.filter.line then filter.to_line(self) end
  elseif row and row.key ~= self.state.focus and self.state.focus then
    local to = c.rows[1].key
    for i, one in ipairs(c.rows) do
      if not one.device and not one.series and (i <= before or last and one.key == last.section) then to = one.key end
      if last and to == last.section then break end
    end
    self.state.focus = to
  end
  if c.picker then
    local device = find_device(self, c.picker.key)
    if not device or device.id ~= c.picker.id or device.key ~= self.state.focus then c.picker = nil end
  end
end

-- The sections of the tab that is open.
local function open_tab(self)
  local c, state, rooms = self.cache, self.state, {}
  if not c.tabs or #c.tabs == 0 then return c.all end
  local open = c.tabs[1].key
  for _, tab in ipairs(c.tabs) do if tab.key == state.tab then open = tab.key end end
  c.tab = open
  for _, room in ipairs(c.all) do if room.tab == open then rooms[#rooms + 1] = room end end
  return rooms
end

-- A message goes away by itself. What went wrong stays until the next action, so
-- that nobody misses it, and so does what is still being sent.
local function say(self, message, failed, stays)
  local c, said = self.cache, {}
  c.message, c.failed, c.said = message, failed or false, said
  if message and not failed and not stays then
    self:after(SECONDS.message, function()
      if c.said == said then c.message = nil self:redraw() end
    end)
  end
  self:redraw()
end

-- Home Assistant --------------------------------------------------------------

-- Waiting for a command inside one of a block's own callbacks holds up its
-- keys, so each request runs from a timer that belongs to the plugin. Jobs
-- can't be wrapped in pcall: before 1.1.0-preview.4, a command can't wait there.
local function enqueue(job) rex.after(0, job) end

local function percent(value) return tonumber(value) and clamp(round(tonumber(value)), 0, 100) or nil end

-- The level of a battery, from its entity. For one that only says on or off, on means low.
local function battery_level(item)
  if item.domain == "binary_sensor" then return item.state == "on" and "low" or item.state == "off" and "ok" or nil end
  return percent(item.state)
end

local function player_device(item, state)
  if not DEAD[state] and state ~= "playing" and state ~= "paused" then state = "idle" end
  local text = util.text
  local sources = {}
  for _, name in ipairs(type(item.sources) == "table" and item.sources or {}) do
    if type(name) == "string" then sources[#sources + 1] = name end
  end
  return {
    kind = "player", card = item.spotify == true and "spotify" or nil, id = item.id, state = state, level = tonumber(item.volume) and percent(tonumber(item.volume) * 100),
    features = tonumber(item.features) or 0,
    title = text(item.title), artist = dashboard.media_text(item), duration = tonumber(item.duration),
    position = tonumber(item.position), position_at = os.time() - (tonumber(item.age) or 0),
    source = type(item.source) == "string" and item.source or nil, sources = sources,
  }
end

-- Returns the device of a card, and for some what its row says.
local function live_device(self, card, items)
  if card.note or card.statistic then return { kind = "reading", state = card.note or card.said } end
  local item = items[card.entity]
  if card.card == "reading" and item then
    return {
      kind = "reading", id = item.id, state = one_line(item.state or ""),
      low = item.class == "battery" and is_battery_low(battery_level(item)),
    }
  end
  if not item then return { kind = "missing", state = NOT_FOUND } end
  local state = one_line(item.state or "")
  if card.card == "player" then return player_device(item, state) end
  if card.card == "run" then return util.runnable(item, state) end
  if card.card == "climate" then return climate.device(item, state, self.cache.fahrenheit) end
  if card.card == "weather" then return weather.device(item, state, card.weather, self.cache.forecasts) end
  if item.domain == "media_player" then
    -- A player that is off has no volume to show or change.
    local volume = tonumber(item.volume)
    if not DEAD[state] then state = not volume and "off" or item.muted == true and "muted" or "on" end
    return {
      kind = "speaker", id = item.id, state = state, level = volume and percent(volume * 100),
      mutable = has_bit(tonumber(item.features) or 0, 8), step = card.buttons,
    }
  end
  if item.domain == "light" or item.domain == "switch" or item.domain == "input_boolean" then
    local level = tonumber(item.level) or 0
    return {
      kind = "light", domain = item.domain, id = item.id, state = state, dimmable = item.dimmable == true,
      level = level > 0 and util.brightness(level) or nil,
    }
  end
  local kind = item.domain == "alarm_control_panel" and "alarm" or item.domain
  local needs_code = item.code == true
  if kind == "alarm" and state == "disarmed" then needs_code = needs_code and item.arm_code == true end
  return {
    kind = kind, id = item.id, state = state, class = item.class, code = kind ~= "cover" and needs_code,
    -- 4 means it can move to a position. Others only open and close.
    presets = card.card == "preset" and has_bit(tonumber(item.features) or 0, 4) and (card.presets or PRESETS) or nil,
    position = kind == "cover" and percent(item.cover_position) or nil,
  }
end

local function build_rooms(self, answer, answers)
  local items, _ = {}, nil
  table.sort(answer, function(a, b) return tostring(a.id) < tostring(b.id) end)
  for _, item in ipairs(answer) do
    if util.entity_id(item.id) then
      items[item.id] = item
      if item.class == "timestamp" or item.class == "uptime" then item.time = client.parse_time(item.state) end
    end
  end
  local c = self.cache
  local layout, now = nil, os.time()
  local about = { items = items, answers = answers, user = c.user, person = c.needs.person, columns = c.columns or 100, now = now }
  layout, _, c.tabs = dashboard.sections(c.config, c.user, function(all, host) return conditions.met(all, about, host) end)
  for _, section in ipairs(layout) do
    for _, badge in ipairs(section.badges) do
      local item = items[badge.entity]
      badge.name = dashboard.name(badge.title, item, badge.entity)
      badge.text = not item and "-" or DEAD[item.state] and "—" or dashboard.state(badge.content, item, now)
      badge.battery = item and item.class == "battery"
      badge.low = badge.battery and is_battery_low(battery_level(item))
    end
    for _, card in ipairs(section) do
      if card.card == "preset" then card.presets = c.favourites[card.entity] end
      if card.statistic then
        card.said = dashboard.statistic(card, (c.statistics[card.statistic.id] or {}).answer, items[card.entity or ""])
      end
      if card.lines then dashboard.set_strips(card, items) end
    end
  end
  return make_rooms(layout, function(card)
    local item, device, text = items[card.entity], live_device(self, card, items)
    device.name = card.name or dashboard.name(card.title, item, card.entity)
    device.confirmation = card.confirmation
    if item and not card.statistic and not card.note then
      device.said = { state = device.state, text = text or card.content and dashboard.state(card.content, item, now) }
      if card.thermostat and card.card == "climate" and not DEAD[device.state] then device.said.text = climate.text(item) end
      if device.kind == "run" and card.content and not DEAD[device.state] and (device.state == "running" or not card.own_content) then
        device.said.text = device.state == "running" and "Running" or util.RUNS[item.domain][1]
      end
      -- A percentage is always there. A battery that only says "low" or not is there when it's low.
      local battery = (item.domain == "cover" or item.domain == "lock") and type(item.battery) == "table" and item.battery
      if battery and not DEAD[device.state] then
        local level = battery_level(battery)
        if level then device.battery_id, device.battery = battery.id, level ~= "ok" and level or nil end
      end
      device.is_battery = card.card == "reading" and item.class == "battery"
      -- What a cover is doing, without its position, if the card says just those two.
      if dashboard.is_position(card.content) then device.said.word = one_line(item.text or item.state or ""):lower() end
      -- Only what the card itself has. A slider needs a light that can be dimmed.
      if device.kind == "light" and card.card == "toggle" then device.dimmable = false end
      if card.card == "slider" and not device.dimmable then device.card = "toggle" end
    end
    return device
  end, function(line)
    local item = items[line.entity]
    return {
      name = dashboard.name(line.title, item, line.entity),
      id = item and item.id, value = item and tonumber(item.state), unit = item and one_line(item.unit or ""),
      problem = not item and NOT_FOUND or not tonumber(item.state) and one_line(item.text or item.state or "") or nil,
    }
  end)
end

-- The demo is built once, and then its devices change by themselves.
local function start_demo(self)
  local c = self.cache
  c.title, c.config, c.needs, c.favourites, c.forecasts = demo.TITLE, demo.CONFIG, {}, {}, demo.forecasts()
  local items, histories = demo.items()
  c.all = build_rooms(self, items, {})
  for _, room in ipairs(c.all) do
    for _, series in ipairs(room.lines) do series.history = histories[series.id] or series.history end
  end
  set_rooms(self, open_tab(self))
end

local function each_series(self, run)
  for _, room in ipairs(self.cache.rooms) do
    for _, series in ipairs(room.lines) do run(series, room) end
  end
end

-- Asks for the histories in as few requests as it can: one for each length of
-- time. Averages come from Home Assistant's statistics, and are lists of their own.
local function load_history(self)
  local c, groups, order = self.cache, {}, {}
  local tab = c.tab
  c.history_at = os.time() -- so that another read doesn't start before this one is done
  each_series(self, function(series)
    if not series.id then return end
    local group = groups[series.group]
    if not group then
      group = { ids = {}, slots = {}, series = series }
      groups[series.group], order[#order + 1] = group, group
    end
    if not group.slots[series.id] then group.ids[#group.ids + 1] = series.id group.slots[series.id] = series.slot end
  end)
  local failed
  for _, group in ipairs(order) do
    local span, period, stat = group.series.hours * 60 * 60, group.series.period, group.series.stat
    local from, answer = os.date("!%Y-%m-%dT%H:%M:%SZ", os.time() - span - (period and 2 * 60 * 60 or 0)), nil
    if period then
      local results = client.read(c.url, { {
        type = "recorder/statistics_during_period", start_time = from, statistic_ids = group.ids, period = period, types = { stat },
      } })
      answer = results and results[1]
    else
      answer = client.request(c.url, "GET", "/api/history/period" .. (span ~= SECONDS.day and "/" .. from or "")
        .. "?minimal_response&no_attributes&significant_changes_only=0" .. "&filter_entity_id=" .. table.concat(group.ids, ","))
    end
    if c.closed then return end
    if type(answer) ~= "table" then failed = true
    elseif period then
      for id, list in pairs(answer) do
        local history = graph.new_history()
        for _, entry in ipairs(type(list) == "table" and list or {}) do
          local value, first, last = tonumber(entry[stat]), tonumber(entry.start), tonumber(entry["end"])
          if value and first and last then
            history.times[#history.times + 1], history.values[#history.values + 1] = (first + last) / 2000, value
          end
        end
        if group.slots[id] then c.histories[group.slots[id]] = history end
      end
    else
      for _, list in ipairs(answer) do
        local slot = type(list) == "table" and list[1] and group.slots[list[1].entity_id or ""]
        if slot then
          local history = graph.new_history()
          for _, entry in ipairs(list) do
            local time, value = client.parse_time(entry.last_changed or entry.last_updated), tonumber(entry.state)
            if time and value then graph.add_sample(history, time, value, span) end
          end
          c.histories[slot] = history
        end
      end
    end
  end
  c.history_error = failed == true
  each_series(self, function(series) series.history = c.histories[series.slot or ""] or series.history end)
  if c.tab == tab then c.history_at = os.time() - (failed and SECONDS.history - SECONDS.history_retry or 0) end
  self:redraw()
end

local function check_confirm(self)
  local ask = self.cache.confirm
  if not ask then return end
  local device = find_device(self, ask.key)
  if confirm.has_changed(ask, device) then
    self.cache.confirm = nil
    say(self, ask.name .. " changed while you were deciding, so nothing was sent", true)
  end
end

-- Lights and speakers change on the screen at once. Until Home Assistant has caught up, an
-- answer that is on its way may still have the old value.
local function keep_held(self, rooms)
  local by_key = {}
  for _, room in ipairs(rooms) do
    for _, device in ipairs(room.devices) do by_key[device.key] = device end
  end
  for slot, held in pairs(self.cache.held) do
    if held.till and os.time() > held.till then
      self.cache.held[slot] = nil
    elseif by_key[held.key] and by_key[held.key].id == held.id then
      for name, value in pairs(held.fields) do by_key[held.key][name] = value end
    end
  end
end

-- Finds the dashboard to show when the options don't name one: the one that Home
-- Assistant opens for this user, or else the first that has cards to read. It
-- makes some pages itself, such as its own Home, and those have none.
-- Returns its name, or nil and what went wrong.
local function find_dashboard(self)
  local c = self.cache
  local results, err = client.read(c.url, {
    { type = "frontend/get_user_data", key = "core" }, { type = "frontend/get_system_data", key = "core" }, { type = "lovelace/dashboards/list" },
  })
  if not results then return nil, err end
  for _, name in ipairs(dashboard.candidates(results[1], results[2], results[3])) do
    if c.closed then return nil end
    local found = client.read(c.url, { dashboard.request(name) })
    if found and dashboard.is_readable(found[1]) then return name end
  end
  return nil, "No dashboard with cards. See docs/configuration.md"
end

-- Reads the dashboard and finds out what it needs. If that fails later on, the
-- block goes on with the one it has.
local function load_dashboard(self)
  local c = self.cache
  -- So that another read doesn't start before this one is done, and a failed one waits its turn.
  if c.layout then c.dashboard_at = os.time() end
  local name, problem = c.dashboard, nil
  if not name then name, problem = find_dashboard(self) end
  if c.closed then return end
  if not name then return problem end
  local results, err = client.read(c.url, { dashboard.request(name), { type = "auth/current_user" }, { type = "lovelace/dashboards/list" }, { type = "get_config" } })
  if c.closed then return end
  local config, user = results and results[1], results and results[2]
  if type(config) ~= "table" then return results and "There is no dashboard called " .. name or err end
  local title = dashboard.title(name, results[3])
  if not dashboard.is_readable(config) then return "Home Assistant makes " .. name .. " itself, so it has no cards to read" end
  local units = type(results[4]) == "table" and results[4].unit_system
  c.fahrenheit = type(units) == "table" and units.temperature == "°F" -- the default steps of a thermostat
  user = type(user) == "table" and type(user.id) == "string" and user.id:match("^%w+$") or nil
  -- Everything that could show, on every tab.
  local needs = { entities = {}, remote = {} }
  local layout, covers, tabs = dashboard.sections(config, user, function(all, host)
    conditions.collect(all, needs, host)
    return true
  end)
  if #tabs == 0 then return "The dashboard has no tabs for this user" end
  if #layout == 0 then return "The dashboard has no cards" end
  local favourites = {}
  if #covers > 0 then
    results = client.read(c.url, { { type = "config/entity_registry/get_entries", entity_ids = covers } })
    if c.closed then return end
    local entries = results and results[1] or {}
    for _, id in ipairs(covers) do favourites[id] = dashboard.favourites(entries and entries[id]) end
  end
  if needs.person then
    needs.person = nil
    if user then
      local people = client.request(c.url, "POST", "/api/template",
        { template = "{{ states.person | selectattr('attributes.user_id', 'eq', '" .. user .. "') | map(attribute='entity_id') | list | to_json }}" })
      if c.closed then return end
      needs.person = type(people) == "table" and util.entity_id(people[1]) or nil
    end
  end
  local place = c.url .. " " .. name -- what the hidden cards belong to
  problem = settings.load(place, dashboard.keys(config, user))
  if problem and problem ~= c.settings_problem then say(self, problem, true) end
  c.settings_problem = problem
  settings.start_closed(self, place)
  c.dashboard, c.place, c.title = name, place, title
  c.config, c.user, c.needs, c.favourites, c.layout, c.dashboard_at = config, user, needs, favourites, layout, os.time()
end

-- Asks Home Assistant about the conditions that only it can check. Without an
-- answer it isn't known if a card shows, and then it doesn't.
local function check_conditions(self)
  local c, commands, answers = self.cache, {}, {}
  local remote = c.needs and c.needs.remote or {}
  if #remote == 0 then return answers end
  for i, one in ipairs(remote) do commands[i] = { type = "test_condition", condition = one } end
  local results = client.read(c.url, commands)
  if not results then return nil end
  for i, one in ipairs(remote) do
    local result = type(results[i]) == "table" and results[i].result
    if type(result) == "boolean" then answers[one] = result end
  end
  return answers
end

local begin -- opens the dashboard from the start, see the end of this file
local open_blocks = {}

local function has_fixed_address(self) return trim(self.options.url or "") ~= "" end

local function open_setup(self, step, problem)
  local c, state = self.cache, self.state
  local shows = #c.rows > 0
  c.confirm, c.picker = nil, nil
  setup.open(self, {
    step = step, address = c.url, fixed = has_fixed_address(self), problem = problem, enqueue = enqueue,
    leaves = shows and "back" or nil,
    back = function()
      if not shows then return self:close() end
      c.setup = nil
      self:redraw()
    end,
    demo = function()
      state.demo = true
      begin(self)
    end,
    connect = function(url)
      if not has_fixed_address(self) then
        problem = settings.save_address(url)
        state.url, state.demo = url, nil
      end
      begin(self)
      if problem then say(self, problem, true) end
      for block in pairs(open_blocks) do -- that wait for the same token
        if block ~= self and block.cache.setup and block.cache.url == url then begin(block) end
      end
    end,
  })
end

-- Home Assistant can't be read. Without a dashboard to show, a token that is
-- missing or doesn't work opens the setup screen.
local function cannot_read(self, problem)
  local c = self.cache
  local wants = client.wants_token(c.url)
  if wants and not c.loaded then return open_setup(self, "token", wants ~= client.NO_TOKEN and wants or nil) end
  -- What is on the screen may be old now, so don't act on it.
  c.offline, c.confirm = problem, nil
  self:redraw()
end

local function load_states(self)
  local c = self.cache
  if not c.dashboard_at or os.time() - c.dashboard_at >= SECONDS.dashboard then
    local problem = load_dashboard(self)
    if c.closed then return end
    if problem and not c.layout then return cannot_read(self, problem) end
  end
  local wanted, listed, attributes, needs = {}, {}, {}, c.needs
  local function want(id, content)
    if not id then return end
    if not listed[id] then wanted[#wanted + 1], listed[id] = "'" .. id .. "'", true end -- dashboard.lua only lets IDs through, without quotes
    local names = dashboard.attributes(content)
    if #names > 0 then attributes[id] = (attributes[id] or "") .. "'" .. table.concat(names, "','") .. "'," end
  end
  for _, section in ipairs(c.layout) do
    for _, badge in ipairs(section.badges) do want(badge.entity, badge.content) end
    for _, card in ipairs(section) do
      want(card.entity, card.content)
      if card.card == "run" then want(card.entity, { "mode", "current", "max" })
      elseif card.card == "climate" then want(card.entity, climate.ATTRIBUTES)
      elseif card.card == "weather" then want(card.entity, weather.attributes(card.weather)) end
      for _, line in ipairs(card.lines or {}) do want(line.entity) end
    end
  end
  for _, one in ipairs(needs.entities) do want(one.entity, { one.attribute }) end
  want(needs.person, { "in_zones" })
  local extra = {}
  for id, names in pairs(attributes) do extra[#extra + 1] = "'" .. id .. "':[" .. names .. "]" end
  local body = { template = "{%- set wanted = [" .. table.concat(wanted, ",") .. "] -%}{%- set attributes = {"
    .. table.concat(extra, ",") .. "} -%}" .. client.TEMPLATE }
  local answer, err = client.request(self.cache.url, "POST", "/api/template", body)
  if c.closed then return end
  if type(answer) ~= "table" then return cannot_read(self, err or "Home Assistant sent an unexpected answer") end
  client.read_statistics(c.url, c.layout, c.statistics)
  weather.read(c.url, c.layout, answer, c.forecasts)
  if c.closed then return end
  local answers = check_conditions(self)
  if c.closed then return end
  -- The dashboard may have been read again in the meantime, and then this is about the old one.
  if c.needs ~= needs then return end
  if answers then c.answers = answers else answers = c.answers or {} end
  c.offline, c.loaded = nil, true
  c.all = build_rooms(self, answer, answers)
  local rooms, now = open_tab(self), os.time()
  for _, room in ipairs(rooms) do
    for _, series in ipairs(room.lines) do
      if series.id then
        local history = c.histories[series.slot]
        if not history then history, c.history_at = graph.new_history(), nil end -- a new line needs its history
        if series.value and not series.period then graph.add_sample(history, now, series.value, series.hours * 60 * 60) end
        c.histories[series.slot], series.history = history, history
      end
    end
  end
  keep_held(self, c.all)
  set_rooms(self, rooms)
  check_confirm(self)
  self:redraw()
  if not c.history_at or now - c.history_at >= SECONDS.history then load_history(self) end
end

-- Finds out if anyone can see the block, and only then reads Home Assistant.
local function check_paused(self)
  local c = self.cache
  if c.waiting then return end
  c.waiting = true
  enqueue(function()
    c.waiting = false
    if c.closed then return end
    c.paused = client.is_asleep() and "asleep" or not client.has_app() and "no client" or nil
    if c.paused then return end
    if c.demo or c.setup then self:redraw() else load_states(self) end
  end)
end

local function refresh(self, all)
  local c = self.cache
  if c.demo or c.setup or c.bad_options then return end
  if all then
    c.dashboard_at = nil
    local wants = client.wants_token(c.url)
    if wants then return open_setup(self, "token", wants) end
  end
  check_paused(self)
end

-- A paused block goes on as soon as an app connects.
rex.on("client_connected", function()
  for block in pairs(open_blocks) do
    if block.cache.paused then check_paused(block) end
  end
end)

-- Sends one or more commands in order, and stops at the first that fails.
local function live_send(self, device, commands, held)
  local last = commands[#commands]
  local label = last.whole and last.label or last.label .. " " .. device.name
  -- A light or speaker shows its new state on its row, so it only needs a
  -- message if it fails.
  if not held then say(self, label .. ": sending", false, true) end
  enqueue(function()
    local c = self.cache
    local failure
    for _, command in ipairs(commands) do
      if c.closed then return end
      local body = { entity_id = device.id }
      for name, value in pairs(command.data or {}) do body[name] = value end
      local answer, err = client.request(self.cache.url, "POST", "/api/services/" .. command.domain .. "/" .. command.service, body)
      if answer == nil then failure = err break end
    end
    if c.closed then return end
    if held then
      held.till = os.time() + SECONDS.hold
      if failure and c.held[held.slot] == held then c.held[held.slot] = nil end
    end
    if failure and last.heading and c.headings[device.key] == last.heading then c.headings[device.key] = nil end
    if failure then
      -- After a timeout it isn't known whether it worked, so never say it didn't.
      say(self, label .. " may not have worked. " .. failure, true)
    elseif not held then
      say(self, label .. ": sent")
    end
    load_states(self)
  end)
  self:after(SECONDS.hold + 2, function() refresh(self) end)
end

-- Actions ---------------------------------------------------------------------

-- The only way to reach Home Assistant's services.
local function send(self, device, commands, held)
  if not commands[1].heading then self.cache.headings[device.key] = nil end -- such as a stop
  if self.cache.demo then
    if not held then demo.send(self, device, commands[1]) end -- change() already did the rest
    return
  end
  live_send(self, device, commands, held)
end

local function command(label, domain, service, data)
  return { label = label, domain = domain, service = service, data = data }
end

-- Changes a light, speaker or Spotify. Its row changes at once, and the
-- commands go out when the keys have been still for a moment, so holding an
-- arrow key sends one command instead of twenty. A later change replaces one
-- that is waiting in the same slot: Spotify has one for each thing it can change.
local function change(self, device, fields, commands, wait, slot)
  local c = self.cache
  slot = slot and device.key .. ":" .. slot or device.key
  local held = { key = device.key, id = device.id, slot = slot, fields = fields, waiting = true }
  c.held[slot] = held
  for name, value in pairs(fields) do device[name] = value end
  say(self, nil)
  self:after(wait, function()
    if c.held[slot] ~= held then return end
    held.waiting = false
    if c.offline then
      c.held[slot] = nil
      return say(self, "Not connected, so nothing was sent", true)
    end
    send(self, device, commands, held)
    if c.demo then c.held[slot] = nil end
  end)
end

local function switch_light(self, device, wait)
  local state = is_on(device) and "off" or "on"
  change(self, device, { state = state, level = device.level }, { command("Turn " .. state, device.domain or "light", "turn_" .. state) }, wait or 0)
end

local function volume_command(level)
  return command("Set the volume of", "media_player", "volume_set", { volume_level = level / 100 })
end

local function mute_command(muted)
  return command(muted and "Mute" or "Unmute", "media_player", "volume_mute", { is_volume_muted = muted })
end

-- Muting keeps the level, so that unmuting goes back to it.
local function mute(self, device)
  if not device.level then return say(self, device.name .. " is " .. device_value(device), true) end
  if not device.mutable then return say(self, device.name .. " can't be muted", true) end
  local muted = device.state ~= "muted"
  local commands = { mute_command(muted) }
  -- A level that hasn't been sent yet would be lost.
  local held = self.cache.held[device.key]
  if held and held.waiting then table.insert(commands, 1, volume_command(device.level)) end
  change(self, device, { state = muted and "muted" or "on", level = device.level }, commands, 0)
end

local function set_level(self, device, level)
  if device.kind == "speaker" then
    local commands = { volume_command(level) }
    if device.state == "muted" then
      if not device.mutable then return end
      commands[2] = mute_command(false)
    else
      -- Keep an unmute that hasn't been sent yet.
      local held = self.cache.held[device.key]
      if held and held.waiting and held.unmute then commands[2] = mute_command(false) end
    end
    change(self, device, { state = "on", level = level }, commands, SECONDS.settle)
    self.cache.held[device.key].unmute = commands[2] ~= nil
  elseif level == 0 then
    -- Home Assistant's own slider stops at 1%. Here 0% is off.
    if is_on(device) then switch_light(self, device, SECONDS.settle) end
  else
    change(self, device, { state = "on", level = level }, { command("Turn on", "light", "turn_on", { brightness_pct = level }) }, SECONDS.settle)
  end
end

local function cancel(self, message)
  self.cache.confirm = nil
  say(self, message or "Cancelled. Nothing was sent")
end

local function can_act(self)
  local c = self.cache
  if c.confirm or c.too_small then return false end
  if c.offline then say(self, "Not connected, so nothing was sent", true) return false end
  return true
end

-- Media players: Spotify and others --------------------------------------------

local function is_spotify(device) return device.card == "spotify" end

-- What Home Assistant says a player can do. Spotify's list changes: with
-- nothing playing it can only choose a speaker, and a phone may have no volume.
local CAN = {
  pause = 1, seek = 2, volume = 4, previous = 16, next = 32, play_media = 512, speakers = 2048, play = 16384, browse = 131072,
}

local function has_feature(device, what) return has_bit(device.features, CAN[what]) end

local function player_can(self, device, what)
  -- Spotify's features come and go, so it says why. Others just lack them.
  if not is_spotify(device) and not has_feature(device, what) or not can_act(self) then return false end
  if not DEAD[device.state] and has_feature(device, what) then return true end
  local why = "Spotify can't do that on " .. (device.source or "this speaker")
  if DEAD[device.state] then why = device.name .. " is unavailable"
  elseif device.features == 0 then why = "Home Assistant can't control this Spotify account. It needs Premium"
  elseif device.state == "idle" then why = "Nothing is playing. Press o to choose a speaker first" end
  say(self, why, true)
  return false
end

local function player_position(device)
  local position = device.position or 0
  if device.state == "playing" and device.position_at then position = position + os.time() - device.position_at end
  return clamp(position, 0, math.max(device.duration or 0, 0))
end

local function player_play(self, device)
  local playing = device.state == "playing"
  if not player_can(self, device, playing and "pause" or "play") then return end
  local fields = { state = playing and "paused" or "playing", position = player_position(device), position_at = os.time() }
  change(self, device, fields,
    { command(playing and "Pause" or "Play", "media_player", playing and "media_pause" or "media_play") }, 0, "play")
end

local function player_skip(self, device, step)
  if not player_can(self, device, step > 0 and "next" or "previous") then return end
  local skip = command(step > 0 and "Next track" or "Previous track", "media_player",
    step > 0 and "media_next_track" or "media_previous_track")
  skip.whole = true -- the label says it all, without the device's name
  send(self, device, { skip })
end

local function player_seek(self, device, part)
  if not has_feature(device, "seek") or not player_can(self, device, "seek") then return end
  local position = round(part * device.duration)
  change(self, device, { position = position, position_at = os.time() },
    { command("Move in", "media_player", "media_seek", { seek_position = position }) }, 0, "seek")
end

-- Spotify and some other players have no mute in Home Assistant. This sets the volume to
-- 0, and remembers the level to go back to.
local function player_muted(self, device) return device.level == 0 and self.state.unmute[device.id] or nil end

-- What the filter looks for besides names: what a row says, and the state behind
-- its symbol. A sensor's own state can be another word than what it shows, and a
-- speaker's is only "on" here, so those only have what they show.
function filter.states(self, device)
  if device.kind == "missing" then return {} end
  local out, plain = { shown_value(device), battery_text(device.battery) or "" }, device.state:gsub("_", " ")
  if device.kind ~= "reading" and device.kind ~= "run" and not (device.kind == "speaker" and device.said and device.state == "on") then out[#out + 1] = plain end
  if player_muted(self, device) then out[#out + 1] = "muted" end
  return out
end

local function player_volume(self, device, level, wait)
  -- Home Assistant rounds down, and 0.57 * 100 is just under 57.
  local sent = level == 0 and 0 or math.min(1, level / 100 + 0.001)
  change(self, device, { level = level },
    { command("Set the volume of", "media_player", "volume_set", { volume_level = sent }) }, wait, "volume")
end

local function player_mute(self, device)
  if not player_can(self, device, "volume") or not device.level then return end
  if device.level == 0 then return player_volume(self, device, player_muted(self, device) or STEP, 0) end
  self.state.unmute[device.id] = device.level
  player_volume(self, device, 0, 0)
end

local function player_adjust(self, device, step)
  if not player_can(self, device, "volume") or not device.level then return end
  local muted = player_muted(self, device)
  if muted and step < 0 then return end
  local level = clamp((muted or device.level) + step, 0, 100)
  if level == device.level then return end
  self.state.unmute[device.id] = nil
  player_volume(self, device, level, SECONDS.settle)
end

-- The list under the card: speakers or playlists, one at a time.

local function picker_items(self, picker)
  local items, device = {}, find_device(self, picker.key)
  local function add(item)
    if item.name:lower():find(picker.filter, 1, true) then items[#items + 1] = item end
  end
  if picker.kind == "speakers" then
    for _, name in ipairs(device and device.sources or {}) do add{ name = one_line(name), source = name } end
  else
    for _, item in ipairs(picker.list or {}) do add(item) end
  end
  return items
end

local function load_library(self, picker)
  local c = self.cache
  picker.list, picker.failure, picker.loading = nil, nil, true
  if c.demo then
    picker.list, picker.loading = {}, false
    for i, name in ipairs(demo.PLAYLISTS) do picker.list[i] = { name = name, uri = ("x"):rep(i), type = "playlist" } end
    return self:redraw()
  end
  self:redraw()
  enqueue(function()
    if c.closed or c.picker ~= picker then return end
    local answer, err = client.request(self.cache.url, "POST", "/api/services/media_player/browse_media?return_response", {
      entity_id = picker.id,
      media_content_type = picker.spotify and "spotify://current_user_playlists" or nil,
      media_content_id = picker.spotify and "current_user_playlists" or nil,
    })
    if c.closed or c.picker ~= picker then return end
    picker.loading = false
    local found = type(answer) == "table" and answer.service_response
    found = type(found) == "table" and found[picker.id]
    if type(found) ~= "table" or type(found.children) ~= "table" then
      picker.failure = err or "Home Assistant sent an unexpected answer"
      return self:redraw()
    end
    picker.list = {}
    for _, child in ipairs(found.children) do
      if type(child) == "table" and type(child.title) == "string" and child.can_play ~= false
        and type(child.media_content_id) == "string" and type(child.media_content_type) == "string" then
        picker.list[#picker.list + 1] = {
          name = one_line(child.title), uri = child.media_content_id, type = child.media_content_type,
        }
      end
    end
    self:redraw()
  end)
end

local function close_picker(self)
  self.cache.picker = nil
  say(self, nil)
end

local function open_picker(self, device, kind)
  local c = self.cache
  if c.picker and c.picker.key == device.key and c.picker.kind == kind then return close_picker(self) end
  if not player_can(self, device, kind == "speakers" and "speakers" or "browse") then return end
  local picker = { id = device.id, key = device.key, kind = kind, spotify = is_spotify(device), filter = "", index = 1, top = 1 }
  c.picker, self.state.focus = picker, device.key
  say(self, nil)
  if kind == "library" then return load_library(self, picker) end
  for i, item in ipairs(picker_items(self, picker)) do
    if item.source == device.source then picker.index = i end
  end
end

local function pick(self, index)
  local c = self.cache
  local picker = c.picker
  local item, device = picker_items(self, picker)[index], find_device(self, picker.key)
  if not device then return close_picker(self) end
  if not item then
    if picker.failure then load_library(self, picker) end
    return
  end
  if not player_can(self, device, picker.kind == "speakers" and "speakers" or "play_media") then return end
  close_picker(self)
  if picker.kind == "speakers" then
    local switch = command("Switch to " .. item.name, "media_player", "select_source", { source = item.source })
    switch.whole = true
    return change(self, device, { source = item.source }, { switch }, 0, "source")
  end
  local play = command("Play " .. item.name, "media_player", "play_media",
    { media_content_type = item.type, media_content_id = item.uri })
  play.whole = true
  send(self, device, { play })
end

local function move_picker(self, step)
  local picker = self.cache.picker
  picker.index = clamp(picker.index + step, 1, math.max(1, #picker_items(self, picker)))
  self:redraw()
end

local function set_filter(self, text, filtering)
  local picker = self.cache.picker
  picker.filter, picker.filtering, picker.index, picker.top = text, filtering, 1, 1
  self:redraw()
end

-- Shows all the hints, or one line of them again.
local function toggle_more(self)
  local c = self.cache
  if not c.more and not c.cut then return end
  c.more = not c.more
  self:redraw()
end

-- While the list is open, it gets every key.
local function picker_key(self, name)
  local picker = self.cache.picker
  if name == "up" then return move_picker(self, -1) end
  if name == "down" then return move_picker(self, 1) end
  if name == "enter" then return pick(self, picker.index) end
  if picker.filtering then
    if name == "escape" then return set_filter(self, "", false) end
    if name == "backspace" then return set_filter(self, picker.filter:sub(1, -2), picker.filter ~= "") end
    if name == "space" then name = " " end
    if #name == 1 then return set_filter(self, picker.filter .. name, true) end
    return
  end
  if name == "." or name == "escape" and self.cache.more then return toggle_more(self) end
  if name == "k" then return move_picker(self, -1) end
  if name == "j" then return move_picker(self, 1) end
  if name == "space" then return pick(self, picker.index) end
  if name == "/" then return set_filter(self, picker.filter, true) end
  if name == "escape" and picker.filter ~= "" then return set_filter(self, "", false) end
  if name == "escape" or name == "q" then return close_picker(self) end
  local device = find_device(self, picker.key)
  if device and name == "o" then return open_picker(self, device, "speakers") end
  if device and name == "b" then return open_picker(self, device, "library") end
end

-- Once a second, for the elapsed time and for covers that are moving.
local function tick(self)
  local c, moving, now = self.cache, false, os.time()
  -- After a sleep, draw nothing until it's clear that the computer is really awake.
  -- A question from before the sleep is too old to answer.
  if c.ticked_at and now - c.ticked_at > SECONDS.woke then c.paused, c.confirm = "asleep", nil end
  c.ticked_at = now
  if c.paused == "asleep" then check_paused(self) end
  if c.paused then return end
  c.ticks = (c.ticks or 0) + 1
  for _, room in ipairs(c.rooms) do
    for _, device in ipairs(room.devices) do
      if device.kind == "cover" and (device.state == "opening" or device.state == "closing") then moving = true end
      if device.kind == "run" and device.state == "running" then moving = true end
      if device.target then
        device.position = clamp(device.target, device.position - 20, device.position + 20)
        if device.position == device.target then
          device.target, device.state = nil, device.position > 0 and "open" or "closed"
        end
        self:redraw()
      end
      if device.kind == "player" and device.state == "playing" then
        if self.cache.demo and player_position(device) >= device.duration then
          demo.play(self, device, (device.track or 1) + 1)
        end
        self:redraw()
      end
    end
  end
  if moving and c.ticks % 2 == 0 then refresh(self) end -- to follow a cover while it moves, or a script
end

-- Any device ------------------------------------------------------------------

-- Asks before a device does something. The answer is what sends it.
local function ask_first(self, device, choices)
  local c = self.cache
  local ask = { key = device.key, name = device.name, state = device.state, position = device.position, choices = choices,
    words = confirm.words(device.confirmation, choices, device.id) }
  c.confirm = ask
  self:after(SECONDS.confirm, function()
    if c.confirm == ask then cancel(self, "No answer, so nothing was sent") end
  end)
  say(self, nil)
end

-- Moves a cover to a preset, after `wait` seconds without another choice.
local function go_to_preset(self, device, index, wait)
  local position = device.presets and device.presets[index]
  if not position or not can_act(self) then return end
  if DEAD[device.state] then return say(self, device.name .. " is unavailable", true) end
  local c, before = self.cache, heading_of(self, device)
  if before and before.sent and before.index == index then return end
  local turned = before and (before.sent or before.turned) and true or false -- it was already told to go somewhere else
  if preset_at(device) == index and not turned then
    c.headings[device.key] = nil
    return self:redraw()
  end
  local move = command("Move " .. device.name .. " to " .. position .. "%", "cover", "set_cover_position", { position = position })
  move.whole = true
  local heading = { id = device.id, index = index, position = position, turned = turned }
  move.heading, c.headings[device.key] = heading, heading
  say(self, nil)
  local function go()
    local now = find_device(self, device.key)
    if c.headings[device.key] ~= heading then return end
    if not now or heading_of(self, now) ~= heading or not can_act(self) then c.headings[device.key] = nil return self:redraw() end
    heading.sent = os.time()
    send(self, now, { move })
  end
  if wait then self:after(wait, go) else go() end
end

-- Left and right: the next preset in that direction, from the chosen one or else
-- from where the cover is. The presets can be in any order.
local function step_preset(self, device, step)
  if DEAD[device.state] or not device.position then return end
  local heading, at, best = heading_of(self, device), preset_at(device), nil
  local from = heading and heading.position or at and device.presets[at] or device.position
  for i, preset in ipairs(device.presets) do
    local off = (preset - from) * (step > 0 and 1 or -1)
    if off > 0 and (not best or off < math.abs(device.presets[best] - from)) then best = i end
  end
  if best then go_to_preset(self, device, best, SECONDS.settle) end
end

local function use(self, device)
  if device.kind == "missing" then
    return say(self, device.name .. " isn't in Home Assistant", true)
  end
  if device.kind == "reading" or device.kind == "weather" then return end
  -- One of two targets is for the arrow keys. This chooses the other one.
  if device.kind == "climate" then
    if climate.side(self, device) and not DEAD[device.state] then self.cache.sides[device.key] = climate.side(self, device) == "low" and "high" or "low" end
    return self:redraw()
  end
  if device.kind == "player" then return player_play(self, device) end
  if not can_act(self) then return end
  if device.kind == "speaker" then
    if DEAD[device.state] then return say(self, device.name .. " is unavailable", true) end
    return mute(self, device)
  end
  local choices, why = choices_for(device)
  if not choices then return say(self, why, true) end
  -- Only the card decides, as in Home Assistant. An alarm can be armed in two ways, so that is a choice.
  if #choices == 1 and not device.confirmation then
    if device.kind == "light" then return switch_light(self, device) end
    say(self, nil)
    return send(self, device, { choices[1] })
  end
  ask_first(self, device, choices)
end

-- Whether left and right do something: the card has a level.
local function has_level(device)
  return device.kind == "speaker" or device.kind == "light" and (device.dimmable or device.card == "slider")
end

local function adjust(self, device, step)
  if device.kind == "player" then return player_adjust(self, device, step) end
  if device.presets then return step_preset(self, device, step) end
  if device.kind == "climate" then
    if DEAD[device.state] or not can_act(self) then return end
    local fields, data = climate.move(self, device, step)
    if fields then change(self, device, fields, { command("Set the target of", device.domain, "set_temperature", data) }, SECONDS.settle) end
    return
  end
  if device.step then step = step < 0 and -device.step or device.step end
  if not has_level(device) then return end
  if not can_act(self) then return end
  if DEAD[device.state] then return say(self, device.name .. " is unavailable", true) end
  local level = next_level(device, step)
  if level and not (is_active(device) and level == device.level) then set_level(self, device, level) end
end

-- Answers the question on the screen. Only one that has been drawn counts.
local function answer(self, key)
  local c = self.cache
  local ask = c.confirm
  if not ask or not ask.shown then return end
  for _, picked in ipairs(ask.choices) do
    if picked.key == key then
      local device = find_device(self, ask.key)
      if confirm.has_changed(ask, device) then return check_confirm(self) end
      c.confirm = nil
      -- At once on the screen, and instead of a level that is still waiting.
      if device.kind == "light" then return switch_light(self, device) end
      return send(self, device, { picked })
    end
  end
end

local function focus(self, key)
  self.state.focus = key
  if self.cache.filter then self.cache.filter.line = false end
  local picked = self.cache.picker and find_device(self, self.cache.picker.key)
  if not picked or picked.key ~= key then self.cache.picker = nil end
  self:redraw()
end

local function move_focus(self, step)
  local rows = self.cache.rows
  if #rows == 0 then return end
  local _, at = focused(self)
  if self.cache.filter and at + step < 1 then return filter.to_line(self) end
  focus(self, rows[clamp(at + step, 1, #rows)].key)
end

-- To the next or previous section title, from any row.
local function move_section(self, step)
  local rows, _, at = self.cache.rows, focused(self)
  repeat at = at + step until not rows[at] or not (rows[at].device or rows[at].series)
  if not rows[at] then return end
  self.cache.reveal = true
  focus(self, rows[at].key)
end

-- Opens another tab, with the row that had the focus there. Only the graphs of
-- the open tab are read, so they catch up now.
local function show_tab(self, key)
  local c, state = self.cache, self.state
  if not c.tabs or c.tab == key then return end
  filter.stop(self)
  c.focus_on[c.tab], state.tab, state.focus = state.focus, key, c.focus_on[key]
  c.picker, c.top, c.message, c.history_at = nil, 0, nil, nil
  c.rooms, c.rows = {}, {}
  set_rooms(self, open_tab(self))
  self:redraw()
  refresh(self)
end

local function move_tab(self, step)
  local tabs = self.cache.tabs or {}
  if #tabs < 2 then return end
  for i, tab in ipairs(tabs) do
    if tab.key == self.cache.tab then return show_tab(self, tabs[(i - 1 + step) % #tabs + 1].key) end
  end
end

-- Shows the cards again after some were hidden or shown, in every block.
local function show_hidden_change(place)
  for block in pairs(open_blocks) do
    if block.cache.place == place and block.cache.loaded then
      set_rooms(block, open_tab(block))
      check_confirm(block)
      block:redraw()
    end
  end
end

-- Looks at a section's hidden cards, or puts them away again.
local function reveal(self, room)
  local c = self.cache
  if not room.hidden or room.hidden == 0 then return end
  c.revealed[room.key] = not c.revealed[room.key] or nil
  if c.revealed[room.key] then
    if filter.is_on(self) then filter.set_open(self, room.key, true) else settings.set_closed(self, room, false) end
  end
  set_rooms(self, open_tab(self))
  self:redraw()
  if c.revealed[room.key] and room.graph_hidden then -- its history wasn't kept up
    c.history_at = nil
    refresh(self)
  end
end

-- Hides the focused card, or shows it again. On a section, looks at what is
-- hidden. This only changes the block, and never Home Assistant.
local function toggle_hidden(self)
  local c, row = self.cache, focused(self)
  if c.demo or not row then return end
  if not row.device and not row.series then return reveal(self, row.room) end
  if row.series and not row.room.graph_hidden then return end -- graphs can't be hidden, but one that was can come back
  local card = row.device or { key = row.room.graph.key, hidden = true }
  -- A card that the block hides by itself needs a note to stay, and no note to go.
  local list = not card.hidden and not card.spare and "hidden" or card.hidden and card.spare and "shown" or nil
  local place, key, name = c.place, card.key, card.name
  settings.set(list, place, key, name)
  show_hidden_change(place)
  say(self, nil)
  enqueue(function()
    local problem = settings.save(list, place, key, name)
    if problem and not c.closed then say(self, "This won't last. " .. problem, true) end
    show_hidden_change(place)
  end)
end

local function is_collapsed(self, row)
  if filter.is_on(self) then return not filter.is_open(self, row.section) end
  return self.state.collapsed[row.section] == true
end

local function collapse(self, row, collapsed)
  local at = focused(self)
  self.cache.picker = nil
  local problem
  if filter.is_on(self) then filter.set_open(self, row.section, not collapsed)
  else problem = settings.set_closed(self, row.room, collapsed) end
  if collapsed and at and at.section == row.section then self.state.focus = row.section end
  if collapsed and self.cache.revealed[row.section] then -- closing it also puts its hidden cards away
    self.cache.revealed[row.section] = nil
    set_rooms(self, open_tab(self))
  end
  build_rows(self)
  if problem then return say(self, "This won't last. " .. problem, true) end
  self:redraw()
end

-- Lines are shown until they are switched off.
local function is_hidden(self, series) return self.state.lines[series.key] == false end

local function toggle_line(self, series)
  self.state.lines[series.key] = is_hidden(self, series)
  say(self, nil)
end

-- Enter: uses a device, shows or hides a line, or closes and opens a section.
local function act(self)
  local row = focused(self)
  if not row then
    if self.cache.offline and not has_fixed_address(self) then open_setup(self, "address") end
    return
  end
  if row.device then return use(self, row.device) end
  if row.series then return toggle_line(self, row.series) end
  collapse(self, row, not is_collapsed(self, row))
end

local function mute_focused(self)
  local row = focused(self)
  local device = row and row.device
  if device and device.kind == "player" then return player_mute(self, device) end
  if not device or device.kind ~= "speaker" then return end
  use(self, device)
end

local function preset_key(index)
  return function(self)
    local row = focused(self)
    if row and row.device then go_to_preset(self, row.device, index) end
  end
end

-- Keys that only do something on a media player.
local function on_player(run, ...)
  local args = { ... }
  return function(self)
    local row = focused(self)
    if row and row.device and row.device.kind == "player" then run(self, row.device, unpack(args)) end
  end
end

-- Left and right: moves a level, or closes and opens a section.
local function sideways(self, step)
  local row = focused(self)
  if not row or row.series then return end
  if row.device then return adjust(self, row.device, step) end
  collapse(self, row, step < 0)
end

-- One graph with every line on one scale, or split into strips. Each section
-- with a graph has its own setting.
local function is_split(self, room)
  if room.graph.fixed then return room.graph.split end
  local split = self.state.split[room.key]
  if split == nil then return room.graph.split == true end
  return split
end

local function set_split(self, room, split)
  self.state.split[room.key] = split
  self:redraw()
end

local function toggle_scale(self)
  local row = focused(self)
  if not row or row.device or not row.room.graph or row.room.graph.fixed or row.loose or is_collapsed(self, row) then return end
  set_split(self, row.room, not is_split(self, row.room))
end

-- Drawing ---------------------------------------------------------------------

-- Makes part of a line clickable. `run` gets the column that was clicked, from 0.
-- `clip` is the part of the screen for the list being drawn, if there is one.
local function hit(self, x, y, width, run)
  local clip = self.cache.clip
  if clip and (y < clip.first or y > clip.last) then return end
  self.cache.hits[#self.cache.hits + 1] = { x = x, y = y, width = width, run = run }
end

local function reading(value, unit)
  if not value then return "–" end
  if unit:find("^°") then return string.format("%.1f°", value) end
  if unit == "%" then return round(value) .. "%" end
  return round(value) .. (unit ~= "" and " " .. unit or "")
end

local function right(text, width)
  return (" "):rep(math.max(0, width - rex.text.width(text))) .. text
end

-- The first line has the dashboard's name once that is known, a note when something
-- isn't normal, and which lines of the list are on the screen if they don't all fit.
local function draw_header(self, frame)
  local c = self.cache
  local name = rex.text.truncate(c.title or "rex-ha", math.min(32, math.floor(frame.width / 3)), "…")
  frame:print(2, 1, S.title(name))
  local note, look
  if c.bad_options then note, look = c.bad_options, S.error
  elseif c.setup then note, look = "setup", S.dim
  elseif c.demo then note, look = "demo data", S.warn
  elseif c.offline then note, look = "offline: " .. c.offline, S.error
  elseif c.paused then note, look = "paused", S.dim
  elseif not c.loaded then note, look = "connecting", S.dim end
  local place = c.shown or ""
  frame:print(frame.width - #place, 1, S.dim(place))
  local x = 3 + rex.text.width(name)
  if note then frame:print(x, 1, look(rex.text.truncate(note, frame.width - #place - x - 2, "…"))) end
end

-- How much a cover covers: all, nothing, or something in between, which
-- looks like a shade that is halfway down.
local function cover_icon(device)
  local position = device.position
  if DEAD[device.state] then return "·" end
  if device.state == "closed" or position == 0 then return "■" end
  if position == 100 or not position and device.state == "open" then return "□" end
  return "⬒"
end

-- A circle is filled when the device is on.
local function icon_for(device)
  if device.kind == "missing" or device.kind == "reading" or device.kind == "weather" then return "·" end
  if device.kind == "climate" then return DEAD[device.state] and "·" or device.state == "off" and "○" or "●" end
  if device.kind == "light" or device.kind == "speaker" then return is_active(device) and "●" or "○" end
  if device.kind == "player" then return device.state == "playing" and "▶" or "⏸" end
  if device.kind == "cover" then return cover_icon(device) end
  if device.kind == "run" then return DEAD[device.state] and "·" or device.state == "running" and "▶" or "▷" end
  if device.state == "locked" or device.state:match("^armed") then return "■" end
  return "□"
end

-- Cards: one device each. A card draws its value from `x` on, in `width` cells.
local CARDS = {}

-- Prints a battery level if there is room for it.
local function draw_battery(frame, device, x, y)
  if not device.battery then return end
  local text = "batt " .. battery_text(device.battery)
  if x + #text <= frame.width + 1 then frame:print(x, y, (is_battery_low(device.battery) and S.warn or S.dim)(text)) end
end

-- Open · 100%   batt low
function CARDS.toggle(_, frame, row, x, y)
  local device = row.device
  local text = shown_value(device)
  frame:print(x, y, device_look(device)(text))
  draw_battery(frame, device, x + rex.text.width(text) + 2, y)
end

-- ━━━━━━━━●─────  62%
function CARDS.slider(self, frame, row, x, y, width)
  local device = row.device
  if DEAD[device.state] then return CARDS.state(self, frame, row, x, y) end
  local size = width >= 40 and 24 or 14
  local active = is_active(device)
  -- A muted speaker still shows the level it goes back to.
  local level = (active or device.state == "muted") and device.level
  if level then
    local look, before = active and S.text or S.dim, round(level / 100 * (size - 1))
    frame:print(x, y, look(("━"):rep(before) .. "●"))
    if before < size - 1 then frame:print(x + before + 1, y, S.dim(("─"):rep(size - 1 - before))) end
  else
    frame:print(x, y, S.dim(("─"):rep(size)))
  end
  frame:print(x + size + 1, y, device_look(device)(right(active and level and level .. "%" or device_value(device), 4)))
  hit(self, x, y, size, function(column)
    focus(self, row.key)
    if not can_act(self) or device.kind == "speaker" and not device.level then return end
    set_level(self, latest(self, device), round(column / (size - 1) * 100 / STEP) * STEP)
  end)
end

-- 63%   Idle
-- The dashboard has buttons for this level, and here the arrow keys change it.
function CARDS.volume(_, frame, row, x, y)
  local device = row.device
  frame:print(x, y, (is_active(device) and S.text or S.dim)(device.level and device.level .. "%" or "–"))
  local text = device.state == "muted" and "Muted" or device.said and device.said.text
  local after = x + 6 -- the same place for every level
  if text and after < frame.width then frame:print(after, y, S.dim(rex.text.truncate(text, frame.width - after, "…"))) end
end

-- Everything without a card of its own yet: locks, covers and alarms.
function CARDS.state(self, frame, row, x, y, width)
  local text = shown_value(row.device)
  if width then text = rex.text.truncate(text, width, "…") end
  frame:print(x, y, device_look(row.device)(text))
  draw_battery(frame, row.device, x + rex.text.width(text) + 2, y)
  hit(self, x, y, rex.text.width(text), function() focus(self, row.key) use(self, latest(self, row.device)) end)
end

-- 50% open ·  1 0%   2 25%  [3 50%]  4 100%   batt ok
function CARDS.presets(self, frame, row, x, y, width)
  local device = row.device
  if DEAD[device.state] then return CARDS.state(self, frame, row, x, y) end
  local heading = heading_of(self, device)
  local at = heading and heading.index or preset_at(device)
  -- "100% open". A dashboard can say something else there, or nothing.
  local position, said = (device.position or 0) > 0 and device.position .. "%" or nil, device.said -- "closed" says enough
  local word = said and said.state == device.state and said.word or device.state:lower():gsub("_", " ")
  local status = (position and position .. " " or "") .. word
  if said and not said.text then status, position = nil, nil
  elseif said and not said.word and said.state == device.state then status = rex.text.truncate(said.text, 24, "…") end
  -- Without enough room, first the word goes, and then what the presets stand for.
  local room = width - (device.battery and #("batt " .. battery_text(device.battery)) + 2 or 1)
  local function size(start, long)
    local total = start and rex.text.width(start) + 3 or 0
    for i, preset in ipairs(device.presets) do total = total + (long and #(i .. " " .. preset .. "%") + 3 or 3) end
    return total - (long and 1 or 0)
  end
  local start, long
  for _, try in ipairs{ { status, true }, { position or status, true }, { status, false }, { position or status, false } } do
    start, long = try[1], try[2]
    if size(start, long) <= room then break end
  end
  if size(start, long) > room and is_battery_low(device.battery) then start = nil end -- the warning matters more
  local column = x - 1
  if start then
    frame:print(x, y, device_look(device)(start))
    column = x + rex.text.width(start) + 3
    frame:print(column - 2, y, S.dim("·"))
  end
  for i, preset in ipairs(device.presets) do
    local text = long and i .. " " .. preset .. "%" or tostring(i)
    -- The number is a key to press, so it has the colour of a button. Brackets mark the current one.
    frame:print(column, y, S.text(i == at and "[" .. text .. "]" or " " .. text .. " "))
    frame:print(column + 1, y, S.active(tostring(i)))
    hit(self, column, y, #text + 2, function()
      focus(self, row.key)
      go_to_preset(self, latest(self, device), i)
    end)
    column = column + #text + (long and 3 or 2)
  end
  draw_battery(frame, device, column + 1, y)
end

function CARDS.climate(self, frame, row, x, y)
  climate.draw(self, frame, row.device, x, y, shown_value(row.device), S, hit, function(side)
    self.cache.sides[row.device.key] = side
    focus(self, row.key)
  end)
end

function CARDS.weather(_, frame, row, x, y) weather.draw(frame, row.device, x, y, shown_value(row.device), S) end

local function clock(seconds)
  seconds = math.floor(seconds)
  local hours, minutes = math.floor(seconds / 3600), math.floor(seconds / 60) % 60
  if hours > 0 then return string.format("%d:%02d:%02d", hours, minutes, seconds % 60) end
  return string.format("%d:%02d", minutes, seconds % 60)
end

local function has_time(device) return device.title and device.duration and device.duration > 0 end

-- What is playing, and the time if it has an end.
local function card_lines(device)
  if device.kind == "weather" then return device.lines end
  return device.kind == "player" and not DEAD[device.state] and has_time(device) and device.state ~= "idle" and 2 or 1
end

local function volume_text(self, device) return player_muted(self, device) and "muted" or (device.level or 0) .. "%" end

-- A media card shows its volume after the last thing on it, if
-- it can be changed. `used` is what that takes. Returns the text, or nil.
local function volume_note(self, device, used, width)
  device.volume_shown = false
  if not device.level or DEAD[device.state] or not has_feature(device, "volume") then return nil end
  local short = volume_text(self, device)
  for _, text in ipairs{ short == "muted" and short or "volume " .. short, short } do
    if used + 2 + #text < width then device.volume_shown = true return text end
  end
end

-- Paper Lanterns · The Night Buses
-- 1:42 ━━━━━●─────── 3:58  volume 48%
function CARDS.player(self, frame, row, x, y, width)
  local device = row.device
  local single = card_lines(device) == 1
  local song = device.title and device.title .. (device.artist and device.artist ~= "" and " · " .. device.artist or "") or device_value(device)
  -- On its only line, the song leaves room for the volume.
  local note = single and volume_note(self, device, math.min(rex.text.width(song), 20), width)
  song = rex.text.truncate(song, width - 1 - (note and #note + 2 or 0), "…")
  frame:print(x, y, (device.title and S.text or S.dim)(song))
  if note then frame:print(x + rex.text.width(song) + 2, y, S.dim(note)) end
  if single then return end
  -- The second line ends in the same column as a slider.
  local total = width >= 40 and 29 or 19
  local position, length = player_position(device), clock(device.duration)
  local size = total - 2 * #length - 2
  local before = round(position / device.duration * (size - 1))
  frame:print(x, y + 1, S.text(right(clock(position), #length)))
  frame:print(x + #length + 1, y + 1, S.text(("━"):rep(before) .. "●"))
  if before < size - 1 then frame:print(x + #length + before + 2, y + 1, S.dim(("─"):rep(size - 1 - before))) end
  frame:print(x + total - #length, y + 1, S.dim(length))
  hit(self, x + #length + 1, y + 1, size, function(column)
    focus(self, row.key)
    player_seek(self, latest(self, device), column / (size - 1))
  end)
  note = volume_note(self, device, total, width)
  if note then frame:print(x + total + 2, y + 1, S.dim(note)) end
end

-- The parts of a section's graph, top to bottom. Split, there is one for each unit.
local function graph_parts(self, room)
  local known = self.cache.parts[room.key] -- draw() empties this, because a draw asks several times
  if known then return known.parts, known.total end
  local split, main, parts = is_split(self, room), { series = {} }, {}
  local shared = {} -- by name, because several lines can have the same strip
  for _, series in ipairs(room.lines) do
    if not is_hidden(self, series) then
      local part = main
      if split and series.strip then
        part = shared[series.strip]
        if not part then
          part = { series = {}, title = series.strip, height = 3 }
          parts[#parts + 1] = part
          shared[series.strip] = part
        end
      end
      part.series[#part.series + 1] = series
    end
  end
  if #main.series > 0 or #parts == 0 then
    main.height = #main.series == 0 and 1 or 8
    table.insert(parts, 1, main)
  end
  -- There are two lines for the time, and one above each part. For the first
  -- part that is an empty one, and two more if it has a title or the buttons:
  -- those, and another empty one.
  local total = 2
  for i, part in ipairs(parts) do
    part.title = part.title or room.graph.title or ""
    part.above = i == 1 and (part.title ~= "" or not room.graph.fixed) and 3 or 1
    total = total + part.height + part.above
  end
  -- Shrink it to fit under its legend, if it can.
  local shrunk = true
  while total > self.cache.space - #room.lines and shrunk do
    shrunk = false
    for _, part in ipairs(parts) do
      if part.height > 2 and total > self.cache.space - #room.lines then
        part.height, total, shrunk = part.height - 1, total - 1, true
      end
    end
  end
  self.cache.parts[room.key] = { parts = parts, total = total }
  return parts, total
end

-- How many lines a row takes: its card, and the list or graph under it.
local function row_height(self, row)
  if row.last then return 1, select(2, graph_parts(self, row.room)) end
  local device, picker = row.device, self.cache.picker
  if not device then return 1, 0 end
  local card = card_lines(device)
  if not picker or picker.key ~= device.key then return card, 0 end
  return card, 1 + clamp(#picker_items(self, picker), 1, self.cache.window)
end

-- Reverses the colours of whole lines while `paint` draws them.
local function draw_reversed(self, frame, y, count, paint)
  reversed = true
  for line = y, y + count - 1 do frame:print(1, line, S.text((" "):rep(frame.width))) end
  frame:print(1, y, S.text("❯"))
  paint()
  reversed = false
end

local function draw_picker(self, frame, y, x)
  local picker, width = self.cache.picker, frame.width - x
  local items, count = picker_items(self, picker), self.cache.window
  picker.index = clamp(picker.index, 1, math.max(1, #items))
  picker.top = clamp(clamp(picker.top, picker.index - count + 1, picker.index), 1, math.max(1, #items - count + 1))
  local title = picker.kind == "speakers" and "Speakers" or picker.spotify and "Playlists" or "Library"
  frame:print(x, y, S.title(title))
  if picker.filtering or picker.filter ~= "" then
    frame:print(x + #title + 2, y,
      S.active(rex.text.truncate("/ " .. picker.filter .. (picker.filtering and "▏" or ""), width - #title - 10, "…")))
  end
  if #items > count then frame:print(frame.width - 8, y, S.dim(right(picker.index .. "/" .. #items, 7))) end
  if #items == 0 then
    local text = "Nothing matches"
    if picker.loading then text = "Loading"
    elseif picker.failure then text = "Can't load the " .. title:lower() .. ". " .. picker.failure
    elseif picker.filter == "" then
      text = picker.kind == "speakers" and "No speakers. Open Spotify on one first" or "Nothing in the " .. title:lower()
    end
    return draw_reversed(self, frame, y + 1, 1, function()
      frame:print(x, y + 1, S.text(rex.text.truncate(text, width, "…")))
    end)
  end
  local device = find_device(self, picker.key)
  for index = picker.top, math.min(#items, picker.top + count - 1) do
    local item, line = items[index], y + 1 + index - picker.top
    local function paint()
      local here = picker.kind == "speakers" and item.source == device.source
      if picker.kind == "speakers" then frame:print(x, line, (here and S.active or S.dim)(here and "●" or "○")) end
      frame:print(x + 2, line, S.text(rex.text.truncate(item.name, width - 2, "…")))
    end
    if index == picker.index then draw_reversed(self, frame, line, 1, paint) else paint() end
    hit(self, 1, line, frame.width, function() if self.cache.picker == picker then pick(self, index) end end)
  end
end

local function card_for(device)
  if device.kind == "player" then return CARDS.player end
  if (device.kind == "climate" or device.kind == "weather") and not DEAD[device.state] then return CARDS[device.kind] end
  if device.presets then return CARDS.presets end
  if util.is_toggle_cover(device) then return CARDS.toggle end
  if device.kind == "speaker" then return device.step and not DEAD[device.state] and CARDS.volume or CARDS.slider end
  if device.kind ~= "light" or DEAD[device.state] then return CARDS.state end
  return device.card == "slider" and CARDS.slider or CARDS.toggle
end

-- What a collapsed section still has to say: what is open or wrong, how many
-- lights are on, and the readings in its graph.
local function draw_summary(self, frame, row, x, y, width)
  local at, on = x, 0
  local function add(text, look)
    if at + 3 > x + width then return end
    text = rex.text.truncate(text, x + width - at, "…")
    frame:print(at, y, look(text))
    at = at + rex.text.width(text) + 2
  end
  for _, device in ipairs(row.room.devices) do
    if is_on(device) then on = on + 1 end
    local look = device_look(device)
    if look == S.warn or look == S.error then add(device_text(device), look)
    elseif is_battery_low(device.battery) then add(device.name .. " batt " .. battery_text(device.battery), S.warn) end
  end
  if on > 0 then add(on .. " on", S.text) end
  for _, series in ipairs(row.room.lines) do
    if not is_hidden(self, series) then add(series.name .. " " .. reading(series.value, series.unit), S.text) end
  end
end

-- ● Office  20.4°
-- These rows are the graph's legend, so the circle has the line's colour.
local function draw_series(self, frame, row, x, y)
  local series = row.series
  local hidden = is_hidden(self, series)
  frame:print(5, y, series.look.plain(hidden and "○" or "●"))
  hit(self, 5, y, 1, function() focus(self, row.key) toggle_line(self, series) end)
  local look = hidden and S.dim or S.text
  filter.draw_name(frame, row, series.name, x, y, S)
  if series.problem then frame:print(x, y, S.dim(rex.text.truncate(series.problem, frame.width - x, "…")))
  else frame:print(x, y, look(right(reading(series.value, series.unit), 5))) end
end

-- The dashboard's tabs, when it has more than one. If they don't all fit, the
-- open one is always there, and an arrow says that there are more.
local function draw_tabs(self, frame, y)
  local c, first, last, open = self.cache, 1, #self.cache.tabs, 1
  local names, room = {}, frame.width - 2
  for i, tab in ipairs(c.tabs) do
    names[i] = " " .. rex.text.truncate(tab.name, 20, "…") .. " "
    if tab.key == c.tab then open = i end
  end
  local function width()
    local total = (first > 1 and 2 or 0) + (last < #names and 2 or 0)
    for i = first, last do total = total + rex.text.width(names[i]) + (i > first and 1 or 0) end
    return total
  end
  while width() > room and first < last do
    if last - open >= open - first then last = last - 1 else first = first + 1 end
  end
  local x = 2
  local function arrow(text, to)
    frame:print(x, y, S.dim(text))
    hit(self, x, y, 1, function() show_tab(self, c.tabs[to].key) end)
    x = x + 2
  end
  if first > 1 then arrow("‹", first - 1) end
  for i = first, last do
    local size, key = rex.text.width(names[i]), c.tabs[i].key
    frame:print(x, y, (i == open and S.chosen or S.dim)(names[i]))
    hit(self, x, y, size, function() show_tab(self, key) end)
    x = x + size + 1
  end
  if last < #names then arrow("›", last + 1) end
end

-- The badges of a heading. Without its icon, a badge needs a name. If the names
-- don't fit, a battery is only called that, except one that is low.
-- Returns where the next text can go.
local function draw_badges(frame, badges, x, y)
  local room, names = frame.width - x, {}
  local function text(badge, short)
    local name = short and badge.battery and not badge.low and "battery" or badge.name
    return badge.silent and name or name .. " " .. badge.text
  end
  local total = 0
  for i, badge in ipairs(badges) do total = total + rex.text.width(text(badge)) + (i > 1 and 3 or 0) end
  for i, badge in ipairs(badges) do names[i] = text(badge, total > room) end
  for i, name in ipairs(names) do
    if x + 3 > frame.width then break end
    name = rex.text.truncate(name, frame.width - x, "…")
    frame:print(x, y, (badges[i].low and S.warn or S.dim)(name))
    x = x + rex.text.width(name) + 3
  end
  return x
end

-- A circle is grey when the device is off. A cover's square already says how
-- open it is, so its colour is only for what secures the house, such as a garage door.
local function icon_look(device)
  if device.kind == "cover" and not DEAD[device.state] and not is_security(device) then return S.text end
  return device_look(device)
end

-- A name always has the default colour. The icon and the value say the rest.
local function draw_row(self, frame, row, x, y)
  local width = frame.width - x
  if row.device then
    local device = row.device
    if device.hidden then frame:print(3, y, S.dim("×")) end
    frame:print(5, y, icon_look(device)(icon_for(device)))
    filter.draw_name(frame, row, device.name, x, y, S)
    hit(self, 5, y, 1, function() focus(self, row.key) use(self, latest(self, device)) end)
    card_for(device)(self, frame, row, x, y, width)
  elseif row.series then
    if row.room.graph_hidden then frame:print(3, y, S.dim("×")) end
    draw_series(self, frame, row, x, y)
  else
    local collapsed, name = is_collapsed(self, row), rex.text.truncate(row.room.name, x - 6, "…")
    frame:print(3, y, S.dim(collapsed and "▸" or "▾"))
    frame:print(5, y, S.title(name))
    hit(self, 1, y, 4, function() focus(self, row.key) collapse(self, row, not collapsed) end)
    local after, hidden = 5 + rex.text.width(name), not collapsed and row.room.hidden or 0
    if hidden > 0 then
      local note = self.cache.revealed[row.room.key] and "(showing " .. hidden .. " hidden)" or "(" .. hidden .. " hidden)"
      frame:print(after + 1, y, S.dim(note))
      hit(self, after + 1, y, #note, function() focus(self, row.key) reveal(self, row.room) end)
      after = after + 1 + #note
      x = math.max(x, after + 3)
    end
    if row.room.badges and #row.room.badges > 0 then x = draw_badges(frame, row.room.badges, math.min(x, after + 3), y) end
    width = frame.width - x
    if collapsed and width > 3 then draw_summary(self, frame, row, x, y, width) end
  end
end

-- The lines of a plot, and the range of its axis, or nil if there is nothing to
-- show. The screen is drawn up to once a second, but a plot only changes with a
-- new sample, another minute, its size or the selected line, so it is kept.
local function plot_lines(self, room, series, width, height)
  if #series == 0 then return nil end
  local now, row = os.time(), focused(self)
  local span = series[1].hours * 60 * 60
  -- A line in another strip of the same graph counts too, but not one that is switched off.
  local line = row and row.series and row.room.key == room.key and not is_hidden(self, row.series) and row.series
  local selected, others = line and line.key, line and "muted" or "plain"
  local parts = { math.floor(now / 60), width, height, others }
  for _, one in ipairs(series) do
    parts[#parts + 1] = one.key .. (one.key == selected and "*" or "") .. tostring(one.history) .. #one.history.times
  end
  local made_from, slot = table.concat(parts, " "), series[1].key
  local known = self.cache.plots[slot]
  if known and known.made_from == made_from then return known end

  local values = {}
  for i, one in ipairs(series) do values[i] = (one.period and graph.join or graph.resample)(one.history, now - span, now, width * 2) end
  known = { made_from = made_from }
  known.low, known.high = graph.axis_range(graph.bounds(values))
  if known.low then
    local canvas = graph.new_canvas(width, height, SHARED[others])
    -- The selected line goes last, and where lines meet it is the only one.
    for pass = 1, 2 do
      for i, one in ipairs(series) do
        local chosen = one.key == selected
        if chosen == (pass == 2) then
          graph.plot(canvas, values[i], known.low, known.high, chosen and one.look.plain or one.look[others], chosen)
        end
      end
    end
    known.pieces = graph.pieces(canvas)
  end
  self.cache.plots[slot] = known
  return known
end

local function draw_plot(self, frame, y, height, room, series)
  local lines, units = plot_lines(self, room, series, frame.width - AXIS - 1, height), nil
  if not lines or not lines.low then
    local why = #series == 0 and "No lines to show" or self.cache.history_error and "Can't load the history" or "No history"
    frame:print(AXIS + 2, y, S.dim(why))
    return
  end
  local low, high = lines.low, lines.high
  for _, one in ipairs(series) do units = (units == nil or units == one.unit) and one.unit or "" end
  local middle, sign = math.floor((height + 1) / 2), units:find("^°") and "°" or units == "%" and "%" or ""
  local function label(value) -- a tenth only matters on a short scale
    local text = string.format(high - low < 6 and value % 1 ~= 0 and "%.1f" or "%.0f", value)
    return (text == "-0" and "0" or text) .. sign
  end
  for line = 1, height do
    local text = ""
    if line == 1 then text = label(high)
    elseif line == height then text = label(low)
    elseif line == middle and height >= 5 then
      text = label(high - ((line - 1) * 4 + 1.5) / (height * 4 - 1) * (high - low))
    end
    frame:print(INDENT, y + line - 1, S.dim(right(text, AXIS - INDENT - 1) .. " ┤"))
  end
  for _, piece in ipairs(lines.pieces) do frame:print(AXIS + 1 + piece.x, y + piece.y, piece.look(piece.text)) end
end

-- The title of a part, in line with the names above, if there is one. Between
-- two parts it is on a line across.
local function draw_title(frame, y, title, across)
  if across then frame:print(INDENT, y, S.dim(("─"):rep(frame.width - INDENT + 1))) end
  if title ~= "" then frame:print(INDENT + 1, y, S.title(" " .. rex.text.truncate(title, frame.width - 30, "…") .. " ")) end
end

local function draw_graph(self, frame, y, room)
  local parts, split = graph_parts(self, room), is_split(self, room)
  local top = y + 1 -- under the empty line
  for i, part in ipairs(parts) do
    draw_title(frame, i == 1 and top or y, part.title, i > 1)
    draw_plot(self, frame, y + part.above, part.height, room, part.series)
    y = y + part.above + part.height
  end
  if not room.graph.fixed then
    local one, two = " one scale ", " split "
    local x = frame.width - #one - #two - 1
    frame:print(x, top, (split and S.dim or S.chosen)(one))
    frame:print(x + #one, top, (split and S.chosen or S.dim)(two))
    hit(self, x, top, #one, function() set_split(self, room, false) end)
    hit(self, x + #one, top, #two, function() set_split(self, room, true) end)
  end

  local width = frame.width - AXIS - 1
  frame:print(AXIS, y, S.dim("└" .. ("─"):rep(width)))
  local hours = room.lines[1].hours
  local function ago(count)
    if hours > 72 then return string.format("-%gd", round(count / 24 * 10) / 10) end
    return string.format("-%gh", round(count * 10) / 10)
  end
  frame:print(AXIS + 1, y + 1, S.dim(ago(hours)))
  frame:print(AXIS + 1 + math.floor(width / 2) - 2, y + 1, S.dim(ago(hours / 2)))
  frame:print(AXIS + width - 2, y + 1, S.dim("now"))
end

local function count_lines(self, first, last)
  local total = 0
  for i = first, last do
    local card, list = row_height(self, self.cache.rows[i])
    total = total + card + list
  end
  return total
end

-- Draws rows `first` to `last` in `count` lines, scrolled to show the focus.
local function draw_rows(self, screen, y, count, first, last)
  local c, width, rows = self.cache, screen.width, self.cache.rows
  local _, selected = focused(self)
  local longest = 4
  for _, room in ipairs(c.rooms) do
    local beside = filter.is_on(self) and rex.text.width(room.name) + 2 or 0 -- see filter.draw_name()
    longest = math.max(longest, rex.text.width(room.name) - 2) -- a title starts two columns before the names
    for _, series in ipairs(room.lines) do longest = math.max(longest, rex.text.width(series.name) + beside) end
    for _, device in ipairs(room.devices) do longest = math.max(longest, rex.text.width(device.name) + beside) end
  end
  local most = width >= 90 and 32 or width >= 60 and 20 or 12
  local values = 9 + clamp(longest, 4, most) -- where readings and cards start

  local total, top = count_lines(self, first, last), 0 -- the number of lines above the first one shown
  if total > count then
    top = c.top or 0
    if selected >= first and selected <= last then
      local from = count_lines(self, first, selected - 1)
      local card, list = row_height(self, rows[selected])
      local to = from + card + list - 1
      local row = rows[selected]
      if row.series and not row.loose then
        -- Show the whole graph with its legend, or as much as fits.
        for i = selected + 1, selected + #row.room.lines - row.number do
          local _, graph = row_height(self, rows[i])
          to = to + 1 + graph
        end
        if to - (from - row.number + 1) < count then from = from - row.number + 1 end
        to = math.min(to, from + count - 1)
      end
      if c.reveal then -- after a jump to a section, show what is in it, or as much as fits
        for i = selected + 1, last do
          if rows[i].section ~= row.section then break end
          local lines, below = row_height(self, rows[i])
          to = to + lines + below
        end
        to = math.min(to, from + count - 1)
      end
      -- If a card and the list under it don't both fit, the list matters more.
      if to - from >= count then from = to - count + 1 end
      top = clamp(top, to - count + 1, from)
    end
    top = clamp(top, 0, total - count)
    c.top = top
    c.shown = top + 1 .. "-" .. top + count .. " of " .. total
  end

  -- A card can be partly scrolled out, so only print the lines that are in.
  c.clip = { first = y, last = y + count - 1 }
  local frame = { width = width, height = screen.height }
  function frame:print(x, line, text)
    if line >= y and line < y + count then screen:print(x, line, text) end
  end
  local here = y - top
  for index = first, last do
    local row = rows[index]
    local card, list = row_height(self, row)
    if here + card + list > y and here < y + count then
      -- Later hits win, so controls go on top of the row.
      for line = here, here + card - 1 do hit(self, 1, line, width, function() focus(self, row.key) end) end
      local function paint() draw_row(self, frame, row, values, here) end
      local picking = list > 0 and not row.last
      if index == selected and not picking then draw_reversed(self, frame, here, card, paint) else paint() end
      if row.last then draw_graph(self, frame, here + card, row.room) end
      if picking then draw_picker(self, frame, here + card, 7) end
    end
    here = here + card + list
  end
  c.clip, c.reveal = nil, nil
end

-- What x does on the focused row.
local function hidden_hint(self)
  local row = focused(self)
  if self.cache.demo or not row then return nil end
  if row.device then return { "x", row.device.hidden and "unhide" or "hide" } end
  if row.series then return row.room.graph_hidden and { "x", "unhide graph" } or nil end
  if (row.room.hidden or 0) == 0 then return nil end
  return { "x", self.cache.revealed[row.room.key] and "put hidden away" or "show hidden" }
end

-- The keys that work on the focused row, each with what it does.
local function row_hints(self)
  local row, picker = focused(self), self.cache.picker
  if picker then
    if picker.filtering then return { { "", "type to filter" }, { "up, down", "move" }, { "enter", "choose" }, { "esc", "clear" } } end
    return { { "up, down", "move" }, { "enter", picker.failure and "try again" or "choose" }, { "/", "filter" }, { "esc", "close" } }
  end
  local tabs = self.cache.tabs and #self.cache.tabs > 1 and { "[ ]", "tab" } or nil
  if not row then
    local out = { { "r", "refresh" }, { "q", "close" } }
    if tabs then table.insert(out, 1, tabs) end
    if self.cache.offline and not has_fixed_address(self) then table.insert(out, 1, { "enter", "set up" }) end
    return out
  end
  local scale = row.room.graph and not row.room.graph.fixed and { "s", is_split(self, row.room) and "one scale" or "split" } or nil
  if row.series then
    return { { "enter", is_hidden(self, row.series) and "show line" or "hide line" }, not row.loose and scale or nil }
  end
  local device = row.device
  if not device then
    local out = { { "enter", is_collapsed(self, row) and "open" or "close" } }
    if not is_collapsed(self, row) then out[#out + 1] = scale end
    out[#out + 1] = tabs
    return out
  end
  if DEAD[device.state] or device.kind == "reading" or device.kind == "weather" then return {} end
  if device.kind == "climate" then
    local side = climate.side(self, device)
    return { (side or device.goal) and { "left, right", "target" } or nil, side and { "enter", side == "low" and "change high" or "change low" } or nil }
  end
  if device.kind == "player" then
    local playing, list = device.state == "playing", {}
    local function add(what, key, action) if has_feature(device, what) then list[#list + 1] = { key, action } end end
    add(playing and "pause" or "play", "enter", playing and "pause" or "play")
    add("next", "n, p", "track")
    -- What the card doesn't show, the footer does.
    local level = not device.volume_shown and " " .. volume_text(self, device) or ""
    if device.level then add("volume", "left, right", "volume" .. level) add("volume", "m", "mute") end
    add("speakers", "o", "speakers" .. (device.source and " (" .. one_line(device.source) .. ")" or ""))
    add("browse", "b", is_spotify(device) and "playlists" or "library")
    return list
  end
  if device.kind == "speaker" then return { { "enter, m", device.state == "muted" and "unmute" or "mute" }, { "left, right", "volume" } } end
  if device.kind == "light" then
    return { { "enter", "toggle" }, device.dimmable and { "left, right", "adjust" } or nil }
  end
  local choices = choices_for(device)
  if not choices then return {} end
  if device.presets then return { { "left, right, 1-" .. #device.presets, "preset" }, { "enter", choices[1].label:lower() } } end
  return { { "enter", #choices > 1 and "arm" or choices[1].label:lower() } }
end

local function hints(self)
  local list, filtering = {}, self.cache.filter
  if filtering and filtering.line then return filter.hints() end
  if filtering and not self.cache.picker then list[1] = { "ctrl+g", "goto" } end
  for _, hint in ipairs(row_hints(self)) do list[#list + 1] = hint end
  if not self.cache.picker then list[#list + 1] = hidden_hint(self) end
  return list
end

-- Between two hints.
local DOT = "  •  "

-- Puts hints on lines of `width`.
local function wrap_hints(list, width)
  local lines, used = { {} }, 0
  for _, hint in ipairs(list) do
    local size = rex.text.width(hint[1] .. " " .. hint[2])
    if used > 0 and used + rex.text.width(DOT) + size > width then lines[#lines + 1], used = {}, 0 end
    table.insert(lines[#lines], hint)
    used = used + (used > 0 and rex.text.width(DOT) or 0) + size
  end
  return lines
end

-- The lines of hints at the bottom, `most` at the most. There is one, which ends
-- with `. more` if some don't fit, until that shows them all. A filter takes the
-- dot too, so its hints always all show.
local function hint_lines(self, width, most)
  local c, list = self.cache, hints(self)
  local filtering = c.picker and c.picker.filtering or c.filter and c.filter.line
  local lines = wrap_hints(list, width)
  c.cut = #lines > 1 and not filtering
  if not c.more and not c.cut and #lines == 1 then return lines end
  local open = c.more or filtering
  if not filtering then list[#list + 1] = c.more and { "esc", "less" } or { ".", "more" } end
  lines = wrap_hints(list, width)
  while #lines > (open and most or 1) and #list > 1 do
    table.remove(list, #list - 1)
    lines = wrap_hints(list, width)
  end
  return lines
end

-- Draws hints with the keys bold, and what they do in grey.
local function draw_hints(frame, y, list)
  local x = 2
  for i, hint in ipairs(list) do
    if i > 1 then
      frame:print(x, y, S.dim(DOT))
      x = x + rex.text.width(DOT)
    end
    local key = hint[1] ~= "" and hint[1] .. " " or ""
    local action = rex.text.truncate(hint[2], math.max(1, frame.width - x - rex.text.width(key)), "…")
    if key ~= "" then frame:print(x, y, S.key(hint[1])) end
    x = x + rex.text.width(key)
    frame:print(x, y, S.dim(action))
    x = x + rex.text.width(action)
  end
end

local function draw_footer(self, frame)
  local c, width, height = self.cache, frame.width, frame.height
  local ask = c.confirm
  if not ask then
    local lines = hint_lines(self, width - 2, c.footer - 1)
    if c.message then
      frame:print(2, height - #lines, (c.failed and S.error or S.text)(rex.text.truncate(c.message, width - 2, "…")))
    end
    for i, line in ipairs(lines) do draw_hints(frame, height - #lines + i, line) end
    return
  end
  local lines = confirm.lines(ask, width - 2, c.footer - 1)
  for i = 0, #lines do frame:print(1, height - i, S.ask((" "):rep(width))) end
  for i, line in ipairs(lines) do frame:print(2, height - #lines + i - 1, S.ask(line)) end
  local at, words = 2, ask.words or {}
  local function button(key, label, run)
    local text = " " .. key .. "  " .. rex.text.truncate(label, math.floor(width / 2) - 8, "…") .. " "
    local size = rex.text.width(text)
    frame:print(at, height, S.button(text))
    hit(self, at, height, size, run)
    at = at + size + 2
  end
  for _, picked in ipairs(ask.choices) do
    button(picked.key, ask.words and (words.yes or "OK") or picked.label, function() answer(self, picked.key) end)
  end
  button("n", words.no or "Cancel", function() cancel(self) end)
  ask.shown, ask.row = true, height
end

local function draw(self, frame)
  local c, height = self.cache, frame.height
  c.hits, c.parts, c.clip, c.shown, reversed = {}, {}, nil, nil, false
  c.too_small = frame.width < 44 or height < 8
  if c.too_small then
    c.confirm, c.picker = nil, nil
    return frame:print(1, 1, S.dim("Needs more room"))
  end
  if c.setup then
    draw_header(self, frame)
    setup.draw(self, frame, S)
    return draw_hints(frame, height, setup.hints(self))
  end
  local top = 2
  c.columns = frame.width
  if c.tabs and #c.tabs > 1 then
    draw_tabs(self, frame, 2)
    top = 3
  end
  if c.filter then
    local y = top
    local function paint() filter.draw(self, frame, y, S) end
    if c.filter.line then draw_reversed(self, frame, y, 1, paint) else paint() end
    hit(self, 1, y, frame.width, function() filter.to_line(self) end)
    top = top + 1
  end
  -- The footer has a line for a message, and the hints. Leave room for some rows.
  c.footer = 1 + (c.confirm and #confirm.lines(c.confirm, frame.width - 2, math.max(1, height - top - 3)) or #hint_lines(self, frame.width - 2, height - top - 3))
  local space = height - top + 1 - c.footer
  c.space, c.window = space, clamp(space - 4, 2, 8) -- for a graph, and for a list of speakers or playlists
  if #c.rows > 0 then draw_rows(self, frame, top, space, 1, #c.rows)
  elseif filter.is_on(self) then frame:print(5, top, S.dim("no matches"))
  elseif c.offline and not c.loaded then frame:print(4, top, S.dim("Nothing to show yet"))
  elseif c.tabs and c.loaded then frame:print(4, top, S.dim("Nothing to show here now")) end
  draw_header(self, frame) -- after the rows, which say what fits
  draw_footer(self, frame)
  if c.tip and not c.confirm then tips.draw(self, frame, S, hit) end
end

-- Input -----------------------------------------------------------------------
-- A key only does or says something on a row that has a use for it.

local function mouse(self, event)
  local c = self.cache
  if c.setup then return end
  if event.kind == "wheel" then
    if c.picker then move_picker(self, event.dy or 0)
    elseif not c.confirm then move_focus(self, event.dy or 0) end
  elseif event.kind == "press" and event.button == "left" then
    for i = #c.hits, 1, -1 do
      local area = c.hits[i]
      if event.y == area.y and event.x >= area.x and event.x < area.x + area.width then
        -- A question only takes an answer from its own buttons.
        if not c.confirm or event.y == c.confirm.row then area.run(event.x - area.x) end
        return
      end
    end
  end
end

local KEYS
do -- the names in here are only for the keys, and Lua limits how many a file can have
  -- While a question is open, keys either answer it or do nothing. While the
  -- setup screen or a list of speakers or playlists is open, it gets them. So does
  -- the line of the filter, if it has the focus.
  local function key(name, run)
    return function(self)
      if self.cache.confirm then return answer(self, name) end
      if self.cache.setup then return setup.key(self, name) end
      if self.cache.picker then return picker_key(self, name) end
      if self.cache.filter and self.cache.filter.line then return filter.key(self, name, move_focus) end
      if run then run(self) end
    end
  end

  local function move(step)
    return function(self)
      local before = self.state.focus
      move_focus(self, step)
      if self.state.focus ~= before then tips.moved(self, step) end
    end
  end
  local function jump(step) return function(self) move_section(self, step) end end
  local function slide(step) return function(self) sideways(self, step) end end
  local function no(name, run) -- also cancels a question
    local other = key(name, run)
    return function(self)
      if self.cache.confirm then return cancel(self) end
      other(self)
    end
  end

  KEYS = {
    up = key("up", move(-1)), down = key("down", move(1)), k = key("k", move(-1)), j = key("j", move(1)),
    left = key("left", slide(-STEP)), right = key("right", slide(STEP)), h = key("h", slide(-STEP)), l = key("l", slide(STEP)),
    enter = key("enter", act), space = key("space", act), backspace = key("backspace"), tab = key("tab"),
    ["shift+up"] = key("shift+up", jump(-1)), ["shift+down"] = key("shift+down", jump(1)),
    n = no("n", on_player(player_skip, 1)), p = key("p", on_player(player_skip, -1)), escape = no("escape", function(self)
      if self.cache.tip then return tips.close(self) end
      if self.cache.more then return toggle_more(self) end
      filter.stop(self)
    end),
    o = key("o", on_player(open_picker, "speakers")), b = key("b", on_player(open_picker, "library")),
    m = key("m", mute_focused), ["."] = key(".", toggle_more), s = key("s", toggle_scale),
    ["["] = key("[", function(self) move_tab(self, -1) end), ["]"] = key("]", function(self) move_tab(self, 1) end),
    x = key("x", toggle_hidden),
    r = key("r", function(self) refresh(self, true) end),
    q = key("q", function(self) self:close() end),
  }
  KEYS["/"] = key("/", function(self) if #self.cache.rows > 0 then filter.start(self, build_rows) end end)
  KEYS["ctrl+g"] = key("ctrl+g", function(self) filter.go_to(self, (focused(self))) end)
  KEYS["ctrl+u"] = key("ctrl+u", filter.clear)
  KEYS["ctrl+c"] = function(self) -- also leaves a list of speakers or playlists
    if self.cache.confirm then return cancel(self) end
    if not self.cache.setup then filter.stop(self) end
  end
  for i = 1, 4 do KEYS[tostring(i)] = key(tostring(i), preset_key(i)) end
  -- The rest of what can be typed: they only answer a question, or type in a filter or in the setup.
  for code = 33, 126 do
    local name = string.char(code)
    KEYS[name] = KEYS[name] or key(name)
  end
end

-- Options ---------------------------------------------------------------------

local function read_options(self)
  local c, state, url = self.cache, self.state, trim(self.options.url or "")
  c.demo = self.options.demo == true or url == "" and state.demo == true
  c.dashboard = trim(self.options.dashboard or "") -- without one, load_dashboard() finds it
  if c.dashboard == "" then c.dashboard = nil end
  if c.dashboard and not c.dashboard:match("^[%w_-]+$") then c.bad_options = "dashboard must look like: dashboard-home" return end
  if c.demo then return end
  if url == "" then url = state.url or settings.address() or "" end
  c.url = url:find("://", 1, true) and client.address(url) or nil
  if not c.url and has_fixed_address(self) then c.bad_options = "url must look like: http://homeassistant.local:8123" end
end

-- Shows the dashboard, or asks for what is missing. Also after the setup, so it
-- forgets everything from before.
function begin(self)
  local c = self.cache
  local closed = c.closed
  for name in pairs(c) do c[name] = nil end
  c.closed = closed
  c.rooms, c.rows, c.hits, c.histories, c.plots, c.held, c.headings, c.parts, c.space, c.window = {}, {}, {}, {}, {}, {}, {}, {}, 20, 8
  c.statistics, c.forecasts = {}, {} -- the numbers of statistic cards, and of weather cards
  c.sides = {} -- which target the arrow keys change, on thermostats with two
  c.revealed = {} -- the sections whose hidden cards are being looked at
  c.all, c.focus_on = {}, {} -- the sections of every tab, and the row that had the focus on each
  read_options(self)
  if c.bad_options then return self:redraw() end
  if c.demo then start_demo(self)
  elseif not c.url then open_setup(self, "address")
  else refresh(self) end
  self:redraw()
end

local function status(self)
  local sections, tabs, open = {}, {}, nil
  for i, tab in ipairs(self.cache.tabs or {}) do
    tabs[i] = tab.name
    if tab.key == self.cache.tab then open = tab.name end
  end
  if #tabs < 2 then open = nil end
  for i, room in ipairs(self.cache.rooms) do
    local devices, readings = {}, {}
    for d, device in ipairs(room.devices) do devices[d] = device_text(device) end
    for l, series in ipairs(room.lines) do readings[l] = series.name .. " " .. reading(series.value, series.unit) end
    sections[i] = { name = room.name, hidden = (room.hidden or 0) > 0 and room.hidden or nil, devices = #devices > 0 and devices or nil, readings = #readings > 0 and readings or nil }
  end
  return {
    source = self.cache.demo and "demo" or "home assistant",
    paused = self.cache.paused,
    setup = self.cache.setup and self.cache.setup.step or nil,
    error = self.cache.bad_options or self.cache.offline,
    asking = self.cache.confirm and self.cache.confirm.name or nil,
    tab = open, tabs = #tabs > 1 and tabs or nil,
    sections = #sections > 0 and sections or nil,
  }
end

return rex.block_type{
  name        = "dev.thisischris.rex.ha.dashboard",
  title       = "rex-ha",
  description = "Home Assistant cards and graphs.",

  options = { url = "string?", dashboard = "string?", demo = "boolean?" },

  -- Also runs when a saved block is restored, so keep what's already there.
  create = function(self)
    local state, c = self.state, self.cache
    state.collapsed = state.collapsed or {}
    if type(state.split) ~= "table" then state.split = {} end -- by section
    state.lines = state.lines or {} -- the temperatures switched on or off by hand
    state.unmute = state.unmute or {} -- the level each muted Spotify goes back to
    self:set_title("rex-ha")
    begin(self)
    if c.bad_options then return end
    open_blocks[self] = true
    self:every(1, function() tick(self) end)
    self:every(SECONDS.poll, function() refresh(self) end)
  end,

  close = function(self)
    self.cache.closed = true
    open_blocks[self] = nil
  end,
  draw  = draw,
  on    = {
    mouse = mouse,
    paste = function(self, event)
      local c, text = self.cache, event.text
      if type(text) ~= "string" or c.confirm then return end
      if c.setup then return setup.paste(self, text) end
      if c.filter and c.filter.line then filter.type(self, c.filter.text .. one_line(text)) end
    end,
  },

  keys = KEYS,
  -- Holding one of these presses it again and again. Left and right change
  -- levels and presets, which wait for more presses (SECONDS.settle) before
  -- anything is sent. No key that acts at once is here.
  repeats = { "up", "down", "left", "right", "k", "j", "h", "l", "shift+up", "shift+down", "backspace" },

  -- None of these can change a device, so nothing gets around the question.
  methods = {
    toggle_scale = { title = "rex-ha: Toggle Graph Scale", description = "Switch the focused graph between one scale and split.", run = toggle_scale },
    refresh      = { title = "rex-ha: Refresh", description = "Read Home Assistant again now.", run = function(self) refresh(self, true) end },
    setup        = { title = "rex-ha: Set Up", description = "Enter the address of Home Assistant, or a new token.", run = function(self)
      open_setup(self, has_fixed_address(self) and "token" or "address")
    end },
    status       = { description = "Get every section with its devices and readings.", run = status },
  },
}
