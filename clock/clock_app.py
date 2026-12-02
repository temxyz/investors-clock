# Investor's Clock - live stock prices on an Adafruit Matrix Portal S3 + 64x32 panel.
#
#   row 1  ticker and % change since yesterday's close
#   row 2  last price and an up/down arrow
#   row 3  US market session (PRE / OPEN / AFTER / CLOSED) and time left
#   bottom a bar that fills as the session goes on
#   corner a small dot, lit while Wi-Fi is on
#
# Buttons on the board:  UP = update now,  DOWN = next ticker,
#                        hold DOWN for 3 seconds = Wi-Fi setup from a phone.
#
# The iPhone app sends settings through Adafruit IO (feed "clock-settings"); the
# clock reads them during its normal updates and reports back on "clock-status".
# New versions of this file arrive from GitHub by themselves (see ota.py).
#
# Wi-Fi is normally set up from a phone (see wifi_setup.py). Set these in
# settings.toml on the CIRCUITPY drive:
#   CIRCUITPY_WIFI_SSID / CIRCUITPY_WIFI_PASSWORD   2.4 GHz Wi-Fi, used if none was set up from a phone
#   FINNHUB_API_KEY                                 free key from finnhub.io
#   TICKERS                                         used until the app sends a watchlist
#   QUOTE_SECONDS                                   how often to fetch prices while the market is open
#   ADAFRUIT_AIO_USERNAME / ADAFRUIT_AIO_KEY        your Adafruit IO login, for the app

FW_VERSION = 3

import gc
import json
import os
import rtc
import ssl
import supervisor
import time

import board
import displayio
import framebufferio
import microcontroller
import rgbmatrix
import terminalio
import wifi
import adafruit_connection_manager
import adafruit_ntp
import adafruit_requests
from adafruit_display_text import label

import ota
import wifi_setup

# ---------- settings ----------
NO_RED = True  # red flickers (loose plug), so red is never used
WIFI_TX_POWER = 8.5  # dBm; lower than the default to reduce interference with the panel
MAX_TICKERS = 12


def setting(name, default):
    value = os.getenv(name)
    return default if value in (None, "") else value


def clean_symbol(value):
    """Upper-case ticker made only of safe characters, or None."""
    if not isinstance(value, str):
        return None
    symbol = value.strip().upper()
    if not symbol or len(symbol) > 15:
        return None
    for ch in symbol:
        if not ("A" <= ch <= "Z" or "0" <= ch <= "9" or ch in ".-:^"):
            return None
    return symbol


SSID = setting("CIRCUITPY_WIFI_SSID", "")
PASSWORD = setting("CIRCUITPY_WIFI_PASSWORD", "")
_saved_ssid, _saved_password = wifi_setup.load_wifi()
if _saved_ssid:
    SSID, PASSWORD = _saved_ssid, _saved_password  # chosen in setup mode on a phone
API_KEY = setting("FINNHUB_API_KEY", "")
AIO_USER = str(setting("ADAFRUIT_AIO_USERNAME", "")).strip()
AIO_KEY = str(setting("ADAFRUIT_AIO_KEY", "")).strip()
TICKERS = []
for _t in str(setting("TICKERS", "AAPL,MSFT,NVDA,SPY")).split(","):
    _s = clean_symbol(_t)
    if _s and _s not in TICKERS:
        TICKERS.append(_s)
QUOTE_SECONDS = max(15, int(setting("QUOTE_SECONDS", 60)))
CLOSED_QUOTE_SECONDS = 600  # prices barely move outside regular hours, so fetch less often
UPDATE_CHECK_SECONDS = 6 * 3600  # how often to look for a new version on GitHub
STATUS_SECONDS = 15 * 60  # how often to tell the app the clock is alive

HAVE_WIFI = SSID and SSID != "your-network-name"
HAVE_KEY = API_KEY and API_KEY != "paste-your-key-here"
HAVE_AIO = bool(AIO_USER and AIO_KEY)
QUOTE_URL = "https://finnhub.io/api/v1/quote?symbol={}&token={}"
AIO_HOST = "io.adafruit.com"
AIO_FEEDS = "https://io.adafruit.com/api/v2/{}/feeds/".format(AIO_USER)

# ---------- display ----------
displayio.release_displays()
matrix = rgbmatrix.RGBMatrix(
    width=64,
    height=32,
    bit_depth=1,  # every LED fully on or off: no flashing to make shades
    rgb_pins=[board.MTX_R1, board.MTX_G1, board.MTX_B1,
              board.MTX_R2, board.MTX_G2, board.MTX_B2],
    addr_pins=[board.MTX_ADDRA, board.MTX_ADDRB, board.MTX_ADDRC, board.MTX_ADDRD],
    clock_pin=board.MTX_CLK,
    latch_pin=board.MTX_LAT,
    output_enable_pin=board.MTX_OE,
)
display = framebufferio.FramebufferDisplay(matrix, auto_refresh=False)  # redraw only when told

# With every LED simply on or off, only 7 colours exist.
# This panel has its green and blue LEDs swapped: 0x0000FF lights the GREEN
# LEDs and 0x00FF00 lights the BLUE ones. The values below allow for that.
PANEL_COLOURS = {"green": 0x0000FF, "blue": 0x00FF00, "cyan": 0x00FFFF}
if not NO_RED:
    PANEL_COLOURS["red"] = 0xFF0000
WHITE = 0x00FFFF   # cyan: ticker names
AMBER = 0x00FFFF   # cyan: session, bar and Wi-Fi dot
GREEN = PANEL_COLOURS["green"]  # price up
RED = PANEL_COLOURS["blue"]     # price down (blue: red isn't reliable on this panel)

FONT = terminalio.FONT  # 6 px wide; capitals are 8 px tall


def text(x, y, colour, anchor=(0, 0)):
    lbl = label.Label(FONT, text=" ", color=colour)
    lbl.anchor_point = anchor
    lbl.anchored_position = (x, y)
    return lbl


root = displayio.Group()
# Letters sit 2 px below each label's top edge: rows 0-7, 10-17 and 20-27.
ticker = text(1, -2, WHITE)
change = text(64, -2, GREEN, anchor=(1, 0))
price = text(1, 8, GREEN)
session = text(1, 18, AMBER)
countdown = text(64, 18, WHITE, anchor=(1, 0))
for item in (ticker, change, price, session, countdown):
    root.append(item)

# Up / down arrow, 7 x 7 pixels
arrow_bmp = displayio.Bitmap(7, 7, 3)
arrow_pal = displayio.Palette(3)
arrow_pal[0] = 0x000000
arrow_pal.make_transparent(0)
arrow_pal[1] = GREEN
arrow_pal[2] = RED
root.append(displayio.TileGrid(arrow_bmp, pixel_shader=arrow_pal, x=56, y=11))
arrow_state = None


def draw_arrow(direction):
    """1 = up, -1 = down, 0 = none."""
    global arrow_state
    if direction == arrow_state:
        return
    arrow_state = direction
    arrow_bmp.fill(0)
    if direction == 0:
        return
    up = direction > 0
    for r in range(7):
        half = r // 2  # widths 1,1,3,3,5,5,7
        row = r if up else 6 - r
        for c in range(7):
            if abs(c - 3) <= half:
                arrow_bmp[c, row] = 1 if up else 2


def set_colours(up_name, down_name):
    """Colours for rising and falling prices, by name (green, blue, cyan)."""
    global GREEN, RED
    GREEN = PANEL_COLOURS.get(up_name, PANEL_COLOURS["green"])
    RED = PANEL_COLOURS.get(down_name, PANEL_COLOURS["blue"])
    if arrow_pal[1] != GREEN:
        arrow_pal[1] = GREEN
    if arrow_pal[2] != RED:
        arrow_pal[2] = RED


# Session progress bar on pixel rows 30-31
bar_bmp = displayio.Bitmap(64, 2, 2)
bar_pal = displayio.Palette(2)
bar_pal[0] = 0x000000
bar_pal.make_transparent(0)
bar_pal[1] = AMBER
root.append(displayio.TileGrid(bar_bmp, pixel_shader=bar_pal, x=0, y=30))
bar_filled = None


def draw_bar(fraction):
    global bar_filled
    filled = int(64 * max(0.0, min(1.0, fraction)))
    if filled == bar_filled:
        return
    bar_filled = filled
    for x in range(64):
        v = 1 if x < filled else 0
        bar_bmp[x, 0] = v
        bar_bmp[x, 1] = v


# Wi-Fi indicator: a 2 x 2 dot in the bottom-right corner, lit while Wi-Fi is on.
dot_bmp = displayio.Bitmap(2, 2, 2)
dot_pal = displayio.Palette(2)
dot_pal[0] = 0x000000
dot_pal.make_transparent(0)
dot_pal[1] = AMBER
root.append(displayio.TileGrid(dot_bmp, pixel_shader=dot_pal, x=62, y=28))


def show_wifi_dot(on):
    dot_bmp.fill(1 if on else 0)
    display.refresh()


display.root_group = root


def set_text(lbl, value, colour=None):
    """Change a label only if something actually changed."""
    if lbl.text != value:
        lbl.text = value
    if colour is not None and lbl.color != colour:
        lbl.color = colour


# ---------- buttons ----------
# DOWN held while the clock starts: go straight to Wi-Fi setup.
down_at_start = False
try:
    import digitalio
    _down = digitalio.DigitalInOut(board.BUTTON_DOWN)
    _down.switch_to_input(pull=digitalio.Pull.UP)  # pressed = low
    down_at_start = not _down.value
    _down.deinit()
except Exception as err:
    print("DOWN button not readable:", repr(err))

buttons = None
try:
    import keypad
    buttons = keypad.Keys((board.BUTTON_UP, board.BUTTON_DOWN), value_when_pressed=False, pull=True)
except Exception as err:
    print("Buttons not available:", repr(err))


def button_events():
    """(key, pressed) since last time. key 0 = UP, 1 = DOWN; pressed False = let go."""
    events = []
    if buttons is None:
        return events
    event = buttons.events.get()
    while event:
        events.append((event.key_number, event.pressed))
        event = buttons.events.get()
    return events


# ---------- quotes ----------
quotes = {}  # symbol -> (price, percent change), or "N/A" for an unknown symbol
key_problem = None  # message to show if the API key is missing or rejected
last_error = None  # short error code shown in place of a missing price


def is_cert_error(err):
    """True if the secure connection failed because a certificate wasn't trusted.
    -12288 means the board's built-in certificate list doesn't know the
    authority that signed the server's certificate."""
    text = repr(err)
    return any(k in text for k in ("12288", "9984", "X509"))


def describe(err):
    """A short (max 10 character) code for an error, to show on the panel."""
    if isinstance(err, MemoryError):
        return "NO MEMORY"
    if is_cert_error(err):
        return "CERT ERR"
    code = getattr(err, "errno", None)
    if isinstance(err, OSError) and isinstance(code, int):
        return "NET {}".format(code)
    return type(err).__name__[:10]


def format_price(value):
    return "{:.0f}".format(value) if value >= 10000 else "{:.2f}".format(value)


def show_message(top, middle):
    set_text(ticker, top, WHITE)
    set_text(change, "")
    set_text(price, middle, WHITE)
    draw_arrow(0)


def show_quote(symbol):
    q = quotes.get(symbol)
    if q is None:
        show_message(symbol[:10], last_error or "...")
        return
    if q == "N/A":
        show_message(symbol[:10], "N/A")
        return
    last, pct = q
    direction = 1 if pct > 0 else -1 if pct < 0 else 0
    colour = GREEN if direction > 0 else RED if direction < 0 else WHITE
    pct_text = "{:+.1f}%".format(pct)
    if len(symbol) + len(pct_text) > 9:  # the top row holds 10 characters
        pct_text = "{:+.0f}%".format(pct)
    set_text(ticker, symbol[: max(1, 9 - len(pct_text))], WHITE)
    set_text(change, pct_text, colour)
    set_text(price, format_price(last), colour)
    draw_arrow(direction)


# Keep each update short: Wi-Fi activity is what disturbs the panel.
REQUEST_TIMEOUT = 8  # seconds per request
RETRY_UNTIL = 12     # only retry a failed request this many seconds into an update
UPDATE_LIMIT = 20    # stop fetching more tickers after this many seconds
update_started = 0


# ---------- secure connections ----------
# A server's certificate can be signed by different authorities over time. If the
# board's built-in list doesn't trust it, the clock tries the root certificates in
# trusted_roots.pem one at a time (the board accepts only one extra root per
# connection setup) and remembers, per server, the one that works.
def load_roots(path="/trusted_roots.pem"):
    roots = []
    try:
        with open(path) as f:
            name = "?"
            pem = []
            for line in f:
                line = line.strip()
                if line.startswith("#"):
                    name = line[1:].strip()
                elif line:
                    pem.append(line)
                    if line.startswith("-----END"):
                        roots.append((name, "\n".join(pem) + "\n"))
                        pem = []
    except OSError:
        print("No", path, "- only the built-in certificates will be used")
    return roots


ROOTS = load_roots()
pool = None    # network connection pool, kept for the whole run
trust = {}     # server -> None (built-in certificates) or an index into ROOTS
sessions = {}  # None or index -> HTTPS session


def make_session(index):
    """An HTTPS session that trusts the built-in list (None) or one root from ROOTS."""
    if index is None:
        context = adafruit_connection_manager.get_radio_ssl_context(wifi.radio)
        return adafruit_requests.Session(pool, context, session_id="builtin")
    context = ssl.create_default_context()
    context.load_verify_locations(cadata=ROOTS[index][1])
    return adafruit_requests.Session(pool, context, session_id="root{}".format(index))


def session_for(index):
    session = sessions.get(index)
    if session is None:
        session = make_session(index)
        sessions[index] = session
    return session


def https(method, url, host, **kwargs):
    """One HTTPS request; returns the open response (the caller closes it).
    Finds a trusted root certificate if the server's certificate is refused."""
    kwargs.setdefault("timeout", REQUEST_TIMEOUT)
    current = trust.get(host)
    try:
        return session_for(current).request(method, url, **kwargs)
    except Exception as err:
        if not is_cert_error(err):
            raise
        print(host, "certificate not trusted; trying other roots")
    for index in [None] + list(range(len(ROOTS))):
        if index == current:
            continue  # that's the one that just failed
        gc.collect()
        name = "built-in list" if index is None else ROOTS[index][0]
        try:
            response = session_for(index).request(method, url, **kwargs)
        except Exception as err:
            if is_cert_error(err):
                print(" not via", name)
                continue
            raise
        print(host, "is trusted via", name)
        trust[host] = index
        return response
    raise RuntimeError("X509 no trusted root for " + host)


def request_quote(symbol):
    response = https("GET", QUOTE_URL.format(symbol, API_KEY), "finnhub.io")
    try:
        status = response.status_code
        data = response.json() if status == 200 else None
    finally:
        response.close()
    return status, data


def get_quote(symbol):
    """Returns (status, data). Retries once if time allows."""
    for attempt in (1, 2):
        try:
            return request_quote(symbol)
        except Exception as err:
            print(symbol, "attempt", attempt, "failed:", repr(err))
            if is_cert_error(err) or attempt == 2 or uptime() - update_started > RETRY_UNTIL:
                raise


def fetch_quotes():
    global key_problem, last_error
    gc.collect()
    for symbol in TICKERS:
        if uptime() - update_started > UPDATE_LIMIT:
            print("Update taking too long; the rest wait for the next one")
            return
        try:
            status, data = get_quote(symbol)
        except Exception as err:
            last_error = describe(err)
            if is_cert_error(err):
                return  # no trusted root found: don't repeat the search for every ticker
            continue
        if status in (401, 403):
            key_problem = "BAD KEY"
            print("Finnhub rejected the API key")
            return
        if status == 429:
            print("Finnhub rate limit reached; will retry later")
            last_error = "TOO MANY"
            return
        if data is None:
            print(symbol, "HTTP", status)
            last_error = "HTTP {}".format(status)
            continue
        key_problem = None
        last_error = None
        last = data.get("c") or 0
        pct = data.get("dp")
        if last and pct is not None:
            quotes[symbol] = (float(last), float(pct))
        else:
            quotes[symbol] = "N/A"  # Finnhub returns zeros for unknown symbols
        print(symbol, quotes[symbol])


# ---------- settings from the iPhone app ----------
settings_text = None  # the raw settings last applied
settings_id = None    # their id, reported back so the app knows they arrived
CYCLE_SECONDS = 5     # how long each ticker stays on screen
pin = None            # a ticker to keep on screen, or None to rotate
night = None          # (start, end) minutes after midnight UTC with the panel off, or None
alerts = []           # [(symbol, ">" or "<", price)]
aio_problem = None    # short message if Adafruit IO refuses the login
restart_after_update = False
update_wanted = False


def apply_settings(text):
    """Use settings sent by the app. Returns True if they were usable."""
    global TICKERS, CYCLE_SECONDS, pin, night, alerts, settings_text, settings_id
    global index, restart_after_update, update_wanted
    try:
        s = json.loads(text)
    except ValueError:
        print("App settings unreadable")
        return False
    if not isinstance(s, dict):
        return False

    new_tickers = []
    for value in s.get("t") or []:
        symbol = clean_symbol(value)
        if symbol and symbol not in new_tickers:
            new_tickers.append(symbol)
    if new_tickers:
        new_tickers = new_tickers[:MAX_TICKERS]
        if new_tickers != TICKERS:
            TICKERS = new_tickers
            index = 0
            for old in list(quotes):
                if old not in TICKERS:
                    del quotes[old]

    rotate = s.get("r")
    if isinstance(rotate, (int, float)):
        CYCLE_SECONDS = max(2, min(60, int(rotate)))

    set_colours(s.get("up", "green"), s.get("dn", "blue"))

    wanted_pin = clean_symbol(s.get("pin"))
    pin = wanted_pin if wanted_pin in TICKERS else None

    n = s.get("n")
    if isinstance(n, list) and len(n) == 2 and all(isinstance(v, int) for v in n) and n[0] != n[1]:
        night = (n[0] % 1440, n[1] % 1440)
    else:
        night = None

    new_alerts = []
    for a in s.get("a") or []:
        if not isinstance(a, dict):
            continue
        symbol = clean_symbol(a.get("s"))
        op = a.get("o")
        level = a.get("p")
        if symbol and op in (">", "<") and isinstance(level, (int, float)):
            new_alerts.append((symbol, op, float(level)))
    alerts = new_alerts[:10]

    # Cable mode: lets a computer change the files again (see boot.py).
    if bool(s.get("cable")) != ota.cable_asked():
        ota.ask_cable(bool(s.get("cable")))
        restart_after_update = True
        print("Cable mode", "on" if s.get("cable") else "off", "- restarting after this update")

    # One-off commands from the app, carried out once each.
    cmd = s.get("cmd")
    if isinstance(cmd, dict) and isinstance(cmd.get("id"), int) and utc_offset is not None:
        state = ota.load_state()
        fresh = abs((uptime() + utc_offset) - int(cmd.get("at") or 0)) < 15 * 60
        if cmd["id"] > state["cmd"]:
            state["cmd"] = cmd["id"]
            ota.save_state(state)
            if fresh and cmd.get("do") == "restart":
                restart_after_update = True
            elif fresh and cmd.get("do") == "update":
                update_wanted = True

    settings_text = text
    settings_id = s.get("id")
    print("App settings applied:", len(TICKERS), "tickers,", CYCLE_SECONDS, "s each")
    return True


def aio_headers():
    return {"X-AIO-Key": AIO_KEY}


def fetch_app_settings():
    """Read the latest settings the app saved. Returns True if they changed."""
    global aio_problem
    response = https("GET", AIO_FEEDS + "clock-settings/data/last?include=value",
                     AIO_HOST, headers=aio_headers())
    try:
        status = response.status_code
        data = response.json() if status == 200 else None
    finally:
        response.close()
    if status in (401, 403):
        aio_problem = "IO LOGIN?"
        print("Adafruit IO refused the username or key")
        return False
    if status == 404:
        aio_problem = None
        print("No settings from the app yet")
        return False
    if status == 429:
        print("Adafruit IO busy; trying next time")
        return False
    if data is None:
        print("Adafruit IO HTTP", status)
        return False
    aio_problem = None
    value = data.get("value") if isinstance(data, dict) else None
    if not isinstance(value, str) or value == settings_text:
        return False
    if apply_settings(value):
        try:
            ota.save_settings_text(value)  # kept for the next start, even without Wi-Fi
        except Exception as err:
            print("Could not keep the settings:", repr(err))
        return True
    return False


update_note = "ok"  # what happened with the last check for a new version


def post_status():
    state = ota.load_state()
    status = {
        "fw": FW_VERSION,
        "set": settings_id,
        "net": SSID,
        "rssi": rssi,
        "t": uptime() + utc_offset if utc_offset is not None else None,
        "up": uptime(),
        "err": key_problem or last_error,
        "mode": "cable" if not files_writable else "wifi",
        "upd": update_note,
        "undid": state["undid"] or None,
        "n": len(TICKERS),
    }
    response = https("POST", AIO_FEEDS + "clock-status/data", AIO_HOST,
                     headers=aio_headers(), json={"value": json.dumps(status)})
    try:
        print("Status sent to the app: HTTP", response.status_code)
    finally:
        response.close()


# ---------- new versions from GitHub ----------
files_writable = ota.files_writable()
print("Files:", "the clock may change them (Wi-Fi mode)" if files_writable else
      "read-only to the clock (cable mode)")


def check_for_update():
    """Install a newer version from GitHub if there is one. Returns True if one
    was installed (the program must then restart)."""
    global update_note
    get = lambda url: https("GET", url, ota.GITHUB_HOST)
    manifest = ota.fetch_manifest(get)
    if manifest is None:
        update_note = "nothing published"
        return False
    version = int(manifest.get("version", 0))
    if version <= FW_VERSION:
        update_note = "up to date"
        return False
    if version == ota.load_state()["skip"]:
        update_note = "v{} failed before".format(version)
        return False
    if not files_writable:
        update_note = "v{} waits: cable mode".format(version)
        return False
    show_message("UPDATING", "v{}".format(version))
    set_text(session, "GITHUB")
    display.refresh()

    def progress(step):
        set_text(countdown, step)
        display.refresh()

    ota.install(manifest, get, FW_VERSION, progress)
    update_note = "installed v{}".format(version)
    return True


# ---------- time and market session ----------
def nth_sunday_utc(year, month, n, hour_utc):
    """Epoch seconds of the n-th Sunday of a month at a given UTC hour."""
    first = time.mktime((year, month, 1, 0, 0, 0, 0, -1, -1))
    wday = time.localtime(first).tm_wday  # Monday = 0
    day = 1 + (6 - wday) % 7 + 7 * (n - 1)
    return time.mktime((year, month, day, hour_utc, 0, 0, 0, -1, -1))


def new_york_offset(utc_s):
    """-4 h during US daylight time, -5 h otherwise."""
    year = time.localtime(utc_s).tm_year
    dst_start = nth_sunday_utc(year, 3, 2, 7)  # 2:00 EST = 07:00 UTC
    dst_end = nth_sunday_utc(year, 11, 1, 6)   # 2:00 EDT = 06:00 UTC
    return -4 * 3600 if dst_start <= utc_s < dst_end else -5 * 3600


# (name, start minute, end minute) in New York time.
SESSIONS = (("PRE", 240, 570), ("OPEN", 570, 960), ("AFTER", 960, 1200))
# Early-close days: regular trading ends at 1:00 pm, after-hours at 5:00 pm.
EARLY_SESSIONS = (("PRE", 240, 570), ("OPEN", 570, 780), ("AFTER", 780, 1020))

# US stock market holidays and early closes, from the NYSE calendar (nyse.com).
# Add new years when NYSE publishes them; after the last year listed, only
# weekends are known.
HOLIDAYS = {
    (2026, 1, 1), (2026, 1, 19), (2026, 2, 16), (2026, 4, 3), (2026, 5, 25),
    (2026, 6, 19), (2026, 7, 3), (2026, 9, 7), (2026, 11, 26), (2026, 12, 25),
    (2027, 1, 1), (2027, 1, 18), (2027, 2, 15), (2027, 3, 26), (2027, 5, 31),
    (2027, 6, 18), (2027, 7, 5), (2027, 9, 6), (2027, 11, 25), (2027, 12, 24),
    (2028, 1, 17), (2028, 2, 21), (2028, 4, 14), (2028, 5, 29), (2028, 6, 19),
    (2028, 7, 4), (2028, 9, 4), (2028, 11, 23), (2028, 12, 25),
}
EARLY_CLOSES = {
    (2026, 11, 27), (2026, 12, 24), (2027, 11, 26), (2028, 7, 3), (2028, 11, 24),
}
LAST_CALENDAR_YEAR = 2028


def new_york_day(utc_s):
    ny = time.localtime(utc_s + new_york_offset(utc_s))
    return (ny.tm_year, ny.tm_mon, ny.tm_mday)


def market_session(utc_s):
    """Returns (name, minutes left, fraction done).
    name is PRE, OPEN, AFTER, CLOSED (nights and weekends) or HOLIDAY."""
    ny = time.localtime(utc_s + new_york_offset(utc_s))
    if ny.tm_wday >= 5:
        return "CLOSED", 0, 0
    day = (ny.tm_year, ny.tm_mon, ny.tm_mday)
    if day in HOLIDAYS:
        return "HOLIDAY", 0, 0
    minute = ny.tm_hour * 60 + ny.tm_min
    for name, start, end in EARLY_SESSIONS if day in EARLY_CLOSES else SESSIONS:
        if start <= minute < end:
            return name, end - minute, (minute - start) / (end - start)
    return "CLOSED", 0, 0


def show_session(utc_s):
    name, left, done = market_session(utc_s)
    set_text(session, name)
    set_text(countdown, "{}:{:02d}".format(left // 60, left % 60) if left else "")
    draw_bar(done)


def show_status(message):
    set_text(session, message)
    set_text(countdown, "")
    draw_bar(0)


def uptime():
    """Whole seconds since the board started. Uses integers, because the board's
    decimal numbers are too imprecise to hold today's date in seconds."""
    return time.monotonic_ns() // 1_000_000_000


def is_night(utc_s):
    if night is None:
        return False
    minute = (utc_s // 60) % 1440
    start, end = night
    if start < end:
        return start <= minute < end
    return minute >= start or minute < end


# ---------- price alerts ----------
fired = {}         # (symbol, op, price) -> New York day it last went off
alert_queue = []   # alerts waiting to be shown
alert_now = None   # (symbol, op, price) being shown
alert_until = 0


def check_alerts(utc_s):
    today = new_york_day(utc_s)
    for alert in alerts:
        symbol, op, level = alert
        q = quotes.get(symbol)
        if not isinstance(q, tuple):
            continue
        hit = q[0] >= level if op == ">" else q[0] <= level
        if hit and fired.get(alert) != today:
            fired[alert] = today
            alert_queue.append(alert)
            print("Alert:", symbol, op, level)


# ---------- Wi-Fi ----------
# Wi-Fi is switched on only while fetching, then off again: its radio bursts can
# disturb the panel's data wires, especially through a loose plug.
def radio_on():
    show_wifi_dot(True)
    if not wifi.radio.enabled:
        wifi.radio.enabled = True
    try:
        wifi.radio.tx_power = WIFI_TX_POWER
    except Exception as err:
        print("Could not lower Wi-Fi power:", err)


def radio_off():
    try:
        wifi.radio.enabled = False
    except Exception as err:
        print("Could not switch Wi-Fi off:", err)
    show_wifi_dot(wifi.radio.enabled)


utc_offset = None  # epoch seconds minus uptime seconds
last_time_sync = None
rssi = None
wifi_status = "WIFI..."  # shown on the bottom row until the clock knows the time
last_status = None       # uptime of the last status sent to the app
last_update_check = None  # uptime of the last look for a new version


def wifi_problem(err):
    """A short (max 10 character) explanation of why Wi-Fi didn't connect."""
    text = str(err).lower()
    if "no network" in text:
        return "NO NETWORK"  # network name not found (or it isn't 2.4 GHz)
    if "auth" in text or "password" in text:
        return "WRONG PASS"
    if "timed out" in text or "timeout" in text:
        return "WIFI SLOW"
    return "WIFI FAIL"


def connected_network():
    try:
        return wifi.radio.ap_info.ssid if wifi.radio.connected else None
    except Exception:
        return None


def network_cycle(now):
    """Switch Wi-Fi on; get the time if due, the app's settings, the latest
    quotes and (now and then) a new version; tell the app how things are;
    switch Wi-Fi off. Returns True if a new version was installed."""
    global utc_offset, last_time_sync, last_error, update_started, pool, wifi_status
    global rssi, last_status, last_update_check, update_wanted, update_note
    update_started = uptime()
    set_text(session, "UPDATE")  # so any flicker can be matched to an update
    set_text(countdown, "")
    radio_on()
    try:
        current = connected_network()
        if current is not None and current != SSID:
            print("Leaving", current, "to join", SSID)
            wifi.radio.stop_station()
            current = None
        if current is None:
            print("Connecting to", SSID)
            wifi.radio.connect(SSID, PASSWORD)
        rssi = wifi.radio.ap_info.rssi
        print("Wi-Fi OK:", SSID, "IP", wifi.radio.ipv4_address, "signal", rssi, "dBm")
        if pool is None:
            pool = adafruit_connection_manager.get_radio_socketpool(wifi.radio)
    except Exception as err:
        print("Wi-Fi error:", repr(err))
        wifi_status = wifi_problem(err)
        last_error = wifi_status
        radio_off()
        return False
    wifi_status = "OK"

    if utc_offset is None or now - last_time_sync >= 3600:
        try:
            ntp = adafruit_ntp.NTP(pool, cache_seconds=3600)
            utc_now = ntp.utc_ns // 1_000_000_000
            utc_offset = utc_now - uptime()
            last_time_sync = now
            try:
                rtc.RTC().datetime = time.localtime(utc_now)  # correct date for certificate checks
            except Exception as err:
                print("Could not set the clock:", repr(err))
            print("Time synced")
        except Exception as err:  # the clock keeps going on its last known time
            print("Time sync error:", repr(err))
            if utc_offset is None:
                # joined the network but can't reach the internet: typically a
                # network that hasn't approved this device's MAC address yet
                wifi_status = "NO ACCESS"

    installed = False
    checked = False
    if utc_offset is not None:
        changed = False
        if HAVE_AIO:
            try:
                changed = fetch_app_settings()
            except Exception as err:
                print("App settings error:", repr(err))

        if HAVE_KEY:
            try:
                fetch_quotes()
            except Exception as err:
                print("Quote error:", repr(err))
                last_error = describe(err)
            check_alerts(uptime() + utc_offset)

        if update_wanted or last_update_check is None or \
                uptime() - last_update_check >= UPDATE_CHECK_SECONDS:
            update_wanted = False
            checked = True
            last_update_check = uptime()
            try:
                installed = check_for_update()
            except Exception as err:
                print("Update check error:", repr(err))
                update_note = "failed: " + describe(err)

        if HAVE_AIO and not installed and (changed or restart_after_update or checked
                                           or last_status is None
                                           or uptime() - last_status >= STATUS_SECONDS):
            try:
                post_status()
                last_status = uptime()
            except Exception as err:
                print("Status error:", repr(err))

    try:  # close this update's connections: they die when Wi-Fi switches off
        adafruit_connection_manager.connection_manager_close_all(pool)
    except Exception as err:
        print("Closing connections:", repr(err))
    radio_off()
    print("Update took", uptime() - update_started, "s")
    return installed


# ---------- Wi-Fi setup mode ----------
SETUP_HOLD_NS = 3_000_000_000  # hold DOWN this long for Wi-Fi setup
WIFI_FAILURES = ("NO NETWORK", "WRONG PASS", "WIFI FAIL", "WIFI SLOW")


def show_setup(top, middle, bottom):
    show_message(top, middle)
    show_status(bottom)
    display.refresh()


def enter_setup(can_leave, error=None):
    """Wi-Fi setup from a phone (see wifi_setup.py). Never returns: the clock
    restarts when it's done."""
    print("Wi-Fi setup mode")
    try:
        if pool is not None:
            adafruit_connection_manager.connection_manager_close_all(pool)
    except Exception as err:
        print("Closing connections:", repr(err))
    matrix.brightness = 1.0
    show_wifi_dot(True)
    wifi_setup.run(adafruit_connection_manager.get_radio_socketpool(wifi.radio),
                   show_setup, buttons, can_leave, error)


# ---------- main loop ----------
show_message("HELLO", "v{}".format(FW_VERSION))
show_status("WIFI..." if HAVE_WIFI else "SET WIFI")
display.refresh()

cached = ota.load_settings_text()
if cached:
    print("Using the app settings kept from last time")
    apply_settings(cached)
    restart_after_update = False  # nothing changed since they were saved

if ota.start_note:
    show_message("UPDATE", ota.start_note)  # e.g. a bad new version was undone
    display.refresh()
    time.sleep(5)

if not HAVE_WIFI:
    enter_setup(can_leave=False)  # a new clock: set up Wi-Fi first
elif down_at_start:
    enter_setup(can_leave=True)

index = 0
last_swap = -100
next_fetch = 0
started = uptime()
last_second = -1
panel_on = True
wake_until = 0
shown = None
down_since = None  # when DOWN was pressed, while it's held

while True:
    now = uptime()
    events = button_events()
    for key, pressed in events:
        if key == 0 and pressed:  # UP: update now
            next_fetch = now
        elif key == 1 and pressed:  # DOWN: what it does depends on how long it's held
            down_since = time.monotonic_ns()
        elif key == 1 and down_since is not None:  # let go within 3 s: next ticker
            down_since = None
            last_swap = -100
            wake_until = now + 30  # also lights the panel at night
    if down_since is not None and time.monotonic_ns() - down_since >= SETUP_HOLD_NS:
        enter_setup(can_leave=True)  # held 3 s: Wi-Fi setup
    if not events and now == last_second:
        time.sleep(0.05)  # check the buttons often, redraw once a second
        continue
    last_second = now

    if HAVE_WIFI and now >= next_fetch:
        if network_cycle(now):
            supervisor.reload()  # start the newly installed version
        if restart_after_update:
            print("Restarting as the app asked")
            microcontroller.reset()  # runs boot.py again (for cable mode)
        now = uptime()
        if utc_offset is None:
            next_fetch = now + 30  # nothing worked yet: try again soon
            show_status(wifi_status if wifi_status != "OK" else "NO ACCESS")
        elif HAVE_KEY and not quotes:
            next_fetch = now + 60  # no prices yet: try again soon
        elif market_session(now + utc_offset)[0] == "OPEN":
            next_fetch = now + QUOTE_SECONDS
        else:
            next_fetch = now + CLOSED_QUOTE_SECONDS
        if utc_offset is not None and now - started >= 120:
            ota.confirm()  # this version starts, connects and runs: keep it

    # Night hours from the app: panel off, unless DOWN was just pressed.
    want_on = not (utc_offset is not None and is_night(now + utc_offset) and now >= wake_until)
    if want_on != panel_on:
        panel_on = want_on
        matrix.brightness = 1.0 if panel_on else 0.0

    if alert_now is None and alert_queue:
        alert_now = alert_queue.pop(0)
        alert_until = now + 20
    if alert_now is not None:
        if now >= alert_until:
            alert_now = None
            last_swap = -100
        else:
            symbol, op, level = alert_now
            show_quote(symbol)
            set_text(session, "ALERT" if now % 2 == 0 else "")
            set_text(countdown, (op + format_price(level))[:6])
            draw_bar(0)
            display.refresh()
            continue

    if utc_offset is None and wifi_status in WIFI_FAILURES:
        # no Wi-Fi yet: say why, and how to fix it from a phone
        show_message("WIFI", wifi_status)
        show_status("HOLD DOWN" if (now // 3) % 2 == 0 else "FOR SETUP")
        display.refresh()
        continue

    if now - last_swap >= CYCLE_SECONDS:
        last_swap = now
        if not HAVE_KEY:
            show_message("ADD", "API KEY")
        elif key_problem:
            show_message("FINNHUB", key_problem)
        elif TICKERS:
            if pin and now >= wake_until:
                symbol = pin  # pinned in the app (DOWN shows the others for 30 s)
            else:
                symbol = TICKERS[index % len(TICKERS)]
                index += 1
            shown = symbol
            show_quote(symbol)

    if utc_offset is not None:
        if aio_problem and (now // max(1, CYCLE_SECONDS)) % 3 == 0:
            show_status(aio_problem)
        else:
            show_session(now + utc_offset)

    display.refresh()  # push all of this second's changes in one go
