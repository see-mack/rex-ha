-- Thermostats: the target temperature, which the arrow keys change, and what the
-- thermostat is doing. Some have two targets, for heating and for cooling. The
-- steps and limits are the ones in Home Assistant's own frontend.

local util = require("rex-ha.util")

local climate = {}

climate.ATTRIBUTES = {
  "temperature", "target_temp_low", "target_temp_high", "current_temperature", "min_temp", "max_temp", "target_temp_step", "hvac_action",
}

local function list(value) return type(value) == "table" and value or {} end

-- Returns the device. `low` and `high` are the two targets, or else there is
-- `goal`, or neither: a thermostat that is off often has none.
function climate.device(item, state, fahrenheit)
  local has, features = list(item.attributes), tonumber(item.features) or 0
  local step = tonumber(has.target_temp_step) or 0
  local device = {
    kind = "climate", domain = item.domain, id = item.id, state = state,
    step = step > 0 and step or fahrenheit and 1 or 0.5, min = tonumber(has.min_temp), max = tonumber(has.max_temp),
  }
  -- Neither heating nor cooling now, though it may be on.
  device.resting = state == "off" or has.hvac_action == "idle" or has.hvac_action == "off"
  local low, high = tonumber(has.target_temp_low), tonumber(has.target_temp_high)
  if util.has_bit(features, 1) then device.goal = tonumber(has.temperature) end
  if not device.goal and item.domain == "climate" and util.has_bit(features, 2) and low and high then device.low, device.high = low, high end
  return device
end

-- What a thermostat card says: "Heating · now 20.4°". A tile has a text of its own.
function climate.text(item)
  local has = list(item.attributes)
  local said = util.text(item.action)
  if not said or said == "" or has.hvac_action == "off" then said = util.one_line(item.text or item.state or "") end
  local now = tonumber(has.current_temperature)
  return said .. (now and " · now " .. util.round(now * 10) / 10 .. "°" or "")
end

-- Which of the two targets the arrow keys change, and nil if there is only one.
function climate.side(self, device)
  if not device.low then return nil end
  return self.cache.sides[device.key] or "low"
end

-- With as many decimals as its steps have, as in Home Assistant.
local function degrees(device, value)
  local decimals = tostring(device.step):match("%.(%d+)$")
  return ("%." .. math.min(2, decimals and #decimals or 0) .. "f°"):format(value)
end

-- The targets, for a text about the device.
function climate.targets(device)
  if device.goal then return degrees(device, device.goal) end
  return device.low and degrees(device, device.low) .. " to " .. degrees(device, device.high) or nil
end

-- The target after one step, as the fields that change and the service's data,
-- or nil if it can't move. The two targets can meet, but never cross.
function climate.move(self, device, step)
  local side = climate.side(self, device)
  local from = device[side or "goal"]
  if not from then return nil end
  local least, most = device.min or -math.huge, device.max or math.huge
  if side == "low" then most = math.min(most, device.high) elseif side == "high" then least = math.max(least, device.low) end
  local to = from + (step < 0 and -device.step or device.step)
  to = util.round(to * 100) / 100
  -- Towards a limit it stops there. One that is already past it can only come back.
  if step < 0 then to = math.max(to, math.min(from, least)) else to = math.min(to, math.max(from, most)) end
  if to == from then return nil end
  if not side then return { goal = to }, { temperature = to } end
  local fields = { low = device.low, high = device.high }
  fields[side] = to
  return fields, { target_temp_low = fields.low, target_temp_high = fields.high }
end

-- 21.5°   Heating · now 20.4°
-- low [19.0°]  high 24.0° · Idle · now 21.0°
-- Brackets mark the target that the arrow keys change. `pick` gets the one that was clicked.
function climate.draw(self, frame, device, x, y, text, S, hit, pick)
  local side, at = climate.side(self, device), x
  if side then
    for _, name in ipairs{ "low", "high" } do
      local shown, from = degrees(device, device[name]), at
      if name == side then shown = "[" .. shown .. "]" end
      frame:print(at, y, S.dim(name))
      at = at + #name + 1
      frame:print(at, y, S.text(shown))
      at = at + rex.text.width(shown)
      hit(self, from, y, at - from, function() pick(name) end)
      at = at + 2
    end
    at = at - 1
    if text ~= "" then text = "· " .. text end
  elseif device.goal then
    local shown = degrees(device, device.goal)
    frame:print(x, y, S.text(shown))
    at = x + math.max(6, rex.text.width(shown)) + 2 -- the same place for most thermostats
  end
  if text ~= "" and at + 2 < frame.width then
    frame:print(at, y, (at == x and S.text or S.dim)(rex.text.truncate(text, frame.width - at, "…")))
  end
end

return climate
