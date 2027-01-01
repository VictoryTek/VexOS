# Microphone mute and push-to-talk (desktop role)

## Mute

- `Super+\` mutes or unmutes the default input. One press is one toggle, however long it is held. The hardware mic-mute key does the same.
- The panel microphone icon and the on-screen indicator show the source's state. With no input there is no on-screen indicator, and the panel icon shows muted. There is no sound.
- Only the default input toggles. An application set to another device can still be heard.

## When inputs are muted

| Event | Result |
|---|---|
| Login | Every input present is muted. |
| An input appears for the first time in the session (USB, Bluetooth, dock) | Muted, even if you have unmuted another one. |
| The same input reconnects | As you last left it. |
| The default input changes | No change to any input. |
| The audio session restarts | Counts as a new session: muted. |

An input is recognised by its PipeWire node name, so one that comes back under a new name (another USB port, another profile) is muted again. The mute is held for the first five seconds after the input appears, so an unmute in that time is undone.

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

The [desktop VM test](../tests/vm/desktop.nix) covers the shortcut and the mute policy with an emulated sound card. These need real hardware and a second person or device on the receiving end. Record the results on [#113](https://github.com/VictoryTek/VexOS/issues/113).

1. Log in with no microphone, then connect a USB one: it is muted.
2. Connect a Bluetooth headset, unmute it, turn it off and on: it stays unmuted.
3. Hold `Super+\` for five seconds: one toggle.
4. For Discord and then Vesktop, with push-to-talk set up and the client in the background:
   - Focus a native Wayland game, then an XWayland game (`xprop` picks only XWayland windows).
   - At the receiving end, check that holding transmits and releasing stops.
   - Note any game that inhibits the shortcut, and any key conflict.
5. While holding the key: change focus, keep holding past autorepeat, and release in a different order if a modifier is involved. Transmission stops on release.
6. Record with another application during steps 4 and 5: push-to-talk does not interrupt it.
7. Mute with `Super+\` and hold push-to-talk: nothing is transmitted.
