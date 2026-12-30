-- What people change in the block itself. It is in a file of its own, so it
-- outlives a block and is the same in every block.
--
-- For now that is the cards they hid, by dashboard, and the cards they want to
-- see although the block would hide them. A card is known by its section, its
-- kind and its entity, and never by its position, so hiding one can't hide
-- another device. If its section gets another name, it is as if it's new.
--
-- It also has the sections that are closed, by dashboard. Each block keeps its own
-- from then on, and a new one starts with what was closed last.
--
-- It also has the tips that were shown, because each one only shows once, and the
-- address of Home Assistant from the setup screen. It never has the token.

local settings = {}

local LISTS, ALL = { "hidden", "shown" }, { "hidden", "shown", "closed" }
-- Each list is by dashboard, then by card: the card's name, for people who read the file.
local lists = { hidden = {}, shown = {}, closed = {} }

local function folder() return rex.fs.home_dir() .. "/.config/rex-ha" end
function settings.path() return folder() .. "/settings.json" end

-- Returns what is in the file, or nil and what is wrong with it.
local function read()
  if not rex.fs.exists(settings.path()) then return { hidden = {}, shown = {}, closed = {} } end
  local text = rex.fs.read(settings.path())
  local ok, found = pcall(rex.json.decode, text or "")
  if not ok or type(found) ~= "table" then return nil, "Can't read " .. settings.path() end
  for _, list in ipairs(ALL) do
    if type(found[list]) ~= "table" then found[list] = {} end
    for place, cards in pairs(found[list]) do if type(cards) ~= "table" then found[list][place] = nil end end
  end
  return found
end

local function write(found)
  if rex.fs.mkdir(folder()) and rex.fs.write(settings.path(), rex.json.encode(found) .. "\n") then return nil end
  return "Can't write " .. settings.path()
end

local function set(all, place, key, name)
  all[place] = all[place] or {}
  all[place][key] = name
  if next(all[place]) == nil then all[place] = nil end
end

-- Reads the file again, and forgets the cards and sections that aren't on their dashboard
-- any more. `keys` has every card that is, so only call this with a dashboard
-- that was just read. If the file can't be read, everything stays as it is. If
-- it can't be written, the next time tries again.
function settings.load(place, keys)
  local found, problem = read()
  if not found then return problem end
  local changed = false
  for _, list in ipairs(ALL) do
    local gone = {}
    for key in pairs(found[list][place] or {}) do if not keys[key] then gone[#gone + 1] = key end end
    for _, key in ipairs(gone) do set(found[list], place, key, nil) changed = true end
  end
  if changed then write(found) end
  lists = found
end

-- Whether a card is in a list: "hidden" or "shown".
function settings.is(list, place, key) return lists[list][place] ~= nil and lists[list][place][key] ~= nil end

-- Puts a card in one list, or in none, until it is saved.
function settings.set(list, place, key, name)
  for _, one in ipairs(LISTS) do set(lists[one], place, key, one == list and name or nil) end
end

-- Saves that one change. The rest of the file stays as it is. A file that can't
-- be read is never replaced. Returns what went wrong, if anything did.
function settings.save(list, place, key, name)
  local found, problem = read()
  if not found then return problem end
  lists = found
  settings.set(list, place, key, name)
  return write(found)
end

-- The first time that a block shows a dashboard, it starts with the closed sections from the file.
function settings.start_closed(self, place)
  local state = self.state
  if state.closed_for == place then return end
  -- A block from before these were saved keeps its own.
  if state.closed_for or next(state.collapsed) == nil then
    state.collapsed = {}
    for key in pairs(lists.closed[place] or {}) do state.collapsed[key] = true end
  end
  state.closed_for = place
end

-- Closes a section in a block, or opens it, and saves that. The demo has no
-- `place`, so it isn't saved. Returns what went wrong, if anything did.
function settings.set_closed(self, room, closed)
  self.state.collapsed[room.key] = closed or nil
  local place = self.cache.place
  if not place then return nil end
  local found, problem = read()
  if not found then return problem end
  if (found.closed[place] or {})[room.key] == (closed and room.name or nil) then return nil end
  set(found.closed, place, room.key, closed and room.name or nil)
  lists = found
  return write(found)
end

local unsaved = {} -- the tips that were shown, but that couldn't be saved

-- Whether a tip was never shown. Then it counts as shown from now on. If the
-- file can't be read it isn't known, so the tip doesn't show. The file decides,
-- so that setting a tip to false there shows it again, without a reload.
function settings.first_time(tip)
  if unsaved[tip] then return false end
  local found = read()
  if not found then return false end
  if type(found.tips) ~= "table" then found.tips = {} end
  if found.tips[tip] then return false end
  found.tips[tip] = true
  unsaved[tip] = write(found) and true or nil
  return true
end

-- The address that a block without a `url` option opens, or nil.
function settings.address()
  local found = read()
  return found and type(found.address) == "string" and found.address or nil
end

-- Returns what went wrong, if anything did.
function settings.save_address(url)
  local found, problem = read()
  if not found then return problem end
  found.address = url
  return write(found)
end

return settings
