-- Small helpers that the other files share.

local util = {}

function util.clamp(n, low, high) return math.max(low, math.min(high, n)) end
function util.round(n) return math.floor(n + 0.5) end
function util.trim(text) return (text:gsub("^%s+", ""):gsub("%s+$", "")) end
function util.one_line(text) return util.trim((tostring(text):gsub("%c+", " "))) end
function util.has_bit(bits, bit) return math.floor(bits / bit) % 2 == 1 end

function util.text(value) return type(value) == "string" and util.one_line(value) or nil end

-- Home Assistant counts brightness to 255. A light that is on is at least 1%.
function util.brightness(value) return util.clamp(util.round(value / 255 * 100), 1, 100) end

-- The text if it is a Home Assistant ID, such as light.desk. Otherwise nil.
function util.entity_id(text) return type(text) == "string" and text:match("^[%w_]+%.[%w_]+$") or nil end

-- A cover shown as a toggle.
function util.is_toggle_cover(device) return device.kind == "cover" and device.card == "toggle" end

-- What a card runs instead of switching: what its row says, and the service.
util.RUNS = {
  script = { "Run", "turn_on" }, scene = { "Activate", "turn_on" }, button = { "Press", "press" }, input_button = { "Press", "press" },
}

-- The device for one of those. Its own state is a time or "unknown", which
-- says nothing about whether it can run. A script says if it's busy, and some
-- can start again before they are done.
function util.runnable(item, state)
  if state ~= "unavailable" then state = item.domain == "script" and state == "on" and "running" or "ready" end
  local has = type(item.attributes) == "table" and item.attributes or {}
  local more = (has.mode == "queued" or has.mode == "parallel") and (tonumber(has.current) or 0) < (tonumber(has.max) or 0)
  return { kind = "run", domain = item.domain, id = item.id, state = state, again = has.mode == "restart" or more }
end

-- Lines of `width` at the most, between words.
function util.wrap(text, width)
  local lines = {}
  for word in text:gmatch("%S+") do
    local last = lines[#lines]
    if last and rex.text.width(last .. " " .. word) <= width then lines[#lines] = last .. " " .. word
    else lines[#lines + 1] = rex.text.truncate(word, width, "…") end
  end
  return lines
end

return util
