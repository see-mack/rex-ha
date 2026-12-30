-- The filter: a line above the rows that only leaves the ones that match it.
--
-- It looks for the text in the names of sections, cards and graph lines on the
-- open tab, and in the words of a card's state, such as open or playing, but never
-- in numbers. Hidden cards don't match. A section that matches is closed until someone opens it here,
-- which doesn't open or close it in the normal list. A card that matches also
-- shows without its section, as a `loose` row. With several words, some can be in
-- the name of its section: "office lamp" finds the lamp in the office.
--
-- `self.cache.filter` has:
--   text    what was typed
--   line    true while the keys go to the line, and not to a row
--   open    the sections that were opened here
--   kept    the rows that matched this text. They stay when their state changes,
--           because someone may be on one, such as after closing what was open
--   was     the row that had the focus before, and `top` how far down the list was
--   build   makes the rows again

local settings, util = require("rex-ha.settings"), require("rex-ha.util")

local filter = {}

-- What to look for, or nil if nothing was typed. Then all rows are as usual.
local function wanted(self)
  local one = self.cache.filter
  local text = one and util.trim(one.text):lower() or ""
  return text ~= "" and text or nil
end

function filter.is_on(self) return wanted(self) ~= nil end
function filter.is_open(self, section) return self.cache.filter.open[section] == true end
function filter.set_open(self, section, open) self.cache.filter.open[section] = open or nil end

-- The words of a card's state, each after a space. filter.states() in init.lua has the texts.
local function state_words(self, device)
  local out = {}
  for _, text in ipairs(filter.states(self, device)) do
    -- A reading such as 21.5 kWh has a unit, and that isn't a word.
    if not text:find("^[%+%-]?%d") or device.kind ~= "reading" then
      for word in text:lower():gmatch("[%a\128-\255]+") do out[#out + 1] = " " .. word end
    end
  end
  return table.concat(out)
end

-- Whether a section has a row, whether its cards all do, and what says so for one of them.
function filter.section(self, room)
  local text = wanted(self)
  if not text then return true, not self.state.collapsed[room.key] end
  local title = room.name:lower()
  local kept = self.cache.filter.kept
  -- Every word must be in the name, the state or the section's name, and one at least
  -- not only in the last. Otherwise a section's own name would bring all its cards.
  local function matches(item)
    if kept[item.key] then return true end
    local name, states, found = item.name:lower(), item.kind and state_words(self, item) or "", false
    for word in text:gmatch("%S+") do
      -- A state matches from the start of a word, so that "locked" isn't also "unlocked".
      if name:find(word, 1, true) or states:find(" " .. word, 1, true) then found = true
      elseif not title:find(word, 1, true) then return false end
    end
    kept[item.key] = found or nil
    return found
  end
  local shows = true
  for word in text:gmatch("%S+") do shows = shows and title:find(word, 1, true) ~= nil end
  return shows, shows and filter.is_open(self, room.key), matches
end

function filter.start(self, build)
  local c = self.cache
  if c.filter then return filter.to_line(self) end
  c.filter = { text = "", open = {}, kept = {}, was = self.state.focus, top = c.top, build = build }
  filter.to_line(self)
end

function filter.to_line(self)
  local c = self.cache
  c.filter.line, c.picker, c.more, c.message, c.top = true, nil, nil, nil, 0
  self:redraw()
end

-- Shows all rows again, with the focus on `key`, or back where it was.
function filter.stop(self, key)
  local c = self.cache
  local one = c.filter
  if not one then return end
  c.filter, c.picker, c.more, c.top = nil, nil, nil, one.top
  self.state.focus = key or one.was
  one.build(self)
  self:redraw()
end

-- Leaves the filter for the focused row, in its place among the others.
function filter.go_to(self, row)
  if not self.cache.filter or not row then return end
  if row.device or row.series then settings.set_closed(self, row.room, false) end
  filter.stop(self, row.key)
end

function filter.type(self, text)
  local one = self.cache.filter
  one.text, one.open, one.kept, self.cache.top = text:sub(1, 100), {}, {}, 0
  one.build(self)
  self:redraw()
end

-- Takes the text away, to type another one.
function filter.clear(self)
  if not self.cache.filter then return end
  filter.type(self, "")
  filter.to_line(self)
end

-- The keys while the line has them. `step` moves to the rows.
function filter.key(self, name, step)
  local one = self.cache.filter
  if name == "escape" then return filter.stop(self) end
  if name == "enter" or name == "down" then return step(self, 1) end
  if name == "ctrl+u" then return filter.clear(self) end
  if name == "backspace" then return filter.type(self, one.text:sub(1, -2)) end
  if name == "space" then name = " " end
  if #name == 1 then filter.type(self, one.text .. name) end
end

function filter.hints() return { { "", "type to filter" }, { "esc", "exit" } } end

-- `S` has the styles. The end of a long text is what someone is typing.
function filter.draw(self, frame, y, S)
  local one, name = self.cache.filter, "filter: "
  local room, text = frame.width - 4 - #name, one.text
  if #text > room then text = "…" .. text:sub(-(room - 1)) end
  frame:print(3, y, S.dim(name))
  frame:print(3 + #name, y, S.text(text .. (one.line and "_" or "")))
end

-- The name of a card or a line, with its section if the filter took it out of there.
-- `x` is where the rest of the row starts.
function filter.draw_name(frame, row, name, x, y, S)
  name = rex.text.truncate(name, x - 9, "…")
  frame:print(7, y, S.text(name))
  local at = 9 + rex.text.width(name)
  if row.loose and x - 2 - at >= 3 then frame:print(at, y, S.dim(rex.text.truncate(row.room.name, x - 2 - at, "…"))) end
end

return filter
