<p align="center">
  <img src="../brand/aion/Icon.png" width="96" height="96" alt="ICHOR app icon">
</p>

# ICHOR for macOS · Preview 6

ICHOR.app is a local terminal built on the ICHOR 0.12 Blood core and the Metal view used by NEKYIA. Each tab opens a new shell. Existing NEKYIA sessions, projects and agent settings stay separate.

Preview 6 [reuses rows across scrolling](viewport.md) and skips identical status updates. Selection and cursor placement stay in visible row order.

## Install the preview

Use a Mac with Apple silicon, Metal and macOS 26 or later. The standalone app
includes its terminal engine. You can run it without NEKYIA, Blood or Xcode.

1. Get the DMG and `SHA256SUMS` from the same [GitHub release](https://github.com/Neky777/ichor/releases).
2. In the folder containing both files, run `shasum -a 256 -c SHA256SUMS`. Check for `OK` next to the exact image you downloaded. Stop if the check fails.
3. Open the DMG, drag **ICHOR** to **Applications**, then eject the disk image.
4. Open **ICHOR** from Applications. Press **⌘T** for another tab or **⌘F** to search.

### First launch

This preview uses an ad hoc signature. It has no Apple Developer ID signature
or Apple notarization. The checksum checks the download against the release
file. It cannot verify the developer's identity.

If macOS says it cannot verify the developer, first confirm you trust the
source and the checksum matches. After trying to open ICHOR, go to
**System Settings → Privacy & Security → Open Anyway** for ICHOR.
See [Apple's instructions](https://support.apple.com/en-us/102445).
If macOS reports damage or malware, stop and do not open the app.

Updates are manual. Quit ICHOR after finishing your shell sessions, then
replace the copy in Applications with the new release.

## Build and run

Use an Apple Silicon Mac with macOS 26 or later, Metal, the Apple command line tools and [Blood 0.0.25](https://github.com/anomalyco/blood/releases/tag/v0.0.25). From the repository root, run the following commands.

```sh
make app
open build/ICHOR.app
```

The build copies the original [Aion icon set](../brand/aion/README.md) and [license notices](../THIRD_PARTY.md) into the bundle, signs the app ad hoc and verifies the signature. Run [`make dmg`](../CONTRIBUTING.md#package-a-macos-preview) to package the app in `dist/`. The existing `make metal` target still builds the single-pane lab.

## Work in a terminal

| Shortcut | Action |
| --- | --- |
| ⌘N | Open a window in your home directory |
| ⌘T | Create a tab in the selected shell’s working directory |
| ⌘O | Choose a folder for a new terminal |
| ⌘1 through ⌘8, ⌘9 | Select a tab by position, or the last tab with ⌘9 |
| ⇧⌘[ and ⇧⌘] | Select the previous or next tab |
| ⌘F, ⌘G, ⇧⌘G | Find text, go forward or go back |
| ⌘C, ⌘V, ⌘A | Copy, paste or select all in the focused terminal, including on a Russian layout |
| ⌘=, ⌘−, ⌘0 | Change the font size in this tab or return to 14 pt |
| ⌘↓ | Follow new output |
| ⌘W, ⌘Q | Close the tab or quit ICHOR |

App menus follow the system language, with Russian and English available. Use the Window menu to move a tab into a separate window or merge windows. A new tab inherits the current text size. The range is 10–28 pt. Sizes reset on relaunch.

## Local session behavior

- ICHOR runs the shell from your macOS account interactively with `-i`, using `/bin/zsh` as a fallback. Interactive shell startup files still run. A login-only startup file may not run.
- The new shell receives home, user and shell information, a fixed path with Homebrew and system tools, a UTF-8 locale, `TERM=xterm-256color`, `COLORTERM=truecolor` and `TERM_PROGRAM=ICHOR`. Credentials and sockets from the process that launched the app are not automatically passed through.
- A new tab takes its directory from the shell process. If the system cannot report that directory, the tab starts in the original folder. Window titles supplied by programs only affect the label.
- Output and up to 10,000 lines of scrollback live in memory. The shell and the programs inside it can still save their own history. A clean shell exit closes the tab. A nonzero exit leaves the final screen available for reading and copying.
- Closing a tab ends its local session. There is no detach or restore. ICHOR checks the foreground process group before closing a tab and checks all tabs on quit. Cancel keeps the session running. Shell builtins, a program that replaces the shell and background jobs can escape foreground detection. Save important work first.
- After an explicit close, the app signals the foreground group of that session and the shell. It gives the shell half a second to handle the hangup before escalating. Independently detached jobs have their own lifetime.

## Verify

Run `make app-check` in a logged-in macOS graphical session. The tests use disposable homes and local `/bin/sh` processes. They cover terminal size, input isolation, foreground jobs, output before exit, native tab selection, current directory, search, zoom, close and quit cancellation, and shell cleanup. The window check briefly shows test windows. It needs no model accounts, network or access to NEKYIA.

To check a packaged build manually, open two tabs, run `sleep 20` in one and switch to the other. Press ⌘Q and choose Cancel. Return to the first tab and press Control-C. Both shells should still accept input.

## Keyboard echo and scrolling

The view remembers the cursor and grid revision for up to 50 ms after keyboard input. A cursor move or damage on its row can trigger an immediate draw once per display interval. This remains a heuristic. The PTY supplies all visible text.

For 120 ms after a qualifying change, the Metal layer can present without waiting for vertical sync. This can reduce latency and can also cause uneven frame spacing or tearing during typing. The display link still schedules ordinary output. A wheel gesture, mouse press, loss of focus or entry into history ends priority. The next draw restores synchronization without an expiry timer. Covered panes keep their existing resource retirement policy.

The wheel accumulates signed motion over complete grid cells. Switching between local scrollback and terminal mouse reporting starts a fresh accumulation. A height-only resize preserves the first visible history row and selection while those rows still exist. Rewrapping to a new column count clears both.

For an embedded measurement, set `nextFrameTiming` once before feeding the echo. The callback reports Core Animation host times for draw entry, drawable acquisition, return from submission, GPU end and presentation. GPU end can be unavailable and a dropped drawable has a zero presentation timestamp. Use `make cadence` to sample mixed terminal output and echo on a visible Mac desktop. These timestamps exclude hardware key travel and panel scanout.
