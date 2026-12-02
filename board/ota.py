# Investor's Clock - installing new versions over Wi-Fi (changed only over the USB cable).
#
# New versions of the clock program are published in the GitHub repository
# below, in the folder "clock": a manifest.json naming the version and the
# files, plus the files themselves. The clock program asks this module to:
#   - read the manifest,
#   - download the files, checking each one's size and SHA-256 fingerprint,
#   - keep the files they replace as <name>.bak,
#   - and, if the new version keeps failing, put the .bak files back.
#
# A little state survives restarts in the board's settings memory
# (microcontroller.nvm):
#   byte 0           1 = cable mode asked for (read by boot.py)
#   bytes 1..511     update state, as JSON
#   bytes 512..end   the last settings received from the iPhone app, as JSON

import binascii
import json
import os

import microcontroller

REPO = "temxyz/investors-clock"
BRANCH = "main"
BASE_URL = "https://raw.githubusercontent.com/{}/{}/clock/".format(REPO, BRANCH)
MANIFEST_URL = BASE_URL + "manifest.json"
GITHUB_HOST = "raw.githubusercontent.com"

# Files an update may never replace: these keep the clock recoverable.
PROTECTED = ("boot.py", "code.txt", "code.py", "main.py", "ota.py",
             "settings.toml", "boot_out.txt", "trusted_roots.pem")
MAX_STARTS = 3  # a new version that hasn't proved itself after this many starts is undone

NVM = microcontroller.nvm
STATE_AT, STATE_SIZE = 1, 511
SETTINGS_AT = 512

start_note = None  # set by code.txt, e.g. "UNDID v4"; the clock shows it once


# ---------- settings memory ----------
def _read_text(start, size):
    try:
        if NVM is None or len(NVM) < start + 2:
            return None
        n = NVM[start] | (NVM[start + 1] << 8)
        if n == 0 or n > size - 2:
            return None  # empty, or never written (erased memory reads 0xFF)
        return bytes(NVM[start + 2:start + 2 + n]).decode()
    except Exception as err:
        print("Settings memory read error:", repr(err))
        return None


def _write_text(start, size, text):
    data = text.encode()
    if len(data) > size - 2:
        raise ValueError("too big for settings memory")
    blob = bytes((len(data) & 255, len(data) >> 8)) + data
    if bytes(NVM[start:start + len(blob)]) != blob:  # write only if different
        NVM[start:start + len(blob)] = blob


DEFAULT_STATE = {
    "v": 0,          # version installed by the last update (0 = installed by cable)
    "prev": 0,       # version it replaced
    "pending": False,  # True until the new version has run successfully
    "tries": 0,      # starts since it was installed
    "files": [],     # files it replaced (each has a .bak)
    "skip": 0,       # a version that failed: don't install it again
    "undid": 0,      # last version that was undone, for the app to show
    "cmd": 0,        # id of the last app command carried out
}


def load_state():
    state = dict(DEFAULT_STATE)
    text = _read_text(STATE_AT, STATE_SIZE)
    if text:
        try:
            state.update(json.loads(text))
        except ValueError:
            print("Update state unreadable; starting fresh")
    return state


def save_state(state):
    _write_text(STATE_AT, STATE_SIZE, json.dumps(state))


def load_settings_text():
    try:
        return _read_text(SETTINGS_AT, len(NVM) - SETTINGS_AT)
    except Exception:
        return None


def save_settings_text(text):
    _write_text(SETTINGS_AT, len(NVM) - SETTINGS_AT, text)


def cable_asked():
    try:
        return NVM[0] == 1
    except Exception:
        return False


def ask_cable(on):
    NVM[0] = 1 if on else 0


# ---------- files ----------
def _exists(path):
    try:
        os.stat(path)
        return True
    except OSError:
        return False


def _remove(path):
    try:
        os.remove(path)
    except OSError:
        pass


def files_writable():
    """True if the clock may change its own files (Wi-Fi mode, see boot.py)."""
    try:
        with open("/.write_test", "w") as f:
            f.write("ok")
        os.remove("/.write_test")
        return True
    except OSError:
        return False


def _safe_name(name):
    if not isinstance(name, str) or not name or name in PROTECTED:
        return False
    if name.startswith("/") or ".." in name:
        return False
    if any(name.endswith(end) for end in (".bak", ".new", ".bad")):
        return False
    parts = name.split("/")
    if len(parts) > 2:
        return False
    folder = parts[0] if len(parts) == 2 else ""
    kinds = (".py", ".mpy", ".txt", ".json", ".pem")
    return folder in ("", "lib") and any(name.endswith(end) for end in kinds)


# ---------- start-up checks (called by code.txt) ----------
def boot_check():
    """Count starts of a newly installed version; undo it after too many.
    Returns a short note to show on the panel, or None."""
    state = load_state()
    if not state["pending"]:
        return None
    state["tries"] += 1
    save_state(state)
    print("New version v{} start {} of {}".format(state["v"], state["tries"], MAX_STARTS))
    if state["tries"] > MAX_STARTS:
        return undo(state, "it never finished starting")
    return None


def undo(state, why):
    """Put back the files the last update replaced. Returns a note for the panel."""
    if not files_writable():
        print("Cannot undo the update in cable mode")
        return "CANT UNDO"
    for name in state["files"]:
        path = "/" + name
        if _exists(path + ".bak"):
            _remove(path + ".bad")
            if _exists(path):
                os.rename(path, path + ".bad")  # kept for a look later
            os.rename(path + ".bak", path)
    bad = state["v"]
    state["v"] = state["prev"]
    state["pending"] = False
    state["tries"] = 0
    state["skip"] = bad
    state["undid"] = bad
    state["files"] = []
    save_state(state)
    print("Went back from v{}: {}".format(bad, why))
    return "UNDID v{}".format(bad)


def confirm():
    """Called by the clock program once it has run properly: the new version stays."""
    state = load_state()
    if state["pending"]:
        state["pending"] = False
        state["tries"] = 0
        state["undid"] = 0
        save_state(state)
        print("Version v{} confirmed".format(state["v"]))


# ---------- download and install (called by the clock program) ----------
def fetch_manifest(get):
    """get(url) returns an open HTTP response. Returns the manifest, or None if
    nothing is published yet."""
    response = get(MANIFEST_URL)
    try:
        if response.status_code == 404:
            return None
        if response.status_code != 200:
            raise OSError("GitHub HTTP {}".format(response.status_code))
        return response.json()
    finally:
        response.close()


def _download(get, url, path):
    hasher = None
    try:
        import hashlib
        hasher = hashlib.new("sha256")
    except Exception as err:
        print("No SHA-256 here; checking sizes only:", repr(err))
    response = get(url)
    size = 0
    try:
        if response.status_code != 200:
            raise OSError("HTTP {} for {}".format(response.status_code, url))
        with open(path, "wb") as f:
            for chunk in response.iter_content(chunk_size=1024):
                if chunk:
                    f.write(chunk)
                    size += len(chunk)
                    if hasher:
                        hasher.update(chunk)
    finally:
        response.close()
    digest = binascii.hexlify(hasher.digest()).decode() if hasher else None
    return size, digest


def install(manifest, get, running_version, show=None):
    """Download and switch to the version described by the manifest.
    Raises an error (and changes nothing) if any file fails its checks.
    The caller restarts the program afterwards."""
    version = int(manifest["version"])
    files = manifest["files"]
    for item in files:
        if not _safe_name(item.get("name")):
            raise ValueError("refusing file name {!r}".format(item.get("name")))
    if not files_writable():
        raise OSError("cable mode: files are read-only to the clock")

    # 1. download everything to .new files and check them
    number = 0
    for item in files:
        number += 1
        name = item["name"]
        if show:
            show("{}/{}".format(number, len(files)))
        path = "/" + name + ".new"
        try:
            size, digest = _download(get, BASE_URL + name, path)
        except Exception:
            _remove(path)
            raise
        want = item.get("sha256")
        if size != int(item["size"]) or (digest and want and digest != want):
            _remove(path)
            raise ValueError("{} failed its check ({} bytes)".format(name, size))
        print("Downloaded", name, size, "bytes")

    # 2. swap them in, keeping the old files as .bak
    names = []
    for item in files:
        path = "/" + item["name"]
        if _exists(path):
            _remove(path + ".bak")
            os.rename(path, path + ".bak")
        os.rename(path + ".new", path)
        names.append(item["name"])

    state = load_state()
    state["prev"] = running_version
    state["v"] = version
    state["pending"] = True
    state["tries"] = 0
    state["files"] = names
    save_state(state)
    print("Installed v{}; restarting into it".format(version))
