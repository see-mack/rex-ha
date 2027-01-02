-- What the block shows without a Home Assistant address, all made up.

local util, graph = require("rex-ha.util"), require("rex-ha.graph")
local round = util.round

local DAY = 24 * 60 * 60

local demo = {}

local function day_of_samples(base, swing, phase, now)
  local history = graph.new_history()
  for i = 0, 288 do
    local time = now - DAY + i * 300
    local hour = (time % DAY) / 3600
    local value = base + swing * (math.sin((hour - phase) / 24 * 2 * math.pi)
      + 0.12 * math.sin(i / 7 + phase) + 0.06 * math.sin(i / 2.3 + base))
    graph.add_sample(history, time, round(value * 10) / 10)
  end
  return history
end

local TRACKS = { -- made up
  { "Paper Lanterns", "The Night Buses", 238 }, { "Slow Weather", "Ada Finch", 201 },
  { "Low Tide", "Harbour Lights", 264 }, { "Second Coffee", "Milo and the Maps", 187 },
}
demo.PLAYLISTS = {
  "Morning mix", "Dinner", "Focus", "Friday night", "Rainy day", "Running", "Long drive", "Sunday cleaning", "Quiet piano", "Old favourites",
}

local function heading(text) return { type = "heading", heading = text } end
local function tile(id, feature, more)
  local card = { type = "tile", entity = id, features = feature and { { type = feature } } or nil }
  for name, value in pairs(more or {}) do card[name] = value end
  return card
end

-- A dashboard as Home Assistant would send it.
demo.TITLE = "Home"
demo.CONFIG = { views = {
  { title = "Downstairs", sections = {
    { cards = { heading("Living room"),
      { type = "media-control", entity = "media_player.music" }, tile("media_player.radio", "media-player-volume-buttons"),
      tile("light.reading", "light-brightness"), tile("light.ceiling"), tile("cover.blinds", "cover-position-favorite") } },
    { cards = { heading("Climate"), { type = "thermostat", entity = "climate.heating" }, { type = "weather-forecast", entity = "weather.home", forecast_type = "daily" },
      { type = "history-graph", hours_to_show = 24, entities = { "sensor.living_temperature", "sensor.bedroom_temperature", "sensor.outside_temperature" } } } },
    { cards = { heading("Entrance"), tile("lock.front_door"), tile("cover.garage_door", nil, { tap_action = { action = "toggle", confirmation = true } }), tile("alarm_control_panel.house") } },
  } },
  { title = "Upstairs", sections = {
    { cards = { heading("Bedroom"), tile("light.bedside", "light-brightness"), tile("cover.curtains", "cover-position-favorite"), tile("switch.fan") } },
    { cards = { heading("Humidity"),
      { type = "history-graph", hours_to_show = 24, entities = { "sensor.bedroom_humidity", "sensor.bathroom_humidity" } } } },
  } },
} }

local LINES = { -- a middle, how far it moves, when, and the unit
  living_temperature = { 21.6, 1.3, 9, "°C", "Living room" }, bedroom_temperature = { 19.2, 1.9, 13, "°C", "Bedroom" },
  outside_temperature = { 5.2, 4.1, 9, "°C", "Outside" },
  bedroom_humidity = { 44, 4, 23, "%", "Bedroom" }, bathroom_humidity = { 58, 5, 1, "%", "Bathroom" },
}

-- The next days, by entity and kind, as weather.lua keeps them.
function demo.forecasts()
  local entries, now = {}, os.time()
  for i, day in ipairs{ { "partlycloudy", 9, 1 }, { "rainy", 7, 3 }, { "cloudy", 6, 0 }, { "snowy", 1, -4 }, { "sunny", 3, -5 } } do
    entries[i] = { datetime = os.date("!%Y-%m-%dT%H:%M:%S+00:00", now + (i - 1) * DAY), condition = day[1], temperature = day[2], templow = day[3] }
  end
  return { ["weather.home daily"] = { entries = entries } }
end

-- Everything on that dashboard, as Home Assistant would answer, and the
-- histories of its sensors by ID.
function demo.items()
  local items, histories, now = {}, {}, os.time()
  local function add(id, name, state, text, more)
    local item = { id = id, domain = id:match("^[^.]+"), name = name, state = state, text = text, class = "", unit = "" }
    for field, value in pairs(more or {}) do item[field] = value end
    items[#items + 1] = item
  end
  add("media_player.music", "Music", "playing", "Playing", {
    spotify = true, type = "music", features = 150071, -- everything in CAN, and seeking
    volume = 0.48, title = TRACKS[1][1], artist = TRACKS[1][2], duration = TRACKS[1][3], position = 102,
    source = "Desktop speakers", sources = { "Desktop speakers", "Living room receiver", "Phone" },
  })
  add("media_player.radio", "Radio", "playing", "Playing", { volume = 0.35, features = 12 })
  add("light.reading", "Reading lamp", "on", "On", { level = 158, dimmable = true })
  add("light.ceiling", "Ceiling", "off", "Off")
  add("cover.blinds", "Blinds", "open", "Open", { class = "blind", features = 15, cover_position = 50 })
  add("lock.front_door", "Front door", "locked", "Locked", { battery = { id = "sensor.front_door_battery", domain = "sensor", state = "82" } })
  add("cover.garage_door", "Garage door", "closed", "Closed", { class = "garage" })
  add("alarm_control_panel.house", "Alarm", "disarmed", "Disarmed")
  add("light.bedside", "Bedside lamp", "on", "On", { level = 76, dimmable = true })
  add("cover.curtains", "Curtains", "open", "Open", {
    class = "curtain", features = 15, cover_position = 100, battery = { id = "binary_sensor.curtains_battery", domain = "binary_sensor", state = "on" },
  })
  add("climate.heating", "Heating", "heat", "Heat", { features = 1, action = "Heating",
    attributes = { temperature = 21.5, current_temperature = 20.6, min_temp = 7, max_temp = 30, target_temp_step = 0.5, hvac_action = "heating" } })
  add("weather.home", "Weather", "partlycloudy", "Partly cloudy", { features = 1, attributes = { temperature = 1.5, humidity = 81 } })
  add("switch.fan", "Fan", "off", "Off")
  for key, line in pairs(LINES) do
    local id, middle, swing, phase, unit, name = "sensor." .. key, unpack(line)
    histories[id] = day_of_samples(middle, swing, phase, now)
    local value = histories[id].values[#histories[id].values]
    add(id, name, tostring(value), value .. " " .. unit, { unit = unit })
  end
  return items, histories
end

local RESULT = {
  unlock = { "unlocking", "unlocked" }, lock = { "locking", "locked" },
  open_cover = { "opening", "open" }, close_cover = { "closing", "closed" }, stop_cover = { "open", "open" },
  alarm_arm_home = { "arming", "armed_home" }, alarm_arm_away = { "arming", "armed_away" },
  alarm_disarm = { "disarmed", "disarmed" },
}

function demo.play(self, device, track)
  track = (track - 1) % #TRACKS + 1
  device.track, device.state = track, "playing"
  device.title, device.artist, device.duration = unpack(TRACKS[track])
  device.position, device.position_at = 0, os.time()
  self:redraw()
end

function demo.send(self, device, picked)
  if device.kind == "player" then
    local track = device.track or 1
    if picked.service == "play_media" then track = #picked.data.media_content_id
    else track = track + (picked.service == "media_next_track" and 1 or -1) end
    return demo.play(self, device, track)
  end
  if device.presets then -- moves a bit every second, in tick()
    local target = { open_cover = 100, close_cover = 0, stop_cover = device.position }
    device.target = picked.data and picked.data.position or target[picked.service]
    if device.target ~= device.position then device.state = device.target > device.position and "opening" or "closing"
    else device.target, device.state = nil, device.position > 0 and "open" or "closed" end
    return self:redraw()
  end
  local result = RESULT[picked.service]
  device.state = result[1]
  self:redraw()
  self:after(1.5, function()
    if device.state == result[1] then device.state = result[2] self:redraw() end
  end)
end

return demo
