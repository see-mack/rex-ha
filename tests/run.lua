-- Tests for rex-ha/init.lua, run by tests/run. It loads the block with a stand-in
-- for Rex's block API, then uses it through its keys, mouse, methods and screen.

local ROOT = rex.args.root
local real, passed, failed = rex, 0, 0

local function check(name, ok, detail)
  if ok then passed = passed + 1
  else failed = failed + 1 print("FAIL  " .. name .. (detail and "\n      " .. tostring(detail) or "")) end
end

local function chars(text)
  local out = {}
  for char in text:gmatch("[%z\1-\127\194-\244][\128-\191]*") do out[#out + 1] = char end
  return out
end

-- Makes a dashboard from short sections and cards, and what Home Assistant would
-- say about its entities. Returns the dashboard, and a function for the rest.
local ASKS = { action = "toggle", confirmation = true }
local FEATURES = { slider = "light-brightness", preset = "cover-position-favorite", volume = "media-player-volume-slider" }
local STATES = {
  toggle = { "light", "on" }, slider = { "light", "on", { level = 102, dimmable = true } }, volume = { "media_player", "playing", { volume = 0.35, features = 12 } },
  preset = { "cover", "open", { class = "shade", features = 15, cover_position = 50 } },
  lock = { "lock", "locked" }, alarm = { "alarm_control_panel", "disarmed" }, cover = { "cover", "closed", { class = "garage" } },
  spotify = { "media_player", "playing", { spotify = true, volume = 0.48, features = 150071, title = "Paper Lanterns", artist = "The Night Buses", type = "music",
    duration = 238, position = 102, source = "Desktop speakers", sources = { "Desktop speakers", "Living room receiver", "Phone" } } },
  player = { "media_player", "playing", { volume = 0.56, features = 153143, title = "Low Tide", artist = "Harbour Lights", type = "music", duration = 264, position = 48 } },
}
local function make_board(sections)
  local views, items, values = {}, {}, {}
  for _, section in ipairs(sections) do
    local cards = { { type = "heading", heading = section.name } }
    for _, card in ipairs(section) do
      if card.lines then
        local graph = { type = card.type or "statistics-graph", days_to_show = 1, entities = {} }
        for i, line in ipairs(card.lines) do
          local id = line.entity or "sensor." .. (section.name .. "_" .. line.name):lower():gsub("%W", "_")
          graph.entities[i], values[id] = { entity = id, name = line.name }, line.value
          items[#items + 1] = { id = id, domain = "sensor", state = tostring(line.value), unit = line.unit, class = "", name = line.name, text = "" }
        end
        cards[#cards + 1] = graph
      else
        local domain, state, more = unpack(STATES[card.card])
        local id = card.entity or domain .. "." .. (section.name .. "_" .. card.name):lower():gsub("%W", "_")
        local item = { id = id, domain = domain, state = state, class = "", unit = "", name = card.name, text = state }
        for field, value in pairs(more or {}) do item[field] = value end
        items[#items + 1] = item
        cards[#cards + 1] = (card.card == "spotify" or card.card == "player") and { type = "media-control", entity = id, name = card.name }
          or { type = "tile", entity = id, name = card.name, features = FEATURES[card.card] and { { type = FEATURES[card.card] } } or nil, tap_action = card.asks and ASKS or nil }
      end
    end
    views[#views + 1] = { cards = cards }
  end
  return { views = { { title = "Main", sections = views } } }, function()
    local copy, histories, now = real.json.decode(real.json.encode(items)), {}, os.time()
    for id, value in pairs(values) do
      histories[id] = { times = {}, values = {} }
      for i = 0, 288 do histories[id].times[i + 1], histories[id].values[i + 1] = now - 86400 + i * 300, value + math.sin(i / 20) end
    end
    return copy, histories
  end
end

-- `exec` answers commands. Everything the block runs or logs lands in `seen`.
local files, read_only = {}, false -- the files that the block saves
local function load_block(exec, sections)
  local queue, seen = {}, { exec = {}, log = {} }
  local fake = {
    json = real.json,
    fs = {
      home_dir = function() return "/home" end, mkdir = function() return not read_only or nil end,
      exists = function(path) return files[path] ~= nil end, read = function(path) return files[path] end,
      write = function(path, text) if read_only then return nil, "no" end files[path] = text return true end,
    },
    log = function(...) seen.log[#seen.log + 1] = table.concat({ ... }, " ") end,
    after = function(_, fn) queue[#queue + 1] = fn end,
    on = function(name, fn) seen.on = { name = name, run = fn } end,
    call = function(method)
      assert(method == "client.list")
      return { clients = seen.clients or { { info = { kind = "app" }, connection_state = "connected", session_ids = { "session:1" } } } }
    end,
    exec = function(argv, opts)
      if argv[1]:find("pmset") then
        return { ok = true, code = 0, stdout = "Current System Capabilities are: CPU " .. (seen.asleep and "" or "Graphics Audio ") .. "Network \n" }
      end
      seen.exec[#seen.exec + 1] = { argv = argv, stdin = opts and opts.stdin or "" }
      return exec(argv, opts)
    end,
    block_type = function(def) return def end,
    tui = { style = function(look) return function(text) return { text = text, look = look } end end },
    text = {
      width = function(text) return #chars(text) end,
      truncate = function(text, width, tail)
        local list = chars(text)
        if #list <= width then return text end
        tail = tail or ""
        return table.concat(list, "", 1, math.max(0, width - #chars(tail))) .. tail
      end,
    },
  }
  local loaded = {}
  local env = setmetatable({ rex = fake }, { __index = _G })
  local function load_file(name)
    local chunk = assert(loadfile(ROOT .. "/rex-ha/" .. name .. ".lua"))
    return setfenv(chunk, env)()
  end
  function env.require(name)
    loaded[name] = loaded[name] or load_file(assert(name:match("^rex%-ha%.([%w_]+)$")))
    return loaded[name]
  end
  if sections then loaded["rex-ha.demo"] = load_file("demo") loaded["rex-ha.demo"].CONFIG, loaded["rex-ha.demo"].items = make_board(sections) end
  local def = load_file("init")

  local function open(options, state)
    local self = { options = options or { demo = true }, state = state or {}, cache = {}, timers = {} }
    function self:redraw() end
    function self:set_title() end
    function self:close() self.closed = true end
    function self:after(_, fn) self.timers[#self.timers + 1] = fn end
    function self:every(seconds, fn) self[seconds == 1 and "second" or "tick"] = fn end
    def.create(self)
    local view = { self = self, def = def }
    function view.work() while #queue > 0 do table.remove(queue, 1)() end end
    function view.timers()
      local list = self.timers
      self.timers = {}
      for _, fn in ipairs(list) do fn() end
    end
    function view.draw(width, height)
      view.width, view.height = width or view.width or 100, height or view.height or 34
      local grid = {}
      for y = 1, view.height do grid[y] = {} for x = 1, view.width do grid[y][x] = " " end end
      view.reversed = {}
      local frame = { width = view.width, height = view.height }
      function frame:print(x, y, item)
        local text = type(item) == "table" and item.text or item
        assert(y >= 1 and y <= view.height, "row " .. y .. " is off the screen")
        local bg = type(item) == "table" and item.look.bg and item.look.bg.dark
        if y > 1 and bg == "#dcd5ee" then view.reversed[y] = (view.reversed[y] or 0) + #chars(text) end
        for i, char in ipairs(chars(text)) do
          assert(x + i - 1 >= 1 and x + i - 1 <= view.width, "column off the screen: " .. text)
          grid[y][x + i - 1] = char
        end
      end
      def.draw(self, frame)
      local lines = {}
      for y = 1, view.height do lines[y] = table.concat(grid[y]) end
      view.lines = lines
      return table.concat(lines, "\n")
    end
    function view.key(...) for _, name in ipairs{ ... } do def.keys[name](self) view.draw() end return view.draw() end
    -- Clicks text, on the row that also holds `row` if it's given.
    function view.click(text, row)
      view.draw()
      for y, line in ipairs(view.lines) do
        local at = (not row or line:find(row, 1, true)) and line:find(text, 1, true)
        if at then
          def.on.mouse(self, { kind = "press", button = "left", x = #chars(line:sub(1, at)), y = y })
          return view.draw()
        end
      end
      error("not on the screen: " .. text)
    end
    function view.line(text)
      view.draw()
      for _, line in ipairs(view.lines) do if line:find(text, 1, true) then return (line:gsub("━", "="):gsub("─", "-")) end end
      return ""
    end
    function view.has(text) return view.draw():find(text, 1, true) ~= nil end
    -- The text of the reversed lines, which must be next to each other.
    function view.focus()
      view.draw()
      local out, last = {}, nil
      for y = 1, view.height do
        if view.reversed[y] then
          assert(view.reversed[y] >= view.width, "not reversed to the edge")
          assert(not last or last == y - 1, "two reversed blocks")
          out[#out + 1], last = view.lines[y], y
        end
      end
      return (table.concat(out, "\n"):gsub("━", "="):gsub("─", "-")), #out
    end
    -- Puts the focus on a room, or on a device in it.
    function view.go(room, name)
      self.state.focus = "section:" .. room:lower()
      for _, row in ipairs(self.cache.rows) do
        local item = row.device or row.series
        if name and item and row.room.name == room and item.name == name then self.state.focus = row.key end
      end
      return view.draw()
    end
    function view.device(room, name)
      for _, item in ipairs(self.cache.rooms) do
        for _, device in ipairs(item.devices) do
          if item.name == room and device.name == name then return device end
        end
      end
    end
    return view
  end
  return open, def, seen
end

-- Histories -------------------------------------------------------------------

do
  local env = setmetatable({}, { __index = _G })
  function env.require(name) return setfenv(assert(loadfile(ROOT .. "/" .. name:gsub("%.", "/") .. ".lua")), env)() end
  local graph = env.require("rex-ha.graph")
  local h, day = graph.new_history(), 86400
  for i = 0, 3 * 1440 do graph.add_sample(h, i * 60, i) end
  check("history: keeps a day, and the value before it", #h.times == 1442 and h.times[1] == 2 * day - 60 and #h.values == 1442, #h.times)
  graph.add_sample(h, 3 * day + 60, h.values[#h.values]) check("history: skips a value that didn't change", #h.times == 1442)
  graph.add_sample(h, day, 5) check("history: skips a sample out of order", #h.times == 1442)
  h = graph.new_history() graph.add_sample(h, 10, 1) graph.add_sample(h, 25, 3) graph.add_sample(h, 27, 5)
  local out = graph.resample(h, 0, 40, 4)
  check("history: buckets average, or repeat the last value", out[1] == false and out[2] == 1 and out[3] == 4 and out[4] == 5)
end

-- Demo ------------------------------------------------------------------------

local HOME = {
  { name = "Office", { card = "preset", name = "Blinds" }, { card = "toggle", name = "Ceiling" }, { card = "slider", name = "Desk" } },
  { name = "Hall", { card = "alarm", name = "Alarm", asks = true }, { card = "lock", name = "Front door", asks = true }, { card = "toggle", name = "Ceiling" } },
  { name = "Garage", { card = "cover", name = "Garage door", asks = true }, { card = "toggle", name = "Strip light" } },
  { name = "Kitchen", { card = "slider", name = "Counter" }, { card = "toggle", name = "Ceiling" }, { card = "volume", name = "Radio" } },
  { name = "Living room", { card = "preset", name = "Curtains" }, { card = "slider", name = "Dimmer" }, { card = "toggle", name = "Lamp" },
    { card = "spotify", name = "Spotify" }, { card = "volume", name = "Speaker" } },
  { name = "Kids", { card = "player", name = "Story box" } },
  { name = "Temps", { lines = { -- two units, so that it can be split
    { name = "Outside", unit = "°F", value = 3 }, { name = "Laundry room", unit = "°C", value = 19 }, { name = "Office", unit = "°C", value = 22 },
  } } },
}

-- Stops the clock, so that two screens can be compared. Returns how to start it.
local function stop_clock()
  local time, date, now = os.time, os.date, os.time()
  os.time = function(at) return at and time(at) or now end
  os.date = function(format, at) return date(format, at or now) end
  return function() os.time, os.date = time, date end
end

local no_exec = function() error("the demo must not run commands") end

local function done()
  print(passed .. " passed, " .. failed .. " failed")
  if failed > 0 then error("tests failed", 0) end
end

-- Different sizes, in a run of their own. These few noticed the same mistakes as
-- a full grid did, when we made some on purpose.
if rex.args.sizes then
  local open = load_block(no_exec)
  for _, width in ipairs{ 20, 48, 76, 146 } do
    for _, height in ipairs{ 4, 10, 28, 46, 76 } do
      local view = open(nil, { tab = height % 4 == 0 and "tab:2" or nil })
      local ok, err = pcall(function()
        view.draw(width, height)
        for _ = 1, #view.self.cache.rows do view.key("down") if width >= 44 and height >= 8 then assert(view.has("❯"), "the focus is off the screen") end end
      end)
      check("fits " .. width .. "x" .. height, ok, err)
    end
  end
  open = load_block(no_exec, HOME)
  for _, width in ipairs{ 44, 63, 120 } do
    for _, height in ipairs{ 8, 28, 60 } do
      for _, name in ipairs{ "", "o", "b" } do
        local view = open() view.draw(width, height) view.go("Living room", "Spotify")
        if name ~= "" then view.key(name, "down", "down") end
        local ok, lines, many = pcall(view.focus)
        local whole = many == (name == "" and math.min(2, height - 3) or 1)
        check("spotify fits " .. width .. "x" .. height .. " " .. name, ok and whole, lines)
      end
    end
  end
  return done()
end

-- The demo that the block comes with.
local open, def, seen = load_block(no_exec)
local v = open()
local screen = v.draw(100, 50)
if rex.args.show then print(screen) end
local before_at = 1
for _, name in ipairs{ "Home", "Downstairs", "Upstairs", "▾ Living room", "▶ Music", "● Radio", "● Reading lamp", "○ Ceiling", "⬒ Blinds", "▾ Climate", "● Heating", "· Weather", "● Living room", "● Bedroom",
  "● Outside", "24", "▾ Entrance", "■ Front door", "■ Garage door", "□ Alarm" } do
  local at = screen:find(name, before_at, true)
  check("demo: " .. name .. " is in order", at, name)
  before_at = at or before_at
end
check("demo: says it is demo data", v.lines[1]:find("^ Home demo data +$"), v.lines[1])
check("demo: the lock has a battery", v.line("Front door"):find("Locked +batt 82%%"), v.line("Front door"))
check("demo: the graph is in degrees, in line with the cards", v.draw():find("\n      [ %d]+° ┤"), v.draw())
check("draws braille", screen:find("\226[\160-\163]") ~= nil)
v.key("]") check("demo: the other tab", v.has("Bedside lamp") and v.has("batt low") and v.has("% ┤") and not v.has("Radio"), v.draw())
v.key("[") check("demo: and back", v.has("Radio"))
v.go("Entrance", "Garage door") v.key("enter") check("demo: a garage door asks", v.self.cache.confirm) v.key("y") v.timers()
check("demo: and opens", v.line("Garage door"):find("□ Garage door +Open"), v.line("Garage door"))
v = open() v.draw(100, 20)
check("scroll: the first line says which lines show", v.lines[1]:find("^ Home demo data +1%-16 of %d%d $"), v.lines[1])
v.draw(100, 60) check("scroll: and nothing when they all fit", v.lines[1]:find("^ Home demo data +$"), v.lines[1])
v.self.cache.demo, v.self.cache.offline = false, "Home Assistant took far too long to answer"
v.draw(44, 12) check("scroll: a long note leaves room for it", v.lines[1]:find("^ Home offline: .*…  1%-%d+ of %d%d $"), v.lines[1])
v = open() v.draw(100, 20) v.go("Climate", "Living room")
check("scroll: a graph shows with its legend", v.has("● Outside") and v.has("● Living room") and v.has("-24h"), v.draw())
v.go("Living room", "Music") for _ = 1, 40 do v.key("down") end check("scroll: down reaches the end", v.has("Alarm"))
for _ = 1, 40 do v.key("up") end check("scroll: up reaches the top", v.has("▾ Living room"))
check("the demo runs no commands", #seen.exec == 0)

-- The rest uses a dashboard with every kind of card.
open, def, seen = load_block(no_exec, HOME)

-- Shift with up and down goes from section to section.
v = open() v.draw(100, 30) v.go("Office")
check("sections: the footer leaves the keys to the tip", not v.has("shift"))
for _, name in ipairs{ "Hall", "Garage", "Kitchen", "Living room", "Kids", "Temps" } do
  v.key("shift+down") check("sections: down goes to " .. name, v.focus():find("▾ " .. name, 1, true), v.focus())
  if name == "Temps" then check("sections: a jump shows the whole section", v.has("-24h") and v.has("● Office"), v.draw()) end
end
v.key("shift+down") check("sections: down stays on the last one", v.focus():find("Temps"))
v.key("shift+up") check("sections: up goes back", v.focus():find("Kids"))
v.key("enter", "shift+up", "shift+down", "shift+down") check("sections: also past a closed one", v.focus():find("Temps"))
v.go("Office") v.key("shift+up") check("sections: up stays on the first one", v.focus():find("Office"))
v.go("Garage", "Garage door") v.key("shift+down") check("sections: down also works on a card", v.focus():find("▾ Kitchen"))
v.go("Kitchen", "Counter") v.key("shift+up") check("sections: up on a device goes to its own title first", v.focus():find("▾ Kitchen"))
v.go("Temps") v.key("n", "p") check("sections: n and p do nothing on a title", v.focus():find("▾ Temps"))
v.go("Living room", "Spotify") v.key("n") check("sections: n still skips a track", v.focus():find("Spotify") and v.has("Slow Weather"))

do -- The tip about them: once ever, after 15 rows in under 5 seconds.
  local clock, now = os.time, os.time()
  os.time = function(at) return at and clock(at) or now end
  local TIP, PATH = "shift+(up, down) jumps between sections", "/home/.config/rex-ha/settings.json"
  local function fresh() local w = load_block(no_exec, HOME)() w.draw(100, 60) return w end -- as after a restart
  local function press(w, name, times, every) for _ = 1, times do w.key(name) now = now + (every or 0) end w.draw() end
  files = {}
  local w = fresh() press(w, "down", 14) check("tip: not after 14 rows", not w.has(TIP))
  w.key("down") w.draw() check("tip: after 15 rows", w.has(TIP) and w.lines[2]:find("╭ Tip .*╮ $") and w.lines[4]:find("╯ $"), w.draw())
  check("tip: and that is saved", files[PATH]:find('"sections":true', 1, true), files[PATH])
  w.timers() check("tip: goes away by itself", not w.has(TIP))
  press(w, "up", 15) check("tip: never again", not w.has(TIP)) w = fresh() press(w, "down", 20) check("tip: also not after a restart", not w.has(TIP))
  files[PATH] = files[PATH]:gsub('"sections":true', '"sections":false') press(w, "up", 20)
  check("tip: again after setting it to false in the file, without a restart", w.has(TIP) and files[PATH]:find('"sections":true', 1, true), files[PATH])
  files = {} w = fresh() press(w, "down", 20, 1) check("tip: not when it's slow", not w.has(TIP) and not files[PATH])
  w = fresh() press(w, "down", 10) press(w, "up", 10) press(w, "down", 10) check("tip: not when going back and forth", not w.has(TIP))
  w = fresh() press(w, "up", 30) check("tip: not at the end of the list", not w.has(TIP))
  w = fresh() for _ = 1, 20 do w.def.on.mouse(w.self, { kind = "wheel", dy = 1 }) end check("tip: not for the wheel", not w.has(TIP))
  w = fresh() press(w, "j", 15) check("tip: j counts", w.has(TIP))
  local at = w.self.state.focus w.key("escape") check("tip: escape closes it", not w.has(TIP) and w.self.state.focus == at)
  files = {} w = fresh() press(w, "down", 15) at = w.self.state.focus w.click("jumps between") check("tip: a click closes it, and does nothing else", not w.has(TIP) and w.self.state.focus == at)
  files = {} w = fresh() w.draw(44, 12) press(w, "down", 15) check("tip: fits in a narrow pane", w.has(TIP) and w.focus():find("❯"), w.draw())
  files = { [PATH] = '{"later":{"a":1}}' } w = fresh() press(w, "down", 15) check("tip: keeps the rest of the file", w.has(TIP) and files[PATH]:find('"later":{"a":1}', 1, true), files[PATH])
  files = { [PATH] = "{ broken" } w = fresh() press(w, "down", 15) check("tip: a broken file is never replaced", files[PATH] == "{ broken" and not w.has(TIP))
  files, read_only = {}, true w = fresh() press(w, "down", 15) check("tip: shows when it can't be saved", w.has(TIP)) w.key("escape") press(w, "up", 15) check("tip: but once", not w.has(TIP))
  files, read_only, os.time = {}, false, clock
end

do -- Holding a key: only the keys that move around, or that wait before they send something.
  local def = load_block(no_exec, HOME)().def
  local repeats = table.concat(def.repeats, " ")
  check("repeats: the right keys", repeats == "up down left right k j h l shift+up shift+down backspace", repeats)
  for _, name in ipairs(def.repeats) do check("repeats: is a key", def.keys[name], name) end
end

do -- A cover's icon says how open it is, on every card, and names always have the default colour.
  local w = load_block(no_exec, HOME)() w.draw(100, 60)
  local function icon(name) return w.line(name):match("(%S+) +" .. name) end
  local cover = w.device("Office", "Blinds")
  local function drawn(state, position) cover.state, cover.position = state, position w.draw() return icon("Blinds") end
  for _, card in ipairs{ "preset", "toggle" } do
    if card == "toggle" then cover.card, cover.presets = "toggle", nil end
    check("cover: open, " .. card, drawn("open", 100) == "□" and drawn("open") == "□", w.line("Blinds"))
    check("cover: closed, " .. card, drawn("closed", 0) == "■" and drawn("closed") == "■" and drawn("open", 0) == "■", w.line("Blinds"))
    for _, position in ipairs{ 1, 50, 99 } do check("cover: in between, " .. card, drawn("open", position) == "⬒", w.line("Blinds")) end
    check("cover: moving, " .. card, drawn("closing", 40) == "⬒" and drawn("opening") == "⬒", w.line("Blinds"))
    check("cover: unavailable says nothing about it, " .. card, drawn("unavailable") == "·", w.line("Blinds"))
  end
  w.device("Living room", "Lamp").state = "off" w.device("Hall", "Front door").state = "unlocked" w.device("Garage", "Garage door").state = "open"
  w.device("Office", "Ceiling").state = "unavailable" w.device("Kitchen", "Counter").hidden = true
  local names = 0
  w.def.draw(w.self, { width = 100, height = 60, print = function(_, x, y, item)
    if y == 1 or x ~= 7 or item.look.bg then return end -- the focused row is reversed
    names = names + 1 check("names: the default colour", item.look.fg.dark == "#d5d9e4", item.text .. " " .. item.look.fg.dark)
  end })
  local circles = { ["●"] = 0, ["○"] = 0 }
  w.draw()
  w.def.draw(w.self, { width = 100, height = 60, print = function(_, x, y, item)
    if x ~= 5 or item.look.bg or not circles[item.text] or w.lines[y]:find("°") then return end -- a graph's circle has its line's colour
    circles[item.text] = circles[item.text] + 1
    check("circles: default when on, grey when off", item.look.fg.dark == (item.text == "●" and "#d5d9e4" or "#7d8598"), w.lines[y] .. item.look.fg.dark)
  end })
  check("circles: both were checked", circles["●"] > 2 and circles["○"] > 1, circles["●"] .. " " .. circles["○"])
  local bars = 0
  w.def.draw(w.self, { width = 100, height = 60, print = function(_, _, _, item)
    if not item.text:find("━") then return end
    bars = bars + 1 check("sliders: the default colour", item.look.fg.dark == "#d5d9e4", item.look.fg.dark)
  end })
  check("sliders: a light, a speaker and a player were checked", bars >= 5, bars)
  check("names: all were checked", names > 12, names)
end

-- A player with no speakers to choose, and a library.
v = open() v.draw(100, 60) v.go("Kids", "Story box")
check("player: shows what is playing", v.focus():find("▶ Story box +Low Tide · Harbour Lights") and v.focus():find("4:24  volume 56%%"), v.focus())
check("player: hints", v.has("b library") and not v.has("o speakers"))
v.key("right") check("player: right goes up", v.focus():find("61%%"), v.focus())
v.key("left", "left") check("player: left goes down", v.focus():find("51%%"), v.focus())
v.key("m") check("player: m mutes", v.focus():find("muted")) v.key("m") check("player: and back", v.focus():find("51%%"))
v.key("enter") check("player: enter pauses", v.focus():find("⏸ Story box"))
v.key("b") check("player: b opens the library", v.has("Library") and v.self.cache.picker) v.key("escape")
local same = stop_clock() local shown = v.draw() v.key("o") check("player: o does nothing", v.draw() == shown and not v.self.cache.picker) same()

v = open() v.draw(100, 60)

-- The graph -------------------------------------------------------------------

local start_clock = stop_clock()
local before = v.go("Temps")
check("graph: one graph by default", not v.has("─ °C ") and v.has("-24h") and v.has("-12h") and v.has("now") and v.has("└──"))
check("graph: an empty line above and below the buttons", v.draw():find("\n +\n +one scale  split *\n +\n[^\n]*┤"), v.draw())
check("graph: no line across above it, only the buttons", v.line("one scale"):find("^ +one scale  split *$"), v.line("one scale"))
v.key("s")
check("graph: s splits outside off", v.has("─ °C ") and v.has("\n      °F ") and not v.has("─ °F "), v.draw())
v.click("one scale")
check("graph: clicking one scale joins them", v.draw() == before)
start_clock()
v.click(" split ") check("graph: clicking split splits them", v.has("─ °C ")) v.key("s")

local function axis(view)
  local numbers = {}
  for number in view.draw():gmatch("(%-?[%d%.]+)[°]* ┤") do numbers[#numbers + 1] = tonumber(number) end
  return numbers[1], numbers[#numbers]
end
local top, bottom = axis(v)
check("graph: the scale covers inside and outside", top > 20 and bottom < 5, top .. " " .. bottom)
v.go("Temps", "Outside") check("graph: hint", v.has("enter toggle visibility")) v.key("enter")
check("graph: enter hides a line, not its reading", v.line("○ Outside"):find("%d°"))
check("graph: the scale fits the lines that are left", select(2, axis(v)) > 10)
v.key("enter")
check("graph: enter shows it again", v.line("● Outside") ~= "" and select(2, axis(v)) == bottom)
v.click("●", "Office  ") check("graph: clicking the circle hides a line", v.line("○ Office") ~= "")
v.go("Temps", "Laundry room") v.key("enter") v.go("Temps", "Outside") v.key("enter")
check("graph: every line can be hidden", v.has("No lines to show"))
v.self.state.lines = {}
v.go("Temps") v.key("enter")
check("graph: collapsing the section hides it", not v.has("-24h") and v.line("▸ Temps"):find("Office %d"))
v.key("enter") check("graph: opening it shows it", v.has("-24h"))
start_clock = stop_clock()
local quiet = v.go("Hall", "Alarm") v.key("s") check("graph: s does nothing where there is no graph", v.draw() == quiet)
start_clock()

local function state_of(view, kind)
  for _, room in ipairs(view.self.cache.rooms) do
    for _, device in ipairs(room.devices) do if device.kind == kind and (kind ~= "cover" or device.class == "garage") then return device.state end end
  end
end

for _, case in ipairs{ { "lock", "Hall", "Front door", "locked" }, { "cover", "Garage", "Garage door", "closed" }, { "alarm", "Hall", "Alarm", "disarmed" } } do
  local kind, room, name, state = unpack(case)
  local function fresh() local view = open() view.draw(100, 60) view.go(room, name) return view end
  local view = fresh()
  view.key("enter")
  check(kind .. ": enter asks first", view.self.cache.confirm and state_of(view, kind) == state)
  view.key("enter", "space", "left", "right", "up", "down", "s", "r", "q")
  check(kind .. ": other keys don't answer", view.self.cache.confirm and state_of(view, kind) == state and not view.self.closed)
  view.key("n") view.timers()
  check(kind .. ": n sends nothing", not view.self.cache.confirm and state_of(view, kind) == state)
  view.key("enter", "escape") view.timers()
  check(kind .. ": escape sends nothing", state_of(view, kind) == state)
  view.key("enter") view.timers()
  check(kind .. ": no answer sends nothing", not view.self.cache.confirm and state_of(view, kind) == state)
  view.key("enter", kind == "alarm" and "h" or "y")
  check(kind .. ": the right key sends it", state_of(view, kind) ~= state)

  view = fresh()
  def.keys.enter(view.self) def.keys[kind == "alarm" and "h" or "y"](view.self)
  check(kind .. ": can't answer before the question is drawn", state_of(view, kind) == state)
  view.draw(30, 5) view.draw(100, 60)
  check(kind .. ": a pane too small to ask cancels", not view.self.cache.confirm and state_of(view, kind) == state)

  view = fresh()
  view.click(kind == "cover" and "■" or state, name) -- a toggle's icon
  check(kind .. ": a click asks first", view.self.cache.confirm and state_of(view, kind) == state)
  view.click("Kitchen")
  check(kind .. ": clicking elsewhere does nothing", view.self.cache.confirm and state_of(view, kind) == state)
  view.click("Cancel")
  check(kind .. ": the Cancel button cancels", not view.self.cache.confirm and state_of(view, kind) == state)
end

-- Sections and cards ------------------------------------------------------------

v = open() v.draw(100, 60)
v.go("Hall") v.key("enter")
check("rooms: enter collapses", not v.has("Front door") and v.line("Hall"):find("▸"))
v.key("enter")
check("rooms: enter opens again", v.has("Front door"))
v.key("left") check("rooms: left collapses", not v.has("Front door"))
v.key("right") check("rooms: right opens", v.has("Front door"))
v.device("Hall", "Front door").state = "unlocked" v.go("Hall") v.key("left")
check("rooms: a collapsed section still shows what is open", v.line("Hall"):find("Front door Unlocked", 1, true))
v.key("right")
v.go("Hall", "Front door") v.click("▾", "Hall")
check("rooms: the focus moves to a room that hides it", v.self.state.focus == "section:hall")
local again = open(nil, v.self.state)
check("rooms: collapsed rooms are remembered", not again.draw(100, 60):find("Front door", 1, true))

v = open() v.draw(100, 60)
v.go("Living room", "Lamp")
check("toggle: looks like the example", v.line(" Lamp "):find("● Lamp +on *$"), v.line(" Lamp "))
v.device("Office", "Ceiling").state = "off"
check("toggle: off has an outline circle", v.line("Ceiling"):find("○ Ceiling +[Oo]ff"))
v.key("enter")
check("toggle: enter turns it off, without asking", not v.self.cache.confirm and v.line(" Lamp "):find("○ Lamp +[Oo]ff"))
v.key("enter")
check("toggle: enter turns it on", v.line(" Lamp "):find("● Lamp +on"))
v.click("on", " Lamp ") check("toggle: clicking the row only moves the focus", v.line(" Lamp "):find("● Lamp"))
v.click("●", " Lamp ") check("toggle: clicking the circle turns it off", v.line(" Lamp "):find("○ Lamp +[Oo]ff"))
v.go("Kitchen", "Ceiling") v.key("left", "right")
check("toggle: a light with no level ignores the arrows", v.line("● Ceiling"):find("on"))

v.device("Living room", "Dimmer").level = 62 v.go("Living room", "Dimmer")
check("slider: looks like the sketch", v.line("Dimmer"):find("● Dimmer +=+●%-+ +62%%"), v.line("Dimmer"))
v.key("right") check("slider: right adds 5", v.line("Dimmer"):find("67%%"))
v.key("left", "left") check("slider: left takes 5", v.line("Dimmer"):find("57%%"))
v.key("enter") check("slider: enter turns it off", v.line("Dimmer"):find("○ Dimmer +%-+ +[Oo]ff"))
v.key("left") check("slider: left does nothing when off", v.line("Dimmer"):find("[Oo]ff"))
v.key("enter") check("slider: enter brings the level back", v.line("Dimmer"):find("57%%"))
for _ = 1, 30 do v.key("right") end check("slider: stops at 100", v.line("Dimmer"):find("100%%"))
for _ = 1, 30 do v.key("left") end check("slider: left ends at off", v.line("Dimmer"):find("○ Dimmer +%-+ +[Oo]ff"), v.line("Dimmer"))
v.key("right") check("slider: right turns it on at 5", v.line("Dimmer"):find("● Dimmer .* 5%%"))
v.click("─", "Dimmer") check("slider: clicking the track sets a level", not v.line("Dimmer"):find(" 5%%"))
v.click("━", "Dimmer") check("slider: and its start turns it off", v.line("Dimmer"):find("○ Dimmer"), v.line("Dimmer"))

v.device("Living room", "Speaker").level = 48 v.go("Living room", "Speaker")
check("volume: looks like a slider", v.line("Speaker"):find("● Speaker +=+●%-+ +48%%"), v.line("Speaker"))
v.key("right") check("volume: right adds 5", v.line("Speaker"):find("53%%"))
v.key("m") check("volume: m mutes", v.line("Speaker"):find("○ Speaker .* Muted"))
v.key("left") check("volume: left does nothing when muted", v.line("Speaker"):find("Muted"))
v.key("m") check("volume: m brings the level back", v.line("Speaker"):find("● Speaker .* 53%%"))
v.key("enter") check("volume: enter mutes too", v.line("Speaker"):find("Muted"))
v.key("right") check("volume: right unmutes", v.line("Speaker"):find("● Speaker .* 58%%"))
for _ = 1, 30 do v.key("left") end check("volume: 0% isn't muted", v.line("Speaker"):find("● Speaker .* 0%%"))
v.go("Living room", "Lamp") local lamp = v.line(" Lamp ") v.key("m")
check("volume: m only mutes speakers", v.line(" Lamp ") == lamp)

v.go("Hall", "Alarm") v.key("left", "right") v.go("Hall", "Front door") v.key("left", "right") v.go("Garage", "Garage door") v.key("left", "right")
check("arrows never change a protected device", state_of(v, "lock") == "locked" and state_of(v, "alarm") == "disarmed" and state_of(v, "cover") == "closed")

for name, method in pairs(def.methods) do
  local view = open() view.draw(100, 34)
  method.run(view.self)
  check("method " .. name .. " changes no device", state_of(view, "lock") == "locked" and state_of(view, "cover") == "closed")
end

-- Focus -------------------------------------------------------------------------

v = open() v.draw(100, 60)
for _ = 1, #v.self.cache.rows do
  local text, count = v.focus()
  local row_name = v.self.state.focus or "first"
  check("focus: one reversed block with a marker, on " .. row_name, count == ((text:find("Spotify") or text:find("Story box")) and 2 or 1) and text:find("❯", 1, true) == 1, text)
  v.key("down")
end
local function hint(view) view.draw() return view.lines[view.height] end
v.go("Living room", "Dimmer") check("hints: a light", hint(v):find("enter toggle  •  left, right adjust", 1, true) and not hint(v):find("playlists"))
v.go("Hall", "Front door") check("hints: a lock", hint(v):find("enter unlock", 1, true))
v.draw(130, 60) v.go("Living room", "Spotify") check("hints: Spotify", hint(v):find("enter pause  •  n, p track  •  left, right volume  •  m mute  •  o speakers (Desktop speakers)  •  b playlists", 1, true), hint(v))
do -- More hints than fit. The clock stands still, because the song's time is on the screen.
  local clock, now = os.time, os.time()
  os.time = function(at) return at and clock(at) or now end
  local ALL = { "enter pause", "n, p track", "left, right volume", "m mute", "o speakers", "b playlists" }
  local function footer(from) return table.concat(v.lines, "\n", from) end
  v.self.cache.tip = nil -- from the keys above
  v.draw(60, 40) check("more: one line, which says that there is more", hint(v):find("^ enter pause  •  n, p track  •  %. more +$") and not v.lines[39]:find("track"), footer(38))
  local closed = v.draw()
  v.key(".") v.draw() check("more: the dot shows them all", hint(v):find("esc less +$") and not footer(36):find(". more", 1, true), footer(36))
  for _, one in ipairs(ALL) do check("more: " .. one, footer(37):find(one, 1, true), footer(37)) end
  for y = 37, 40 do check("more: a dot never starts or ends a line", not v.lines[y]:find("• +$") and not v.lines[y]:find("^ +•"), v.lines[y]) end
  v.key("down") v.draw() check("more: stays open on the next row", hint(v):find("enter, m mute  •  left, right volume  •  esc less", 1, true), hint(v))
  v.key("up", "escape") check("more: escape closes it", v.draw() == closed, footer(37))
  v.key("escape") check("more: and then does nothing", v.draw() == closed)
  v.key(".", ".") check("more: the dot closes it too", v.draw() == closed)
  v.key(".") v.self.cache.message = "A message" v.draw() check("more: a message goes above", footer(36):find("A message *\n enter pause"), footer(36)) v.self.cache.message = nil
  for _, size in ipairs{ { 44, 8 }, { 44, 12 }, { 45, 20 }, { 70, 9 }, { 100, 30 } } do
    v.draw(size[1], size[2]) check("more: fits in " .. size[1] .. " by " .. size[2], v.has("esc less") and v.focus():find("Spotify"), v.draw())
  end
  v.draw(44, 40) for _, one in ipairs(ALL) do check("more: narrow, " .. one, footer(36):find(one, 1, true), footer(36)) end
  v.key("b") v.draw() check("more: in a list", v.has("esc less") and v.self.cache.picker)
  v.key("escape") check("more: escape closes it before the list", v.self.cache.picker and not v.self.cache.more)
  v.draw(44, 40) check("more: a list can have more too", hint(v):find(". more", 1, true)) v.key(".") check("more: and shows it", v.has("/ filter"))
  v.key(".", "/", ".") v.draw() check("more: a filter takes the dot", v.self.cache.picker.filter == "." and not v.self.cache.more and footer(38):find("esc clear") and not footer(38):find(". more", 1, true), footer(38))
  v.key("escape", "escape") check("more: the list closes", not v.self.cache.picker)
  v.go("Hall", "Front door") v.key(".") check("more: the dot does nothing when all of them fit", not v.self.cache.more)
  v.self.cache.more = true v.key("enter") v.draw() v.key(".") check("more: a question comes first", v.self.cache.confirm and v.has("Cancel"))
  v.key("escape") check("more: escape answers it first", not v.self.cache.confirm and v.self.cache.more) v.key("escape") check("more: and then closes", not v.self.cache.more)
  v.draw(100, 60)
  os.time = clock
end

-- Every key on every kind of row: without a use for the key, nothing happens.
do
  local start_clock = stop_clock()
  local uses = {
    title = "enter space left right h l", graph_title = "enter space left right h l s", line = "enter space s",
    toggle = "enter space", dims = "enter space left right h l", volume = "enter space left right h l m",
    preset = "enter space left right h l 1 2 3 4", ask = "enter space", spotify = "enter space left right h l m n p o b",
  }
  local rows = {
    { "Hall", nil, "title" }, { "Temps", nil, "graph_title" }, { "Temps", "Office", "line" }, { "Hall", "Ceiling", "toggle" },
    { "Kitchen", "Counter", "dims" }, { "Kitchen", "Radio", "volume" }, { "Office", "Blinds", "preset" },
    { "Hall", "Alarm", "ask" }, { "Hall", "Front door", "ask" }, { "Garage", "Garage door", "ask" }, { "Living room", "Spotify", "spotify" },
  }
  local keys = {}
  for name in ("enter space left right h l m . n p o b s 1 2 3 4 escape backspace"):gmatch("%S+") do keys[#keys + 1] = name end
  for _, state in ipairs{ "normal", "unavailable", "offline" } do
    for _, row in ipairs(rows) do
      local wrong = ""
      for _, name in ipairs(keys) do
        if not (" " .. uses[row[3]] .. " "):find(" " .. name .. " ", 1, true) then
          local view = open() view.draw(130, 70) view.go(row[1], row[2])
          if state == "unavailable" and row[2] and row[3] ~= "line" then view.device(row[1], row[2]).state = "unavailable" end
          if state == "offline" then view.self.cache.offline = "test" end
          local was, focus = view.draw(), view.self.state.focus
          view.key(name) view.timers()
          if view.draw() ~= was or view.self.state.focus ~= focus or view.self.cache.message or view.self.cache.confirm then wrong = wrong .. " " .. name end
        end
      end
      check("keys: only its own on " .. (row[2] or row[1]) .. ", " .. state, wrong == "", wrong)
    end
  end
  local view = open() view.draw(100, 70) view.go("Temps") view.key("enter") local was = view.draw() view.key("s")
  check("keys: s does nothing on a closed graph", view.draw() == was) view.key("enter")
  check("keys: and hasn't split it", not view.has("─ °C ")) check("hints: a title with a graph", view.has("s split"))
  start_clock()
end

-- Presets -----------------------------------------------------------------------

v = open() v.draw(100, 60) v.go("Office", "Blinds")
check("presets: looks like the sketch", v.focus():find("⬒ Blinds +50%% open ·  1 0%%   2 25%%  %[3 50%%%]  4 100%% +$"), v.focus())
check("presets: hints", hint(v):find("left, right, 1-4 preset  •  enter close", 1, true), hint(v))
v.key("left", "right") v.timers() v.self.second() check("presets: left and right end where they began", v.focus():find("50%% open .*%[3 50%%%]"), v.focus())
do -- the arrows
  local w = open() w.draw(100, 60) w.go("Office", "Blinds")
  local blinds = w.device("Office", "Blinds")
  local function at(position) w.self.cache.headings, blinds.target, blinds.position, blinds.state = {}, nil, position, position > 0 and "open" or "closed" end
  local function goes(position, name) at(position) w.key(name) w.timers() return blinds.target end
  for _, one in ipairs{ { 50, "right", 100 }, { 50, "left", 25 }, { 25, "l", 50 }, { 25, "h", 0 }, { 26, "right", 50 }, { 24, "left", 0 },
    { 30, "right", 50 }, { 30, "left", 25 }, { 10, "left", 0 }, { 80, "right", 100 }, { 80, "left", 50 } } do
    local to = goes(one[1], one[2]) check("presets: " .. one[2] .. " from " .. one[1] .. " goes to " .. one[3], to == one[3], tostring(to))
  end
  check("presets: left at the first one does nothing", goes(0, "left") == nil and blinds.state == "closed")
  check("presets: right at the last one does nothing", goes(100, "right") == nil and blinds.state == "open")
  at(0) w.key("right") check("presets: an arrow shows its choice at once, and waits", w.focus():find("closed · .*%[2 25%%%]") and not blinds.target, w.focus())
  w.key("right", "right", "right") w.timers() check("presets: quick presses add up", blinds.target == 100 and w.focus():find("[4 100%]", 1, true), w.focus())
  w.self.second() w.key("left") w.timers() check("presets: while it moves, from where it is going", blinds.target == 50, tostring(blinds.target))
  for _ = 1, 5 do w.self.second() end check("presets: and it gets there", w.focus():find("50%% open .*%[3 50%%%]"), w.focus())
  at(50) w.key("right", "enter") w.timers() check("presets: enter replaces a choice that is waiting", blinds.target == 0 and w.focus():find("closing"), w.focus())
  at(50) blinds.presets = { 100, 0, 50, 25 } w.key("right") w.timers() check("presets: in any order", blinds.target == 100, tostring(blinds.target))
end
do -- A graph while one of its lines has the focus: how many characters each colour has.
  local function colours(...)
    v.go(...) local found = {}
    def.draw(v.self, { width = 100, height = 60, print = function(_, _, _, item)
      if type(item) == "table" and item.text:find("^\226[\160-\163]") then found[item.look.fg.dark] = (found[item.look.fg.dark] or 0) + 1 end
    end })
    return found
  end
  v.draw(100, 60)
  local office, blue, orange, teal = v.self.state.focus, "#6ea8ff", "#ff9d57", "#4fd1c5"
  local all = colours("Office") check("graph: every line has its colour without a selected one", all[blue] and all[orange] and all[teal])
  local one = colours("Temps", "Office")
  check("graph: the selected line keeps its colour, and the others are muted", one[blue] and not one[orange] and not one[teal], real.json.encode(one))
  one = colours("Temps", "Outside") check("graph: also when the lines are in strips", one[teal] and not one[blue] and not one[orange], real.json.encode(one))
  v.go("Temps", "Office") v.key("enter") one = colours("Temps", "Office")
  check("graph: nothing is muted for a line that is switched off", one[teal] and one[orange] and not one[blue], real.json.encode(one))
  v.key("enter") v.self.state.focus = office v.draw(100, 40)
end
do -- Colours, with the focus on another row.
  local was, printed = v.self.state.focus, {} v.go("Office")
  def.draw(v.self, { width = 100, height = 40, print = function(_, x, y, item)
    for i, char in ipairs(chars(type(item) == "table" and item.text or item)) do printed[y * 1000 + x + i - 1] = { char, type(item) == "table" and item.look.fg.dark } end
  end })
  local colours = {}
  for y, line in ipairs(v.lines) do if line:find("⬒ Blinds", 1, true) then
    for i, char in ipairs(chars(line)) do local cell = printed[y * 1000 + i] if cell and char:find("[%[%]%d%%]") then colours[#colours + 1] = char .. (cell[2] == "#7fb0ff" and "!" or "") end end
  end end
  check("presets: only the numbers have the accent colour", table.concat(colours):find("1!0%2!25%[3!50%]4!100%", 1, true), table.concat(colours))
  local function footer(section, name)
    v.go(section, name) local keys, actions = {}, {}
    def.draw(v.self, { width = 130, height = 40, print = function(_, _, y, item)
      if y == 40 and item.text == "  •  " then assert(item.look.fg.dark == "#7d8598")
      elseif y == 40 then table.insert(item.look.fg.dark == "#d5d9e4" and keys or actions, item.text) assert((item.look.bold == true) == (item.look.fg.dark == "#d5d9e4"), "only keys are bold") assert(item.look.fg.dark == "#d5d9e4" or item.look.fg.dark == "#7d8598") end
    end })
    return table.concat(keys, ";"), table.concat(actions, ",")
  end
  for _, one in ipairs{ { "Office", nil, "enter", "close" }, { "Office", "Blinds", "left, right, 1-4;enter", "preset,close" }, { "Kitchen", "Counter", "enter;left, right", "toggle,adjust" },
    { "Living room", "Spotify", "enter;n, p;left, right;m;o;b", "pause,track,volume,mute,speakers (Desktop speakers),playlists" } } do
    local keys, actions = footer(one[1], one[2])
    check("hints: keys are bold and actions are grey on " .. (one[2] or one[1]), keys == one[3] and actions == one[4], keys .. " " .. actions)
  end
  v.self.state.focus = was v.draw()
end
v.key("2") check("presets: a number starts it moving", v.focus():find("50%% closing ·  1 0%%  %[2 25%%%]") and hint(v):find("enter stop", 1, true), v.focus())
v.self.second() check("presets: shows where it is", v.focus():find("30%% closing ·"))
v.key("enter") check("presets: enter stops it between presets", v.focus():find("30%% open ·  1 0%%   2 25%%   3 50%%   4 100%% +$") and not v.focus():find("[", 1, true), v.focus())
v.key("4") for _ = 1, 5 do v.self.second() end check("presets: gets there", v.focus():find("[4 100%]", 1, true))
v.key("enter") check("presets: enter closes an open one", v.focus():find("closing")) for _ = 1, 6 do v.self.second() end
check("presets: closed", v.focus():find("Blinds +closed · %[1 0%%%]") and v.device("Office", "Blinds").state == "closed")
v.key("enter") for _ = 1, 6 do v.self.second() end check("presets: enter opens a closed one", v.focus():find("[4 100%]", 1, true))
v.click("2 25%", "Curtains") check("presets: a click does the same", v.focus():find("Curtains .*closing"))
v.go("Living room", "Lamp") v.key("1", "2") check("presets: numbers do nothing on other rows", v.line(" Lamp "):find("on"))
v.device("Office", "Blinds").battery = "82%" v.draw(46, 40) v.go("Office", "Blinds") check("presets: only numbers when narrow", v.focus():find("□ Blinds +100%% ·  1  2  3 %[4%] +$"), v.focus())
v.draw(100, 60) v.go("Living room", "Spotify") v.key("b", "/", "2") check("presets: numbers still filter a list", v.self.cache.picker and v.has("/ 2"))

local function garage()
  local view = open() view.draw(100, 60)
  local door = view.device("Garage", "Garage door") door.position, door.presets = 0, { 0, 25, 50, 100 }
  view.go("Garage", "Garage door") return view, door
end
local view, door = garage()
view.key("2") check("presets: a garage door moves at once", door.state == "opening" and not view.self.cache.confirm)

-- Spotify -----------------------------------------------------------------------

v = open() v.draw(100, 60) v.go("Living room", "Spotify")
local text, count = v.focus()
check("spotify: two lines, one stop", count == 2 and text:find("▶ Spotify +Paper Lanterns · The Night Buses") and text:find("1:4%d =+●%-+ 3:58  volume 48%%"), text)
v.key("down") check("spotify: down leaves the card", not v.focus():find("Spotify"))
v.key("up") check("spotify: up comes back", v.focus():find("Spotify"))
v.key("enter") check("spotify: enter pauses", v.has("⏸ Spotify") and hint(v):find("enter play", 1, true))
v.key("enter") check("spotify: enter plays", v.has("▶ Spotify"))
v.click("▶") check("spotify: clicking the icon pauses", v.has("⏸ Spotify")) v.key("enter")
v.key("n") check("spotify: n skips", v.has("Slow Weather"))
v.key("p", "p") check("spotify: p goes back", v.has("Second Coffee"))
v.key("right", "right") check("spotify: right adds 5", v.has("58%"))
v.key("m") check("spotify: m mutes", v.focus():find("muted"))
v.key("left") check("spotify: left does nothing when muted", v.focus():find("muted"))
v.key("m") check("spotify: m brings the level back", v.focus():find("58%%"))
v.key("m", "right") check("spotify: right unmutes", v.focus():find("63%%"))
v.device("Living room", "Spotify").position = 9999 v.self.second()
check("spotify: the demo goes on to the next track", v.has("Paper Lanterns"))
v.go("Living room", "Lamp") v.key("n", "p", "o", "b")
check("spotify: its keys do nothing on other rows", v.has("Paper Lanterns") and not v.self.cache.picker)

v.go("Living room", "Spotify") v.key("o")
check("picker: o lists speakers", v.has("Speakers") and v.has("● Desktop speakers") and v.has("○ Phone"))
check("picker: only its item is reversed", select(2, v.focus()) == 1 and v.focus():find("● Desktop speakers", 1, true), v.focus())
check("picker: hints", hint(v):find("enter choose  •  / filter  •  esc close", 1, true))
v.key("down", "down", "down", "down", "enter")
check("picker: enter chooses", not v.self.cache.picker and hint(v):find("(Phone)", 1, true), hint(v))
v.key("o", "escape") check("picker: escape closes", not v.self.cache.picker and hint(v):find("(Phone)", 1, true))
v.key("o", "b") check("picker: one at a time", v.has("Playlists") and not v.has("Speakers"))
v.key("b") check("picker: the same key closes it", not v.self.cache.picker)
v.key("b") for _ = 1, 9 do v.key("down") end
check("picker: scrolls", v.focus():find("Old favourites") and v.has("10/10"))
v.key("/", "n", "i") check("picker: filters", v.has("/ ni") and v.focus():find("Morning mix") and not v.has("Rainy"))
v.key("q", "o", "/") check("picker: letters go to the filter", v.has("Nothing matches") and not v.self.closed)
v.key("backspace", "backspace", "backspace") check("picker: backspace", v.has("Friday night"))
v.key("down", "enter") check("picker: plays a playlist", not v.self.cache.picker and v.has("Second Coffee"), v.focus())
v.key("b", "/", "x", "escape") check("picker: escape clears the filter first", v.has("Dinner"))
v.key("escape") check("picker: then it closes", not v.self.cache.picker)
v.key("o") v.click("○ Living room receiver") check("picker: a click chooses", v.draw(130):find("(Living room receiver)", 1, true)) v.draw(100)
v.key("o")
v.click("Lamp") check("picker: clicking another row closes it", not v.self.cache.picker and v.focus():find("Lamp"))

-- The filter ---------------------------------------------------------------------

do
  local open = load_block(no_exec, HOME)
  local w
  local function fresh() w = open() w.draw(100, 60) return w end
  local function type_in(text) for char in text:gmatch(".") do w.key(char == " " and "space" or char) end return w.draw() end
  local function list() -- the rows: sections in brackets, and * for one without its section
    local out = {}
    for i, row in ipairs(w.self.cache.rows) do
      local item = row.device or row.series
      out[i] = item and (row.loose and "*" or "") .. item.name or "[" .. row.room.name .. "]"
    end
    return table.concat(out, ", ")
  end
  local function shows(name, wanted) check("filter: " .. name, list() == wanted, list()) end

  fresh() w.go("Kitchen", "Radio") local all, before = list(), w.self.state.focus
  w.key("/") check("filter: a line on top, with the focus", w.lines[2]:find("filter: _", 1, true) and w.focus():find("filter:"), w.draw())
  shows("nothing goes away before something is typed", all)
  check("filter: the hints for the line", w.lines[60]:find("^ type to filter  •  esc exit +$"), w.lines[60])
  type_in("CEIL") shows("matches names in any case", "*Ceiling, *Ceiling, *Ceiling")
  check("filter: what was typed shows", w.has("filter: CEIL_")) check("filter: with the section of each", w.line("Ceiling"):find("Ceiling  Office") and w.has("Ceiling  Kitchen"), w.draw())
  w.key("ctrl+c") shows("ctrl+c shows all rows again", all) check("filter: and goes back to the row from before", w.self.state.focus == before and not w.self.cache.filter)
  for _, name in ipairs{ "escape" } do w.key("/", "z", "z") check("filter: no matches", w.has("no matches") and #w.self.cache.rows == 0) w.key("enter", "down", "up", name) shows(name .. " does too", all) end
  check("filter: also after nothing matched", w.self.state.focus == before)
  w.key("/") type_in("ceil") w.key("ctrl+u") check("filter: ctrl+u clears the text and stays", w.has("filter: _") and list() == all, w.draw())
  type_in("desk") w.key("down", "ctrl+u") check("filter: also from a result", w.has("filter: _") and list() == all and w.self.cache.filter.line, w.draw())
  type_in("a/b") check("filter: a slash can be typed", w.has("filter: a/b_"), w.draw()) w.key("escape")
  check("filter: and it still goes back", w.self.state.focus == before) w.key("ctrl+u", "ctrl+g") check("filter: the other keys do nothing outside it", not w.self.cache.filter and list() == all)

  w.key("/") type_in("office") shows("a section that matches is closed, and a line stands alone", "[Office], *Office")
  check("filter: without its graph", w.has("▸ Office") and not w.has("one scale"), w.draw())
  w.key("down") check("filter: down goes to the first result", w.focus():find("▸ Office") and w.has("filter: office ") and w.has("ctrl+g goto"), w.draw())
  w.key("enter") shows("enter opens a section, with all its cards", "[Office], Blinds, Ceiling, Desk, *Office")
  w.key("enter") shows("and closes it", "[Office], *Office") w.key("right") shows("right opens it", "[Office], Blinds, Ceiling, Desk, *Office")
  w.key("ctrl+c") shows("which changes nothing in the normal list", all)

  w.self.state.collapsed["section:office"] = true w.key("/", "o", "f", "f", "i", "c", "e", "backspace") check("filter: backspace", w.has("filter: offic_"))
  w.key("down", "enter", "down", "down", "ctrl+g")
  check("filter: ctrl+g goes to the row, and opens its section", not w.self.cache.filter and w.focus():find("Ceiling") and not w.self.state.collapsed["section:office"], w.draw())

  fresh() w.key("/") type_in("living") w.key("down", "ctrl+g") check("filter: ctrl+g on a section", w.focus():find("▾ Living room") and list() == all, w.draw())
  fresh() w.key("/") type_in("c") local ceiling
  check("filter: a section and its card both match, once each", list():find("%[Kitchen%], %*Counter, %*Ceiling"), list())
  for _ = 1, 20 do if w.focus():find("Kitchen") and not w.focus():find("Ceiling") then break end w.key("down") end
  w.key("enter") check("filter: opening it doesn't repeat the card", list():find("%[Kitchen%], Counter, Ceiling, Radio"), list())

  fresh() w.key("/") type_in("desk") w.key("enter") local desk = w.device("Office", "Desk") local level = desk.level
  check("filter: enter on the line only moves", desk.level == level and w.focus():find("Desk"), w.focus())
  w.key("right") check("filter: a result works as usual", desk.level ~= level and w.has("left, right adjust"), w.draw())
  w.key("up") check("filter: up goes back to the line", w.self.cache.filter.line and w.focus():find("filter: desk_")) w.key("x", "q") check("filter: where letters are typed", w.has("filter: deskxq_") and not w.self.closed)
  w.key("backspace", "backspace", "down", "/") check("filter: so does /", w.self.cache.filter.line)
  w.click("Desk") check("filter: a click goes to a result", not w.self.cache.filter.line and w.focus():find("Desk"), w.focus())
  w.click("filter:") check("filter: and to the line", w.self.cache.filter.line)
  w.key("ctrl+c", "/") type_in("front") w.key("down", "enter") check("filter: a lock still asks", w.self.cache.confirm and w.has("Unlock"), w.draw())
  w.key("ctrl+c") check("filter: ctrl+c first cancels that", not w.self.cache.confirm and w.self.cache.filter) w.key("escape") check("filter: then it leaves", not w.self.cache.filter)
  w.key("/") type_in("19") shows("numbers on the screen don't match", "") w.key("ctrl+c")
  for text, wanted in pairs{ ["office ceil"] = "*Ceiling", ["ceil office"] = "*Ceiling", ["living room"] = "[Living room]", ["room living lamp"] = "*Lamp",
    ["office lamp"] = "", ["garage door"] = "*Garage door", ["temps office"] = "*Office", ["ceil zz"] = "", ["   "] = list() } do
    w.key("/") type_in(text) shows("words: " .. text, wanted) w.key("ctrl+c")
  end
  w.key("/") type_in("office ceil") check("filter: words: from the right section", w.has("Ceiling  Office"), w.draw()) w.key("ctrl+c")
  w = load_block(no_exec)() w.draw(100, 60) -- the demo, which has more states
  local function find(text, wanted) w.key("/") type_in(text) shows("states: " .. text, wanted) w.key("ctrl+c") end
  find("open", "*Blinds") find("locked", "*Front door") find("closed", "*Garage door") find("playing", "*Music, *Radio") find("off", "*Ceiling")
  find("on living", "*Reading lamp") find("entrance dis", "*Alarm") find("50", "") find("82", "") find("unlocked", "")
  w.key("/") type_in("open") w.key("down", "enter") for _ = 1, 8 do w.self.second() end
  check("filter: a card found by its state stays when that changes", list() == "*Blinds" and w.focus():find("closed"), w.draw())
  w.key("up", "backspace") shows("and goes when the text changes", "") w.key("ctrl+c") fresh()
  w.key("/") type_in("laundry") shows("a line of a graph does", "*Laundry room")
  w.key("down", "s") check("filter: no scale without the graph", not w.has("one scale") and not w.has("s split"), w.draw())
  w.key("up", "ctrl+c", "/") type_in("temps") w.key("down", "enter") check("filter: an open section has its graph", w.has("one scale") and w.has("Laundry room"), w.draw())
  w.key("ctrl+c", "/") w.def.on.paste(w.self, { text = "story\nbox" }) shows("text can be pasted", "*Story box") w.key("ctrl+c")
  w.key("/") type_in("spotify") w.key("down", "o") check("filter: lists open in a result", w.self.cache.picker and w.has("Speakers"), w.draw())
  w.key("ctrl+c") check("filter: ctrl+c leaves from there", not w.self.cache.picker and not w.self.cache.filter)

  for _, width in ipairs{ 44, 62, 110 } do for _, height in ipairs{ 8, 14, 30 } do for _, text in ipairs{ "", "o", "office", "zz", ("long"):rep(30) } do
    fresh() w.draw(width, height) w.key("/") type_in(text) w.key("down", "enter", "down", "down", "up")
  end end end
  check("filter: draws in every size", true)
end

-- Home Assistant ----------------------------------------------------------------

local TOKEN = "header.SECRETSECRET.sig-nature_1"
local items, status_code, sent, bodies, browse = nil, "200", {}, {}, nil
local function stamp(ago) return os.date("!%Y-%m-%dT%H:%M:%S.5+00:00", os.time() - ago) end
local function reply(body) return { ok = true, code = 0, stdout = body .. "\n" .. status_code .. "", stderr = "" } end
local board, asked = nil, {} -- the dashboard, and what was asked for
-- A stand-in for the macOS Keychain: tokens by account.
local keychain = { ["http://ha.test:8123"] = TOKEN }
local function use_keychain(argv, opts)
  if argv[2] == "-i" then
    local account, token = opts.stdin:match('^add%-generic%-password %-U %-s rex%-ha %-a "([^"]+)" %-w (%S+)\n$')
    if account and keychain.works ~= false then keychain[account] = token end
    return { ok = true, code = 0, stdout = "", stderr = "" }
  end
  assert(argv[3] == "-s" and argv[4] == "rex-ha" and argv[5] == "-a")
  if keychain.locked then return { ok = false, code = 36, stdout = "", stderr = "" } end
  local found = keychain[argv[6]]
  if not found then return { ok = false, code = 44, stdout = "", stderr = "" } end
  if argv[2] == "delete-generic-password" then keychain[argv[6]] = nil end
  return { ok = true, code = 0, stdout = argv[2] == "find-generic-password" and found .. "\n" or "", stderr = "" }
end
local function server(argv, opts)
  if argv[1]:find("python3") then
    local input, results = real.json.decode(opts.stdin), {}
    assert(input.token == TOKEN, "no token")
    for i, one in ipairs(input.commands) do
      asked[#asked + 1] = one.type
      if one.type == "lovelace/config" then
        asked.name = one.url_path or "lovelace"
        if asked.boards then results[i] = asked.boards[asked.name] or false else results[i] = board or false end
      elseif one.type:find("^frontend/") then results[i] = { value = { default_panel = asked[one.type:match("get_(%a+)")] } }
      elseif one.type == "lovelace/dashboards/list" then results[i] = { { url_path = "first-one" }, { url_path = "second-one" }, { url_path = "dashboard-home", title = asked.title or "My house" }, { url_path = "mine", title = "Mine too" } }
      elseif one.type == "auth/current_user" then results[i] = { id = "me1", name = "Somebody" }
      elseif one.type == "get_config" then results[i] = { unit_system = { temperature = asked.unit or "°C" } }
      elseif one.type == "test_condition" then
        asked.condition = one.condition
        results[i] = asked.answer ~= nil and { result = asked.answer }
      elseif one.type == "recorder/statistic_during_period" then
        asked.count, asked.periods = asked.count + 1, asked.periods or {}
        for _, name in ipairs{ "calendar", "rolling_window", "fixed_period" } do asked.periods[name] = one[name] or asked.periods[name] end
        results[i] = asked.numbers
      elseif one.type:find("statistics") then
        asked.statistics = one
        local hour, now = 3600, os.time()
        results[i] = { ["sensor.office_temp"] = {
          { start = (now - 10 * hour) * 1000, ["end"] = (now - 9 * hour) * 1000, mean = 10 }, { start = (now - 2 * hour) * 1000, ["end"] = (now - hour) * 1000, mean = 30 },
        } }
      else results[i] = { ["cover.shade"] = { options = { cover = { favorite_positions = { 0, 35, 100 } } } } } end
    end
    return { ok = true, code = 0, stdout = real.json.encode{ results = results }, stderr = "" }
  end
  if argv[1]:find("security") then return use_keychain(argv, opts) end
  if status_code == "down" then return { ok = false, code = 7, stdout = "", stderr = "refused " .. TOKEN } end
  local url, method = opts.stdin:match('url = "([^"]+)"'), opts.stdin:match("request = (%u+)")
  if url:find("/api/template", 1, true) then return reply(real.json.encode(items)) end
  if url:find("browse_media", 1, true) then
    if browse == "fail" then return { ok = true, code = 0, stdout = "\n500", stderr = "" } end
    return reply(real.json.encode{ changed_states = {}, service_response = { ["media_player.spotify_me"] = { children = {
      { title = "Mix \27[31m\"one\"", media_content_id = "spotify:playlist:1", media_content_type = "spotify://playlist" },
      { title = "Two", media_content_id = "spotify:playlist:2", media_content_type = "spotify://playlist" },
    } } } })
  end
  if url:find("weather/get_forecasts?return_response", 1, true) then
    asked.forecasts, asked.forecast = (asked.forecasts or 0) + 1, opts.stdin:match('data%-raw = "(.-)"\n'):gsub('\\"', '"')
    if not asked.days then return { ok = true, code = 0, stdout = "\n500", stderr = "" } end
    return reply(real.json.encode{ service_response = { ["weather.home"] = { forecast = asked.days } } })
  end
  if url:find("/api/history", 1, true) then
    return reply(real.json.encode{ {
      { entity_id = "sensor.office_temp", state = "18.0", last_changed = stamp(80000) },
      { state = "unavailable", last_changed = stamp(50000) }, { state = "24.0", last_changed = stamp(3600) },
    } })
  end
  sent[#sent + 1] = method .. " " .. url:gsub("^https?://[^/]+", "")
  bodies[#sent] = (opts.stdin:match('data%-raw = "(.-)"\n') or ""):gsub('\\"', '"')
  return reply("[]")
end
local function item(id, state, more)
  local out = { id = id, domain = id:match("^[^.]+"), state = state, class = "", unit = "", code = false, arm_code = false, features = 0 }
  for k, value in pairs(more or {}) do out[k] = value end
  return out
end
local function reset()
  status_code, sent = "200", {}
  items = {
    item("sensor.office_temp", "21.5", { unit = "°C" }), item("sensor.co2", "612", { unit = "ppm" }),
    item("light.a", "on", { level = 158, dimmable = true }), item("light.b", "unavailable"),
    item("script.party", "off", { attributes = { mode = "single", current = 0, max = 1 } }), item("scene.movie", "unknown"),
    item("button.bell", "unknown"), item("input_button.meal", "2026-12-01T10:00:00+00:00"),
    item("switch.plug", "on"), item("light.dim", "on", { level = 158, dimmable = true }),
    item("alarm_control_panel.on", "armed_home"), item("alarm_control_panel.off", "disarmed"),
    item("lock.front", "locked"), item("lock.keypad", "locked", { code = true }),
    item("cover.garage", "closed", { class = "garage", features = 15, cover_position = 0 }), item("cover.gate", "closed", { code = true }),
    item("cover.blind", "open", { class = "blind" }), item("cover.nook", "closed", { class = "shade" }),
    item("cover.shade", "open", { class = "shade", features = 15, cover_position = 40 }), item("sensor.shade_battery", "9"), item("binary_sensor.nook", "on"),
    item("media_player.tv", "playing", { volume = 0.4, muted = false, features = 12 }), item("media_player.old", "off", { features = 12 }),
  }
end
reset()
local HOUSE = make_board{
  { name = "Office", { card = "slider", name = "lamp", entity = "light.a" }, { card = "slider", name = "B", entity = "light.b" },
    { card = "toggle", name = "Dim", entity = "light.dim" }, { card = "toggle", name = "Plug", entity = "switch.plug" },
    { card = "preset", name = "Blind", entity = "cover.blind" }, { card = "toggle", name = "Nook", entity = "cover.nook", },
    { card = "preset", name = "Shade", entity = "cover.shade", },
    { card = "volume", name = "TV", entity = "media_player.tv" }, { card = "volume", name = "Old", entity = "media_player.old" },
    { card = "toggle", name = "Gone", entity = "light.gone" } },
  { name = "Hall", { card = "lock", name = "Front door", entity = "lock.front", asks = true }, { card = "lock", name = "Keypad", entity = "lock.keypad" } },
  { name = "House", { card = "cover", name = "Gate", entity = "cover.gate", asks = true },
    { card = "preset", name = "Garage door", entity = "cover.garage" } },
  { name = "Music", { card = "spotify", name = "Spotify", entity = "media_player.spotify_me" }, { card = "player", name = "Tales", entity = "media_player.tales" } },
  { name = "Temps", { type = "history-graph", lines = { { name = "Desk", entity = "sensor.office_temp" }, { name = "Air", entity = "sensor.co2" } } } },
}
board = HOUSE
local live, live_def, trace = load_block(server)
local OPTIONS = { url = "http://ha.test:8123/" }
local function connect() local view = live(OPTIONS) view.draw(110, 60) view.work() view.draw() return view end

v = connect()
check("live: the first line only has the name", v.lines[1]:find("^ Overview +$"), v.lines[1])
check("live: readings", v.line("● Desk"):find("21%.5°") and v.line("● Air"):find("612 ppm"))
check("live: history is read", (function()
  local h = v.self.cache.rooms[5].lines[1].history
  return #h.times == 2 and math.abs(os.time() - h.times[1] - 80000) <= 2 and h.values[2] == 24
end)())
check("live: a card with no device says why", v.line("Gone"):find("not found"))
v.go("Office", "Gone") v.key("right", "enter") v.timers() v.work()
check("live: and send nothing", #sent == 0 and v.has("Gone isn't in Home Assistant"))
v.go("House", "Gate") v.key("enter") v.work()
check("live: nothing sent before the answer", #sent == 0 and v.self.cache.confirm)
v.key("y") v.work() check("live: gate opens after y", sent[1] == "POST /api/services/cover/open_cover", sent[1])
sent = {} v.go("Hall", "Front door") v.key("enter", "y") v.work()
check("live: unlock is explicit, not a toggle", sent[1] == "POST /api/services/lock/unlock", sent[1])
sent = {} v.go("Hall", "Keypad") v.key("enter") v.key("y") v.work()
check("live: a lock with a code is refused", #sent == 0 and v.has("needs a code"))
v.go("Office", "Plug") v.key("enter") v.timers() v.work()
check("live: a plug uses its own service", #sent == 1 and sent[1]:find("switch/turn_off"), sent[1])

reset() v = connect() v.go("Hall", "Front door") v.key("enter")
for _, it in ipairs(items) do if it.id == "lock.front" then it.state = "unlocked" end end v.self.tick() v.work() v.draw() v.key("y") v.work()
check("live: a change while asking cancels", #sent == 0 and not v.self.cache.confirm and v.has("nothing was sent"))

reset() v = connect() v.go("Hall", "Front door") v.key("enter")
status_code = "down" v.self.tick() v.work() v.draw() v.key("y") v.key("enter") v.key("y") v.work()
check("live: offline sends nothing", #sent == 0 and v.has("offline"))
status_code = "200" v.self.tick() v.work()
check("live: comes back", not v.has("offline"))
status_code = "401" v.self.tick() v.work()
check("live: a rejected token is explained", v.has("rejected the token"))
status_code = "200"

-- Messages: what worked goes away by itself, what went wrong stays.
reset() v = connect() v.timers() v.go("Hall", "Front door") v.key("enter", "y") v.timers()
check("message: stays while it's being sent", v.has("Front door: sending"), v.draw())
v.work() check("message: says that it was sent", #sent == 1 and v.has("Front door: sent"), v.draw())
v.timers() v.draw() check("message: and then goes away", not v.has("Front door: sent"), v.draw())
v.go("Hall", "Front door") v.key("enter", "n") check("message: cancelled", v.has("Cancelled"))
local older = v.self.timers v.self.timers = {} v.key("enter", "n") for _, fn in ipairs(older) do fn() end
check("message: an older one's timer leaves a newer one", v.has("Cancelled"))
v.timers() v.draw() check("message: its own timer doesn't", not v.has("Cancelled"))
status_code = "500" v.key("enter", "y") v.work() status_code = "200" v.timers() v.work() v.timers() v.draw()
check("message: a failure stays", v.has("may not have worked"), v.draw())
v.key("enter") check("message: until the next action", not v.has("may not have worked")) v.key("n")

reset() v = connect() v.go("Office", "lamp")
check("live light: brightness becomes a percentage", v.line("lamp"):find("● lamp +=+●%-+ +62%%"), v.line("lamp"))
v.key("right", "right", "right")
check("live light: the row changes at once", v.line("lamp"):find("77%%") and #sent == 0)
v.timers() v.work()
check("live light: held arrows send one command", #sent == 1 and sent[1]:find("light/turn_on") and bodies[1]:find('"brightness_pct":77', 1, true), bodies[1])
v.self.tick() v.work()
check("live light: an old answer doesn't move it back", v.line("lamp"):find("77%%"))
for _, held in pairs(v.self.cache.held) do held.till = os.time() - 1 end
v.self.tick() v.work()
check("live light: Home Assistant has the last word", v.line("lamp"):find("62%%"))
sent = {} v.key("right", "enter") v.timers() v.work()
check("live light: enter replaces a level that wasn't sent", #sent == 1 and sent[1]:find("light/turn_off"), sent[1])
reset() v = connect() v.go("Office", "lamp") status_code = "500" v.key("right") v.timers() v.work() status_code = "200"
check("live light: a failure is shown", v.has("may not have worked"))
v.self.tick() v.work() check("live light: and the old level comes back", v.line("lamp"):find("62%%"))
reset() v = connect() v.go("Office", "B") v.key("enter", "right") v.timers() v.work()
check("live light: an unavailable light sends nothing", #sent == 0 and v.has("B is unavailable"))
sent = {} v.go("Office", "Dim") v.key("right") v.timers() v.work() check("live light: a toggle only turns it on and off", #sent == 0)

reset() v = connect() v.go("Office", "TV")
check("live volume: shows the level", v.line("TV"):find("● TV .* 40%%"))
v.key("right", "right") v.timers() v.work()
check("live volume: held arrows send one command", #sent == 1 and sent[1]:find("media_player/volume_set") and bodies[1]:find('"volume_level":0.5', 1, true), bodies[1])
sent = {} v.key("right", "m") v.timers() v.work()
check("live volume: muting keeps a level that wasn't sent", #sent == 2 and bodies[1]:find("0.55", 1, true) and sent[2]:find("volume_mute") and bodies[2]:find("true"))
sent = {} v.key("right", "right") v.timers() v.work()
check("live volume: raising a muted speaker also unmutes it", #sent == 2 and bodies[1]:find("0.65", 1, true) and bodies[2]:find("false"), table.concat(sent, " "))
sent = {} v.go("Office", "Old") v.key("right", "m", "enter") v.timers() v.work()
check("live volume: a player that is off sends nothing", #sent == 0 and v.has("Old is off"))


reset() v = connect() v.go("Office", "Shade")
local function find_item(id) for _, it in ipairs(items) do if it.id == id then return it end end end
check("live presets: the favourite positions", v.focus():find("40%% open ·  1 0%%   2 35%%   3 100%%"), v.focus())
v.key("2") v.work()
check("live presets: sends the position", #sent == 1 and sent[1]:find("cover/set_cover_position") and bodies[1]:find('"position":35', 1, true), bodies[1])
sent = {} v.key("4") v.work() check("live presets: a preset it doesn't have sends nothing", #sent == 0)
find_item("cover.shade").cover_position = 36 v.self.tick() v.work()
check("live presets: a percent off still counts", v.focus():find("[2 35%]", 1, true), v.focus())
v.key("2") v.work() check("live presets: already there sends nothing", #sent == 0)
v.go("Office", "Blind") v.key("1", "2") v.work() check("live presets: a cover with no positions ignores numbers", #sent == 0 and v.line("Blind"):find("open"))
v.go("Office", "Shade") find_item("cover.shade").state = "opening" v.self.tick() v.work()
local before_poll = #trace.exec v.self.second() v.self.second() v.work()
check("live presets: follows a cover while it moves", v.focus():find("36%% opening") and #trace.exec == before_poll + 1)

-- The arrows on a cover that answers late.
reset() v = connect() v.go("Office", "Shade")
v.key("left", "right", "right", "right") check("live presets: an arrow waits", #sent == 0) v.timers() v.work()
check("live presets: and quick presses send one command", #sent == 1 and bodies[1]:find('"position":100', 1, true), table.concat(bodies, " "))
sent, bodies = {}, {} v.key("left") v.timers() v.work()
check("live presets: goes back before it says that it moves", #sent == 1 and bodies[1]:find('"position":35', 1, true), table.concat(bodies, " "))
for _, one in pairs(v.self.cache.headings) do one.sent = one.sent - 20 end
check("live presets: a choice that it never went to is dropped", not v.focus():find("[", 1, true), v.focus())
sent = {} status_code = "500" v.key("right") v.timers() v.work() status_code = "200"
check("live presets: so is one that failed", v.has("may not have worked") and not v.focus():find("[", 1, true), v.focus())
sent = {} v.key("right") find_item("cover.shade").state = "unavailable" v.self.tick() v.work() v.timers() v.work()
check("live presets: nothing goes to one that went away", #sent == 0, table.concat(sent, " "))

-- Polling stops while nobody can see the block.
reset() v = connect()
local function polls(run) local from = #trace.exec run() v.work() return #trace.exec - from end
check("pause: polls with an app connected", polls(v.self.tick) > 0)
for name, clients in pairs{
  none = {}, ["only the rex command"] = { { info = { kind = "cli" }, session_ids = { "session:1" } } },
  ["only plugins"] = { { info = { kind = "other" } } }, ["an app with no session open"] = { { info = { kind = "app" } } },
  ["an app that lost its connection"] = { { info = { kind = "app" }, connection_state = "lost", session_ids = { "session:1" } } },
} do
  trace.clients = clients
  check("pause: no requests with these clients: " .. name, polls(v.self.tick) == 0 and v.self.cache.paused == "no client")
end
check("pause: r sends nothing either", polls(function() v.key("r") end) == 0 and live_def.methods.status.run(v.self).paused == "no client")
trace.clients = nil
check("pause: goes on when an app connects", trace.on.name == "client_connected" and polls(trace.on.run) > 0 and not v.self.cache.paused)
check("pause: a connection changes nothing otherwise", polls(trace.on.run) == 0)
do
  local clock, redraws = os.time, 0
  function v.self:redraw() redraws = redraws + 1 end
  v.self.second()
  os.time = function(at) return at and clock(at) or clock() + 900 end
  trace.asleep = true
  check("pause: no requests or drawing when a sleeping Mac wakes for a moment",
    polls(function() v.self.second() v.self.tick() end) == 0 and redraws == 0 and v.self.cache.paused == "asleep")
  check("pause: still none a second later", polls(v.self.second) == 0 and redraws == 0)
  trace.asleep = false
  check("pause: goes on a second after it is really awake", polls(v.self.second) > 0 and redraws > 0 and not v.self.cache.paused)
  os.time = clock
end
v.go("House", "Gate") v.key("enter")
do
  local clock, asked = os.time, v.self.cache.confirm
  os.time = function(at) return at and clock(at) or clock() + 5000 end
  v.self.second() os.time = clock
  check("pause: a question doesn't outlast a sleep", asked and not v.self.cache.confirm)
end
live_def.close(v.self) v.self.cache.paused = "no client"
check("pause: a closed block stays quiet", polls(trace.on.run) == 0)

local function spotify(state, more)
  local out = { spotify = true, volume = 0.4, features = 150071, title = "Song", artist = "Band", duration = 200, position = 50, age = 10, source = "Phone", sources = { "Desk", "Phone" }, type = "music" }
  for k, value in pairs(more or {}) do out[k] = value end
  reset() items[#items + 1] = item("media_player.spotify_me", state, out)
  v = connect() v.go("Music", "Spotify")
end
local function tales(state, more)
  local out = { volume = 0.5625, features = 153143, title = "Sleep Radio" }
  for k, value in pairs(more or {}) do out[k] = value end
  reset() items[#items + 1] = item("media_player.tales", state, out)
  v = connect() v.go("Music", "Tales")
end
tales("playing")
check("live player: a stream has no time line", select(2, v.focus()) == 1 and v.focus():find("▶ Tales +Sleep Radio  volume 56%%"), v.focus())
v.key("right") v.timers() v.work()
check("live player: sends its own level", #sent == 1 and sent[1]:find("volume_set") and bodies[1]:find("0.611", 1, true), bodies[1])
sent = {} v.key("o") v.timers() v.work() check("live player: o sends nothing", #sent == 0 and not v.self.cache.picker)
v.key("enter") v.timers() v.work() check("live player: pauses", #sent == 1 and sent[1]:find("media_pause"), sent[1])
tales("idle", { title = false }) check("live player: idle still shows the volume", v.focus():find("idle") and v.focus():find("56%%"), v.focus())
v.key("m") v.timers() v.work() check("live player: and can change it", #sent == 1 and bodies[1]:find('"volume_level":0[,}]'), bodies[1])
tales("unavailable", { title = false, volume = false }) v.key("enter", "right", "m", "n", "p", "o", "b") v.timers() v.work()
check("live player: unavailable sends nothing", #sent == 0 and select(2, v.focus()) == 1)

spotify("playing")
check("live spotify: shows what is playing", v.focus():find("▶ Spotify +Song · Band") and v.focus():find("1:0%d ") and v.focus():find("volume 40%%") and hint(v):find("(Phone)", 1, true), v.focus())
v.key("right", "right", "right", "enter") v.timers() v.work()
check("live spotify: volume and pause don't replace each other", #sent == 2 and table.concat(sent):find("volume_set") and table.concat(sent):find("media_pause") and table.concat(bodies):find("0.551", 1, true), table.concat(bodies, " "))
v.self.tick() v.work() check("live spotify: an old answer doesn't undo it", v.has("⏸ Spotify") and v.has("55%"))
spotify("playing") v.key("m") v.timers() v.work()
check("live spotify: mute sets the volume to 0", #sent == 1 and sent[1]:find("volume_set") and bodies[1]:find('"volume_level":0[,}]'), bodies[1])
sent = {} v.key("m") v.timers() v.work()
check("live spotify: unmute goes back", #sent == 1 and bodies[1]:find("0.401", 1, true), bodies[1])
sent = {} v.key("n") v.work() v.key("p") v.work()
check("live spotify: skips", sent[1]:find("media_next_track") and sent[2]:find("media_previous_track"))
sent = {} v.key("o", "up", "enter") v.timers() v.work()
check("live spotify: chooses a speaker", #sent == 1 and sent[1]:find("select_source") and bodies[1]:find('"source":"Desk"', 1, true), bodies[1])
sent = {} v.key("b") check("live spotify: says it is loading", v.has("Loading")) v.work()
check("live spotify: lists playlists", v.has("Two") and v.has('[31m"one"') and not v.draw():find("\27"))
v.key("down", "enter") v.work()
check("live spotify: plays one", #sent == 1 and sent[1]:find("play_media") and bodies[1]:find("spotify:playlist:2", 1, true) and bodies[1]:find("spotify://playlist", 1, true), bodies[1])
browse = "fail" v.key("b") v.work()
check("live spotify: a failure is a row in the list", v.focus():find("Can't load the playlists") and hint(v):find("try again"))
browse = nil v.key("enter") v.work() check("live spotify: enter tries again", v.has("Two"))
v.key("escape", "b", "escape") v.work() check("live spotify: a late answer doesn't open the list", not v.self.cache.picker)
v.key("b") v.work() items[#items] = nil v.self.tick() v.work() check("live spotify: the list goes when Spotify does", not v.self.cache.picker and v.draw())
spotify("playing") v.draw(50, 40) check("live spotify: a narrow pane keeps the volume", v.focus():find("Song") and v.focus():find("40%%"), v.focus()) v.draw(110, 60)
spotify("idle", { volume = false, features = 2048, title = false, artist = false, source = false })
check("live spotify: idle is one line", select(2, v.focus()) == 1 and v.focus():find("⏸ Spotify +idle"), v.focus())
v.key("enter", "n", "m", "right", "b") v.timers() v.work()
check("live spotify: idle sends nothing and says what to do", #sent == 0 and v.has("Press o to choose a speaker"))
v.key("o", "down", "enter") v.timers() v.work() check("live spotify: idle can choose a speaker", #sent == 1 and sent[1]:find("select_source"))
spotify("playing", { features = 150067 }) v.key("right", "m") v.timers() v.work()
check("live spotify: a speaker with no volume sends nothing", #sent == 0 and v.has("can't do that on Phone"))
spotify("paused", { features = 0 }) v.key("enter", "o") v.timers() v.work() check("live spotify: no Premium is explained", #sent == 0 and v.has("needs Premium"))
spotify("unavailable", { title = false }) v.key("enter", "o", "b", "m", "right") v.timers() v.work() check("live spotify: unavailable sends nothing", #sent == 0 and v.focus():find("unavailable"))


-- What a dashboard can have -------------------------------------------------------

local function heading(text) return { type = "heading", heading = text } end
local function connect_board(cards)
  reset()
  board = { views = { { type = "sections", sections = cards } } }
  for _, it in ipairs(items) do
    it.name, it.text = "Full " .. it.id, "text " .. it.state
    it.names = { area = "Den", device = "Box", entity = "Air" }
  end
  for _, it in ipairs(asked.more or {}) do items[#items + 1] = it end
  local view = live{ url = "http://ha.test:8123", dashboard = "dashboard-home" }
  view.draw(110, 60) view.work() view.draw()
  return view
end
local BOARD = {
  { cards = { heading("First"),
    { type = "tile", entity = "media_player.tv", name = "Telly", features = { { type = "media-player-volume-buttons" } } },
    { type = "media-control", entity = "media_player.tv" },
    { type = "tile", entity = "cover.shade", features = { { type = "cover-position-favorite" } } },
    { type = "tile", entity = "binary_sensor.nook" }, { type = "tile", entity = "cover.nook", name = "Nook" },
    { type = "tile", entity = "light.a", name = "Dimmer", features = { { type = "light-brightness" } } }, { type = "markdown", content = "hi" } } },
  { cards = { heading("Second"), { type = "tile", entity = "lock.front", name = "Front", tap_action = ASKS }, { type = "tile", entity = "cover.garage", name = "Garage", tap_action = ASKS },
    { type = "vertical-stack", cards = { { type = "entities", entities = { "switch.plug", { entity = "light.gone" } } } } } } },
  { cards = { heading("Air"), { type = "statistics-graph", title = "Both", entities = {
    { entity = "sensor.office_temp", name = { type = "area" } }, { entity = "sensor.co2", name = { { type = "area" }, { type = "entity" } } } } } } },
}
v = connect_board(BOARD)
before_at = 1
for _, name in ipairs{ "▾ First", "Telly", "⏸ Full media_player.tv", "⬒ Full cover.shade", "· Full binary_sensor.nook", "Nook", "Dimmer", "markdown",
  "▾ Second", "Front", "Garage", "Full switch.plug", "light.gone", "▾ Air", "● Den ", "● Den Air", "Both" } do
  if name:find("⏸") then name = "Full media_player.tv" end
  local at = v.draw():find(name, before_at, true)
  check("dashboard: " .. name .. " is in order", at, v.draw()) before_at = at or before_at
end
check("dashboard: presets are the favourite positions", v.line("Full cover.shade"):find("40%% text open ·  1 0%%   2 35%%   3 100%%"), v.line("Full cover.shade"))
check("dashboard: a sensor has Home Assistant's text", v.line("binary_sensor.nook"):find("text on"))
check("dashboard: says what it can't show", v.line("markdown"):find("can't show this card"))
check("dashboard: only reads", #sent == 0)
v.go("First", "Full binary_sensor.nook")
local readings_same = stop_clock() shown = v.draw()
for name in ("enter space left right h l m . n p o b s 1 2 3 4 escape backspace"):gmatch("%S+") do
  v.key(name) v.timers() v.work()
  check("dashboard: " .. name .. " does nothing on a sensor", v.draw() == shown and #sent == 0 and not v.self.cache.message)
end
readings_same()
v.go("First", "Telly") v.key("right") v.timers() v.work()
check("dashboard: two rows for one player don't mix", #sent == 1 and v.line("Telly"):find("45%%") and v.line("Full media_player.tv"):find("▶"), v.draw())
v = connect_board(BOARD) v.go("Second", "Front") v.key("enter") v.work()
check("dashboard: a lock asks", #sent == 0 and v.self.cache.confirm)
local moved = { BOARD[1], { cards = { heading("Second"), { type = "tile", entity = "cover.garage", name = "Garage" } } } }
board = { views = { { sections = moved } } } v.self.cache.dashboard_at = 0 v.self.tick() v.work() v.draw() v.key("y") v.work()
check("dashboard: a question goes when its row does", #sent == 0 and not v.self.cache.confirm)
check("dashboard: follows changes", v.line("Front") == v.line("Front changed") and not v.has("▾ Air") and v.has("Garage"))
v = connect_board(BOARD) v.go("Second", "Garage") v.key("enter") v.work()
check("dashboard: a garage door asks", #sent == 0 and v.self.cache.confirm)
v.key("y") v.work() check("dashboard: and opens after y", #sent == 1 and sent[1]:find("open_cover"))
v = connect_board(BOARD) board = nil v.self.cache.dashboard_at = 0 v.self.tick() v.work()
check("dashboard: stays when it can't be read later", v.has("Telly") and not v.has("offline"))
v = live{ url = "http://ha.test:8123", dashboard = "nope" } v.draw(110, 30) v.work() check("dashboard: says when there is none", v.has("no dashboard called nope"))
v = live{ url = "http://ha.test:8123", dashboard = "a/b" } v.draw(110, 30) check("dashboard: refuses a bad name", v.has("dashboard must look like"))

-- What each card says and does, as in Home Assistant.
do
  local CARDS = { { cards = {
    { type = "heading", heading = "Top", badges = { { type = "entity", entity = "sensor.shade_battery" }, { entity = "binary_sensor.nook", name = "Nook battery" },
      { type = "entity", entity = "sensor.nope" }, { type = "button" } } },
    { type = "tile", entity = "cover.shade", name = "Shade", features = { { type = "cover-position-favorite" } } },
    { type = "tile", entity = "cover.garage", name = "Garage" }, { type = "tile", entity = "light.a", name = "Bright" },
    { type = "tile", entity = "light.dim", name = "Slide", features = { { type = "light-brightness" } } },
    { type = "tile", entity = "switch.plug", name = "Quiet", hide_state = true }, { type = "tile", entity = "switch.plug", name = "Ago", state_content = { "state", "last_changed" } },
    { type = "tile", entity = "media_player.tv", name = "Buttons", features = { { type = "media-player-volume-buttons", step = 10 } } },
    { type = "media-control", entity = "media_player.song", name = "Song" },
    { type = "heading", heading = "Lower", heading_style = "subtitle" }, { type = "tile", entity = "media_player.tv", name = "Plain" },
    { type = "history-graph", hours_to_show = 48, entities = { { entity = "sensor.office_temp", name = "Warm" }, { entity = "sensor.co2", name = "Gas" } } },
    { type = "heading", heading = "Mean" }, { type = "statistics-graph", days_to_show = 7, stat_types = { "mean" }, entities = { "sensor.office_temp" } },
  } } }
  local function open_cards()
    local before = reset
    reset = function()
      before()
      items[#items + 1] = item("media_player.song", "playing", { volume = 0.4, features = 150071, title = "Tune", artist = "Band", type = "tvshow", series = "Show",
        season = 2, episode = 3, duration = 200, position = 50, age = 0, source = "Phone" })
      for _, it in ipairs(items) do
        it.changed = os.time() - 300
        if it.id == "cover.shade" then it.attributes = { current_position = 40 } end
        if it.id == "cover.garage" then it.attributes = { current_position = 0 } end
        if it.id == "light.a" then it.attributes = { brightness = 158 } end
        if it.id == "sensor.shade_battery" or it.id == "binary_sensor.nook" then it.class = "battery" end
      end
    end
    local view = connect_board(CARDS)
    reset = before
    return view
  end
  local w = open_cards()
  check("cards: badges are next to the heading", w.line("▾ Top"):find("Full sensor.shade_battery text 9") and w.line("▾ Top"):find("Nook battery text on"), w.line("▾ Top"))
  check("cards: a cover says its position", w.line("Shade "):find("40%% text open ·  1 0%%"), w.line("Shade "))
  check("cards: but not 0", w.line("Garage"):find("text closed +$"), w.line("Garage"))
  check("cards: a light says its brightness, and has no buttons without that feature", w.line("Bright"):find("62%% +$"), w.line("Bright"))
  check("cards: a hidden state is left out", w.line("Quiet"):find("Quiet +$"), w.line("Quiet"))
  check("cards: other text", w.line("Ago"):find("text on · 5 minutes ago"), w.line("Ago"))
  check("cards: volume buttons", w.line("Buttons"):find("Buttons +40%%   text playing"), w.line("Buttons"))
  check("cards: a tile without controls only says its state", w.line("Plain"):find("· Plain +text playing"), w.line("Plain"))
  check("cards: a media card has no volume line", w.line("▶ Song"):find("Tune · Show S2E3") and not w.has("Playing on"), w.line("▶ Song"))
  w.go("Top", "Song") check("cards: the footer says the speaker", w.has("(Phone)") and w.has("left, right volume  "))
  local _, times = w.draw():gsub("volume 40%%", "") check("cards: a media card says its volume once, after the time", times == 1 and w.has("3:20  volume 40%"), w.draw())
  w.draw(50, 40) check("cards: a narrow media card still says it", w.has("40%"), w.draw()) w.draw(110, 60)
  check("cards: a second heading is its own section", w.line("▾ Lower") ~= "" and w.line("▾ Mean") ~= "")
  check("cards: a history graph has a chart for each unit", w.has("\n      °C ") and w.has("─ ppm ") and w.has("-48h") and not w.has("split"))
  local _, across = w.draw():gsub("\n    ─", "") check("cards: only lines across between charts, not under the rows", across == 1, w.draw())
  check("cards: one empty line above a graph without a title", w.draw():find("Mean[^\n]*\n[^\n┤]*●[^\n]*\n +\n[^\n]*┤"), w.draw())
  check("cards: a statistics graph covers its days with averages", w.has("-7d") and asked.statistics.period == "hour" and asked.statistics.types[1] == "mean")
  w.go("Lower", "Warm") local was = w.draw() w.key("s") check("cards: s does nothing without a choice", w.draw() == was)
  sent, bodies = {}, {} w.go("Top", "Buttons") w.key("right") w.timers() w.work()
  check("cards: right uses the button's step", #sent == 1 and bodies[1]:find('"volume_level":0.5[,}]'), bodies[1])
  w = open_cards() sent, bodies = {}, {} w.click("40%", "Buttons") w.timers() w.work()
  check("cards: a click on the level only moves the focus", #sent == 0 and w.focus():find("Buttons"), w.focus())
  w.key("left") w.timers() w.work() check("cards: left lowers it", #sent == 1 and bodies[1]:find('"volume_level":0.3'), bodies[1])
  w = open_cards() sent, bodies = {}, {} w.go("Top", "Slide") for _ = 1, 30 do w.key("left") end w.timers() w.work()
  check("cards: holding left sends one command, which turns it off", #sent == 1 and sent[1]:find("light/turn_off") and not bodies[1]:find("brightness") and w.line("Slide"):find("○"), table.concat(sent, ","))
  sent, bodies = {}, {} w.key("left") w.timers() w.work() check("cards: left sends nothing when it's off", #sent == 0)
  w.key("right") w.timers() w.work() check("cards: right turns it on at the first step", #sent == 1 and sent[1]:find("light/turn_on") and bodies[1]:find('"brightness_pct":5[,}]'), bodies[1])
  w = open_cards() sent, bodies = {}, {} w.go("Top", "Slide") for _ = 1, 30 do w.key("left") end w.key("right") w.timers() w.work()
  check("cards: going back up before it's sent leaves it on", #sent == 1 and sent[1]:find("light/turn_on"), table.concat(sent, ","))
  w = open_cards() sent, bodies = {}, {} w.go("Top", "Quiet") w.key("enter") check("cards: a hidden state shows a change on its circle", w.line("Quiet"):find("○"))
  w = open_cards() sent, bodies = {}, {}
  local bar for _, area in ipairs(w.self.cache.hits) do if area.width > 5 and w.lines[area.y]:find("3:20", 1, true) and area.width < 30 then bar = area end end
  w.self.cache.hits = { bar }  live_def.on.mouse(w.self, { kind = "press", button = "left", x = bar.x, y = bar.y }) w.timers() w.work()
  check("cards: a click on the time moves there", #sent == 1 and sent[1]:find("media_seek") and bodies[1]:find('"seek_position":0[,}]'), bodies[1])
  for _, width in ipairs{ 44, 60, 80 } do for _, height in ipairs{ 8, 20, 70 } do w.draw(width, height) for _ = 1, 25 do w.key("down") end end end
  w.draw(60, 60) w.go("Top") check("cards: badges shorten when there is no room", w.line("▾ Top"):find("▾ Top"), w.line("▾ Top"))
end
-- Conditions, against the rules in Home Assistant's frontend.
do
  local env = setmetatable({}, { __index = _G })
  function env.require(name) return setfenv(assert(loadfile(ROOT .. "/rex-ha/" .. name:match("%w+$") .. ".lua")), env)() end
  local rules = env.require("rex-ha.conditions")
  local noon = os.time{ year = 2026, month = 12, day = 28, hour = 12, min = 0, sec = 0 } -- a Monday
  local remote = { condition = "template", value_template = "{{ x }}" }
  local about = {
    user = "me1", person = "person.me", columns = 100, now = noon, answers = {},
    items = {
      ["light.a"] = { state = "on", attributes = { effect = "rain", big = true } }, ["light.b"] = { state = "on" }, ["light.c"] = { state = "off" },
      ["sensor.t"] = { state = "21.5" }, ["sensor.max"] = { state = "20" }, ["sensor.dead"] = { state = "unavailable" },
      ["person.me"] = { state = "home", attributes = { in_zones = { "zone.home" } } },
    },
  }
  local function state(id, value, more) more = more or {} more.condition, more.entity, more.state = "state", id, value return more end
  local on, off = state("light.a", "on"), state("light.a", "off")
  local function numeric(above, below, id) return { condition = "numeric_state", entity = id or "sensor.t", above = above, below = below } end
  local function screen(query) return { condition = "screen", media_query = query } end
  local function time(after, before, days) return { condition = "time", after = after, before = before, weekdays = days } end
  local function all(kind, ...) return { condition = kind, conditions = { ... } } end
  for name, case in pairs{
    ["no conditions"] = { {}, true }, ["state"] = { { on }, true }, ["another state"] = { { off }, false }, ["all must be true"] = { { on, off }, false },
    ["a list of states"] = { { state("light.a", { "off", "on" }) }, true }, ["state_not"] = { { state("light.a", nil, { state_not = "off" }) }, true },
    ["a list of state_not"] = { { state("light.a", nil, { state_not = { "off", "on" } }) }, false }, ["no state"] = { { state("light.a") }, false },
    ["the old form"] = { { { entity = "light.a", state = "on" } }, true }, ["an attribute"] = { { state("light.a", "rain", { attribute = "effect" }) }, true },
    ["a yes or no attribute"] = { { state("light.a", "true", { attribute = "big" }) }, true }, ["no such attribute"] = { { state("light.a", "unknown", { attribute = "no" }) }, true },
    ["another entity's state"] = { { state("light.a", "light.b") }, true }, ["another entity's other state"] = { { state("light.a", "light.c") }, false },
    ["no such entity"] = { { state("light.gone", nil, { state_not = "on" }) }, false }, ["not no such entity"] = { { all("not", state("light.gone", "on")) }, false },
    ["above"] = { { numeric(21) }, true }, ["above is not equal"] = { { numeric(21.5) }, false }, ["below"] = { { numeric(nil, "22") }, true },
    ["between"] = { { numeric(22, 25) }, false }, ["above an entity"] = { { numeric("sensor.max") }, true }, ["below an entity"] = { { numeric(nil, "sensor.max") }, false },
    ["not a number"] = { { numeric(1, nil, "sensor.dead") }, false },
    ["or"] = { { all("or", off, on) }, true }, ["or with none"] = { { all("or", off) }, false }, ["and"] = { { all("and", on, off) }, false },
    ["not"] = { { all("not", off) }, true }, ["not is not all"] = { { all("not", on, off) }, true }, ["not both"] = { { all("not", on, on) }, false },
    ["one that is switched off"] = { { on, state("light.a", "off", { enabled = false }) }, true },
    ["unknown hides"] = { { remote }, false }, ["not unknown hides"] = { { all("not", remote) }, false }, ["unknown or true"] = { { all("or", remote, on) }, true },
    ["user"] = { { { condition = "user", users = { "you2", "me1" } } }, true }, ["another user"] = { { { condition = "user", users = { "you2" } } }, false },
    ["narrow"] = { { screen("(max-width: 767px)") }, false }, ["wide enough"] = { { screen("(min-width: 768px) and (max-width: 1023px)") }, true },
    ["one of two widths"] = { { screen("(max-width: 500px), (min-width: 700px)") }, true }, ["another query"] = { { screen("(hover: hover)") }, false },
    ["after"] = { { time("11:00") }, true }, ["after, exactly"] = { { time("12:00:00") }, true }, ["before"] = { { time(nil, "11:59") }, false },
    ["past midnight"] = { { time("22:00", "12:30") }, true }, ["not past midnight"] = { { time("22:00", "06:00") }, false },
    ["weekday"] = { { time(nil, nil, { "mon" }) }, true }, ["another weekday"] = { { time("08:00", nil, { "sat", "sun" }) }, false },
    ["one column"] = { { { condition = "view_columns", max = 1 } }, true }, ["two columns"] = { { { condition = "view_columns", min = 2 } }, false },
    ["at home"] = { { { condition = "location", locations = { "home" } } }, true }, ["away"] = { { { condition = "location", away = true } }, false },
    ["in a zone"] = { { { condition = "location", target = { entity_id = "zone.home" } } }, true },
    ["a zone by its area"] = { { { condition = "location", target = { area_id = "a" } } }, false },
  } do check("condition: " .. name, rules.met(case[1], about) == case[2]) end
  check("condition: the card's own entity", rules.met({ { condition = "state", state = "on" } }, about, "light.a") and not rules.met({ { condition = "state", state = "on" } }, about, "light.c"))
  about.answers[remote] = true check("condition: Home Assistant's answer", rules.met({ remote }, about) and not rules.met({ all("not", remote) }, about))
end

-- Where lines of a graph meet.
do
  local env = setmetatable({}, { __index = _G })
  function env.require(name) return setfenv(assert(loadfile(ROOT .. "/rex-ha/" .. name:match("%w+$") .. ".lua")), env)() end
  local lines = env.require("rex-ha.graph")
  -- Four dots high and three cells wide: one line along the top, and one that is only in the middle cell.
  local flat, middle = { 3, 3, 3, 3, 3, 3 }, { false, false, 0, 0, false, false }
  local function drawn(alone, ...)
    local canvas, out = lines.new_canvas(3, 1, "grey"), {}
    for i, values in ipairs{ ... } do lines.plot(canvas, values, 0, 3, "line " .. i, alone and i == select("#", ...)) end
    for i, piece in ipairs(lines.pieces(canvas)) do out[i] = piece.look .. " " .. piece.text end
    return table.concat(out, ", ")
  end
  local both, all = drawn(false, flat, middle), nil
  check("graph: a shared character is grey and has both lines", both == "line 1 ⠉, grey ⣉, line 1 ⠉", both)
  all = drawn(true, flat, middle) check("graph: the selected line is alone in its characters", all == "line 1 ⠉, line 2 ⣀, line 1 ⠉", all)
  all = drawn(true, middle, flat) check("graph: also when it goes through all of them", all == "line 2 ⠉⠉⠉", all)
  all = drawn(false, flat, flat) check("graph: lines on top of each other are shared", all == "grey ⠉⠉⠉", all)
  all = drawn(false, { 3, 0, 3, 0, 3, 0 }) check("graph: one line is never shared", all:find("^line 1 ") and not all:find("grey"), all)
end

-- What comes before the presets on a dashboard's card.
do
  local function shade(more, width)
    local card = { type = "tile", entity = "cover.shade", name = "Blind", features = { { type = "cover-position-favorite" } } }
    for name, value in pairs(more) do card[name] = value end
    local w = connect_board{ { cards = { heading("Top"), card } } } w.draw(width or 110, 30)
    return w.line("Blind")
  end
  check("presets: a hidden state has nothing before them", shade{ hide_state = true }:find("Blind +1 0%%   2 35%%   3 100%%"), shade{ hide_state = true })
  check("presets: a card can say something else", shade{ state_content = "state" }:find("Blind +text open ·  1 0%%"), shade{ state_content = "state" })
  check("presets: the word goes first when it's narrow", shade({}, 52):find("40%% ·  1 0%%   2 35%%   3 100%%"), shade({}, 52))
end

-- Tabs and hidden cards.
local function use_items()
  for _, it in ipairs(items) do it.name, it.text, it.names = "Full " .. it.id, "text " .. it.state, { area = "", device = "", entity = "" } end
end
local function item(id) for _, it in ipairs(items) do if it.id == id then return it end end end
local function when(id, value) return { { condition = "state", entity = id, state = value } } end
local function tile(id, name, visibility) return { type = "tile", entity = id, name = name, visibility = visibility, tap_action = id == "lock.front" and ASKS or nil } end
local function poll(w) w.self.tick() w.self.cache.waiting = false live_def.methods.refresh.run(w.self) w.work() w.draw() end
local TABS = {
  { title = "Main", path = "main", sections = {
    { cards = { heading("One"), tile("light.a", "Lamp"), tile("lock.front", "Front", when("light.a", "on")), tile("light.a", "Below") } },
    { cards = { { type = "heading", heading = "Gone", visibility = when("light.a", "nope"), badges = {} }, tile("switch.plug", "Orphan") } },
    { visibility = when("light.a", "nope"), cards = { heading("Never"), tile("switch.plug", "Unseen") } },
    { cards = { heading("Rest"), { type = "conditional", conditions = when("light.a", "off"), card = { type = "vertical-stack", cards = { tile("switch.plug", "Inner") } } },
      { type = "tile", entity = "switch.plug", name = "Off for good", disabled = true }, tile("switch.plug", "Sunny", { { condition = "sun", after = "sunset" } }),
      { type = "entities", entities = { { type = "conditional", conditions = when("light.a", "on"), row = { entity = "switch.plug", name = "Row" } } } } } },
  } },
  { path = "up-stairs", cards = { tile("switch.plug", "Upper") } }, { title = "Sub", subview = true, cards = { tile("switch.plug", "Subbed") } },
  { title = "Theirs", visible = { { user = "you2" } }, cards = { tile("switch.plug", "Private") } },
  { title = "Mine", visible = { { user = "me1" } }, cards = { tile("switch.plug", "Own", when("light.a", "nope")) } },
}
local function open_tabs(width, height)
  reset() use_items() item("light.a").state = "on" asked.answer = nil
  board = { views = TABS }
  local w = live{ url = "http://ha.test:8123", dashboard = "dashboard-home" }
  w.draw(width or 100, height or 40) w.work() w.draw()
  return w
end
v = open_tabs()
check("tabs: a line of tabs", v.lines[2]:find("Main") and v.lines[2]:find("Up stairs") and v.lines[2]:find("Mine"), v.lines[2])
check("tabs: no subviews or other users' tabs", not v.has("Sub") and not v.has("Theirs"), v.lines[2])
check("tabs: only the open one", v.has("Lamp") and not v.has("Upper"))
check("conditions: a card that shows", v.has("Front") and v.has("Row"))
check("conditions: hidden cards and sections", not v.has("Never") and not v.has("Unseen") and not v.has("Inner") and not v.has("Off for good"), v.draw())
check("conditions: without its heading, a card is still there", v.has("Orphan") and not v.has("Gone"))
check("conditions: hidden while Home Assistant's answer isn't known", not v.has("Sunny") and asked.condition.condition == "sun")
asked.answer = true poll(v) check("conditions: Home Assistant says yes", v.has("Sunny"))
asked.answer = false poll(v) check("conditions: Home Assistant says no", not v.has("Sunny"))
v.go("One", "Lamp") v.key("]") v.work()
check("tabs: ] opens the next", v.has("Upper") and not v.has("Lamp") and v.focus():find("▾"), v.draw())
v.key("]") v.work() check("tabs: one where everything is hidden", v.has("Nothing to show here now") and v.has("[ ] tab"), v.draw())
v.key("]") v.work() check("tabs: round to the first, with its focus", v.focus():find("Lamp"), v.focus())
v.key("[") v.work() check("tabs: [ goes back", v.has("Nothing to show here now"))
v.click("Up stairs") v.work() check("tabs: a click opens one", v.has("Upper"))
check("tabs: kept in the block's state", v.self.state.tab == "tab:up-stairs")
check("tabs: in the status", live_def.methods.status.run(v.self).tab == "Up stairs")
check("tabs: only reads", #sent == 0)
v = open_tabs() v.go("One", "Front") v.key("enter") check("conditions: a lock asks", v.self.cache.confirm)
v.key("]") check("tabs: don't change during a question", v.has("Lamp"))
item("light.a").state = "off" poll(v)
check("conditions: the question goes with its card", not v.self.cache.confirm and not v.has("🔒 Front") and #sent == 0, v.draw())
check("conditions: the focus goes to a title, not another device", v.focus():find("▾ One"), v.focus())
check("conditions: a conditional card shows", v.has("Inner") and not v.has("Row"))
v.key("y", "enter") v.work() check("conditions: nothing is sent", #sent == 0)
files = {} v = open_tabs() v.go("One", "Below") item("light.a").state = "off" poll(v) check("conditions: the focus stays on its row", v.focus():find("Below"), v.focus())
for _, width in ipairs{ 44, 45, 60 } do for _, height in ipairs{ 8, 9, 20 } do
  v = open_tabs(width, height) for _ = 1, 4 do v.key("]") v.work() v.draw(width, height) end
end end
local many = {} for i = 1, 12 do many[i] = { title = "Long tab " .. i, cards = { tile("switch.plug", "Plug " .. i) } } end
local old = TABS TABS = many v = open_tabs(50, 20)
check("tabs: more to the right", v.lines[2]:find("›") and not v.lines[2]:find("‹"), v.lines[2])
for i = 2, 12 do v.key("]") v.work() check("tabs: the open one is on the screen " .. i, v.lines[2]:find("Long tab " .. i, 1, true) and v.has("Plug " .. i), v.lines[2]) end
check("tabs: more to the left", v.lines[2]:find("‹") and not v.lines[2]:find("›"), v.lines[2])
TABS = { { cards = { tile("switch.plug", "Only") } } } v = open_tabs()
check("tabs: one view has no tab line", v.lines[2]:find("▾ Home") and not v.has("[ ] tab"), v.lines[2])
local same = v.draw() v.key("]", "[") check("tabs: and the keys do nothing", v.draw() == same)
TABS = old

-- Cards that are hidden in the block.
do
  local FILE = "/home/.config/rex-ha/settings.json"
  local function views(more, name)
    local cards = { heading(name or "Tales"), { type = "media-control", entity = "media_player.tv", name = "Player" },
      { type = "tile", entity = "media_player.tv", name = "Volume", features = { { type = "media-player-volume-buttons" } } },
      tile("lock.front", "Front"), tile("light.a", "Lamp") }
    if more then table.insert(cards, 2, more) end
    return { { title = "Main", cards = cards }, { title = "Air", cards = { heading("Air"), { type = "history-graph", title = "Degrees", entities = { "sensor.office_temp" } }, tile("light.a", "Other lamp") } } }
  end
  local function open(more, name) TABS = views(more, name) return open_tabs() end
  local function press(w, ...) w.key(...) w.work() w.draw() end
  files = {} v = open()
  check("hide: no note before anything is hidden", not v.has("hidden") and not v.line("▾ Tales"):find("x "))
  v.go("Tales", "Volume") check("hide: the footer says how", v.has("x hide"))
  press(v, "x")
  check("hide: the card is gone", not v.has("40%   text playing") and v.has("Player") and v.has("Front"), v.draw())
  check("hide: the section says so", v.line("▾ Tales"):find("▾ Tales (1 hidden)", 1, true), v.line("▾ Tales"))
  check("hide: the focus goes to the section", v.focus():find("▾ Tales") and v.has("x show hidden"), v.focus())
  check("hide: saved without the token", files[FILE] and files[FILE]:find("Volume") and not files[FILE]:find("SECRET"), files[FILE])
  v = open() check("hide: a new block hides it too", not v.has("40%   text playing") and v.has("(1 hidden)"), v.draw())
  local second = live{ url = "http://ha.test:8123", dashboard = "other" } second.draw(100, 40) second.work()
  check("hide: another dashboard has its own", second.has("40%   text playing") and not second.has("hidden"), second.draw())
  v.go("Tales") press(v, "x") check("hide: x on the section shows it", v.has("40%   text playing") and v.has("(showing 1 hidden)") and v.line("Volume"):find("×"), v.draw())
  v.go("Tales", "Volume") check("hide: and says how to get it back", v.has("x unhide"))
  v.go("Tales") press(v, "x") check("hide: x again puts it away", not v.has("40%   text playing") and v.has("(1 hidden)"))
  v.click("(1 hidden)") check("hide: a click does the same", v.has("40%   text playing"))
  v.go("Tales", "Volume") press(v, "x") check("hide: unhide", v.has("40%   text playing") and not v.has("hidden)") and v.focus():find("Volume"), v.focus())
  v = open() check("hide: and that lasts", v.has("40%   text playing") and not v.has("hidden)"))
  -- The right card, whatever changes around it.
  v.go("Tales", "Volume") press(v, "x")
  v = open(tile("lock.front", "New lock")) check("hide: a new card above changes nothing", v.has("New lock") and v.has("Front") and v.has("Lamp") and v.has("Player") and not v.has("40%   text playing") and v.has("(1 hidden)"), v.draw())
  v = open({ type = "tile", entity = "switch.plug", name = "Volume" }) check("hide: another device with that name still shows", v.line("Volume") ~= "" and not v.has("40%   text playing"), v.draw())
  v = open(nil, "Renamed") check("hide: in a renamed section it shows again", v.has("40%   text playing") and not v.has("hidden)"))
  check("prune: the old name is forgotten", not files[FILE]:find("tales:"), files[FILE])
  v.go("Renamed", "Volume") press(v, "x") v.go("Renamed", "Lamp") press(v, "x")
  local function reread() v.self.cache.dashboard_at = nil poll(v) end
  local function change(run) board = real.json.decode(real.json.encode(board)) run(board.views[1].cards) reread() end
  local before = files[FILE] reread() check("prune: nothing changes while the cards are there", files[FILE] == before)
  local good = board board = nil reread() check("prune: a dashboard that can't be read keeps the list", files[FILE] == before)
  board = { views = {} } reread() check("prune: an empty one too", files[FILE] == before)
  board = good change(function(cards) cards[5].visibility = when("light.a", "nope") end)
  check("prune: a card that a condition hides stays", files[FILE] == before and not v.has("Lamp"), files[FILE])
  change(function() board.views[1].visible = { { user = "you2" } } end) check("prune: a tab for others stays", files[FILE] == before, files[FILE])
  change(function() board.views[1].visible = nil end)
  files[FILE] = files[FILE]:gsub('"hidden":{', '"hidden":{"http://other.test other":{"section:a:card:toggle:light.z":"Z"},') 
  change(function(cards) table.remove(cards, 3) end)
  check("prune: a removed card is forgotten", not files[FILE]:find("card:volume") and files[FILE]:find("light.a"), files[FILE])
  check("prune: other dashboards stay", files[FILE]:find("light.z"), files[FILE])
  change(function(cards) local lamp = table.remove(cards, 4) lamp.visibility = nil table.insert(board.views[2].cards, 1, heading("New home")) table.insert(board.views[2].cards, 2, lamp) end)
  check("prune: a moved card is forgotten", not files[FILE]:find("light.a") and files[FILE]:find("light.z"), files[FILE])
  v.key("]") v.work() check("prune: and shows in its new section", v.has("▾ New home") and v.has("● Lamp") and not v.has("hidden)"), v.draw())
  -- Every block follows.
  files = {} v = open() local w = live{ url = "http://ha.test:8123", dashboard = "dashboard-home" } w.draw(100, 40) w.work() w.draw()
  w.go("Tales", "Front") w.key("enter") check("hide: a question is open in another block", w.self.cache.confirm)
  v.go("Tales", "Front") press(v, "x") w.draw() check("hide: it goes with its card", not w.self.cache.confirm and w.has("(1 hidden)") and #sent == 0, w.draw())
  v.key("x") v.go("Tales", "Front") v.key("enter") check("hide: a hidden lock still asks", v.self.cache.confirm and #sent == 0)
  press(v, "x") check("hide: x does nothing during a question", v.self.cache.confirm and v.line("Front"):find("×"))
  v.key("escape")
  -- Graphs can't be hidden, but one that was can come back. And a section with nothing left.
  files = {} v = open() v.key("]") v.work() v.go("Air", "Full sensor.office_temp")
  check("hide: a graph's line has no hint for it", not v.has("x hide") and not v.has("x unhide"), v.draw())
  press(v, "x") check("hide: x does nothing on a graph's line", v.has("┤") and not v.has("hidden)") and next(files) == nil, v.draw())
  v.go("Air", "Other lamp") press(v, "x")
  local graph for _, room in ipairs(v.self.cache.rooms) do if room.graph then graph = room.graph.key end end
  files[FILE] = files[FILE]:gsub('"section:air:card', '"' .. graph .. '":"Degrees","section:air:card') v.self.cache.dashboard_at = nil poll(v)
  check("hide: everything in a section", v.has("▾ Air (2 hidden)") and not v.has("Other lamp") and not v.has("┤"), v.draw())
  v.go("Air") press(v, "x") check("hide: and a graph comes back", v.has("┤") and v.has("Other lamp"), v.draw())
  press(v, "enter") check("hide: a closed section doesn't count them", v.has("▸ Air") and not v.has("hidden)"), v.draw())
  press(v, "enter", "x") v.go("Air", "Full sensor.office_temp") check("hide: a hidden graph says how to get it back", v.has("x unhide graph"), v.draw())
  press(v, "x") check("hide: and does", v.has("┤") and v.has("(showing 1 hidden)") and not files[FILE]:find(":graph:"), files[FILE])
  -- A battery's row, when the device's own row has it too.
  local function shades(low, more)
    files = more or {}
    TABS = { { title = "Main", cards = { heading("Office"), { type = "tile", entity = "cover.shade", name = "Blind", features = { { type = "cover-position-favorite" } } },
        tile("cover.nook", "Bath"), tile("binary_sensor.blind_batt", "Something else"), tile("binary_sensor.nook", "Tub"), tile("sensor.lone", "Lone") } },
      { title = "Air", cards = { heading("There"), tile("binary_sensor.blind_batt", "Far away") } } }
    local w = open_tabs()
    items[#items + 1] = { id = "binary_sensor.blind_batt", domain = "binary_sensor", state = low and "on" or "off", class = "battery", text = low and "Low" or "Normal" }
    items[#items + 1] = { id = "sensor.lone", domain = "sensor", state = "55", class = "battery", text = "55%" }
    item("binary_sensor.nook").class, item("binary_sensor.nook").state = "battery", "off"
    item("cover.shade").battery = { id = "binary_sensor.blind_batt", domain = "binary_sensor", state = low and "on" or "off" }
    item("cover.nook").battery = { id = "binary_sensor.nook", domain = "binary_sensor", state = "off" }
    poll(w)
    return w
  end
  v = shades(false)
  check("battery: its row goes, whatever its name is", not v.has("Something else") and not v.has("Tub") and v.has("▾ Office (2 hidden)"), v.draw())
  check("battery: one without a device stays", v.has("Lone") and v.has("55%"))
  check("battery: nothing to say when it's fine", not v.has("batt"), v.draw())
  check("battery: nothing is saved for that", next(files) == nil)
  v.key("]") v.work() check("battery: its row stays on another tab", v.has("Far away") and not v.has("hidden)"), v.draw()) v.key("[") v.work()
  v = shades(true) check("battery: the shade says it's low", v.line("Blind"):find("batt low") and not v.line("Bath"):find("batt"), v.line("Blind"))
  for _, width in ipairs{ 44, 50, 60, 80 } do v.draw(width, 40) check("battery: low fits in " .. width, v.line("Blind"):find("batt low"), v.line("Blind")) end v.draw(100, 40)
  v.go("Office") v.key("enter") check("battery: a closed section says it's low", v.line("▸ Office"):find("Blind batt low"), v.line("▸ Office"))
  v.key("enter", "x") check("battery: x on the section shows the rows", v.has("Something else") and v.line("Something else"):find("×"), v.draw())
  v.go("Office", "Something else") press(v, "x") v.go("Office") press(v, "x")
  check("battery: a row that someone wants stays", v.has("Something else") and v.has("(1 hidden)") and files[FILE]:find('"shown":{"', 1, true), files[FILE])
  local kept = files v = shades(true, kept) check("battery: also in a new block", v.has("Something else") and v.has("(1 hidden)"), v.draw())
  v.go("Office", "Something else") press(v, "x") check("battery: and x lets it go again", not v.has("Something else") and v.has("(2 hidden)") and not files[FILE]:find("blind_batt"), files[FILE])
  v.go("Office", "Blind") press(v, "x") check("battery: it comes back when the shade's row is hidden", v.has("Something else") and v.has("(2 hidden)") and not v.has(" Blind "), v.draw())
  v = shades(false) item("cover.shade").battery.state = "unavailable" poll(v) check("battery: and when its state isn't known", v.has("Something else") and v.has("(1 hidden)"), v.draw())
  item("cover.shade").battery = nil poll(v) check("battery: and without a sure match", v.has("Something else"))
  item("cover.shade").battery = { id = "binary_sensor.blind_batt", domain = "sensor", state = "64" } poll(v)
  check("battery: a percentage is always there", v.line("Blind"):find("batt 64%%") and not v.has("Something else"), v.line("Blind"))
  -- A dashboard that can't be read any more waits its turn, and the block goes on with the one it has.
  v = shades(false) board = nil local read = #asked v.self.cache.dashboard_at = os.time() - 61
  for _ = 1, 2 do v.self.tick() v.work() v.draw() end
  check("dashboard: one that fails isn't read again on every poll", #asked == read + 4 and v.has("Blind"), #asked - read)
  v.key("r") v.work() check("dashboard: r reads it again", #asked == read + 8 and v.has("Blind"), #asked - read)
  -- Things in a card that aren't an entity.
  TABS = { { title = "Main", cards = { { type = "history-graph", entities = { 5, "sensor.office_temp" } }, { type = "entities", entities = { 7, "light.a" } } } } }
  v = open_tabs() check("dashboard: skips what isn't an entity", v.has("┤") and v.has("Full light.a"), v.draw())
  -- Without the option, it's the dashboard that Home Assistant opens.
  local function opened(user, system, boards, option)
    reset() use_items() asked.user, asked.system, asked.boards = user, system, {}
    for name, title in pairs(boards) do
      asked.boards[name] = title == "made" and { strategy = { type = "home" } } or { views = { { title = title, cards = { heading(title), tile("light.a", "Lamp") } } } }
    end
    files = {} local w = live{ url = "http://ha.test:8123", dashboard = option } w.draw(100, 40) w.work() w.draw() return w
  end
  local all = { mine = "Mine", theirs = "Theirs", ["second-one"] = "Second", lovelace = "Overview", auto = "made" }
  v = opened("mine", "theirs", all) check("default: the user's own", v.has("▾ Mine"), v.draw())
  v.go("Mine", "Lamp") press(v, "x") check("default: hidden cards belong to it by name", files[FILE]:find("http://ha.test:8123 mine", 1, true), files[FILE])
  local kept_mine = files v = live{ url = "http://ha.test:8123", dashboard = "mine" } v.draw(100, 40) v.work() check("default: also when the option names it", v.has("(1 hidden)"), v.draw())
  files = kept_mine v = opened(nil, "theirs", all) check("default: or everyone's", v.has("▾ Theirs"), v.draw())
  v = opened("mine", "theirs", all, "second-one") check("default: the option wins", v.has("▾ Second"), v.draw())
  v = opened(nil, "lovelace", all) check("default: Overview has no name", v.has("▾ Overview") and asked.name == "lovelace", v.draw())
  v = opened(nil, "auto", all) check("default: not a page that Home Assistant makes itself", v.has("▾ Overview"), v.draw())
  v = opened(nil, nil, { ["second-one"] = "Second" }) check("default: the first that can be read", v.has("▾ Second"), v.draw())
  v = opened(nil, nil, {}) check("default: says when there is none", v.has("No dashboard with cards"), v.draw())
  v = opened(nil, nil, all, "auto") check("default: says why it can't show one", v.has("Home Assistant makes auto itself"), v.draw())
  v = opened("mine", nil, all)
  check("title: the dashboard's name", v.lines[1]:find("^ Mine too +$"), v.lines[1])
  check("title: Overview, which can be missing from the list", opened(nil, "lovelace", all).lines[1]:find("^ Overview +$"))
  check("title: the address without a name", opened("theirs", nil, all).lines[1]:find("^ theirs +$"))
  check("title: rex-ha when no dashboard was read", opened(nil, nil, {}).lines[1]:find("^ rex%-ha offline: "))
  asked.title = ("Long name "):rep(20) v = opened("dashboard-home", nil, { ["dashboard-home"] = "Any" })
  v.draw(44, 12) check("title: a long one is cut off", v.lines[1]:find("^ Long name Lon…"), v.lines[1]) asked.title = "Renamed"
  v.self.cache.dashboard_at = 0 v.self.tick() v.work() v.draw(100, 40) check("title: follows a new name", v.lines[1]:find("^ Renamed +$"), v.lines[1]) asked.title = nil
  asked.user, asked.system, asked.boards = nil, nil, nil files = {}
  -- Without an address it's the demo, which has nothing to hide.
  local demo = live{ dashboard = "dashboard-home" } files = {} demo.draw(100, 60) demo.go("Entrance") demo.key("down") press(demo, "x")
  check("hide: not in the demo", demo.has("demo data") and not demo.has("x hide") and not demo.has("hidden)") and next(files) == nil, demo.draw())
  -- When the file is broken or can't be written.
  files = { [FILE] = "{ broken" } v = open() check("hide: a broken file is reported", v.has("Can't read") and v.has("40%   text playing"), v.draw())
  v.go("Tales", "Volume") press(v, "x") check("hide: and never replaced", files[FILE] == "{ broken" and v.has("This won't last") and not v.has("40%   text playing"), v.draw())
  files, read_only = {}, true v = open() v.go("Tales", "Volume") press(v, "x") check("hide: says when it can't save", v.has("This won't last") and not v.has("40%   text playing"), v.draw())
  read_only = false files = { [FILE] = '{"later":{"a":1},"hidden":{}}' } v = open() v.go("Tales", "Volume") press(v, "x")
  check("hide: keeps what else is in the file", files[FILE]:find('"later"') and files[FILE]:find("Volume"), files[FILE])
  check("hide: only reads Home Assistant", #sent == 0)
  files = {} v = live{ demo = true } v.draw(100, 40) v.work() local was = v.draw() v.key("down", "x") v.key("up") check("hide: not in the demo", v.draw() == was and next(files) == nil)
  for _, width in ipairs{ 44, 60 } do
    files = {} TABS = views(nil, "A section with quite a long name") v = open_tabs(width, 20) v.go("A section with quite a long name", "Volume") press(v, "x")
    check("hide: fits in " .. width, v.has("hidden)"), v.draw(width, 20))
  end
  files = {} TABS = old
end

local READS = {
  ["auth/current_user"] = true, get_config = true, test_condition = true, ["lovelace/config"] = true, ["lovelace/dashboards/list"] = true, ["config/entity_registry/get_entries"] = true,
  ["recorder/statistics_during_period"] = true, ["recorder/statistic_during_period"] = true, ["frontend/get_user_data"] = true, ["frontend/get_system_data"] = true,
}
local other = "" for _, kind in ipairs(asked) do if not READS[kind] then other = other .. " " .. kind end end
check("dashboard: only commands that read", other == "" and #asked > 0, other)

local leak = real.json.encode(live_def.methods.status.run(v.self)) .. v.draw() .. table.concat(trace.log, " ")
  .. real.json.encode(v.self.state) .. real.json.encode(v.self.options)
local in_args, in_stdin = false, false
for _, run in ipairs(trace.exec) do
  if table.concat(run.argv, " "):find("SECRET") then in_args = true end
  if run.stdin:find("SECRET") then in_stdin = true end
end
check("token: never shown, logged or saved", not leak:find("SECRET"))
check("token: never in a command line", not in_args and in_stdin)

for _, bad in ipairs{ "ha.test", "file:///etc/passwd", 'http://x"\nurl = "http://evil', "http://me:pw@ha.test" } do
  local count = #trace.exec
  local view = live{ url = bad } view.draw(100, 34) view.work()
  check("bad url is refused: " .. bad:sub(1, 12), #trace.exec == count and view.has("url must look like"))
end

do -- The filter with hidden cards and new readings.
  reset() board = HOUSE files = {} local w = live(OPTIONS) w.draw(110, 60) w.work() w.go("Office", "Dim") w.key("x") w.work()
  w.key("/", "d", "i", "m") check("filter: hidden cards don't match", #w.self.cache.rows == 0, w.draw())
  w.key("ctrl+c", "/", "p", "l", "u", "g", "down") w.self.cache.waiting = false w.self.tick() w.work()
  check("filter: stays when Home Assistant is read again", w.focus():find("Plug") and #w.self.cache.rows == 1, w.draw())
  w.key("x") w.work() w.draw() check("filter: a result that gets hidden gives the focus to the line", w.self.cache.filter.line and w.has("no matches"), w.draw())
  w.key("ctrl+c", "/", "o", "f", "f", "i", "down", "x") check("filter: a section can show its hidden cards", w.has("showing 2 hidden") and w.has("Plug"), w.draw())
  w.key("ctrl+c") files = {} w = live(OPTIONS) w.draw(110, 60) w.work()
  w.key("/", "u", "n", "a", "v", "a") check("filter: finds what is unavailable", w.has("unavailable") and #w.self.cache.rows == 1, w.draw()) w.key("ctrl+c")
  w.key("/", "a", "s", "s", "i", "s") check("filter: but not by the note of a missing one", #w.self.cache.rows == 0, w.draw()) w.key("ctrl+c")
end

do -- The hidden count is only on open sections.
  files = {} reset() board = HOUSE local w = live(OPTIONS) w.draw(110, 60) w.work() w.go("Office", "Dim") w.key("x") w.work() w.go("Office")
  check("hide: an open section has the count", w.line("▾ Office"):find("(1 hidden)", 1, true), w.draw())
  w.key("enter") check("hide: a closed one doesn't", w.has("▸ Office") and not w.has("hidden)"), w.draw())
  w.key("/", "o", "f", "f", "i", "down") check("hide: nor in the filter", w.has("▸ Office") and not w.has("hidden)"), w.draw())
  w.key("enter") check("hide: until it is opened there", w.line("▾ Office"):find("(1 hidden)", 1, true), w.draw())
  w.key("escape", "x") check("hide: x still shows them", w.has("(showing 1 hidden)") and w.has("Dim"), w.draw()) files = {}
end

do -- The action that opens the block, in the user's init.lua.
  local made, split, answer = {}, nil, { { block_id = "new" } }
  local env = setmetatable({ rex = { action = function(action) made[#made + 1] = action end,
    session = { new_split = function(args) split = args return answer[1], answer[2] end }, layout = { block = function(args) return args end } } }, { __index = _G })
  local source = assert(io.open(ROOT .. "/rex-ha/init.lua")):read("*a")
  function env.require(name) return setfenv(assert(loadfile(ROOT .. "/rex-ha/" .. name:match("%w+$") .. ".lua")), env)() end
  env.require("rex-ha.action")("ha") check("open: adds ha, once", #made == 1 and made[1].name == "ha" and made[1].title == "Open Home Assistant")
  local result = made[1].run{ session_id = "s", block_id = "b" }
  check("open: beside the pane, focused", split.session_id == "s" and split.anchor_id == "b" and split.side == "after" and split.focus)
  check("open: returns nothing for rex do to print", result == nil)
  check("open: the block's own name", source:find('name        = "' .. split.layout.flavor .. '"', 1, true), split.layout.flavor)
  split = nil local ok, problem = pcall(made[1].run, {}) check("open: outside Rex, says so", not ok and problem == "Run this in a pane inside Rex." and not split, problem)
  answer = { nil, "no room" } ok, problem = pcall(made[1].run, { session_id = "s" }) check("open: passes on what Rex says", not ok and problem == "no room", problem)
  env.require("rex-ha.action")("home") check("open: another name", #made == 2 and made[2].name == "home")
end

do -- Closed sections, in a new block.
  local FILE = "/home/.config/rex-ha/settings.json"
  files = {} reset() board = HOUSE
  local function new(more, state) local w = live(more or OPTIONS, state) w.draw(110, 60) w.work() w.draw() return w end
  local w, before = new(), new() w.go("Office") w.key("enter") w.go("Hall") w.key("left")
  check("closed: saved", files[FILE]:find('"section:office"') and files[FILE]:find('"section:hall"'), files[FILE])
  check("closed: a block that is open keeps its own", before.has("▾ Office"))
  w = new() check("closed: a new block starts with them", w.has("▸ Office") and w.has("▸ Hall") and w.has("▾ House"), w.draw())
  w = new{ url = "http://ha.test:8123", dashboard = "other" } check("closed: another dashboard has its own", w.has("▾ Office"))
  w = new() w.go("Hall") w.key("enter") w = new() check("closed: opening one is saved too", w.has("▸ Office") and w.has("▾ Hall"), w.draw())
  local saved = files[FILE] w.key("/", "o", "f", "f", "i", "c", "e", "down", "enter", "enter", "enter", "escape")
  check("closed: opening it in the filter isn't", files[FILE] == saved and w.has("▸ Office"), files[FILE])
  w.key("/", "l", "a", "m", "p", "down", "ctrl+g") check("closed: going to a card in it is", not files[FILE]:find("section:office") and w.has("▾ Office"), files[FILE])
  w = new(nil, { collapsed = { ["section:house"] = true } }) check("closed: an older block keeps what it had", w.has("▸ House") and w.has("▾ Office"), w.draw())
  w.go("Office") w.key("enter") w = new(nil, w.self.state) check("closed: a block that comes back does too", w.has("▸ House") and w.has("▸ Office"), w.draw())
  board = { views = { { sections = { { cards = { { type = "heading", heading = "Attic" }, { type = "tile", entity = "light.a" } } } } } } }
  w = new() check("closed: a section that is gone is forgotten", not files[FILE]:find("section:office"), files[FILE]) board = HOUSE
  files = {} read_only = true w = new() w.go("Office") w.key("enter") check("closed: says when it can't save", w.has("This won't last") and w.has("▸ Office"), w.draw())
  read_only = false files = {}
end

-- Confirmations, entity filters and statistics ----------------------------------

do
  local FILE = "/home/.config/rex-ha/settings.json"
  local function tile_of(id) return { type = "tile", entity = id, name = id } end
  local function board_with(...) return connect_board{ { cards = { { type = "heading", heading = "Test" }, ... } } } end
  local function names(w)
    local out = {}
    for _, row in ipairs(w.self.cache.rows) do out[#out + 1] = (row.device or row.series or {}).name end
    return table.concat(out, " ")
  end
  local function poll(w) w.self.cache.waiting = false w.self.tick() w.work() w.draw() end

  local w
  -- What a card says about asking first.
  local function asks(id, asked, more)
    local card = { type = "tile", entity = id, name = "Thing", tap_action = { action = "toggle", confirmation = asked } }
    for k, value in pairs(more or {}) do card[k] = value end
    files = {} local view = board_with(card) view.go("Test", "Thing") sent = {} view.key("enter") view.work()
    return view, view.self.cache.confirm ~= nil and #sent == 0
  end
  local function shown(view, count) view.draw() local out = {} for i = view.height - count + 1, view.height do out[#out + 1] = (view.lines[i]:gsub("^ +", ""):gsub(" +$", "")) end return table.concat(out, "|") end
  local ok
  for _, value in ipairs{ true, "yes", 1 } do w, ok = asks("light.a", value) check("confirmation: asks", ok and shown(w, 2) == "Turn off Thing? It is on.|y  Turn off    n  Cancel", shown(w, 3)) end
  w.key("enter") w.work() check("confirmation: enter isn't an answer", #sent == 0 and w.self.cache.confirm)
  w.key("y") w.timers() w.work() check("confirmation: y is", #sent == 1 and sent[1] == "POST /api/services/light/turn_off", table.concat(sent, ","))
  w = asks("light.a", true) w.key("n") w.timers() w.work() check("confirmation: n cancels", #sent == 0 and not w.self.cache.confirm)
  for _, value in ipairs{ false, "", 0 } do w, ok = asks("light.a", value) check("confirmation: off", not ok and not w.self.cache.confirm) end
  local FULL = { title = "Careful", text = "This opens the garage", confirm_text = "Do it", dismiss_text = "Leave it" }
  w, ok = asks("switch.plug", FULL) check("confirmation: the card's own words", ok and shown(w, 3) == "Careful|This opens the garage|y  Do it    n  Leave it", shown(w, 4))
  w.key("n")
  w = asks("switch.plug", FULL) w.click("Do it") w.timers() w.work() check("confirmation: a click on its button", #sent == 1 and sent[1] == "POST /api/services/switch/turn_off", table.concat(sent, ","))
  w = asks("switch.plug", FULL) w.click("Leave it") w.timers() w.work() check("confirmation: and on the other", #sent == 0 and not w.self.cache.confirm)
  w = asks("light.a", {}) check("confirmation: Home Assistant's own words without any", shown(w, 3) == "Are you sure?|Turn off Thing? It is on.|y  OK    n  Cancel", shown(w, 3))
  w = asks("light.a", { text = "Sure\nabout this?" }) check("confirmation: only a text", shown(w, 3) == "Are you sure?|Sure about this?|y  OK    n  Cancel", shown(w, 3))
  w, ok = asks("light.a", { exemptions = { { user = "me1" } } }) check("confirmation: not for a user who is exempt", not ok)
  w, ok = asks("light.a", { exemptions = { { user = "you2" } } }) check("confirmation: only for that one", ok)
  w, ok = asks("lock.front", { exemptions = { { user = "me1" } } }) check("confirmation: also for a lock", not ok)
  w, ok = asks("lock.front", FULL) check("confirmation: a lock has the card's words too", ok and shown(w, 3):find("^Careful|This opens"), shown(w, 3))
  for id, service in pairs{ ["lock.front"] = "lock/unlock", ["cover.garage"] = "cover/open_cover", ["cover.gate"] = "cover/open_cover", ["alarm_control_panel.on"] = "alarm_control_panel/alarm_disarm" } do
    w, ok = asks(id, nil) check("confirmation: without one, not even " .. id, not ok and #sent == 1 and sent[1] == "POST /api/services/" .. service, table.concat(sent, ","))
    w, ok = asks(id, true) check("confirmation: with one, " .. id, ok) w.key("enter") w.work() check("confirmation: enter isn't an answer for it", #sent == 0)
  end
  w, ok = asks("alarm_control_panel.off", nil) check("confirmation: arming is a choice between two", ok and w.has("h  Arm home") and w.has("a  Arm away"))
  w, ok = asks("cover.blind", FULL) check("confirmation: a blind asks", ok and shown(w, 3):find("^Careful|"), shown(w, 3))
  w.key("y") w.work() check("confirmation: and then moves", #sent == 1 and sent[1]:find("/cover/close_cover"), sent[1])
  w = asks("light.a", nil) w.timers() w.work() check("confirmation: without one, at once", #sent == 1)
  local function tap(action, name) return { tap_action = { action = "none" }, [name or "icon_tap_action"] = action } end
  w, ok = asks("light.a", nil, tap{ action = "toggle", confirmation = FULL }) check("confirmation: on the icon", ok and shown(w, 3):find("^Careful"))
  w, ok = asks("light.a", nil, tap({ action = "toggle", confirmation = FULL }, "hold_action")) check("confirmation: on holding", ok and shown(w, 3):find("^Careful"))
  w, ok = asks("light.a", nil, tap{ action = "more-info", confirmation = true }) check("confirmation: not for a window", not ok)
  local function run(service, target) return tap{ action = "perform-action", perform_action = service, target = { entity_id = target or "light.a" }, confirmation = FULL } end
  w, ok = asks("light.a", nil, run("light.turn_off")) check("confirmation: the same service", ok and shown(w, 3):find("^Careful"))
  w, ok = asks("light.a", nil, run("homeassistant.toggle", { "light.b", "light.a" })) check("confirmation: a toggle of several", ok and shown(w, 3):find("^Careful"))
  w, ok = asks("light.a", nil, run("light.turn_on")) check("confirmation: words about the opposite aren't used", ok and shown(w, 2):find("^Turn off Thing"), shown(w, 3))
  w, ok = asks("light.a", nil, run("script.party", "script.party")) check("confirmation: nor about something else", ok and shown(w, 2):find("^Turn off Thing"), shown(w, 3))
  w = asks("light.a", { title = ("Long "):rep(40), text = ("Word "):rep(60) .. "end", confirm_text = ("Yes "):rep(40), dismiss_text = ("No "):rep(40) })
  for _, width in ipairs{ 44, 45, 80, 110 } do for _, height in ipairs{ 8, 9, 12, 40 } do
    w.draw(width, height) check("confirmation: long words fit " .. width .. "x" .. height, w.lines[height]:find("y  Yes") and w.lines[height]:find("n  No") and w.draw():find("Word Word"), w.draw())
  end end
  w.draw(110, 60) check("confirmation: all of a long text", w.has("Word end") and w.has("Long Long"), w.draw())
  w = asks("light.a", FULL) find_item("light.a").state = "off" poll(w) check("confirmation: goes away when the light changes", not w.self.cache.confirm and #sent == 0, w.draw())
  w = connect_board{ { cards = { { type = "heading", heading = "Test" }, { type = "tile", entity = "light.a", name = "Safe", tap_action = { action = "toggle", confirmation = true } }, tile_of("light.a") } } }
  w.go("Test", "light.a") sent = {} w.key("enter") w.timers() w.work() check("confirmation: only on its own card", #sent == 1 and not w.self.cache.confirm)

  -- Scripts, scenes and buttons.
  for id, one in pairs{ ["script.party"] = { "Run", "script/turn_on" }, ["scene.movie"] = { "Activate", "scene/turn_on" },
    ["button.bell"] = { "Press", "button/press" }, ["input_button.meal"] = { "Press", "input_button/press" } } do
    w = board_with(tile_of(id)) w.go("Test", id) sent = {}
    check("run: says " .. one[1], w.focus():find("▷ " .. id .. " +" .. one[1] .. " *$") and w.has("enter " .. one[1]:lower()), w.draw())
    w.key("space") w.work() check("run: at once, " .. id, #sent == 1 and sent[1] == "POST /api/services/" .. one[2] and bodies[1]:find(id, 1, true), sent[1])
    sent = {} w.click("▷", id) w.work() check("run: with a click on the icon", #sent == 1)
    sent = {} w.click(one[1], id) w.work() check("run: or on the word", #sent == 1)
    sent = {} w.click(id) w.key("left", "right", "1", "m") w.timers() w.work() check("run: nothing else does it", #sent == 0, table.concat(sent, ","))
    find_item(id).state = "unavailable" poll(w) w.key("enter") w.work() check("run: not when it's unavailable", #sent == 0 and w.has("is unavailable") and w.focus():find("·"), w.draw())
  end
  w, ok = asks("script.party", true) check("run: asks when the card does", ok and shown(w, 2) == "Run Thing?|y  Run    n  Cancel", shown(w, 3))
  w.key("y") w.work() check("run: and runs after y", #sent == 1 and sent[1] == "POST /api/services/script/turn_on", sent[1])
  local function own(service) return tap({ action = "perform-action", perform_action = service, target = { entity_id = service == "script.turn_on" and "script.party" or nil }, confirmation = FULL }) end
  w, ok = asks("script.party", nil, own("script.party")) check("run: with the card's words for its own service", ok and shown(w, 3):find("^Careful|"), shown(w, 3))
  w, ok = asks("script.party", nil, own("script.turn_on")) check("run: and for turn_on", ok and shown(w, 3):find("^Careful|"), shown(w, 3))
  w, ok = asks("script.party", nil, own("script.other")) check("run: but not for another script", ok and shown(w, 2):find("^Run Thing"), shown(w, 3))
  w = board_with(tile_of("script.party")) w.go("Test", "script.party") local party = find_item("script.party") party.state, party.attributes.current = "on", 1 poll(w) sent = {}
  check("run: says that it runs", w.focus():find("▶ script.party +Running") and not w.has("enter run"), w.draw())
  w.key("enter") w.work() check("run: not twice", #sent == 0 and w.has("is still running"), w.draw())
  local before = #trace.exec w.self.second() w.self.second() w.work() check("run: looks sooner while it runs", #trace.exec > before)
  party.attributes = { mode = "queued", current = 1, max = 2 } poll(w) w.key("enter") w.work() check("run: one that can queue does", #sent == 1)
  party.attributes.current = 2 poll(w) sent = {} w.key("enter") w.work() check("run: until its queue is full", #sent == 0)
  party.attributes = { mode = "restart", current = 1, max = 1 } poll(w) w.key("enter") w.work() check("run: one that starts again does", #sent == 1)
  local card = tile_of("script.party") card.hide_state = true w = board_with(card) check("run: a hidden state stays hidden", not w.line("script.party"):find("Run"))
  card.hide_state, card.state_content = nil, "name" w = board_with(card) check("run: a card's own text stays", w.line("script.party"):find("Full script.party"), w.line("script.party"))

  -- The light card always has brightness, if the light does.
  w = board_with({ type = "light", entity = "light.a", name = "light.a" }) w.go("Test", "light.a") sent = {}
  check("light card: has a slider", w.focus():find("● light.a +=+●%-+ +62%%") and w.has("left, right adjust"), w.focus())
  w.key("right") w.timers() w.work() check("light card: right makes it brighter", #sent == 1 and bodies[1]:find('"brightness_pct":67'), bodies[1])
  find_item("light.a").dimmable = false poll(w) sent = {} w.key("right") w.timers() w.work()
  check("light card: none for a light that can't", not w.focus():find("=") and #sent == 0, w.focus())

  -- Thermostats.
  local heat = { id = "climate.hall", domain = "climate", state = "heat", name = "climate.hall", text = "Heat", features = 385, action = "Heating",
    attributes = { temperature = 21, current_temperature = 20.44, min_temp = 7, max_temp = 22, hvac_action = "heating" } }
  asked.more = { heat }
  local function thermostat(card) w = board_with(card or { type = "thermostat", entity = "climate.hall" }) w.go("Test", "climate.hall") sent = {} return w end
  local function settle() w.timers() w.work() w.draw() end
  thermostat() check("climate: the target and what it does", w.focus():find("● climate.hall +21%.0°   Heating · now 20%.4° *$") and w.has("left, right temp") and not w.has("enter"), w.draw())
  w.key("right") check("climate: changes on the screen at once", w.focus():find("21%.5°") and #sent == 0)
  w.key("right") settle() check("climate: two quick presses send one", #sent == 1 and sent[1] == "POST /api/services/climate/set_temperature" and bodies[1]:find('"temperature":22[,}]') and not bodies[1]:find("target_temp"), bodies[1])
  w.key("right") settle() check("climate: not past its highest", #sent == 1 and w.focus():find("22%.0°"), w.focus())
  sent = {} thermostat() w.key("enter", "space", "m", "1", "s", "o") settle() check("climate: other keys do nothing", #sent == 0 and not w.self.cache.message and not w.self.cache.confirm)
  heat.attributes.temperature = 7.2 poll(w) w.key("left") settle() check("climate: stops at its lowest", #sent == 1 and bodies[1]:find('"temperature":7[,}]'), bodies[1])
  sent, heat.attributes.temperature = {}, 5 thermostat() w.key("left") settle() check("climate: one that is past it stays", #sent == 0)
  w.key("right") settle() check("climate: and can come back", #sent == 1 and bodies[1]:find('"temperature":5.5'), bodies[1])
  heat.attributes.temperature, heat.attributes.max_temp, asked.unit = 70, 90, "°F" thermostat() w.key("right") settle()
  check("climate: whole degrees in Fahrenheit", #sent == 1 and bodies[1]:find('"temperature":71[,}]') and w.focus():find("71°  "), w.focus())
  heat.attributes.target_temp_step = 0.1 thermostat() w.key("left") settle() check("climate: its own steps come first", bodies[1]:find('"temperature":69.9'), bodies[1])
  asked.unit, heat.attributes.target_temp_step = nil, nil
  thermostat() status_code = "500" w.key("right") settle() status_code = "200" check("climate: says when it failed", w.has("Set the target of climate.hall may not have worked"), w.draw())
  thermostat{ type = "tile", entity = "climate.hall" } w.key("right") settle() check("climate: a tile without the buttons is only shown", #sent == 0 and w.focus():find("· climate.hall +Heat · 20"), w.focus())
  thermostat{ type = "tile", entity = "climate.hall", features = { { type = "target-temperature" } } } w.key("right") settle()
  check("climate: a tile with them has its own text", #sent == 1 and w.focus():find("70%.5°   Heat · 20"), w.focus())
  local BOTH = { target_temp_low = 19, target_temp_high = 20, current_temperature = 19.5, min_temp = 7, max_temp = 30, hvac_action = "idle" }
  heat.attributes, heat.features, heat.state, heat.text, heat.action = BOTH, 387, "heat_cool", "Heat/cool", "Idle"
  thermostat() check("climate: two targets", w.focus():find("○ climate.hall +low %[19%.0°%]  high 20%.0° · Idle · now 19%.5°") and w.has("enter select high"), w.focus())
  w.key("right", "right", "right") settle() check("climate: the low one stops at the high one", #sent == 1 and bodies[1]:find('"target_temp_low":20[,}]') and bodies[1]:find('"target_temp_high":20[,}]') and not bodies[1]:find('"temperature"'), bodies[1])
  sent = {} thermostat() w.key("enter") settle() check("climate: enter only picks the other one", #sent == 0 and w.focus():find("low 19%.0°  high %[20%.0°%] · Idle") and w.has("enter select low"), w.focus())
  w.key("right") settle() check("climate: and then that one moves", #sent == 1 and bodies[1]:find('"target_temp_high":20.5') and bodies[1]:find('"target_temp_low":19[,}]'), bodies[1])
  sent = {} w.click("19.0°", "climate.hall") check("climate: a click picks one", #sent == 0 and w.focus():find("%[19%.0°%]"), w.focus())
  local looks = {}
  w.go("Test") w.def.draw(w.self, { width = 100, height = 60, print = function(_, _, _, one) if not one.look.bg then looks[one.text] = one.look.fg.dark end end })
  check("climate: grey titles, temperatures in the default colour", looks.low == "#7d8598" and looks.high == "#7d8598" and looks["[19.0°]"] == "#d5d9e4" and looks["20.5°"] == "#d5d9e4", tostring(looks.low) .. tostring(looks["[19.0°]"]) .. tostring(looks["20.5°"]))
  heat.attributes, heat.state, heat.text = { current_temperature = 19.5, hvac_action = "off" }, "off", "Off" thermostat() w.key("left", "right", "enter") settle()
  check("climate: off, without a target", #sent == 0 and w.focus():find("○ climate.hall +Off · now 19%.5°") and not w.has("left, right"), w.draw())
  heat.attributes, heat.state, heat.text = nil, "unavailable", "Unavailable" thermostat() w.key("left", "right", "enter") settle() check("climate: unavailable", #sent == 0 and w.focus():find("· climate.hall +[Uu]navailable"), w.focus())

  -- The weather, and its forecast.
  local sky = { id = "weather.home", domain = "weather", state = "partlycloudy", name = "weather.home", text = "Partly cloudy", features = 3,
    attributes = { temperature = -0.04, humidity = 67, pressure = 1027.1, pressure_unit = "hPa", wind_speed = 10.1, wind_speed_unit = "km/h", wind_bearing = 339.9 } }
  asked.more = { sky }
  local noon = os.time{ year = 2027, month = 1, day = 2, hour = 12 } -- a Saturday
  local function days(step, more)
    local out = {}
    for i, one in ipairs{ { "rainy", 7.26, 3 }, { "snowy-rainy", 1, -4 }, { "clear-night", 3, -5 }, { "sunny", 9, 0 }, { "fog", 2, 1 }, { "hail", 2, 1 } } do
      out[i] = { datetime = os.date("!%Y-%m-%dT%H:%M:%S+00:00", noon + (i - 1) * step), condition = one[1], temperature = one[2], templow = more ~= "no low" and one[3] or nil, is_daytime = i % 2 == 1 }
    end
    return out
  end
  local function forecast(more)
    local card = { type = "weather-forecast", entity = "weather.home", forecast_type = "daily" }
    for name, value in pairs(more or {}) do card[name] = value end
    w = board_with(card) w.go("Test", "weather.home") sent = {}
    return w
  end
  asked.days, asked.forecasts = days(86400), 0
  forecast() local text, lines = w.focus()
  check("weather: now", lines == 4 and text:find("· weather.home +Partly cloudy · 0° · humidity 67%%"), text)
  check("weather: five days", text:find("Sat +Sun +Mon +Tue +Wed *\n") and text:find("Rainy +Snowy, rainy +Clear, night +Sunny +Fog *\n") and text:find("7%.3°  3° +1°  %-4° +3°  %-5° +9°  0° +2°  1°"), text)
  check("weather: asks for days", asked.forecast:find('"type":"daily"') and asked.forecast:find('"entity_id":"weather.home"'), asked.forecast)
  poll(w) check("weather: not on every poll", asked.forecasts == 1, asked.forecasts)
  w.key("enter", "left", "right", "m", "1") w.timers() w.work() check("weather: keys do nothing", #sent == 0 and not w.self.cache.message)
  for _, one in pairs(w.self.cache.forecasts) do one.next = 0 end asked.days = nil poll(w) check("weather: a failed read keeps the old one", asked.forecasts == 2 and w.has("Snowy, rainy"), w.draw())
  asked.days = days(86400)
  forecast{ forecast_slots = 2, round_temperature = true, secondary_info_attribute = "wind_speed" } text, lines = w.focus()
  check("weather: fewer days, rounded, with the wind", lines == 4 and text:find("wind speed 10%.1 km/h %(NNW%)") and text:find("Sat +Sun *\n") and text:find(" 7°  3°"), text)
  forecast{ secondary_info_attribute = "pressure" } check("weather: the pressure", w.focus():find("0° · pressure 1027%.1 hPa"), w.focus())
  forecast{ show_current = false } text, lines = w.focus() check("weather: only the forecast", lines == 3 and text:find("weather.home +Sat +Sun") and not text:find("Partly"), text)
  asked.forecasts = 0 forecast{ show_forecast = false } text, lines = w.focus() check("weather: only the weather now", lines == 1 and text:find("Partly cloudy") and asked.forecasts == 0, text)
  forecast{ forecast_type = "twice_daily" } check("weather: doesn't ask for what there isn't", asked.forecasts == 0 and select(2, w.focus()) == 1, asked.forecasts)
  sky.features = 7 asked.days = days(43200) forecast{ forecast_type = "twice_daily" } check("weather: days and nights", w.has("Sat day") and w.has("Sun night"), w.draw())
  asked.days = days(3600, "no low") start_clock = stop_clock() local stopped = os.time os.time = function(at) return at and stopped(at) or noon end
  forecast{ forecast_type = "hourly" } os.time = stopped start_clock()
  check("weather: hours, with today's highest and lowest", w.focus():find("today 9° / 1°") and w.focus():find("12:00 +13:00 +14:00 +15:00 +16:00"), w.focus())
  asked.days = { days(86400)[1] } forecast() check("weather: one day is no forecast", select(2, w.focus()) == 1, w.focus())
  asked.days = days(86400) forecast() for _, width in ipairs{ 44, 60, 80 } do w.draw(width, 12) check("weather: fits in " .. width, w.has("Sat") and select(2, w.focus()) == 4, w.draw()) end
  check("weather: leaves out days without room", not w.draw(44, 12):find("Wed"), w.draw())
  sky.attributes, sky.state, sky.text, asked.forecasts = nil, "unavailable", "Unavailable", 0 forecast() w.draw(100, 40) check("weather: unavailable", asked.forecasts == 0 and select(2, w.focus()) == 1 and w.focus():find("[Uu]navailable"), w.focus())
  asked.more, asked.days = nil, nil

  local E = { "light.a", "light.b", "switch.plug", "light.gone", "sensor.office_temp", "sensor.co2" }
  local function filtered(name, wanted, more, entities)
    local card = { type = "entity-filter", entities = entities or E }
    for k, value in pairs(more) do card[k] = value end
    local view = board_with(card)
    local got = names(view):gsub("Full ", "")
    check("entity filter: " .. name, got == wanted, got)
    return view
  end
  w = filtered("only what matches", "light.a switch.plug", { conditions = { { condition = "state", state = "on" } } })
  find_item("light.a").state = "off" find_item("light.b").state = "on" poll(w) check("entity filter: follows the states", names(w) == "Full light.b Full switch.plug", names(w))
  filtered("state_not", "light.b sensor.office_temp sensor.co2", { conditions = { { condition = "state", state_not = "on" } } })
  filtered("a number", "sensor.co2", { conditions = { { condition = "numeric_state", above = 100 } } })
  filtered("all conditions", "sensor.office_temp", { conditions = { { condition = "numeric_state", above = 10 }, { condition = "numeric_state", below = 100 } } })
  filtered("or", "light.a switch.plug sensor.co2", { conditions = { { condition = "or", conditions = { { condition = "state", state = "on" }, { condition = "numeric_state", above = 100 } } } } })
  filtered("a missing one never shows", "light.b sensor.office_temp sensor.co2", { conditions = { { condition = "not", conditions = { { condition = "state", state = "on" } } } } })
  filtered("the older kind, any is enough", "light.a light.b switch.plug", { state_filter = { "on", { operator = "==", value = "unavailable" } } })
  filtered("numbers as text", "sensor.co2", { state_filter = { 612.0 } })
  filtered("compares numbers", "sensor.co2", { state_filter = { { operator = ">", value = 100 } } })
  filtered("in a list", "light.a switch.plug", { state_filter = { { operator = "in", value = { "on", "off" } } } })
  filtered("not in a list", "light.b sensor.office_temp sensor.co2", { state_filter = { { operator = "not in", value = { "on" } } } })
  filtered("!=", "light.b sensor.office_temp sensor.co2", { state_filter = { { operator = "!=", value = "on" } } })
  filtered("an unknown operator", "", { state_filter = { { operator = "~", value = "on" } } })
  asked.answer = true filtered("Home Assistant checks an expression", "light.a", { state_filter = { { operator = "regex", value = '^o"n' } } }, { "light.a" })
  check("entity filter: which is quoted", asked.condition.value_template == [[{{ (states('light.a') | string) is search("^o\"n") }}]], asked.condition.value_template)
  asked.answer = false filtered("and it can say no", "", { state_filter = { { operator = "regex", value = "^on" } } }, { "light.a" }) asked.answer = nil
  filtered("an entity can have its own", "light.a light.b", { conditions = { { condition = "state", state = "on" } } },
    { "light.a", { entity = "light.b", state_filter = { "unavailable" } }, { entity = "switch.plug", conditions = { { condition = "state", state = "off" } } } })
  w = filtered("a graph inside", "sensor.co2", { conditions = { { condition = "numeric_state", above = 100 } }, card = { type = "history-graph" } }, { "sensor.office_temp", "sensor.co2" })
  check("entity filter: with its lines", w.has("612 ppm"), w.draw())
  files = {} w = filtered("can hide a card", "light.a switch.plug", { conditions = { { condition = "state", state = "on" } } }) w.go("Test", "Full light.a") w.key("x") w.work()
  find_item("light.a").state = "off" w.self.cache.dashboard_at = 0 poll(w) find_item("light.a").state = "on" poll(w)
  check("entity filter: and it stays hidden when it comes back", names(w) == "Full switch.plug" and w.has("(1 hidden)"), w.draw()) files = {}

  local function statistic(kind, period, more)
    local card = { type = "statistic", entity = "sensor.office_temp", name = "Number", stat_type = kind, period = period }
    for k, value in pairs(more or {}) do card[k] = value end
    return card
  end
  local month = { calendar = { period = "month" } }
  asked.numbers = { mean = 20.456, min = 3, max = 31.25, change = -1.04 } asked.count = 0
  w = connect_board{ { cards = { { type = "heading", heading = "Test" }, statistic("mean", month), statistic("min", month, { name = "Low" }),
    statistic("max", { rolling_window = { duration = { hours = 24 }, offset = { hours = -1 } } }, { name = "High", unit = "K" }),
    statistic("sum", month, { name = "Sum" }), statistic("mean", "energy_date_selection", { name = "Energy" }), statistic("change", { fixed_period = { start = "2026-01-01" } }, { name = "Change" }),
    statistic("mean", month, { entity = "meter:grid", name = "Outside" }) } } }
  check("statistic: shows its own number", w.line("Number"):find("20%.46 °C"), w.line("Number"))
  check("statistic: another one", w.line("Low"):find(" 3 °C"), w.line("Low")) check("statistic: its unit", w.line("High"):find("31%.25 K"), w.line("High"))
  check("statistic: a number that isn't there", w.line("Sum"):find("%?"), w.line("Sum")) check("statistic: a period that isn't here", w.line("Energy"):find("can't show this period"), w.line("Energy"))
  check("statistic: without an entity", w.line("Outside"):find("20%.46"), w.line("Outside")) check("statistic: change", w.line("Change"):find("%-1%.04 °C"), w.line("Change"))
  check("statistic: asks once for the same period", asked.count == 4, asked.count)
  check("statistic: sends the period", asked.periods.rolling_window.duration.hours == 24 and asked.periods.rolling_window.offset.hours == -1 and asked.periods.fixed_period.start_time == "2026-01-01")
  poll(w) check("statistic: not again right away", asked.count == 4, asked.count)
  for _, one in pairs(w.self.cache.statistics) do one.next = 0 end asked.numbers = { mean = 25 } poll(w) check("statistic: but later", asked.count == 8 and w.line("Number"):find("25 °C"), w.line("Number"))
  find_item("sensor.office_temp").text = "21.5 °C" poll(w) check("statistic: with the decimals of its entity", w.line("Number"):find("25%.0 °C"), w.line("Number"))
  asked.numbers = false for _, one in pairs(w.self.cache.statistics) do one.next = 0 end poll(w) check("statistic: says when there is none", w.line("Number"):find("unavailable"), w.line("Number"))
  w.go("Test", "Number") sent = {} w.key("enter", "right") w.work() check("statistic: can't be used", #sent == 0)
  asked.numbers = nil files = {} reset() board = HOUSE w = live(OPTIONS) w.draw(110, 60) w.work()
end

-- Setup, and a token for each address ------------------------------------------

do
  local A, B = "http://ha.test:8123", "https://other.test"
  local TOKEN_B = "header.SECRETOTHER.sig"
  local works, went, house = {}, {}, HOUSE -- the token each address takes, and what was sent to each
  local function exec(argv, opts)
    if argv[1]:find("security") then return use_keychain(argv, opts) end
    local is_python = argv[1]:find("python3")
    local input = is_python and real.json.decode(opts.stdin)
    local url = is_python and input.url or opts.stdin:match('url = "(https?://[^/"]+)')
    local token = is_python and input.token or opts.stdin:match("Bearer ([^\"]+)")
    went[url] = went[url] or {} went[url][token] = true
    if works[url] ~= token then
      if is_python then return { ok = true, code = 0, stdout = real.json.encode{ error = "Home Assistant rejected the token", rejected = true } } end
      return { ok = true, code = 0, stdout = "\n401", stderr = "" }
    end
    if is_python then opts = { stdin = real.json.encode{ url = url, token = TOKEN, commands = input.commands } } end
    if not is_python and status_code ~= "down" and opts.stdin:find("{{ 1 }}", 1, true) then return reply("1") end
    return server(argv, opts)
  end
  local function only(url, ...) -- whether these are the only tokens that the address got
    local count, wanted = 0, { ... }
    for _ in pairs(went[url] or {}) do count = count + 1 end
    for _, token in ipairs(wanted) do if not (went[url] or {})[token] then return false end end
    return count == #wanted
  end
  local function clear(stored)
    for account in pairs(keychain) do keychain[account] = nil end
    for account, token in pairs(stored or {}) do keychain[account] = token end
    files, went, works = {}, {}, { [A] = TOKEN, [B] = TOKEN_B }
    reset() board = house
  end
  local function start(options, state) -- as after a restart
    local open, def, log = load_block(exec)
    local w = open(options or {}, state) w.draw(100, 40) w.work() w.draw()
    function w.paste(text) def.on.paste(w.self, { text = text }) return w.draw() end
    function w.type(text) for char in text:gmatch(".") do def.keys[char](w.self) end return w.draw() end
    function w.press(name) w.key(name) w.work() return w.draw() end
    w.log, w.open = log, open
    return w
  end

  clear()
  local w = start()
  check("setup: the first block asks for the address", w.has("Connect to Home Assistant") and w.has("Address") and not w.has("Token  "), w.draw())
  check("setup: and nothing was sent", next(went) == nil)
  w.press("enter") check("setup: an empty address is refused", w.has("must look like") and w.self.cache.setup.step == "address")
  w.type("me:pw@ha.test") w.press("enter") check("setup: so is one with a password", w.has("must look like"))
  for _ = 1, 20 do w.key("backspace") end
  w.type("HA.Test:8123/dashboard-home/0") w.press("enter")
  check("setup: a copied address is made whole", w.has(A) and w.has("Token") and not w.has("dashboard-home"), w.draw())
  check("setup: says that http isn't encrypted", w.has("unencrypted"))
  w.press("enter") check("setup: an empty token is refused", w.has("Paste the token first"))
  w.paste("just some text") w.press("enter") check("setup: so is half a token", w.has("isn't a whole access token") and next(went) == nil)
  w.paste(" header.WRONG.sig\n") check("setup: the token shows as dots", w.has("••••") and w.has("16 characters") and not w.has("WRONG"), w.draw())
  w.press("enter") check("setup: a wrong token is explained", w.has("rejected the token") and next(keychain) == nil, w.draw())
  for _ = 1, 16 do w.key("backspace") end w.type(TOKEN)
  check("setup: a token can be typed", w.has(#TOKEN .. " characters") and not w.has("SECRET"))
  keychain.works = false w.press("enter") check("setup: says when the Keychain doesn't save it", w.has("Keychain didn't save")) keychain.works = nil
  status_code = "403" w.press("enter") check("setup: needs an administrator", w.has("administrator") and next(keychain) == nil) status_code = "200"
  w.press("enter") check("setup: then the dashboard shows", not w.self.cache.setup and w.has("▾ Office") and keychain[A] == TOKEN, w.draw())
  check("setup: the address is remembered, and the token isn't in the file", files["/home/.config/rex-ha/settings.json"]:find("ha.test") and not files["/home/.config/rex-ha/settings.json"]:find("SECRET"))
  check("setup: the token isn't in the block's own tables", (function()
    local seen, found = {}, false
    local function look(value)
      if type(value) == "string" and value:find("SECRET") then found = true end
      if type(value) ~= "table" or seen[value] then return end
      seen[value] = true
      for k, one in pairs(value) do look(k) look(one) end
    end
    look(w.self.cache) look(w.self.state)
    return not found
  end)())
  local args = "" for _, run in ipairs(w.log.exec) do args = args .. table.concat(run.argv, " ") end
  check("setup: the token is never in a command line or a log", not args:find("SECRET") and not table.concat(w.log.log):find("SECRET"))

  w = start() check("setup: the next block needs no questions", not w.self.cache.setup and w.has("▾ Office"), w.draw())
  local before = #sent
  w.def.methods.setup.run(w.self) check("setup: can be opened again", w.has("Connect to Home Assistant") and w.has("esc back"), w.draw())
  w.press("escape") check("setup: escape goes back to the dashboard", w.has("▾ Office") and not w.self.cache.setup and not w.self.closed)

  went = {} w = start{ url = B } check("tokens: another address asks for its own", w.has(B) and w.has("Token") and next(went) == nil, w.draw())
  check("setup: an address in the options stays", w.has("esc close") and w.press("escape") and w.self.closed)
  w = start{ url = B } w.paste(TOKEN_B) w.press("enter") check("tokens: both are kept", keychain[A] == TOKEN and keychain[B] == TOKEN_B and w.has("▾ Office"), w.draw())
  w = start{ url = A } check("tokens: each goes to its own address", only(A, TOKEN) and only(B, TOKEN_B))
  local two = w.open({ url = B }) two.draw(100, 40) two.work() check("tokens: also in one server", two.has("▾ Office") and only(A, TOKEN) and only(B, TOKEN_B))

  works[A] = "header.NEW.sig" w.self.tick() w.work() check("tokens: a rejected one keeps the dashboard", w.has("Press r to replace it") and w.has("▾ Office"), w.lines[1])
  w.press("r") check("tokens: r asks for a new one", w.has("rejected the token") and w.has("Token") and not w.has("esc address"), w.draw())
  w.paste("header.NEW.sig") w.press("enter") check("tokens: and saves it", keychain[A] == "header.NEW.sig" and w.has("▾ Office") and not w.has("offline"), w.draw())
  works[A] = TOKEN w = start{ url = A } check("tokens: a rejected one at the start asks for a new one", w.self.cache.setup and w.has("rejected the token"), w.draw())

  clear{ [A] = TOKEN } keychain.locked = true w = start{ url = A }
  check("tokens: a locked Keychain isn't a missing token", not w.self.cache.setup and w.has("Can't read the Keychain"), w.draw())
  keychain.locked = nil w.self.tick() w.work() check("tokens: and it goes on by itself", w.has("▾ Office"))

  clear() w = start() w.press("tab") check("setup: tab shows the demo", w.has("demo data") and not w.self.cache.setup and next(went) == nil, w.draw())
  local again = start({}, w.self.state) check("setup: which stays after a restart", again.has("demo data"))
  w.def.methods.setup.run(w.self) w.type("ha.test:8123") w.press("enter") w.paste(TOKEN) w.press("enter")
  check("setup: and can become a real one", not w.has("demo data") and w.has("▾ Office") and w.self.state.url == A, w.draw())

  clear() w = start() local other = w.open({}) other.draw(100, 40)
  w.type("ha.test:8123") w.press("enter") status_code = "down" w.paste(TOKEN) w.press("enter")
  check("setup: says when it can't connect, and keeps the token", w.has("Can't reach") and w.has("characters"), w.draw())
  w.press("escape") check("setup: escape goes back to the address", w.self.cache.setup.step == "address" and w.has(A))
  w.press("enter") check("setup: and forgets the token", not w.has("characters")) status_code = "200"
  local empty = w.self.cache.setup w.self.tick() w.self.second() w.work() check("setup: a poll doesn't disturb it", w.self.cache.setup == empty and only(A, TOKEN))
  clear{ [A] = TOKEN } w = start({}, { url = A }) status_code = "down" w = start({}, { url = A })
  check("setup: enter opens it when nothing could be loaded", w.has("enter set up") and w.press("enter") and w.has(A) and w.self.cache.setup.step == "address", w.draw())
  status_code = "200"
  for _, width in ipairs{ 44, 66, 110 } do for _, height in ipairs{ 8, 9, 12, 20 } do
    for _, step in ipairs{ "address", "token" } do
      clear() w = start(step == "token" and { url = "http://" .. ("long-name."):rep(9) .. "test:8123" } or nil)
      w.paste(("x"):rep(183)) w.draw(width, height)
    end
  end end
  check("setup: draws in every size", true)
  clear{ [A] = TOKEN }
end

done()
