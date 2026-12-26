# Fullscreen and minimap debugging notes (2026-12-21)

A session of fixes after using Space Grid day to day. Most issues came from how macOS reports Spaces around fullscreen apps. Each item below has the symptom, the cause, the fix and how it was checked.

## 1. Minimap missing, especially in fullscreen Spaces

- **Symptom:** After a swipe into a fullscreen app, the minimap did not show.
- **Suspected causes:** The minimap is shown right after our instant synthetic swipe, so it can be ordered front on the Space we just left. It was also placed using `NSScreen.main`, which follows keyboard focus and is unreliable in fullscreen Spaces.
- **Fix:** Place it on `NSScreen.screens.first`, and order it front again when `activeSpaceDidChangeNotification` fires (`Overlay.refront`). Also show it when jumping to a Space outside the grid, with no cell highlighted.
- **Check:** The user confirmed it showed again. Not reproducible without a real trackpad, so it was verified by hand.

## 2. Blocked-swipe feedback

- **Symptom:** A swipe into a wall or off the grid edge gave only a small 6pt nudge, easy to miss.
- **Fix:** Red bar on the edge or corner of the minimap that the swipe pointed at, and a red flash on the wall cell when it is inside the grid. Bigger nudge (10pt), and the minimap stays up longer (1.3s instead of 0.9s).
- **Check:** The user confirmed it looked good.

## 3. A fullscreen app's cell was forgotten

- **Symptom:** Unfullscreen then fullscreen an app (VS Code) and it came back unassigned, instead of in its old cell.
- **Cause 1:** `Layout.sync` renamed live cells on every refresh. Right after a switch macOS has not listed the new window yet, so the Space got the placeholder label "Fullscreen", and that got saved into the cell. Later the app came back as "Code", which did not match "Fullscreen".
- **Cause 2:** The re-created Space's window may not be listed for a moment, and nothing looked again until the next Space change.
- **Fix:** `Space.unnamed` is the placeholder, and cells are never renamed to it. A closed cell already saved under it matches the next named fullscreen Space. `Controller.refresh` retries every 0.15s, up to 20 times, while a fullscreen Space has no cell.
- **Known limit:** Matching is by app name, so two closed fullscreen windows of one app can swap cells.

## 4. The desktop left after unfullscreening was off the grid

- **Symptom:** After unfullscreening, you land on a desktop with no cell, so swipes fell through to macOS. That was disorienting.
- **Design choice:** Instead of only saying "Not in grid", give that desktop the closed fullscreen app's cell. When the app goes fullscreen again, it takes the cell back and the desktop returns to the tray (`Cell.holdFor` remembers whose cell it is).
- **First attempt (wrong):** Place a brand-new desktop. The screenshot of Mission Control showed macOS had put the window on the existing "Desktop 2", so nothing was new.
- **Second attempt:** Place the desktop you are on (`tracker.current`) in the cell of a fullscreen Space that closed in the last 5 seconds (`closedAt`). Still not enough on its own.
- **Root cause:** macOS can drop the closed fullscreen Space from its list a beat after the switch, so the first refresh still saw it as open. Fix: if we land off the grid, refresh again at 0.5s and 1.5s, and only then show "Not in grid" if the Space is still unplaced.
- **Check:** The user confirmed swipes work almost instantly after unfullscreening.

## 5. Minimap only on the freshly fullscreened Space

- **Symptom:** After a restart of the app while a fullscreen app was active, the minimap showed only on that fullscreen Space.
- **Cause (best guess):** A single minimap window created once can end up stuck on one Space.
- **Fix:** Create the panel fresh for each showing and discard it when it fades (`Overlay.makePanel`).
- **Check:** The user confirmed the minimap shows on every Space.

## 6. Fullscreen title bar stuck open (not a Space Grid bug)

- **Symptom:** In some fullscreen apps the title bar stayed revealed over the app, even with the cursor still.
- **Ruled out:** Space Grid (it happened with the app quit) and the macOS menu bar setting.
- **Outcome:** It stopped after other background software was disabled and the Mac was restarted. Which of the two mattered was not confirmed. If it comes back with all other tools off, it is a macOS bug to report with Feedback Assistant.

## Debugging tips from this session

- Use `/usr/bin/log`, not `log`: in zsh, `log` is a builtin and fails with "too many arguments".
- The app's `NSLog` lines did not show in the unified log for the installed app, so debugging was by reading code and asking for screenshots. A debug line written to a file would be the next step.
- `./build.sh` runs the self-test (`SpaceGrid --self-test`). It covers the cell-memory rules in `layoutSelfTest`.
- Gestures, the minimap and fullscreen transitions need a real trackpad. They cannot be driven from a script.

# Moving one app to another desktop (2026-12-25)

- **What fails on macOS 27.2 (SIP on):** `CGSMoveWindowsToManagedSpace`, `SLSAddWindowsToSpaces` and the `SLSSpaceSetCompatID` workaround all do nothing for another app's window.
- **What works:** hold the window's title bar with synthetic mouse events, press Ctrl+arrow, let go (`Mover.carry`). The instant synthetic swipe is ignored while the mouse is held.
- **Stuck Control key:** posting the arrow with only the Control flag set left Control held for the whole session, so every click became a right-click. Control must be pressed and released as its own key.
- **Window at the right screen edge didn't move:** macOS holds a window back for about 34 points when it's dragged sideways off the edge it touches, so a short sideways drag did nothing. `Mover.carry` drags down instead, until the window follows.
- **Moves from a desktop you weren't on failed:** the swipe to that desktop came while macOS was still finishing the drop, and was ignored. `visit` in `Controller.move` retries.
- **The editor stays open during a move:** `pinEditor` puts it on every Space, above other windows, and makes it ignore the mouse, because it often covers the title bar that has to be grabbed.
- **The editor closed on the second move:** the "click elsewhere closes it" monitor left from the first move caught our own synthetic click. `pinEditor` removes it first.
- **Known annoyance:** the desktop switches and pointer jumps show behind the editor. Idea, not built: hold a still picture of the screen behind the editor until the move is done.
- **Check:** scripted runs moved System Settings between two adjacent desktops, in both directions, with the editor as a window and as a popover. Not tested: a fullscreen Space between the two desktops, apps with several windows, and browsers with tabs.
