-- Talks to Home Assistant's REST API through curl, and asks Rex and macOS if
-- anyone can see the block.
--
-- Each address has its own token in the macOS Keychain, and a token only goes to
-- its own address. It only leaves this file for curl, dashboard.py and the
-- Keychain. It reaches them on standard input, so it isn't in a command line, and
-- it is never in a result, a log line or an error message.

local trim = require("rex-ha.util").trim

local DAY = 24 * 60 * 60
local STATISTICS, STATISTICS_RETRY = 300, 60 -- seconds until they are read again
local KEYCHAIN_SERVICE = "rex-ha" -- the account of each entry is the address
local NOT_FOUND = 44 -- what `security` exits with

local client = {}

client.NO_TOKEN = "There is no token for this address yet"
local tokens = {}    -- by address, and only ever held here
local unusable = {}  -- by address: why a new token is needed

-- "HA.local:8123/" is http://ha.local:8123. Returns nil if it can't be an address.
function client.address(text)
  local url = trim(text):gsub("/+$", "")
  if not url:find("://", 1, true) then url = "http://" .. url end
  url = url:gsub("^%a+://[^/]*", string.lower)
  return url:match("^https?://[%w%.%-%[%]:]+$") or url:match("^https?://[%w%.%-%[%]:]+/[%w%./_%-]*$")
end

function client.is_token(text) return text:match("^[%w_-]+%.[%w_-]+%.[%w_-]+$") ~= nil end

-- Why the address needs a new token, or nil if it doesn't, as far as is known.
function client.wants_token(url) return unusable[url] end

local function keychain(command, account, ...)
  return rex.exec({ "/usr/bin/security", command, "-s", KEYCHAIN_SERVICE, "-a", account, ... }, { timeout = 30 })
end

-- Returns the token, or nil and whether the Keychain could be read at all.
local function find_token(account)
  local result = keychain("find-generic-password", account, "-w")
  if not result or not result.ok then return nil, result ~= nil and result.code == NOT_FOUND end
  local found = trim(result.stdout)
  -- Also keeps anything that could change the meaning of curl's config out.
  if not client.is_token(found) then return nil, true end
  return found, true
end

-- Returns whether the Keychain has it now.
function client.save_token(url, token)
  if client.address(url) ~= url or not client.is_token(token) then return false end
  rex.exec({ "/usr/bin/security", "-i" }, { timeout = 30,
    stdin = ('add-generic-password -U -s %s -a "%s" -w %s\n'):format(KEYCHAIN_SERVICE, url, token) })
  if find_token(url) ~= token then return false end
  tokens[url], unusable[url] = token, nil
  return true
end

local function read_token(url)
  if tokens[url] then return tokens[url] end
  local found, could_read = find_token(url)
  if not could_read then return nil, "Can't read the Keychain" end
  if not found then
    unusable[url] = client.NO_TOKEN
    return nil, unusable[url]
  end
  tokens[url] = found
  return found
end

-- Whether there is a token for the address. If the Keychain can't be read, says so.
function client.has_token(url)
  local found, problem = read_token(url)
  return found ~= nil, not found and not unusable[url] and problem or nil
end

local function reject(url)
  tokens[url] = nil -- read it again next time, in case it was replaced
  unusable[url] = "Home Assistant rejected the token"
  return nil, unusable[url] .. ". Press r to replace it", true
end

local function quote(text) -- for curl's config format
  return '"' .. text:gsub("\\", "\\\\"):gsub('"', '\\"'):gsub("\n", "\\n"):gsub("\r", "\\r"):gsub("\t", "\\t") .. '"'
end

-- Returns the decoded answer, or nil and a message that is safe to show.
-- `secret` is only for a token that isn't saved yet.
function client.request(url, method, path, body, secret)
  local missing
  if not secret then secret, missing = read_token(url) end
  if not secret then return nil, missing end
  local config = {
    "silent", "max-time = 8", 'proto = "=http,https"',
    "request = " .. method,
    "url = " .. quote(url .. path),
    "header = " .. quote("Authorization: Bearer " .. secret),
    'header = "Content-Type: application/json"',
    'write-out = "\\n%{http_code}"',
  }
  if body then config[#config + 1] = "data-raw = " .. quote(rex.json.encode(body)) end
  -- -q skips ~/.curlrc, which could turn on logging. Redirects aren't
  -- followed, so the token only goes to the address in the options.
  local result = rex.exec({ "/usr/bin/curl", "-q", "--config", "-" },
    { stdin = table.concat(config, "\n") .. "\n", timeout = 12 })
  if not result then return nil, "Can't run curl" end
  if not result.ok then return nil, "Can't reach Home Assistant (curl error " .. tostring(result.code) .. ")" end
  local text, status = result.stdout:match("^(.*)\n(%d+)%s*$")
  if status == "401" then return reject(url)
  elseif status == "403" then return nil, "The token's user must be a Home Assistant administrator"
  elseif not status or not status:match("^2") then
    return nil, "Home Assistant answered with status " .. tostring(status)
  end
  local ok, answer = pcall(rex.json.decode, text)
  if not ok or answer == nil then return nil, "Home Assistant sent an answer that isn't JSON" end
  unusable[url] = nil
  return answer
end

-- Tries a token that isn't saved yet. Returns what is wrong with it, or nil.
function client.try_token(url, token)
  local answer, problem, rejected = client.request(url, "POST", "/api/template", { template = "{{ 1 }}" }, token)
  if answer then return nil end
  return rejected and unusable[url] or problem
end

-- Dashboards only come over a WebSocket, which curl can't open, so a small
-- Python script asks for them. It refuses commands that aren't for reading.
local HERE = debug.getinfo(1, "S").source:gsub("^@", ""):match("^(.*)/") or "."

-- Returns one result for each command, or nil and a message that is safe to show.
function client.read(url, commands)
  local secret, missing = read_token(url)
  if not secret then return nil, missing end
  local result = rex.exec({ "/usr/bin/python3", "-I", HERE .. "/dashboard.py" },
    { stdin = rex.json.encode{ url = url, token = secret, commands = commands }, timeout = 20 })
  if not result or not result.ok then return nil, "Can't run dashboard.py" end
  local ok, answer = pcall(rex.json.decode, result.stdout)
  if not ok or type(answer) ~= "table" then return nil, "Can't read the dashboard" end
  if answer.error then
    if answer.rejected then return reject(url) end
    return nil, answer.error
  end
  return answer.results
end

-- Reads the numbers of statistic cards into `known`, by the ID that
-- dashboard.lua gives them. Home Assistant has new ones every 5 minutes.
function client.read_statistics(url, layout, known)
  local commands, ids, now = {}, {}, os.time()
  for _, section in ipairs(layout) do
    for _, card in ipairs(section) do
      local one = card.statistic
      if one and not ids[one.id] and (not known[one.id] or now >= known[one.id].next) then
        commands[#commands + 1] = one.request
        ids[one.id], ids[#commands] = true, one.id
      end
    end
  end
  if #commands == 0 then return end
  local results = client.read(url, commands)
  for i in ipairs(commands) do
    local before = known[ids[i]]
    known[ids[i]] = results and { next = now + STATISTICS, answer = results[i] } or { next = now + STATISTICS_RETRY, answer = before and before.answer }
  end
end

-- One request for everything on the dashboard. Spotify is known by its
-- integration, because it has its own rules. A cover or lock comes with its battery,
-- which is another entity of the same device, and never found by its name. If
-- the device has several batteries, or several covers, it isn't clear which one
-- it is, so there is none.
client.TEMPLATE = [[
{%- set ns = namespace(items=[]) -%}
{%- set spotify = integration_entities('spotify') -%}
{%- for s in states if s.entity_id in wanted -%}
{%- set device_key = device_id(s.entity_id) -%}
{%- set device = (device_attr(device_key, 'name_by_user') or device_attr(device_key, 'name')) if device_key else '' -%}
{%- set extra = namespace(found={}) -%}
{%- for one in attributes.get(s.entity_id, []) if s.attributes.get(one) is not none -%}
{%- set extra.found = dict(extra.found, **{one: s.attributes.get(one)}) -%}
{%- endfor -%}
{%- set pair = namespace(battery=none) -%}
{%- if s.domain in ['cover', 'lock'] and device_key -%}
{%- set mates = device_entities(device_key) -%}
{%- set batteries = expand(mates) | selectattr('domain', 'in', ['sensor', 'binary_sensor']) | selectattr('attributes.device_class', 'defined')
  | selectattr('attributes.device_class', 'eq', 'battery') | list -%}
{%- if batteries | length == 1 and mates | select('match', s.domain ~ '[.]') | list | length == 1 -%}
{%- set pair.battery = {'id': batteries[0].entity_id, 'domain': batteries[0].domain, 'state': batteries[0].state} -%}
{%- endif -%}
{%- endif -%}
{%- set modes = s.attributes.get('supported_color_modes') or [] -%}
{%- set ns.items = ns.items + [{'id': s.entity_id, 'domain': s.domain, 'state': s.state,
  'class': s.attributes.get('device_class') or '', 'unit': s.attributes.get('unit_of_measurement') or '',
  'level': s.attributes.get('brightness') or 0,
  'volume': s.attributes.get('volume_level'), 'muted': s.attributes.get('is_volume_muted') == true,
  'name': s.name, 'text': (states(s.entity_id, rounded=True, with_unit=True) if s.domain == 'sensor' else state_translated(s.entity_id)),
  'changed': as_timestamp(s.last_changed), 'updated': as_timestamp(s.last_updated),
  'action': state_attr_translated(s.entity_id, 'hvac_action') if s.domain == 'climate' and s.attributes.get('hvac_action') else '',
  'attributes': extra.found, 'battery': pair.battery,
  'type': s.attributes.get('media_content_type'), 'playlist': s.attributes.get('media_playlist'), 'channel': s.attributes.get('media_channel'),
  'series': s.attributes.get('media_series_title'), 'season': s.attributes.get('media_season'), 'episode': s.attributes.get('media_episode'),
  'app': s.attributes.get('app_name'),
  'names': dict(device=device or '', area=area_name(s.entity_id) or '', floor=floor_name(s.entity_id) or '',
    entity=(s.name[device | length:] | trim) if device and s.name.startswith(device ~ ' ') else ('' if s.name == device else s.name)),
  'spotify': s.entity_id in spotify, 'features': s.attributes.get('supported_features', 0) | int(0),
  'title': s.attributes.get('media_title'), 'artist': s.attributes.get('media_artist'),
  'duration': s.attributes.get('media_duration'), 'position': s.attributes.get('media_position'),
  'age': as_timestamp(now()) - as_timestamp(s.attributes.get('media_position_updated_at'), as_timestamp(now())),
  'source': s.attributes.get('source'), 'sources': s.attributes.get('source_list') or [],
  'cover_position': s.attributes.get('current_position'),
  'dimmable': (modes | reject('in', ['onoff', 'unknown']) | list | length > 0),
  'code': (s.attributes.get('code_format') is not none),
  'arm_code': (s.attributes.get('code_arm_required') == true)}] -%}
{%- endfor -%}
{{ ns.items | to_json }}]]

-- Seconds since 1970 for "2026-12-27T04:14:54.123+00:00".
function client.parse_time(text)
  if type(text) ~= "string" then return nil end
  local y, m, d, hour, minute, second, zone = text:match("^(%d+)-(%d+)-(%d+)T(%d+):(%d+):(%d+)%.?%d*(.*)$")
  if not y then return nil end
  y, m, d = tonumber(y), tonumber(m), tonumber(d)
  if m <= 2 then y, m = y - 1, m + 12 end
  local days = 365 * y + math.floor(y / 4) - math.floor(y / 100) + math.floor(y / 400)
    + math.floor((153 * (m - 3) + 2) / 5) + d - 1 - 719468
  local sign, zone_hour, zone_minute = zone:match("^([+-])(%d%d):?(%d%d)$")
  local offset = sign and (tonumber(zone_hour) * 60 + tonumber(zone_minute)) * 60 * (sign == "-" and -1 or 1) or 0
  return days * DAY + tonumber(hour) * 3600 + tonumber(minute) * 60 + tonumber(second) - offset
end

-- A sleeping Mac wakes up for a few seconds every few minutes, with its screen
-- off and its graphics unavailable. Lua can be so slow then that Rex stops a
-- block for good, because drawing took too long three times in a row.
function client.is_asleep()
  local result = rex.exec({ "/usr/bin/pmset", "-g", "systemstate" }, { timeout = 5 })
  local able = result and result.ok and result.stdout:match("Capabilities are:([^\n]*)")
  return able ~= nil and not able:find("Graphics") -- not a Mac, or no answer: awake
end

-- Whether a Rex app has a session open. The rex command and plugins are clients too.
function client.has_app()
  local answer = rex.call("client.list", {})
  if type(answer) ~= "table" then return true end -- can't tell
  for _, one in ipairs(answer.clients or {}) do
    local is_app = one.info and one.info.kind == "app"
    if is_app and one.connection_state ~= "lost" and #(one.session_ids or {}) > 0 then return true end
  end
  return false
end

return client
