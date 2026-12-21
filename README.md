# macos-grid-switcher

Space Grid is a macOS menu bar app that arranges your Spaces in a grid instead of one long row. Swipe with three fingers to move up, down, left, right or diagonally. Moves are instant, and a small minimap shows where you are.

## How it works

- **Grid editor:** click the menu bar icon and drag Space thumbnails into cells, or click a thumbnail to go straight to that Space. The grid can be up to 5x5. Cells you leave empty are walls: you can't swipe into them.
- **Three-finger swipes** on a Space in the grid move you within the grid. On a Space that isn't in the grid (the minimap says "Not in grid"), and whenever an external display is connected, macOS swipes work as usual.
- **Fullscreen apps** count as Spaces. If one closes, its cell becomes a wall until that app goes fullscreen again. If it closed because you left fullscreen, the desktop that appears takes its cell meanwhile, and gives it back when the app returns to fullscreen.

While you're on a grid Space, a three-finger swipe up moves you in the grid, so open Mission Control with its key or Ctrl+Up.

## Requirements

- Apple silicon Mac. Developed and tested on macOS 27; other versions are untested.
- Xcode command line tools, to build it.
- Permissions: Accessibility (to read swipes) and Screen Recording (for thumbnails; without it, the editor shows icons).

## Build and install

```sh
./build.sh install
```

This builds the app, runs its self-test, copies it to `/Applications` and launches it. If you have an Apple Development certificate, the app is signed with it, so macOS keeps its permissions across rebuilds. Otherwise it's signed ad hoc, and you may need to grant the permissions again after each rebuild. Set `SIGN_IDENTITY` to use a different certificate.

If the menu bar icon is missing, it may be hidden by a menu bar manager, or by macOS because the menu bar is full (common on MacBooks with a notch). Open Space Grid again from Spotlight to get the editor in a window.

Settings are behind the gear in the editor: on/off, invert up/down, open at login.

## Limits

- It uses private macOS APIs (Spaces, window capture, trackpad touches and synthetic Dock swipes), so a macOS update can break it, and it can't be on the App Store.
- Thumbnails are redrawn from each Space's windows when you open the editor. They're kept in memory only, never saved to disk.
- It only works on the built-in display. With an external display connected, or the lid closed, macOS swipes work as usual.

## Credits

Instant Space switching is based on [InstantSpaceSwitcher](https://github.com/jurplel/InstantSpaceSwitcher) by jurplel (MIT). A copy with one added function is in `vendor/iss`.

## License

MIT. See [LICENSE](LICENSE).
