# OpenQuill

A free, open-source handwriting notebook for iPad. It draws with PencilKit, the ink engine behind
Apple Notes. There are no accounts, ads or tracking, and notes stay on your iPad.

Requires iPadOS 17 or later.

## Features

- Notebooks with blank, lined, grid or dotted pages
- Apple's tool palette: pens, highlighter, eraser, lasso and ruler
- PDF import, markup and export; the original PDF text stays selectable
- Text boxes and photos
- Optional shape snapping for lines, ellipses, triangles and rectangles
- Audio recording that highlights your writing during playback; tap writing to jump to that moment
- Single-file backups you can keep in Files, iCloud Drive or Google Drive

## Install from Windows

1. On GitHub, open **Actions**, choose the latest successful **Build**, and download
   `OpenQuill-unsigned-ipa`. Unzip it to get `OpenQuill-unsigned.ipa`.
2. Install [Sideloadly](https://sideloadly.io) or [AltStore](https://altstore.io), connect the iPad, and
   install the IPA with your Apple ID.
3. On the iPad, turn on **Settings › Privacy & Security › Developer Mode**, then trust your Apple ID
   under **Settings › General › VPN & Device Management**.

With a free Apple ID the app stops opening after 7 days until you install it again. Reinstall over the
existing app: **deleting the app deletes your notes.** Make backups regularly.

## Using it

- Swipe with a finger to turn pages. Swiping past the last page adds a new one.
- No Apple Pencil? Turn on **Draw with Finger** in the ••• menu, and turn pages with the arrows.
- The text-cursor button switches between writing and moving text and images.

## Develop

`Core` holds storage, backups, shape recognition and audio timing, and has no UI. `App` is the iPad app.
On a Mac:

```sh
brew install xcodegen
swift test --package-path Core
xcodegen generate
open OpenQuill.xcodeproj
```

To keep the pencil fast, never do work while a stroke is in progress. The canvas is a plain
`PKCanvasView`; saving and shape snapping run only after a stroke ends.

## License

[MIT](LICENSE)
