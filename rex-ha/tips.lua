-- Tips: a box in the top right corner, over the rows, that goes away by itself.
-- Each one only shows once ever, see settings.lua.

local settings = require("rex-ha.settings")

local tips = {}

local SHOW_SECONDS = 10
-- Moving over this many rows in less time shows the tip about sections.
local WALK_ROWS, WALK_SECONDS = 15, 5

-- `keys` is what to press, and `text` is what that does.
local function show(self, name, keys, text)
  if not settings.first_time(name) then return end
  local tip = { keys = keys, text = text }
  self.cache.tip = tip
  self:after(SHOW_SECONDS, function() if self.cache.tip == tip then tips.close(self) end end)
  self:redraw()
end

function tips.close(self)
  self.cache.tip = nil
  self:redraw()
end

-- After the up and down keys moved the focus. Someone who goes over many rows in
-- one direction may not know that they can jump.
function tips.moved(self, step)
  local c = self.cache
  if not c.walk or c.walk.step ~= step then c.walk = { step = step } end
  local times = c.walk
  times[#times + 1] = os.time()
  if #times > WALK_ROWS then table.remove(times, 1) end
  if #times < WALK_ROWS or times[#times] - times[1] >= WALK_SECONDS then return end
  c.walk = nil
  if #c.rooms > 1 then show(self, "sections", "shift+(up, down)", "jumps between sections") end
end

-- `S` has the styles, and `hit` makes a part of the screen clickable.
function tips.draw(self, frame, S, hit)
  local tip, width = self.cache.tip, rex.text.width
  local inside = width(tip.keys .. " " .. tip.text) + 2
  local x = math.max(1, frame.width - inside - 2)
  frame:print(x, 2, S.active("╭ Tip " .. ("─"):rep(inside - 5) .. "╮"))
  frame:print(x, 3, S.active("│ "))
  frame:print(x + 2, 3, S.key(tip.keys))
  frame:print(x + 2 + width(tip.keys), 3, S.text(" " .. tip.text .. " "))
  frame:print(x + inside + 1, 3, S.active("│"))
  frame:print(x, 4, S.active("╰" .. ("─"):rep(inside) .. "╯"))
  for y = 2, 4 do hit(self, x, y, inside + 2, function() tips.close(self) end) end
end

return tips
