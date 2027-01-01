# Microphone mute and push-to-talk (desktop role)

## Mute

- `Super+\` mutes or unmutes the default input. One press is one toggle, however long it is held. The hardware mic-mute key does the same.
- The panel microphone icon and the on-screen indicator show the source's state. With no input there is no on-screen indicator, and the panel icon shows muted. There is no sound.
- Only the default input toggles. An application set to another device can still be heard.

## When inputs are muted

| Event | Result |
|---|---|
| A graphical session starts | Every input present is muted. |
| An input appears for the first time in the session (USB, dock, a headset in the jack) | Muted, even if you have unmuted another one. |
| A Bluetooth headset connects | Muted when its microphone is first put to use, such as at the start of a call. |
| The same input reconnects, or is plugged back into the jack | As you last left it. |
| The default input changes | No change to any input. |
| The audio service (WirePlumber) restarts | Every input is muted again. |

On a sound card, each route (internal microphone, headset jack) counts as its own input. An input is recognised by its PipeWire node and route name, so one that comes back under a new name (another USB port, another profile) is muted again. The mute is held for the first five seconds after the input appears, so an unmute in that time is undone. An application that is already recording may hear a newly connected input for a fraction of a second before the mute lands.

## Push-to-talk

Discord and Vesktop bind their own key through GNOME's GlobalShortcuts portal. It controls only what that application sends: system mute wins, so unmute the input first.

1. Pick a single key that nothing else uses, without modifiers. F13 is a good choice if your keyboard or mouse can send it. Do not use `Super+\`.
2. **Discord:** User Settings → Voice & Video → input mode "Push to Talk", then set the shortcut under Keybinds.
3. **Vesktop:** the same in its Discord settings.
4. Approve the GNOME dialog that asks to register the shortcut, and assign the key there. It can be changed later in Settings → Apps.

Do not force either client onto XWayland or give it access to raw input devices.

### Without portal support

The Nothing to Say extension has a push-to-talk mode that unmutes the whole system input while a key is held. It is off: its shortcut is empty. To use it, set a shortcut and the "push-to-talk" mode in the extension's preferences. Bind one key without modifiers: releasing a modifier first can leave the microphone open ([nothing-to-say#90](https://github.com/wbolster/nothing-to-say/issues/90)). Test that releasing the key mutes before relying on it.

## Manual test

The [desktop VM test](../tests/vm/desktop.nix) covers the shortcut and the mute policy with an emulated sound card. It cannot change a card's route or stand in for Bluetooth. These need real hardware and a second person or device on the receiving end. Record the results on [#113](https://github.com/VictoryTek/VexOS/issues/113).

1. Log in with no microphone, then connect a USB one: it is muted.
2. Connect a Bluetooth headset, start a recording or call: it is muted. Unmute it with `Super+\` and check that the other side hears you. End the call, turn the headset off and on, call again: it stays unmuted.
3. Plug a headset into the jack: its microphone is muted. Unmute, unplug, plug in again: it stays unmuted.
4. Within five seconds, plug a headset into the jack and pull it out: the internal microphone stays as you left it. Likewise, make a call of a second or two on a Bluetooth headset, then another: `Super+\` still controls what the other side hears.
5. Hold `Super+\` for five seconds: one toggle.
6. For Discord and then Vesktop, with push-to-talk set up and the client in the background:
   - Focus a native Wayland game, then an XWayland game (`xprop` picks only XWayland windows).
   - At the receiving end, check that holding transmits and releasing stops.
   - Note any game that inhibits the shortcut, and any key conflict.
7. While holding the key: change focus, keep holding past autorepeat, and release in a different order if a modifier is involved. Transmission stops on release.
8. Record with another application during the two steps above: push-to-talk does not interrupt it.
9. Mute with `Super+\` and hold push-to-talk: nothing is transmitted.
