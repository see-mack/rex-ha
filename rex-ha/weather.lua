-- The weather forecast card: the weather now, and the next days or hours under it.

local client, util = require("rex-ha.client"), require("rex-ha.util")

local weather = {}

local REFRESH, RETRY = 300, 60 -- seconds until a forecast is read again
local SLOTS = 5                -- how many days or hours Home Assistant shows
local FEATURES = { daily = 1, hourly = 2, twice_daily = 4 }

-- Home Assistant translates the weather now, but sends a forecast with only these.
local CONDITIONS = {
  ["clear-night"] = "Clear, night", ["lightning-rainy"] = "Lightning, rainy", partlycloudy = "Partly cloudy",
  ["snowy-rainy"] = "Snowy, rainy", ["windy-variant"] = "Windy, cloudy",
}

-- The attributes that a card can show as its second number, each with its unit or
-- the attribute that has it.
local UNITS = {
  temperature = "°", apparent_temperature = "°", dew_point = "°", humidity = "%", cloud_coverage = "%",
  pressure = "pressure_unit", visibility = "visibility_unit", wind_speed = "wind_speed_unit", wind_gust_speed = "wind_speed_unit",
}
local POINTS = { "N", "NNE", "NE", "ENE", "E", "ESE", "SE", "SSE", "S", "SSW", "SW", "WSW", "W", "WNW", "NW", "NNW" }

local DAYS = { "Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat" } -- Rex's own "%a" is always "mon"

local function list(value) return type(value) == "table" and value or {} end

-- What a card asks for, from the dashboard.
function weather.options(card)
  local kind = FEATURES[card.forecast_type] and card.show_forecast ~= false and card.forecast_type or nil
  local second = type(card.secondary_info_attribute) == "string" and card.secondary_info_attribute:match("^[%w_]+$") or nil
  return {
    forecast = kind, slots = util.clamp(math.floor(tonumber(card.forecast_slots) or SLOTS), 1, 24),
    current = card.show_current ~= false, whole = card.round_temperature == true, second = second,
  }
end

function weather.attributes(options)
  local out = { "temperature", "humidity" }
  if options.second then
    out[#out + 1] = options.second
    local unit = UNITS[options.second]
    if unit and #unit > 1 then out[#out + 1] = unit end
    if options.second == "wind_speed" then out[#out + 1] = "wind_bearing" end
  end
  return out
end

-- Reads the forecasts of the cards in `layout` into `known`. Home Assistant only
-- gives them as the answer of a service, which changes nothing.
function weather.read(url, layout, items, known)
  local features, now = {}, os.time()
  for _, item in ipairs(items) do
    if item.domain == "weather" and item.state ~= "unavailable" then features[item.id] = tonumber(item.features) or 0 end
  end
  for _, section in ipairs(layout) do
    for _, card in ipairs(section) do
      local kind = card.card == "weather" and card.weather.forecast
      local slot = kind and card.entity .. " " .. kind
      if slot and features[card.entity] and util.has_bit(features[card.entity], FEATURES[kind]) and (not known[slot] or now >= known[slot].next) then
        local answer = client.request(url, "POST", "/api/services/weather/get_forecasts?return_response", { entity_id = card.entity, type = kind })
        local found = list(list(list(answer).service_response)[card.entity]).forecast
        local before = known[slot]
        if type(found) == "table" then known[slot] = { next = now + REFRESH, entries = found }
        else known[slot] = { next = now + RETRY, entries = before and before.entries } end
      end
    end
  end
end

local function degrees(value, whole)
  value = tonumber(value)
  if not value then return nil end
  value = whole and util.round(value) or util.round(value * 10) / 10
  return (value == 0 and 0 or value) .. "°" -- never -0
end

local function title(condition)
  if type(condition) ~= "string" then return "" end
  return CONDITIONS[condition] or (util.one_line(condition):gsub("^%l", string.upper))
end

-- The columns of a forecast. Home Assistant shows none if it has only one or two entries.
local function columns(entries, options)
  local out = {}
  if #list(entries) < 3 then return out end
  for i = 1, math.min(#entries, options.slots) do
    local entry = list(entries[i])
    local time = client.parse_time(entry.datetime)
    if time then
      local label = options.forecast == "hourly" and os.date("%H:%M", time) or DAYS[os.date("*t", time).wday]
      if options.forecast == "twice_daily" then label = label .. (entry.is_daytime == false and " night" or " day") end
      out[#out + 1] = {
        label = label, condition = title(entry.condition), time = time,
        high = degrees(entry.temperature, options.whole) or "", low = degrees(entry.templow, options.whole) or "",
      }
    end
  end
  return out
end

-- The highest and lowest temperature of today that the forecast has, as in Home
-- Assistant. Not for days, where the first column already says it.
local function today(entries, options, count)
  if options.forecast == "daily" then return nil end
  local day, low, high = os.date("%Y-%m-%d"), nil, nil
  for i = 1, count do
    local entry = list(entries[i])
    local time, top = client.parse_time(entry.datetime), tonumber(entry.temperature)
    if not time or os.date("%Y-%m-%d", time) ~= day then break end
    if top then
      local bottom = tonumber(entry.templow) or top
      low, high = math.min(low or bottom, bottom), math.max(high or top, top)
    end
  end
  return high and "today " .. degrees(high, options.whole) .. " / " .. degrees(low, options.whole) or nil
end

local function second(has, options)
  local name = options.second
  if not name then return tonumber(has.humidity) and "humidity " .. util.round(has.humidity) .. "%" or nil end
  local value, unit = has[name], UNITS[name]
  if value == nil or type(value) == "table" then return nil end
  local text = unit == "°" and degrees(value, options.whole) or util.one_line(value)
  if unit == "%" then text = text .. "%"
  elseif unit and #unit > 1 and util.text(has[unit]) then text = text .. " " .. util.text(has[unit]) end
  if name == "wind_speed" and has.wind_bearing ~= nil then
    local bearing = tonumber(has.wind_bearing)
    text = text .. " (" .. (bearing and POINTS[math.floor((bearing + 11.25) / 22.5) % 16 + 1] or util.one_line(has.wind_bearing)) .. ")"
  end
  return name:gsub("_", " ") .. " " .. text
end

-- Returns the device, and what its first line says: "Partly cloudy · 3.5° · humidity 81%".
function weather.device(item, state, options, known)
  local entries = options.forecast and list(known[item.id .. " " .. options.forecast]).entries
  local has, shown = list(item.attributes), state ~= "unavailable" and columns(entries, options) or {}
  local parts = {}
  if options.current or #shown == 0 then
    parts = { util.one_line(item.text or item.state or "") }
    parts[#parts + 1] = degrees(has.temperature, options.whole)
    parts[#parts + 1] = not options.second and #shown > 0 and today(entries, options, #shown) or second(has, options)
  end
  local device = { kind = "weather", id = item.id, state = state, forecast = shown, lines = 1 }
  -- Without the weather now, the forecast starts on the first line.
  if #shown > 0 then device.lines, device.below = #parts > 0 and 4 or 3, #parts > 0 and 1 or 0 end
  return device, table.concat(parts, " · ")
end

-- Partly cloudy · 3.5° · humidity 81%
-- Sat         Sun       Mon
-- Rainy       Cloudy    Sunny
-- 5°  -2°     4°  -1°   2°  -4°
function weather.draw(frame, device, x, y, text, S)
  if text ~= "" then frame:print(x, y, S.text(rex.text.truncate(text, frame.width - x, "…"))) end
  if #device.forecast == 0 then return end
  y = y + device.below
  for i, one in ipairs(device.forecast) do
    local width = math.max(rex.text.width(one.label), rex.text.width(one.condition), rex.text.width(one.high .. one.low) + 2)
    if x + width > frame.width then
      if i > 1 then return end -- the next ones don't fit either
      width = frame.width - x
    end
    frame:print(x, y, S.dim(rex.text.truncate(one.label, width, "…")))
    frame:print(x, y + 1, S.text(rex.text.truncate(one.condition, width, "…")))
    frame:print(x, y + 2, S.text(one.high))
    if one.low ~= "" then frame:print(x + rex.text.width(one.high) + 2, y + 2, S.dim(one.low)) end
    x = x + width + 3
  end
end

return weather
