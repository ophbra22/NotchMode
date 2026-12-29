# NotchMode

Notch around the camera: Codex (weekly), Claude, and Antigravity usage, a "keep Mac awake" button, and a file shelf.

## Install
Double-click `התקנה.command` (if macOS blocks it: right-click → Open).
Or in Terminal:  `cd <this folder> && ./build.sh`

The app installs to ~/Applications/NotchMode.app and starts automatically at login.

## Usage
- Hover over a ring → usage card. Hover over the notch → the shelf opens.
- Drag files onto the notch to keep them; drag them out (or "הכל" for all of them) wherever you want. Double-click opens the file.
- The cup = Mac stays awake (even with the lid closed). A password is needed the first time only. Turns off automatically at 10% battery or when the app quits.
- Right-click on the notch: refresh, start at login, clear shelf, quit.

## Diagnostics
`./build.sh --probe` prints what each service returns.
