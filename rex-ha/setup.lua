-- The setup screen: asks for the address of Home Assistant and an access token.
-- It shows when the block doesn't know them, or when the token doesn't work.
--
-- The token shows as dots. Until it is saved, it is only in `typed`, and not in
-- the block's own tables.

local client, settings = require("rex-ha.client"), require("rex-ha.settings")

local setup = {}

local EXAMPLE = "http://homeassistant.local:8123"
local MOST_DOTS = 16
local typed = setmetatable({}, { __mode = "k" }) -- by screen, the token so far

-- `how` has:
--   step      "address" or "token"
--   address   what is known of it
--   fixed     true if the address can't be changed here
--   problem   what is wrong, if anything
--   enqueue   runs a function that waits for commands
--   connect   what to do with an address that has a token
--   demo      shows the demo data
--   back      what Escape does on the first step, and `leaves` is what to call that
function setup.open(self, how)
  how.address = how.address or ""
  typed[how] = ""
  self.cache.setup = how
  self:redraw()
end

local function go(self, step, problem)
  local screen = self.cache.setup
  screen.step, screen.problem, typed[screen] = step, problem, ""
  self:redraw()
end

-- Runs something that waits, and takes no keys in the meantime. It gets a
-- function that says whether this screen is still the one that is open.
local function wait_for(self, text, run)
  local screen = self.cache.setup
  screen.busy, screen.problem = text, nil
  self:redraw()
  screen.enqueue(function()
    local function open() return not self.cache.closed and self.cache.setup == screen end
    if open() then run(open) end
    screen.busy = nil
    if open() then self:redraw() end
  end)
end

local function submit_address(self)
  local screen = self.cache.setup
  -- Home Assistant is never in a folder, so the rest of a copied address can go.
  local scheme, rest = screen.address:match("^(%a+://)(.*)$")
  local url = client.address((scheme or "") .. (rest or screen.address):match("^[^/]*"))
  if not url then
    screen.problem = "The address must look like " .. EXAMPLE
    return self:redraw()
  end
  screen.address = url
  wait_for(self, "Looking for a saved token", function(open)
    local found, problem = client.has_token(url)
    if not open() then return end
    if found then return screen.connect(url) end
    if problem then screen.problem = problem return end
    go(self, "token")
  end)
end

local function submit_token(self)
  local screen = self.cache.setup
  local url, token = screen.address, typed[screen]
  if not client.is_token(token) then
    return go(self, "token", token == "" and "Paste the token first" or "That isn't a whole access token. Copy it again")
  end
  wait_for(self, "Trying the token", function(open)
    local problem = client.try_token(url, token)
    if not open() then return end
    if problem then screen.problem = problem return end
    if not client.save_token(url, token) then screen.problem = "The Keychain didn't save the token" return end
    if open() then screen.connect(url) end
  end)
end

local function add(self, text)
  local screen = self.cache.setup
  if screen.busy then return end
  screen.problem = nil
  if screen.step == "token" then typed[screen] = (typed[screen] .. text):sub(1, 2000)
  else screen.address = (screen.address .. text):sub(1, 200) end
  self:redraw()
end

function setup.paste(self, text) add(self, (text:gsub("[%s%c]+", ""))) end

function setup.key(self, name)
  local screen = self.cache.setup
  if name == "escape" then
    if screen.step == "token" and not screen.fixed then return go(self, "address") end
    return screen.back()
  end
  if screen.busy then return end
  if name == "enter" then return (screen.step == "token" and submit_token or submit_address)(self) end
  if name == "tab" and screen.step == "address" then return screen.demo() end
  if name == "backspace" then
    if screen.step == "token" then typed[screen] = typed[screen]:sub(1, -2)
    else screen.address = screen.address:sub(1, -2) end
    screen.problem = nil
    return self:redraw()
  end
  if #name == 1 then add(self, name) end
end

function setup.hints(self)
  local screen = self.cache.setup
  local back = screen.step == "token" and not screen.fixed and "address" or screen.leaves or "close"
  if screen.step == "token" then return { { "enter", "connect" }, { "esc", back } } end
  return { { "enter", "next" }, { "tab", "demo data" }, { "esc", back } }
end

local function wrap(text, width)
  local lines, line = {}, ""
  for word in text:gmatch("%S+") do
    if line ~= "" and rex.text.width(line .. " " .. word) > width then lines[#lines + 1], line = line, "" end
    line = line == "" and word or line .. " " .. word
  end
  lines[#lines + 1] = line
  return lines
end

-- `S` has the styles. The last line is for the hints.
function setup.draw(self, frame, S)
  local screen = self.cache.setup
  local x, y, width = 4, 3, frame.width - 5
  local function lines(text, look)
    for _, line in ipairs(wrap(text, width)) do
      if y < frame.height - 1 then frame:print(x, y, look(rex.text.truncate(line, width, "…"))) end
      y = y + 1
    end
  end
  local function field(name, text, here, empty)
    if y >= frame.height - 1 then return end
    frame:print(x, y, (here and S.key or S.dim)(name))
    local room = width - 9
    -- The end of a long address is what someone is typing.
    if #text > room - 1 then text = "…" .. text:sub(-(room - 2)) end
    if here and not screen.busy then text = text .. "▏" end
    frame:print(x + 9, y, S.text(text))
    if text == "▏" then frame:print(x + 10, y, S.dim(rex.text.truncate(empty, room - 1, "…"))) end
    y = y + 1
  end

  lines("Connect to Home Assistant", S.title)
  if frame.height > 12 then y = y + 1 end
  local token = typed[screen]
  field("Address", screen.address, screen.step == "address", EXAMPLE)
  if screen.step == "token" then
    local dots = ("•"):rep(math.min(#token, MOST_DOTS))
    field("Token", "", true, "paste it here")
    if token ~= "" then
      frame:print(x + 9, y - 1, S.text(dots .. (screen.busy and " " or "▏")))
      frame:print(x + 11 + math.min(#token, MOST_DOTS), y - 1, S.dim(#token .. " characters"))
    end
  end
  if frame.height > 12 then y = y + 1 end
  if screen.busy then return lines(screen.busy, S.dim) end
  if screen.problem then lines(screen.problem, S.error) end
  if screen.step == "address" then
    return lines("The address you use to open Home Assistant in a browser.", S.dim)
  end
  lines("In Home Assistant, open your profile, then Security, and create a long-lived access token."
    .. " The user must be an administrator.", S.dim)
  lines("The token is saved in the macOS Keychain, and only sent to this address.", S.dim)
  if screen.address:find("^http:") then lines("With http, it crosses your network unencrypted.", S.dim) end
end

return setup
