# Investor's Clock - Wi-Fi setup mode.
#
# The clock opens its own Wi-Fi network and shows its name and password on the
# panel. Join it from a phone: the setup page opens by itself (or go to
# http://192.168.4.1). Pick your home Wi-Fi, type its password, tap Connect.
# The clock tries that network, keeps it if it works, and restarts.
#
# The chosen network is kept in the board's settings memory
# (microcontroller.nvm, its last 256 bytes), so it survives updates and works
# in cable mode too. It takes priority over the Wi-Fi in settings.toml.

import json
import os
import time

import microcontroller
import supervisor
import wifi

HTTP_PORT = 80
DNS_PORT = 53
WIFI_SIZE = 256           # bytes at the end of the settings memory
LEAVE_AFTER = 15 * 60     # seconds; only when the clock already has working Wi-Fi

NVM = microcontroller.nvm


# ---------- the saved network ----------
def _wifi_at():
    at = len(NVM) - WIFI_SIZE
    if at < 2048:
        raise OSError("settings memory too small")
    return at


def load_wifi():
    """(name, password) chosen in setup mode, or (None, None)."""
    try:
        at = _wifi_at()
        n = NVM[at] | (NVM[at + 1] << 8)
        if n == 0 or n > WIFI_SIZE - 2:
            return None, None  # never set (erased memory reads 0xFF)
        data = json.loads(bytes(NVM[at + 2:at + 2 + n]).decode())
        return (data.get("s") or None), (data.get("p") or "")
    except Exception as err:
        print("Saved Wi-Fi unreadable:", repr(err))
        return None, None


def save_wifi(ssid, password):
    data = json.dumps({"s": ssid, "p": password}).encode()
    if len(data) > WIFI_SIZE - 2:
        raise ValueError("Wi-Fi name and password too long")
    at = _wifi_at()
    blob = bytes((len(data) & 255, len(data) >> 8)) + data
    NVM[at:at + len(blob)] = blob


def mac_text():
    return ":".join("{:02X}".format(b) for b in wifi.radio.mac_address)


def problem_text(err):
    """A short (max 10 character) reason a network didn't work."""
    text = str(err).lower()
    if "no network" in text or "not found" in text:
        return "NO NETWORK"
    if "auth" in text or "password" in text or "handshake" in text:
        return "WRONG PASS"
    if "timed out" in text or "timeout" in text:
        return "WIFI SLOW"
    return "WIFI FAIL"


# ---------- tiny DNS server: every name points at the clock ----------
# Phones check for internet by looking up a web address. Answering every lookup
# with the clock's own address makes them open the setup page by themselves.
def dns_reply(query, n, ip_bytes):
    if n < 17:
        return None
    i = 12
    while i < n and query[i] != 0:  # the question's name: length-prefixed labels
        i += query[i] + 1
    end = i + 5  # zero byte, type (2), class (2)
    if end > n:
        return None
    qtype = (query[i + 1] << 8) | query[i + 2]
    answers = b"\x00\x01" if qtype == 1 else b"\x00\x00"  # only A records get an answer
    reply = bytes(query[0:2]) + b"\x81\x80\x00\x01" + answers + b"\x00\x00\x00\x00"
    reply += bytes(query[12:end])
    if qtype == 1:
        reply += b"\xc0\x0c\x00\x01\x00\x01\x00\x00\x00\x3c\x00\x04" + ip_bytes
    return reply


# ---------- tiny web server ----------
def _unquote(text):
    out = bytearray()
    i = 0
    while i < len(text):
        ch = text[i]
        if ch == "+":
            out.append(32)
            i += 1
        elif ch == "%" and i + 2 < len(text):
            try:
                out.append(int(text[i + 1:i + 3], 16))
                i += 3
            except ValueError:
                out.append(37)
                i += 1
        else:
            out.extend(ch.encode())
            i += 1
    return bytes(out).decode()


def parse_form(body):
    form = {}
    for pair in body.split("&"):
        if "=" in pair:
            key, value = pair.split("=", 1)
            try:
                form[_unquote(key)] = _unquote(value)
            except Exception:
                pass  # not valid UTF-8: ignore that field
    return form


def _esc(text):
    return (text.replace("&", "&amp;").replace("<", "&lt;")
            .replace(">", "&gt;").replace('"', "&quot;").replace("'", "&#39;"))


def read_request(conn):
    """(method, path, body) from one HTTP request, or None."""
    data = b""
    chunk = bytearray(1024)
    while data.find(b"\r\n\r\n") < 0:
        n = conn.recv_into(chunk)
        if not n:
            break
        data += bytes(chunk[:n])
        if len(data) > 8192:
            return None
    end = data.find(b"\r\n\r\n")
    if end < 0:
        return None
    lines = data[:end].decode().split("\r\n")
    first = lines[0].split(" ")
    if len(first) < 2:
        return None
    length = 0
    for line in lines[1:]:
        if line.lower().startswith("content-length:"):
            try:
                length = min(int(line[15:].strip()), 4096)
            except ValueError:
                length = 0
    body = data[end + 4:]
    while len(body) < length:
        n = conn.recv_into(chunk)
        if not n:
            break
        body += bytes(chunk[:n])
    return first[0], first[1], body[:length].decode()


def send_page(conn, html):
    body = html.encode()
    head = ("HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\n"
            "Content-Length: {}\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n").format(len(body))
    data = memoryview(head.encode() + body)
    sent = 0
    while sent < len(data):
        n = conn.send(data[sent:])
        if not n:
            break
        sent += n


STYLE = ("body{font-family:-apple-system,system-ui,sans-serif;background:#0E1116;color:#E6EDF3;"
         "margin:0;padding:20px;max-width:480px}"
         "h1{font-size:22px;margin:4px 0 4px}p{color:#8B949E;font-size:15px;line-height:1.4}"
         ".net{display:flex;align-items:center;gap:10px;padding:12px;margin:6px 0;background:#161B22;"
         "border:1px solid #262D37;border-radius:12px;font-size:16px}"
         ".net span{margin-left:auto;color:#8B949E;font-size:13px}"
         "input[type=text],input[type=password]{width:100%;box-sizing:border-box;padding:12px;"
         "font-size:16px;border-radius:10px;border:1px solid #262D37;background:#161B22;color:#E6EDF3}"
         "label.l{display:block;margin:16px 0 6px;font-weight:600}"
         "button{width:100%;margin-top:20px;padding:14px;font-size:17px;font-weight:600;border:0;"
         "border-radius:12px;background:#F5A524;color:#000}"
         ".err{background:#3A1D1D;color:#FF6B5E;padding:12px;border-radius:10px}"
         "small{color:#5C6570}")


def setup_page(networks, error, mac):
    rows = []
    for number, (ssid, rssi) in enumerate(networks):
        bars = "Strong" if rssi >= -60 else ("Good" if rssi >= -72 else "Weak")
        checked = " checked" if number == 0 else ""
        rows.append('<label class="net"><input type="radio" name="ssid" value="{}"{}> {} <span>{}</span></label>'
                    .format(_esc(ssid), checked, _esc(ssid), bars))
    if not rows:
        rows.append("<p>No networks found nearby. Type the name below.</p>")
    err = '<p class="err">{}</p>'.format(_esc(error)) if error else ""
    return ("<!DOCTYPE html><html><head><meta charset='utf-8'>"
            "<meta name='viewport' content='width=device-width,initial-scale=1'>"
            "<title>Investor's Clock setup</title><style>" + STYLE + "</style></head><body>"
            "<h1>Connect your clock</h1><p>Choose your home Wi-Fi. The clock works with 2.4 GHz networks.</p>"
            + err + "<form method='post' action='/join'>" + "".join(rows) +
            "<label class='l'>Or type a network name</label>"
            "<input type='text' name='other' autocapitalize='off' autocorrect='off' placeholder='Network name'>"
            "<label class='l'>Password</label>"
            "<input type='password' id='pw' name='pw' autocapitalize='off' autocorrect='off'>"
            "<p><label><input type='checkbox' onclick=\"pw.type=this.checked?'text':'password'\"> Show password</label></p>"
            "<button type='submit'>Connect</button></form>"
            "<p><small>If your network asks to register devices, this clock's MAC address is "
            + mac + ".</small></p></body></html>")


def joining_page(ssid):
    return ("<!DOCTYPE html><html><head><meta charset='utf-8'>"
            "<meta name='viewport' content='width=device-width,initial-scale=1'>"
            "<title>Joining</title><style>" + STYLE + "</style></head><body>"
            "<h1>Joining " + _esc(ssid) + "…</h1>"
            "<p>Watch the clock. It shows CONNECTED and then your stocks.</p>"
            "<p>If it shows a Wi-Fi error instead, it opens its setup network again: join it and try once more.</p>"
            "</body></html>")


def _handle(conn, networks, error, mac):
    """Answers one browser request. Returns (ssid, password) when the form is sent."""
    try:
        conn.settimeout(3)
        request = read_request(conn)
        if request is None:
            return None
        method, path, body = request
        if method == "POST" and path.startswith("/join"):
            form = parse_form(body)
            ssid = (form.get("other") or "").strip() or form.get("ssid") or ""
            password = form.get("pw") or ""
            if not ssid:
                send_page(conn, setup_page(networks, "Choose a network or type its name.", mac))
                return None
            if password and not 8 <= len(password) <= 63:
                send_page(conn, setup_page(networks, "Wi-Fi passwords are 8 to 63 characters.", mac))
                return None
            if len(ssid.encode()) > 32:
                send_page(conn, setup_page(networks, "That network name is too long.", mac))
                return None
            send_page(conn, joining_page(ssid))
            return ssid, password
        send_page(conn, setup_page(networks, error, mac))
        return None
    except Exception as err:
        print("Setup page error:", repr(err))
        return None
    finally:
        try:
            conn.close()
        except Exception:
            pass


# ---------- setup mode ----------
def _scan():
    found = {}
    try:
        for net in wifi.radio.start_scanning_networks():
            name = net.ssid
            if name and (name not in found or net.rssi > found[name]):
                found[name] = net.rssi
    except Exception as err:
        print("Wi-Fi scan failed:", repr(err))
    finally:
        try:
            wifi.radio.stop_scanning_networks()
        except Exception:
            pass
    names = sorted(found, key=lambda name: -found[name])
    return [(name, found[name]) for name in names[:15]]


def _session(pool, show, buttons, can_leave, error, ap_password):
    """Runs the setup network until the form is sent ("join", ssid, password)
    or the user leaves ("leave",)."""
    wifi.radio.enabled = True
    try:
        wifi.radio.start_station()
    except Exception:
        pass
    show("WIFI SETUP", "LOOKING...", " ")
    networks = _scan()
    try:
        wifi.radio.stop_station()
    except Exception:
        pass

    mac = mac_text()
    name = "CLOCK-" + mac[-5:].replace(":", "")
    wifi.radio.start_ap(ssid=name, password=ap_password)
    ip = str(wifi.radio.ipv4_address_ap or "192.168.4.1")
    ip_bytes = bytes([int(part) for part in ip.split(".")])
    print("Setup network", name, "at", ip)
    show("WIFI SETUP", name, ap_password)

    web = pool.socket(pool.AF_INET, pool.SOCK_STREAM)
    try:
        web.setsockopt(pool.SOL_SOCKET, pool.SO_REUSEADDR, 1)
    except Exception:
        pass
    web.bind((ip, HTTP_PORT))
    web.listen(4)
    web.setblocking(False)
    dns = pool.socket(pool.AF_INET, pool.SOCK_DGRAM)
    dns.bind((ip, DNS_PORT))
    dns.setblocking(False)

    if buttons is not None:
        buttons.events.clear()  # a button still held from before doesn't count
    pressed_here = False
    started = time.monotonic()
    buf = bytearray(512)
    try:
        while True:
            try:
                n, addr = dns.recvfrom_into(buf)
                reply = dns_reply(buf, n, ip_bytes)
                if reply:
                    dns.sendto(reply, addr)
            except OSError:
                pass  # nothing waiting

            try:
                conn, _ = web.accept()
            except OSError:
                conn = None
            if conn is not None:
                chosen = _handle(conn, networks, error, mac)
                if chosen:
                    time.sleep(1)  # let the phone receive the "joining" page
                    return ("join",) + chosen

            if can_leave and buttons is not None:
                event = buttons.events.get()
                while event:
                    if event.key_number == 1 and event.pressed:
                        pressed_here = True
                    elif event.key_number == 1 and event.released and pressed_here:
                        return ("leave",)
                    event = buttons.events.get()
            if can_leave and time.monotonic() - started > LEAVE_AFTER:
                return ("leave",)
            time.sleep(0.02)
    finally:
        for sock in (web, dns):
            try:
                sock.close()
            except Exception:
                pass
        try:
            wifi.radio.stop_ap()
        except Exception:
            pass


def _try_network(ssid, password):
    """Joins the network. Returns None if it worked, else a short reason."""
    try:
        try:
            wifi.radio.start_station()
        except Exception:
            pass
        wifi.radio.connect(ssid, password, timeout=20)
        return None
    except Exception as err:
        print("Could not join", ssid, ":", repr(err))
        return problem_text(err)


def run(pool, show, buttons=None, can_leave=True, error=None):
    """Setup mode. Never returns: it restarts the clock program when done.
    show(top, middle, bottom) puts three short lines on the panel.
    can_leave: the clock already has Wi-Fi, so a press of DOWN (or 15 quiet
    minutes) goes back to normal without changing anything."""
    # one password per setup, so a retry doesn't need the panel read again
    ap_password = "{:08d}".format(int.from_bytes(os.urandom(4), "big") % 100000000)
    while True:
        result = _session(pool, show, buttons, can_leave, error, ap_password)
        if result[0] == "leave":
            show("WIFI SETUP", "CANCELLED", " ")
            time.sleep(2)
            supervisor.reload()
        ssid, password = result[1], result[2]
        show("JOINING", ssid[:10], " ")
        error = _try_network(ssid, password)
        if error is None:
            save_wifi(ssid, password)
            print("Wi-Fi saved:", ssid)
            show("CONNECTED", ssid[:10], " ")
            time.sleep(3)
            supervisor.reload()
        show("WIFI ERROR", error, "TRY AGAIN")
        time.sleep(5)
        error = "Couldn't join {}: {}. Check the password and try again.".format(
            ssid, {"NO NETWORK": "network not found (it must be 2.4 GHz)",
                   "WRONG PASS": "wrong password",
                   "WIFI SLOW": "no answer from the network"}.get(error, "connection failed"))
