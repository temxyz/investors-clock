# Investor's Clock - start-up settings (changed only over the USB cable).
#
# Decides who may change the files on the CIRCUITPY drive:
#
#   Wi-Fi mode (normal)  The clock may change its own files, so it can install
#                        new versions from GitHub by itself. A computer sees the
#                        drive as read-only.
#   Cable mode           A computer may change the files, as before.
#                        To get it: hold the UP button while pressing RESET,
#                        or turn on "Cable mode" in the iPhone app.
#
# This file runs only when the board powers up or is reset, not when a
# program file changes.

import board
import digitalio
import microcontroller
import storage

held = False
try:
    button = digitalio.DigitalInOut(board.BUTTON_UP)
    button.switch_to_input(pull=digitalio.Pull.UP)  # pressed = low
    held = not button.value
    button.deinit()
except Exception as err:
    print("UP button not readable:", err)

asked = False
try:
    asked = microcontroller.nvm[0] == 1  # set by the clock when the app asks for cable mode
except Exception as err:
    print("Settings memory not readable:", err)

if held or asked:
    print("Cable mode: a computer may change the files")
else:
    storage.remount("/", readonly=False)
    print("Wi-Fi mode: the clock may change its own files")
