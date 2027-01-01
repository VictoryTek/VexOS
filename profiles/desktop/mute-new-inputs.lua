-- Mutes each audio input the first time it appears in a session, and every
-- input again when a graphical session starts. An input that reconnects keeps
-- what the user last chose.
--
-- An input is a node, or on a card with routes one route of a node: plugging a
-- headset into a laptop changes the route and adds no node. The lists live in
-- memory, so a restart of WirePlumber starts over.

cutils = require ("common-utils")
log = Log.open_topic ("s-vexos-mic")

local seen = {}
local holds = {}

-- WirePlumber restores a device's saved state at some point after an input
-- appears, which can undo an early mute. The mute is held for `rounds` times
-- `round_ms`.
local first_ms = 50
local round_ms = 500
local rounds = 10

local function alive (node)
  return (node:get_active_features () & Feature.Proxy.BOUND) ~= 0
end

-- The key an input is remembered by, or nil for a node on a card that has no
-- input route at present, such as a Bluetooth headset playing music.
local function input_key (source, node)
  local props = node.properties
  local name = props ["node.name"]
  local device_id = props ["device.id"]
  local card_device = tonumber (props ["card.profile.device"])
  if device_id == nil or card_device == nil
      or (tonumber (props ["device.routes"]) or 0) == 0 then
    return name
  end

  local device = source:call ("get-object-manager", "device"):lookup {
    Constraint { "bound-id", "=", device_id, type = "gobject" },
  }
  if device == nil then
    return nil
  end

  for p in device:iterate_params ("Route") do
    local route = cutils.parseParam (p, "Route")
    if route and route.direction == "Input" and route.device == card_device then
      return name .. "/" .. route.name
    end
  end
  return nil
end

local function hold_mute (source, key, hold, delay, left)
  Core.timeout_add (delay, function ()
    -- replaced by a newer hold
    if holds [key] ~= hold then
      return false
    end
    -- gone again, or its card switched to another route: the next appearance
    -- starts over
    if not alive (hold.node) or input_key (source, hold.node) ~= key then
      holds [key] = nil
      return false
    end

    local mixer = Plugin.find ("mixer-api")
    local id = hold.node ["bound-id"]
    local state = mixer:call ("get-volume", id)
    local is_muted = state ~= nil and state.mute

    local muted_now = is_muted
    if not muted_now then
      muted_now = mixer:call ("set-volume", id, { mute = true })
    end

    if left > 0 then
      hold_mute (source, key, hold, round_ms, left - 1)
    else
      holds [key] = nil
      if muted_now then
        seen [key] = true
      else
        log:warning ("could not mute " .. key)
      end
    end
    return false
  end)
end

local function consider (source, node, retries)
  local key = input_key (source, node)
  -- The card may not have reported its route yet.
  if key == nil and retries > 0 then
    Core.timeout_add (round_ms, function ()
      if alive (node) then
        consider (source, node, retries - 1)
      end
      return false
    end)
    return
  end
  if key == nil or seen [key]
      or (holds [key] ~= nil and alive (holds [key].node)) then
    return
  end
  holds [key] = { node = node }
  hold_mute (source, key, holds [key], first_ms, rounds)
end

local source = Plugin.find ("standard-event-source")

-- An object manager, and no event hook: the card's monitor may have added its
-- inputs before this script loads, and a manager reports those too.
local inputs = ObjectManager {
  Interest {
    type = "node",
    Constraint { "media.class", "=", "Audio/Source" },
  },
}

inputs:connect ("object-added", function (_, node)
  consider (source, node, rounds)
end)

local function consider_all (device_id, retries)
  for node in inputs:iterate () do
    if device_id == nil
        or tonumber (node.properties ["device.id"]) == device_id then
      consider (source, node, retries)
    end
  end
end

inputs:activate ()

SimpleEventHook {
  name = "device/vexos-mute-new-routes",
  interests = {
    EventInterest {
      Constraint { "event.type", "=", "device-params-changed" },
      Constraint { "event.subject.param-id", "=", "Route" },
    },
  },
  execute = function (event)
    -- No retries: the next route change asks again.
    consider_all (event:get_subject () ["bound-id"], 0)
  end
}:register ()

-- The audio session can outlive a logout, so the start of a graphical session
-- is announced through the default metadata.
SimpleEventHook {
  name = "metadata/vexos-mute-inputs",
  interests = {
    EventInterest {
      Constraint { "event.type", "=", "metadata-changed" },
      Constraint { "metadata.name", "=", "default" },
      Constraint { "event.subject.key", "=", "vexos.mute-inputs" },
    },
  },
  execute = function ()
    seen = {}
    holds = {}
    consider_all (nil, rounds)
  end
}:register ()
