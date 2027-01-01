-- Mutes each audio input the first time it appears in a session. One that
-- reconnects keeps what the user last chose. The session starts with
-- WirePlumber, so the list of inputs already seen lives only in memory.

log = Log.open_topic ("s-vexos-mic")

local seen = {}

-- WirePlumber restores a device's saved state at some point after its node
-- appears, which can undo an early mute. The mute is held for the first
-- `rounds` times `round_ms`.
local round_ms = 500
local rounds = 10

local function hold_mute (node, name, left)
  Core.timeout_add (round_ms, function ()
    local id = node ["bound-id"]
    -- gone again: the next appearance starts over
    if seen [name] or id == nil then
      return false
    end

    local mixer = Plugin.find ("mixer-api")
    local state = mixer:call ("get-volume", id)
    local is_muted = state ~= nil and state.mute
    if not is_muted then
      mixer:call ("set-volume", id, { mute = true })
    end

    if left > 1 then
      hold_mute (node, name, left - 1)
    else
      seen [name] = true
      if not is_muted then
        log:warning ("the mute of " .. name .. " did not hold")
      end
    end
    return false
  end)
end

SimpleEventHook {
  name = "node/vexos-mute-new-inputs",
  interests = {
    EventInterest {
      Constraint { "event.type", "=", "node-added" },
      Constraint { "media.class", "=", "Audio/Source" },
    },
  },
  execute = function (event)
    local node = event:get_subject ()
    local name = node.properties ["node.name"]
    if not seen [name] then
      hold_mute (node, name, rounds)
    end
  end
}:register ()
