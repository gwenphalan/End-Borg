# Steam gaming workspace

`dots/.config/hypr/custom/steam.lua`, loaded by `custom/execs.lua`, manages
Steam windows using native Hyprland Lua events. No daemon, Steam launch options,
session-bus calls, process suspension, or disk-backed runtime state is needed.

The first detected Big Picture/game window creates a numbered workspace above
the highest existing positive workspace ID, with display name `Steam`. Positive
IDs preserve the shell's numbered workspace bar and navigation. Later game
windows share this workspace. A foreground window follows the move; background
windows move silently. Existing unrelated workspaces are not repurposed.

Big Picture and newly detected games become fullscreen. While any detected game
window remains open, Big Picture is taken out of fullscreen and parked silently
on `special:steam-big-picture-<workspace ID>`. This is Hyprland's special-workspace
equivalent of minimizing; Steam continues running. Its activation requests are
suppressed while parked. After the last game window closes, Big Picture returns
fullscreen. Restoration does not change the user's workspace or steal focus from
an unrelated window. A 250ms event debounce avoids reacting midway through close
and launch transitions; the gaming workspace remains persistent for the session.

Detection is deliberately specific:

- Big Picture: class `steam` (case insensitive), exact title
  `Steam Big Picture Mode`. A later title change is also detected.
- Games: class `steam_app_<positive numeric app ID>`. Class changes after launch
  are detected. All matching game windows count until the last one closes.
- Native games with other app IDs need an exact class entry in
  `extra_game_classes` near the top of the module. Inspect `hyprctl clients -j`
  to obtain that class. Generic Wine, `.exe`, Steam chat, library, and updater
  windows are not classified as games. Non-Steam shortcuts without a matching
  class also need an explicit entry.

Once admitted, game windows are not repeatedly moved or forced fullscreen on
title changes: manual workspace moves/fullscreen toggles remain possible.
Exiting Big Picture clears the fullscreen state imposed by this controller,
including when its window was parked. Reload discovers the `Steam` workspace or
recovers the destination ID from the parked workspace name.

For manual recovery, move the parked Steam window to a numbered workspace using
the existing window controls. Removing this module while Big Picture is parked
does not automatically bring it back; restore it before disabling the module.

## Validation and deployment

Run `python tools/validate.py --tests`. The allowlist includes
`tests/test_steam_workspace.lua`, an offline compositor mock exercising allocation,
multiple games, close-before-unmap, focus preservation, delayed classification,
reload recovery, persistence release, and exiting Big Picture. The runner provides
temporary HOME/XDG directories and no live compositor or session bus access.

Hyprland 0.57.2 accepts this module with isolated `--verify-config`. Timers are
created lazily only for relevant window events because this version's verifier
crashes when a timer is constructed with no runtime event loop. Neither static
parsing nor the mock proves real Steam/Proton behavior or rendered output.

Deployment remains separate under [DEPLOYMENT.md](DEPLOYMENT.md). After authorized
activation, verify Big Picture entry, a real game launch/exit, multiple game
windows, leaving for another workspace before game exit, and reload during a
game. No live desktop deployment or physical gameplay trial is claimed here.

API references: [Lua events](https://wiki.hypr.land/0.57.0/configuring/core/advanced-configuration/events/),
[dispatchers](https://wiki.hypr.land/configuring/core/dispatchers/), and
[special-workspace minimization](https://wiki.hypr.land/configuring/code-snippets/#minimize-windows-using-special-workspaces).
