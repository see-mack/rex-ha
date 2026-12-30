-- Histories, and drawing them as lines in braille.

local util = require("rex-ha.util")
local clamp, round, has_bit = util.clamp, util.round, util.has_bit

local DAY = 24 * 60 * 60

local graph = {}

-- A history is two lists of the same length, `times` and `values`, oldest
-- first. One table per sample would take several times the memory.
function graph.new_history() return { times = {}, values = {} } end

-- Adds a sample unless nothing changed, and drops what is older than `span`
-- seconds, or a day. The newest of the old ones stays, because it is the value
-- that the graph starts with.
function graph.add_sample(history, time, value, span)
  local times, values = history.times, history.values
  local count = #times
  if count > 0 and (time < times[count] or value == values[count]) then return end
  times[count + 1], values[count + 1] = time, value
  while times[2] and times[2] < time - (span or DAY) do
    table.remove(times, 1)
    table.remove(values, 1)
  end
end

-- Turns a history into `count` values between two times. A bucket
-- holds the average of its samples, or the last value before it. Buckets
-- before the first sample are false.
function graph.resample(history, from, to, count)
  local times, samples = history.times, history.values
  local out, at, last = {}, 1, false
  local step = (to - from) / count
  while times[at] and times[at] < from do last = samples[at] at = at + 1 end
  for i = 1, count do
    local finish, sum, seen = from + step * i, 0, 0
    while times[at] and (times[at] < finish or (i == count and times[at] <= to)) do
      last = samples[at]
      sum, seen = sum + last, seen + 1
      at = at + 1
    end
    out[i] = seen > 0 and sum / seen or last
  end
  return out
end

-- The same for averages, one for each hour or so: straight lines between them.
function graph.join(history, from, to, count)
  local times, samples = history.times, history.values
  local out, at, step = {}, 1, (to - from) / count
  for i = 1, count do
    local time = from + step * (i - 0.5)
    while times[at + 1] and times[at + 1] <= time do at = at + 1 end
    if not times[at] or time < times[at] then out[i] = false
    elseif not times[at + 1] then out[i] = samples[at]
    else out[i] = samples[at] + (samples[at + 1] - samples[at]) * (time - times[at]) / (times[at + 1] - times[at]) end
  end
  return out
end

function graph.bounds(lists)
  local low, high
  for _, values in ipairs(lists) do
    for _, value in ipairs(values) do
      if value then
        low, high = math.min(low or value, value), math.max(high or value, value)
      end
    end
  end
  return low, high
end

-- Whole numbers around the values, at least two apart.
function graph.axis_range(low, high)
  if not low then return nil end
  low, high = math.floor(low - 0.1), math.ceil(high + 0.1)
  if high - low < 2 then high = low + 2 end
  return low, high
end

-- The bit for each dot of a braille cell, by column and row.
local DOTS = { { 1, 2, 4, 64 }, { 8, 16, 32, 128 } }

local function braille(bits) -- U+2800 + bits, as UTF-8
  return string.char(0xE2, 0xA0 + math.floor(bits / 64), 0x80 + bits % 64)
end

-- A cell only has one colour, so one that several lines go through is in `shared`.
function graph.new_canvas(width, height, shared)
  local cells = {}
  for row = 1, height do cells[row] = {} end
  return { width = width, height = height, cells = cells, shared = shared, lines = 0 }
end

local function dot(canvas, x, y, look, alone) -- dots count from 0, from the top left
  local row, column = math.floor(y / 4) + 1, math.floor(x / 2) + 1
  local cell = canvas.cells[row][column]
  if not cell or alone and cell.line ~= canvas.lines then
    cell = { bits = 0, line = canvas.lines, look = look }
    canvas.cells[row][column] = cell
  end
  local bit = DOTS[x % 2 + 1][y % 4 + 1]
  if not has_bit(cell.bits, bit) then cell.bits = cell.bits + bit end
  if cell.line ~= canvas.lines then cell.look = canvas.shared or look end
end

-- A line that is `alone` takes the cells that it goes through from the lines
-- that are already there. It has to be the last one.
function graph.plot(canvas, values, low, high, look, alone)
  canvas.lines = canvas.lines + 1
  local tall, before = canvas.height * 4 - 1, nil
  for i, value in ipairs(values) do
    if value then
      local y = clamp(round((high - value) / (high - low) * tall), 0, tall)
      local from = y
      if before and before < y then from = before + 1 elseif before and before > y then from = before - 1 end
      for fill = math.min(from, y), math.max(from, y) do dot(canvas, i - 1, fill, look, alone) end
      before = y
    else
      before = nil
    end
  end
end

-- The canvas as pieces of text, one for each run of cells with the same look.
function graph.pieces(canvas)
  local out = {}
  for row = 1, canvas.height do
    local start, look, run = nil, nil, {}
    local function flush()
      if start then out[#out + 1] = { x = start - 1, y = row - 1, look = look, text = table.concat(run) } end
      start, look, run = nil, nil, {}
    end
    for column = 1, canvas.width do
      local cell = canvas.cells[row][column]
      if not cell then flush()
      else
        if look ~= cell.look then flush() end
        start, look = start or column, cell.look
        run[#run + 1] = braille(cell.bits)
      end
    end
    flush()
  end
  return out
end

return graph
