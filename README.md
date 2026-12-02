# Investor's Clock

A desk LED stock ticker: Adafruit Matrix Portal S3 + 64×32 HUB75 panel, running
CircuitPython, with an iPhone app.

| Folder   | What it is |
|----------|------------|
| `clock/` | The clock program. The clock downloads new versions from here by itself. |
| `board/` | Start-up files installed once over USB: `boot.py`, `code.txt`, `ota.py`. |
| `ios/`   | The SwiftUI iPhone app (open `ios/InvestorsClock/InvestorsClock.xcodeproj`). |
| `tools/` | `make_manifest.py` writes `clock/manifest.json`. |

## Publishing a new clock version

1. Edit `clock/clock_app.py` and raise `FW_VERSION`.
2. Run `python3 tools/make_manifest.py`.
3. Commit and push to `main`.

The clock looks for a new version every 6 hours, or straight away when the app
asks ("Look for a new clock program now"). It checks each file's size and
SHA-256, keeps the previous files as `.bak`, and goes back to them if the new
version crashes or never finishes starting.

## Wi-Fi mode and cable mode

- **Wi-Fi mode** (normal): the clock may change its own files, so it can update
  itself; a computer sees the CIRCUITPY drive as read-only.
- **Cable mode**: a computer can edit the files over USB. Hold **UP** while
  pressing **RESET**, or turn on "Cable mode" in the app.

## Buttons

- **UP**: update prices (and settings from the app) now.
- **DOWN**: next stock; at night, lights the panel for 30 seconds.
