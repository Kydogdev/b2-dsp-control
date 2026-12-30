"""Local web GUI: an aiohttp server on 127.0.0.1 that drives the same Dsp/Link core as
the CLI, and a single offline page (web/index.html) talking to it over a WebSocket.

The page keeps a *draft* of the settings; Apply sends the whole draft and the server
writes only the differences, each acknowledged and verified by read-back.
"""

from __future__ import annotations

import argparse
import asyncio
import json
import logging
import os
import shutil
import socket
import subprocess
import sys
import webbrowser
from pathlib import Path

from aiohttp import WSMsgType, web

from . import APP_NAME, __version__, autoeq, cli, genres
from . import model as m
from .device import Dsp, Stopped, UnsupportedDevice, VerifyError
from .link import Link, LinkConfig, LinkError, LinkState

log = logging.getLogger("sixten.gui")
WEB = Path(__file__).parent / "web"

DEFAULT_NAMES = [f"CH{i}" for i in range(1, 13)]  # users name their own channels (up to 12 outputs)


class UiLogHandler(logging.Handler):
    def __init__(self, app: App) -> None:
        super().__init__(logging.INFO)
        self.app = app

    def emit(self, record: logging.LogRecord) -> None:
        if record.name.startswith(("sixten.link", "sixten.device", "sixten.ble", "sixten.gui")):
            self.app.push({"type": "log", "level": record.levelname, "text": record.getMessage()})


class App:
    def __init__(self, args) -> None:
        self.args = args
        self.clients: set[web.WebSocketResponse] = set()
        self.dsp: Dsp | None = None
        self.link: Link | None = None
        self.busy = ""  # what the DSP is doing right now, for the UI
        self.progress: dict | None = None
        self.stop_requested = False
        self.next_target: tuple[dict, str] | None = None
        self.apply_task: asyncio.Task | None = None
        self.connect_task: asyncio.Task | None = None
        self.idle_since: float | None = None

    # --- pushing to the page ---------------------------------------------------

    def push(self, msg: dict) -> None:
        data = json.dumps(msg)
        for ws in list(self.clients):
            if not ws.closed:
                asyncio.get_event_loop().create_task(ws.send_str(data))

    def snapshot(self) -> dict:
        cfg = cli.load_config()
        link = self.link
        return {
            "type": "snapshot",
            "version": __version__,
            "link": {"state": link.state.value if link else "disconnected",
                     "text": cli.STATE_TEXT[link.state] if link else "Not connected",
                     "stats": link.stats if link else {}},
            "address": cfg.get("address"),
            "sim": self.args.sim,
            "device": m.to_json(self.dsp.state) if self.loaded else None,
            "voltage": self.dsp.state.voltage if self.dsp and self.dsp.state else None,
            "pending": [c.desc for c in self.dsp.pending.values()] if self.dsp else [],
            "busy": self.busy,
            "progress": self.progress,
            "names": cfg.get("channel_names", DEFAULT_NAMES),
            "input_names": cfg.get("input_names", m.INPUT_NAMES),
            "genres": {k: {"filters": v, "trim": genres.trim_db(v)} for k, v in genres.GENRES.items()},
            "genre_plan": genres.DEFAULT_PLAN,
            "models": [{"proid": p.proid, "name": p.name, "outputs": p.outputs} for p in m.PROFILES.values()],
            "distances": cfg.get("distances"),
            "ui": cfg.get("ui", {}),
        }

    @property
    def loaded(self) -> bool:
        s = self.dsp.state if self.dsp else None
        return bool(s and s.outputs and all(o.eq for o in s.outputs) and s.input_eq)

    def push_snapshot(self) -> None:
        self.push(self.snapshot())

    def on_state(self, st: LinkState, detail: str) -> None:
        self.push_snapshot()

    # --- connection ------------------------------------------------------------------

    def start_connect(self, address: str | None = None, attempts: int | None = None) -> None:
        if self.connect_task and not self.connect_task.done():
            return
        self.connect_task = asyncio.get_event_loop().create_task(self._connect(address, attempts))

    async def _connect(self, address: str | None, attempts: int | None = None) -> None:
        if address:
            cfg = cli.load_config()
            cfg["address"] = address
            cli.save_config(cfg)
        if self.link:
            await self.link.close()
        self.args.address = address or cli.load_config().get("address")
        if not self.args.sim and not self.args.address:
            self.push({"type": "need_scan"})
            return
        try:
            self.link = cli.make_link(self.args, keepalive=8.0)
            self.link.on_state = self.on_state
            if attempts:
                self.link.cfg.connect_attempts = attempts
            self.dsp = Dsp(self.link)
            self.busy = "Connecting"
            self.push_snapshot()
            await self.link.open()
            self.busy = "Reading settings"
            await self.read_all()
            path = cli.write_backup(self.dsp.state, "auto")
            self.toast("info", f"Connected. Safety backup saved: {path.name}")
        except LinkError as e:
            self.toast("warn", f"DSP not reachable ({e}). You can keep working offline and connect later.")
        except (UnsupportedDevice, m.ProtocolError) as e:
            self.toast("error", str(e))
        except Exception as e:
            if type(e).__module__.startswith("bleak"):
                self.toast("warn", f"Bluetooth unavailable ({e.args[0] if e.args else e}). Working offline.")
                if self.link:
                    await self.link.close()
            else:
                log.exception("connect failed")
                self.toast("error", f"Unexpected error: {e}")
        finally:
            self.busy = ""
            self.progress = None
            self.push_snapshot()

    async def read_all(self) -> None:
        assert self.dsp
        groups = self.dsp.all_groups()
        done = 0

        def tick(label: str) -> None:
            nonlocal done
            done += 1
            self.progress = {"done": done, "total": len(groups), "text": f"Reading {label}"}
            self.push_snapshot()

        await self.dsp.read_all(tick)
        self.progress = None

    def toast(self, level: str, text: str) -> None:
        self.push({"type": "toast", "level": level, "text": text})

    # --- applying ------------------------------------------------------------------

    def request_apply(self, target_json: dict, reason: str) -> None:
        self.next_target = (target_json, reason)
        if not self.apply_task or self.apply_task.done():
            self.apply_task = asyncio.get_event_loop().create_task(self._apply_loop())

    async def _apply_loop(self) -> None:
        while self.next_target:
            target_json, reason = self.next_target
            self.next_target = None
            await self._apply(target_json, reason)

    async def _apply(self, target_json: dict, reason: str) -> None:
        dsp = self.dsp
        if not dsp or not self.loaded or not self.link or self.link.state == LinkState.CLOSED:
            self.toast("error", "Not connected; nothing was sent.")
            return
        try:
            target = m.from_json(target_json)
        except (KeyError, ValueError, TypeError) as e:
            self.toast("error", f"Settings not understood: {e}")
            return
        errs = m.validate(target)
        if errs:
            self.toast("error", "Not sent; out of range: " + "; ".join(errs))
            return
        why = m.same_shape(dsp.state, target)
        if why:
            self.toast("error", f"Not sent: {why}")
            return
        # The draft is the whole truth: drop anything left queued by an earlier, interrupted
        # apply, so a value the user has since reverted is never sent.
        dsp.pending.clear()
        changes = m.diff(dsp.state, target)
        if not changes:
            self.push({"type": "applied", "count": 0})
            return
        self.stop_requested = False
        self.busy = "Applying"

        def prog(i: int, n: int, c: m.Change) -> None:
            self.progress = {"done": i, "total": n, "text": c.desc}
            self.push_snapshot()

        try:
            n = await dsp.apply(changes, prog, stop=lambda: self.stop_requested)
            self.push({"type": "applied", "count": n})
            log.info("%s: %d change(s) applied and verified", reason, n)
        except Stopped:
            self.toast("warn", "Stopped for MUTE ALL; the remaining changes were not sent.")
        except (LinkError, VerifyError) as e:
            self.toast("error", f"NOT SAVED: {e}")
        finally:
            self.busy = ""
            self.progress = None
            self.push_snapshot()

    async def mute_all(self, on: bool) -> None:
        """Master mute jumps the queue: stop after the in-flight command, then mute."""
        dsp = self.dsp
        if not dsp or not dsp.state:
            return
        self.stop_requested = True
        self.next_target = None
        if self.apply_task and not self.apply_task.done():
            await asyncio.wait({self.apply_task})
        mm = m.Master(dsp.state.master.gain_db, on, dsp.state.master.phase_inverted)
        dsp.pending.pop(("master",), None)
        try:
            self.busy = "Muting" if on else "Unmuting"
            self.push_snapshot()
            await dsp.apply([m.set_master(mm)])
            self.toast("info", "All outputs muted." if on else "Unmuted.")
        except (LinkError, VerifyError) as e:
            self.toast("error", f"{'MUTE' if on else 'Unmute'} failed: {e}")
        finally:
            self.busy = ""
            self.stop_requested = False
            self.push_snapshot()

    # --- websocket -------------------------------------------------------------------

    async def ws_handler(self, request: web.Request) -> web.WebSocketResponse:
        ws = web.WebSocketResponse(heartbeat=20)
        await ws.prepare(request)
        self.clients.add(ws)
        self.idle_since = None
        await ws.send_str(json.dumps(self.snapshot()))
        try:
            async for msg in ws:
                if msg.type != WSMsgType.TEXT:
                    continue
                try:
                    await self.handle(json.loads(msg.data))
                except Exception as e:
                    log.exception("handler error")
                    self.toast("error", f"Error: {e}")
        finally:
            self.clients.discard(ws)
            if not self.clients:
                self.idle_since = asyncio.get_event_loop().time()
        return ws

    async def handle(self, msg: dict) -> None:
        t = msg.get("type")
        if t == "apply":
            self.request_apply(msg["target"], msg.get("reason", "apply"))
        elif t == "mute_all":
            await self.mute_all(bool(msg["on"]))
        elif t == "connect":
            self.start_connect(msg.get("address"))
        elif t == "disconnect":
            if self.link:
                await self.link.close()
            self.push_snapshot()
        elif t == "read":
            if self.dsp and self.link and self.link.ready and not self.busy:
                self.busy = "Reading settings"
                try:
                    await self.read_all()
                except (LinkError, m.ProtocolError) as e:
                    self.toast("error", str(e))
                finally:
                    self.busy = ""
                    self.push_snapshot()
        elif t == "scan":
            await self.scan()
        elif t == "backup":
            if self.dsp and self.dsp.state:
                p = cli.write_backup(self.dsp.state, "backup")
                self.toast("info", f"Backup saved: {p}")
        elif t == "rew_filters":
            try:
                bands, warnings = autoeq.parse_rew_filters(msg["text"])
            except autoeq.RewImportError as e:
                self.toast("error", f"{msg.get('name', 'File')}: {e}")
                return
            self.push({"type": "rew_filters", "name": msg.get("name"), "ch": msg.get("ch"),
                       "bands": [b.as_json() for b in bands], "warnings": warnings})
        elif t == "autoeq_fit":
            await self.autoeq_fit(msg)
        elif t == "new_doc":
            proid = int(msg.get("proid", 0xF135))
            if proid not in m.DEFAULTS:
                self.toast("error", "Unknown model")
                return
            name = f"New {m.PROFILES[proid].name} tune"
            self.push({"type": "file", "kind": "new", "name": name, "data": m.to_json(m.factory_defaults(proid))})
        elif t == "list_files":
            self.push({"type": "files", "files": list_files()})
        elif t == "open_file":
            path = file_path(msg["kind"], msg["name"])
            try:
                data = json.loads(path.read_text(encoding="utf-8"))
                m.from_json(data)  # raises if it isn't a settings file
            except (OSError, ValueError, KeyError, TypeError) as e:
                self.toast("error", f"Couldn't open {path.name}: {e}")
                return
            self.push({"type": "file", "kind": msg["kind"], "name": path.stem, "data": data})
        elif t == "save_file":
            name = safe_name(msg["name"])
            data = msg["data"]
            try:
                errs = m.validate(m.from_json(data))
            except (ValueError, KeyError, TypeError) as e:
                self.toast("error", f"Not saved: {e}")
                return
            path = file_path("tune", name)
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(json.dumps(data, indent=2), encoding="utf-8")
            self.push({"type": "saved", "name": name, "path": str(path)})
            if errs:
                self.toast("warn", "Saved, but these values are out of range and would be refused: " + "; ".join(errs))
        elif t in ("password_get", "password_set"):
            await self.password(msg)
        elif t == "preset_save":
            await self.preset_save(int(msg["slot"]), str(msg.get("name", "")))
        elif t == "genre_presets":
            await self.genre_presets()
        elif t == "backup_memories":
            await self.backup_memories()
        elif t == "preset_load":
            await self.preset_load(int(msg["slot"]))
        elif t == "save_config":
            cfg = cli.load_config()
            for k in ("channel_names", "input_names", "distances", "ui"):
                if k in msg:
                    cfg[k] = msg[k]
            cli.save_config(cfg)

    async def autoeq_fit(self, msg: dict) -> None:
        o = msg.get("options", {})
        t = o.get("target", {})
        try:
            f, db = autoeq.parse_measurement(msg["text"])
            custom = autoeq.parse_curve(t["custom_text"]) if t.get("kind") == "custom" and t.get("custom_text") else None
            if t.get("kind") == "custom" and custom is None:
                raise autoeq.RewImportError("choose a target curve file for the custom target")
            opt = autoeq.FitOptions(
                lo=float(o.get("lo", 20)), hi=float(o.get("hi", 18000)),
                max_bands=max(1, min(31, int(o.get("max_bands", 12)))),
                max_boost=float(o.get("max_boost", 3)), max_cut=float(o.get("max_cut", 12)),
                smoothing=float(o.get("smoothing", 6)),
                target=autoeq.Target(kind=t.get("kind", "house"), bass_db=float(t.get("bass_db", 6)),
                                     bass_hz=float(t.get("bass_hz", 120)), tilt_db_oct=float(t.get("tilt", -0.5)),
                                     custom=custom),
                subtract=msg.get("subtract") or [],
                xo_ref=msg.get("xo_ref"), xo_new=msg.get("xo_new"))
            result = await asyncio.to_thread(autoeq.fit, f, db, opt)
        except (autoeq.RewImportError, ValueError, KeyError) as e:
            self.toast("error", f"Auto-EQ: {e}")
            return
        log.info("auto-EQ %s: %d bands, error %.2f -> %.2f dB RMS", msg.get("name"), len(result["bands"]),
                 result["rms_before"], result["rms_after"])
        self.push({"type": "autoeq_result", "name": msg.get("name"), "ch": msg.get("ch"), **result})

    async def preset_save(self, slot: int, name: str) -> None:
        if not self.dsp or not self.loaded or self.busy:
            self.toast("warn", "Not connected (or busy); nothing was saved.")
            return
        try:
            self.busy = f"Backing up memory {slot - 1}"
            self.push_snapshot()
            path = await cli.backup_memory(self.dsp, slot, "before-save")
            self.busy = f"Saving to memory {slot - 1}"
            self.push_snapshot()
            problems = await self.dsp.preset_save(slot, name)
            if problems:
                self.toast("error", f"Memory {slot - 1} doesn't read back as expected: " + "; ".join(problems))
            else:
                self.toast("ok", f"✓ Saved to memory {slot - 1} as “{name}” and verified. (Its old contents: {path.name})")
        except (LinkError, ValueError, m.ProtocolError) as e:
            self.toast("error", f"Memory {slot - 1} not saved: {e}")
        finally:
            self.busy = ""
            self.progress = None
            self.push_snapshot()

    async def password(self, msg: dict) -> None:
        if not self.dsp or not self.link or not self.link.ready or self.busy:
            self.toast("warn", "Connect to the DSP first.")
            return
        try:
            self.busy = "Password"
            if msg["type"] == "password_set":
                new = msg.get("new") or self.dsp.DEFAULT_PASSWORD
                await self.dsp.password_set(new)
                self.toast("ok", f"✓ DSP password set to “{new}” and verified.")
            self.push({"type": "password", "value": await self.dsp.password_get()})
        except (LinkError, ValueError, m.ProtocolError) as e:
            self.toast("error", f"Password: {e}")
        finally:
            self.busy = ""
            self.push_snapshot()

    async def genre_presets(self) -> None:
        if not self.dsp or not self.loaded or self.busy:
            self.toast("warn", "Connect to the DSP first (and wait for it to finish what it's doing).")
            return
        try:
            for mem, _g in genres.DEFAULT_PLAN:
                self.busy = f"Backing up memory {mem}"
                self.push_snapshot()
                await cli.backup_memory(self.dsp, mem + 1, "before-genre")

            def say(msg: str) -> None:
                self.busy = msg[0].upper() + msg[1:]
                self.push_snapshot()

            problems = await self.dsp.create_genre_presets(genres.DEFAULT_PLAN, say)
            if problems:
                self.toast("error", "Some presets didn't verify: " + "; ".join(problems))
            else:
                made = ", ".join(f"{g} (memory {mem})" for mem, g in genres.DEFAULT_PLAN)
                self.toast("ok", f"✓ Created and verified {made}. Your live settings are back as they were.")
        except (LinkError, VerifyError, ValueError, m.ProtocolError) as e:
            self.toast("error", f"Genre presets not created: {e}")
        finally:
            self.busy = ""
            self.progress = None
            self.push_snapshot()

    async def backup_memories(self) -> None:
        if not self.dsp or not self.loaded or self.busy:
            return
        try:
            paths = []
            for slot in self.dsp.profile.preset_slots:
                self.busy = f"Backing up memory {slot - 1}"
                self.push_snapshot()
                paths.append(await cli.backup_memory(self.dsp, slot, "backup"))
            self.toast("ok", f"All 6 memories backed up to {paths[0].parent}")
        except (LinkError, m.ProtocolError) as e:
            self.toast("error", f"Memory backup failed: {e}")
        finally:
            self.busy = ""
            self.push_snapshot()

    async def preset_load(self, slot: int) -> None:
        if not self.dsp or self.busy:
            return
        try:
            self.busy = f"Loading memory {slot - 1}"
            self.push_snapshot()
            await self.dsp.preset_load(slot)
            await self.read_all()
            self.toast("info", f"Memory {slot - 1} loaded.")
        except (LinkError, ValueError, m.ProtocolError) as e:
            self.toast("error", str(e))
        finally:
            self.busy = ""
            self.push_snapshot()

    async def scan(self) -> None:
        if self.args.sim:
            self.push({"type": "scan_result", "devices": [{"address": "SIM", "name": "Simulated DSP", "rssi": -40, "likely": True}]})
            return
        from .ble import DSP_NAME, scan
        self.busy = "Scanning"
        self.push_snapshot()
        try:
            found = await scan(6.0)
            self.push({"type": "scan_result", "devices": [
                {"address": f.address, "name": f.name, "rssi": f.rssi, "likely": f.has_ae30 or f.name.startswith(DSP_NAME)}
                for f in found]})
        except Exception as e:
            self.toast("error", f"Scan failed: {e.args[0] if e.args else e}")
        finally:
            self.busy = ""
            self.push_snapshot()

    async def idle_watch(self, app_runner: web.AppRunner) -> None:
        """Quit (cleanly disconnecting) once the window has been closed for 15 s."""
        loop = asyncio.get_event_loop()
        while True:
            await asyncio.sleep(2)
            if self.idle_since and loop.time() - self.idle_since > 15 and not (self.apply_task and not self.apply_task.done()):
                log.info("window closed; shutting down")
                if self.link:
                    await self.link.close()
                try:
                    if json.loads(LOCK.read_text()).get("pid") == os.getpid():
                        LOCK.unlink()
                except (OSError, ValueError):
                    pass
                os._exit(0)


FOLDERS = {"tune": "tunes", "backup": "backups"}
BUNDLED = Path(__file__).resolve().parent.parent / "tunes"  # ready-made tunes shipped in the tool folder


def safe_name(name: str) -> str:
    keep = "".join(c for c in name.strip() if c.isalnum() or c in " -_.()").strip(" .")
    if not keep:
        raise ValueError("file name is empty")
    return keep.removesuffix(".json")[:80]


def file_path(kind: str, name: str) -> Path:
    folder = BUNDLED if kind == "example" else cli.HOME / FOLDERS[kind]
    return folder / f"{safe_name(name)}.json"


def list_files() -> list[dict]:
    out = []
    folders = [(kind, cli.HOME / folder) for kind, folder in FOLDERS.items()] + [("example", BUNDLED)]
    for kind, folder in folders:
        for p in folder.glob("*.json"):
            out.append({"kind": kind, "name": p.stem, "mtime": p.stat().st_mtime})
    out.sort(key=lambda f: -f["mtime"])
    return out[:200]


def free_port() -> int:
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def open_window(url: str) -> None:
    """Open the page as an app-style window (Edge/Chrome --app), else a normal tab."""
    if sys.platform == "darwin":
        candidates = [str(Path(root) / app) for root in ("/Applications", Path.home() / "Applications")
                      for app in ("Google Chrome.app/Contents/MacOS/Google Chrome",
                                  "Microsoft Edge.app/Contents/MacOS/Microsoft Edge")]
    else:
        candidates = [
            shutil.which("msedge"),
            r"C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe",
            r"C:\Program Files\Microsoft\Edge\Application\msedge.exe",
            shutil.which("chrome"),
            r"C:\Program Files\Google\Chrome\Application\chrome.exe",
        ]
    for exe in candidates:
        if exe and Path(exe).exists():
            subprocess.Popen([exe, f"--app={url}", "--window-size=1400,900"])
            return
    webbrowser.open(url)


LOCK = cli.HOME / "gui-running.json"


def running_instance() -> str | None:
    """URL of a GUI that's already running, so a second launch just reopens its window
    instead of starting a second copy that would fight over the DSP's single connection."""
    import urllib.request
    try:
        url = json.loads(LOCK.read_text())["url"]
        with urllib.request.urlopen(url, timeout=1):
            return url
    except Exception:
        return None


async def serve(args) -> None:
    if not args.sim and not args.port and (url := running_instance()):
        log.info("already running at %s; opening its window", url)
        open_window(url)
        return
    app_state = App(args)
    logging.getLogger().addHandler(UiLogHandler(app_state))
    app = web.Application()
    app.router.add_get("/ws", app_state.ws_handler)
    async def index(_request: web.Request) -> web.FileResponse:
        return web.FileResponse(WEB / "index.html", headers={"Cache-Control": "no-store"})

    app.router.add_get("/", index)
    runner = web.AppRunner(app)
    await runner.setup()
    port = args.port or free_port()
    await web.TCPSite(runner, "127.0.0.1", port).start()
    url = f"http://127.0.0.1:{port}/"
    log.info("GUI at %s", url)
    print(f"SixTen GUI running at {url}  (close the window to quit)")
    if not args.sim:
        LOCK.parent.mkdir(parents=True, exist_ok=True)
        LOCK.write_text(json.dumps({"url": url, "pid": os.getpid()}))
    if not args.no_browser:
        open_window(url)
    if cli.load_config().get("ui", {}).get("autoConnect", True):
        app_state.start_connect(attempts=3)  # short try: out of the car it falls back to offline quickly
    await app_state.idle_watch(runner)


def main(argv: list[str] | None = None) -> None:
    ap = argparse.ArgumentParser(prog="sixten-gui")
    ap.add_argument("--sim", action="store_true")
    ap.add_argument("--sim-awful", action="store_true")
    ap.add_argument("--sim-six12", action="store_true")
    ap.add_argument("--port", type=int, default=0)
    ap.add_argument("--no-browser", action="store_true")
    ap.add_argument("-v", "--verbose", action="store_true")
    ap.add_argument("--version", action="version", version=f"{APP_NAME} {__version__}")
    args = ap.parse_args(argv)
    args.sim = "awful" if args.sim_awful else ("clean" if args.sim or args.sim_six12 else None)
    args.address = None
    if sys.stdout is None:  # pythonw (no console)
        sys.stdout = sys.stderr = open(os.devnull, "w")
    cli.setup_logging(args.verbose)
    try:
        asyncio.run(serve(args))
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
