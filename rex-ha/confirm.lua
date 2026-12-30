-- Questions before something happens: when a card asks for one with
-- `confirmation`, and what any question says.

local util = require("rex-ha.util")

local confirm = {}

-- What a tap does counts first. Holding or double tapping only counts if it
-- switches the device, because Enter here is all of them.
local TAPS = { "tap_action", "icon_tap_action" }
local OTHERS = { "hold_action", "icon_hold_action", "double_tap_action", "icon_double_tap_action" }

local function list(value) return type(value) == "table" and value or {} end
local function text(value) local said = util.text(value) return said ~= "" and said or nil end

-- Home Assistant takes anything that JavaScript calls true.
local function is_set(value)
  return value == true or type(value) == "table" or type(value) == "string" and value ~= "" or type(value) == "number" and value ~= 0
end

local function is_exempt(asked, user)
  for _, one in ipairs(list(list(asked).exemptions)) do if user and list(one).user == user then return true end end
  return false
end

local function has(ids, id)
  if type(ids) == "string" then return ids == id end
  for _, one in ipairs(list(ids)) do if one == id then return true end end
  return false
end

-- The confirmation of a card, or nil if it has none for this user. `any` says
-- that it is for switching the device, and `service` that it is for one service.
-- With neither, it is for something that this card doesn't do here, such as another script.
function confirm.of(card, id, user)
  local found
  local function look(names, only_toggle)
    for _, name in ipairs(names) do
      local action = list(card[name])
      local kind, asked = action.action, action.confirmation
      local performs = kind == "perform-action" or kind == "call-service"
      if (kind == "toggle" or performs and not only_toggle) and is_set(asked) and not is_exempt(asked, user) then
        local service = performs and (action.perform_action or action.service)
        local own = performs and (has(list(action.target).entity_id, id) or has(list(action.data or action.service_data).entity_id, id))
        local one = { any = kind == "toggle", service = (own or service == id) and type(service) == "string" and service or nil }
        if type(asked) == "table" then
          one.words = { title = text(asked.title), text = text(asked.text), yes = text(asked.confirm_text), no = text(asked.dismiss_text) }
        end
        if one.any or one.service then return one end
        found = found or one
      end
    end
  end
  return look(TAPS) or found or look(OTHERS, true)
end

-- The card's own words, if they are about what is going to happen. "Open the
-- garage?" must not be the question before it closes.
function confirm.words(asked, choices, id)
  if not asked or not asked.words or #choices > 1 then return nil end
  if asked.any or asked.service == id then return asked.words end -- a script is also a service of its own
  local domain, service = (asked.service or ""):match("^([%w_]+)%.([%w_]+)$")
  local only = choices[1]
  if (domain == only.domain or domain == "homeassistant") and (service == "toggle" or service == only.service) then return asked.words end
end

-- The lines of a question, `most` at the most. A card's own words have a title,
-- like Home Assistant's dialog. Without room for all, the text matters more.
function confirm.lines(ask, width, most)
  local state, only, words, said = ask.state:gsub("_", " "), ask.choices[1], ask.words, nil
  if #ask.choices > 1 then said = ask.name .. " is " .. state .. ". Arm it?"
  else said = only.label .. " " .. ask.name .. "?" .. (ask.state ~= "ready" and " It is " .. state .. "." or "") end
  if not words then return { rex.text.truncate(said, width, "…") } end
  local lines = util.wrap(words.text or said, width)
  local title = util.wrap(words.title or "Are you sure?", width)
  if #lines + #title <= most then
    for i, line in ipairs(title) do table.insert(lines, i, line) end
  end
  if #lines > most then
    lines[most] = rex.text.truncate(lines[most] .. " " .. lines[most + 1], width, "…")
    for i = #lines, most + 1, -1 do lines[i] = nil end
  end
  return lines
end

-- Whether a device isn't as it was when the question came up.
function confirm.has_changed(ask, device)
  return not device or device.state ~= ask.state or device.position ~= ask.position
end

return confirm
