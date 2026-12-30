"""Command-line interface: sixten scan | info | backup | show | diff | apply | set | preset | shell."""

from __future__ import annotations

import argparse
import asyncio
import datetime as dt
import json
import logging
import os
import sys
from pathlib import Path

from . import APP_NAME, __version__
from . import model as m
from .device import Dsp, UnsupportedDevice, VerifyError
from .link import Link, LinkConfig, LinkError, LinkState
from .model import DspState

HOME = Path(os.environ.get("SIXTEN_HOME", Path.home() / "Documents" / "SixTen"))
CONFIG = HOME / "config.json"
log = logging.getLogger("sixten")


# --- setup -----------------------------------------------------------------------

def setup_logging(verbose: bool) -> Path:
    (HOME / "logs").mkdir(parents=True, exist_ok=True)
    path = HOME / "logs" / f"sixten-{dt.datetime.now():%Y%m%d-%H%M%S}.log"
    fh = logging.FileHandler(path, encoding="utf-8")
    fh.setFormatter(logging.Formatter("%(asctime)s.%(msecs)03d %(name)-13s %(levelname)-7s %(message)s", "%H:%M:%S"))
    fh.setLevel(logging.DEBUG)
    ch = logging.StreamHandler(sys.stderr)
    ch.setFormatter(logging.Formatter("  %(message)s"))
    ch.setLevel(logging.DEBUG if verbose else logging.WARNING)
    root = logging.getLogger()
    root.setLevel(logging.DEBUG)
    root.addHandler(fh)
    root.addHandler(ch)
    logging.getLogger("bleak").setLevel(logging.INFO)
    return path


def load_config() -> dict:
    try:
        return json.loads(CONFIG.read_text())
    except (OSError, ValueError):
        return {}


def save_config(cfg: dict) -> None:
    HOME.mkdir(parents=True, exist_ok=True)
    CONFIG.write_text(json.dumps(cfg, indent=2))


STATE_TEXT = {
    LinkState.CONNECTING: "Connecting", LinkState.HANDSHAKE: "Talking to DSP", LinkState.READY: "Connected",
    LinkState.RECONNECTING: "Reconnecting", LinkState.DISCONNECTED: "Disconnected", LinkState.CLOSED: "Closed",
}


def print_state(st: LinkState, detail: str) -> None:
    print(f"* {STATE_TEXT[st]}{f' ({detail})' if detail else ''}", file=sys.stderr, flush=True)


def make_link(args, keepalive: float | None = None) -> Link:
    cfg = LinkConfig(keepalive=keepalive)
    if args.sim:
        from .sim import Faults, SimTransport
        from .sim import SimDsp
        proid = 0xF137 if getattr(args, "sim_six12", False) else 0xF135
        t = SimTransport(SimDsp(proid=proid), faults=Faults.awful() if args.sim == "awful" else Faults())
    else:
        from .ble import BleTransport
        address = args.address or load_config().get("address")
        if not address:
            sys.exit("No DSP address yet. Run `sixten scan`, then `sixten --address <address> info` once.")
        t = BleTransport(address)
    return Link(t, cfg, on_state=print_state)


async def connect(args, keepalive: float | None = None, read: bool = True) -> Dsp:
    link = make_link(args, keepalive)
    info = await link.open()
    if not args.sim and args.address:
        cfg = load_config()
        if cfg.get("address") != args.address:
            cfg["address"] = args.address
            save_config(cfg)
            print(f"  (remembered {args.address} as your DSP)")
    print(f"  DSP ProId 0x{info.proid:04X}, firmware {info.firmware} ({info.date})")
    dsp = Dsp(link)
    if read:
        await read_with_progress(dsp)
        path = write_backup(dsp.state, "auto")
        print(f"  Safety backup of current settings: {path}")
    return dsp


async def read_with_progress(dsp: Dsp) -> DspState:
    groups = dsp.all_groups()
    done = 0

    def tick(label: str) -> None:
        nonlocal done
        done += 1
        print(f"\r  Reading settings {done}/{len(groups)} ({label})".ljust(60), end="", file=sys.stderr, flush=True)

    s = await dsp.read_all(tick)
    print("\r  Read all settings.".ljust(60), file=sys.stderr)
    return s


def write_backup(s: DspState, tag: str, path: Path | None = None) -> Path:
    if path is None:
        (HOME / "backups").mkdir(parents=True, exist_ok=True)
        path = HOME / "backups" / f"{dt.datetime.now():%Y%m%d-%H%M%S}-{tag}.json"
    path.write_text(json.dumps(m.to_json(s), indent=2))
    return path


def load_settings(path: str) -> DspState:
    s = m.from_json(json.loads(Path(path).read_text()))
    errs = m.validate(s)
    if errs:
        sys.exit("Settings file has out-of-range values:\n  " + "\n  ".join(errs))
    return s


async def apply_changes(dsp: Dsp, changes: list[m.Change]) -> bool:
    if not changes:
        print("  Nothing to change.")
        return True

    def prog(i: int, n: int, c: m.Change) -> None:
        print(f"  [{i}/{n}] {c.desc}", file=sys.stderr, flush=True)

    try:
        await dsp.apply(changes, prog)
    except (LinkError, VerifyError) as e:
        print(f"\n!! NOT SAVED: {e}")
        if dsp.pending:
            print("!! These changes are still waiting to be sent:")
            for c in dsp.pending.values():
                print(f"     - {c.desc}")
        return False
    print(f"  OK - {len(changes)} change(s) sent, acknowledged and verified by read-back.")
    return True


# --- display --------------------------------------------------------------------

def fmt_filter(f: m.Filter) -> str:
    return f"{f.freq}Hz {m.FILTER_TYPES[f.type] if f.type < len(m.FILTER_TYPES) else f.type}" if f.enabled else "off"


def show(s: DspState, what: list[str]) -> None:
    if what and what[0] == "eq":
        ch = what[1] if len(what) > 1 else "1"
        bands = s.input_eq if ch.lower() == "in" else s.outputs[int(ch) - 1].eq
        print(f"  EQ {'Input' if ch.lower() == 'in' else 'CH' + ch}:  band  freq     gain    Q")
        for i, b in enumerate(bands, 1):
            print(f"  {'':12}{i:>4}  {b.freq:>6}Hz {b.gain_db:+6.2f}dB {b.q:5.2f}{'  bypassed' if b.bypass else ''}")
        return
    if s.info:
        print(f"  Device 0x{s.info.proid:04X}  firmware {s.info.firmware} ({s.info.date})"
              + (f"  supply {s.voltage:.2f} V" if s.voltage else ""))
    mm = s.master
    print(f"  Master {mm.gain_db:+g} dB{'  MUTED' if mm.mute else ''}   Noise gate "
          f"{str(s.noise_gate.threshold_db) + ' dB' if s.noise_gate.enabled else 'off'}   Source atten {s.source_atten}")
    if s.presets.names:
        names = ", ".join(f"{k}={v!r}" for k, v in sorted(s.presets.names.items()))
        print(f"  Preset current {s.presets.current}, startup {s.presets.startup}; names {names}")
    print("  CH  gain    mute phase delay    HPF          LPF          limiter          mix (IN1..6,BTL,BTR)  EQ")
    for i, o in enumerate(s.outputs, 1):
        eq = sum(1 for b in o.eq if b.gain_db or b.bypass)
        print(f"  {i:<3} {o.gain_db:+6.1f}  {'yes' if o.mute else '-':<4} {'180' if o.phase_inverted else '0':<5} "
              f"{o.delay_ms:5.2f}ms  {fmt_filter(o.hpf):<12} {fmt_filter(o.lpf):<12} "
              f"{o.limiter.threshold_db:+3d}dB a{o.limiter.attack_ms:g} r{o.limiter.release_ms:<4} "
              f"{','.join(map(str, o.mix)):<21} {f'{eq} bands set' if eq else 'flat'}")
    ieq = sum(1 for b in s.input_eq if b.gain_db or b.bypass)
    print(f"  Input EQ: {f'{ieq} bands set' if ieq else 'flat'}   (`show eq N` / `show eq in` for detail)")


# --- edit grammar shared by `set` and the shell ------------------------------------

EDIT_HELP = """\
  Channels are 1-10 (1-12 on a Six Twelve); several at once with commas, e.g. 1,2. Input EQ: `in`.
    gain   <ch> <dB>                    -60..+6
    mute   <ch|master> on|off
    phase  <ch> 0|180
    delay  <ch> <ms>                    0..20
    hpf    <ch> <Hz> [type] | off | on  types: BW6..BW48, BS12..BS48, LR12..LR48
    lpf    <ch> <Hz> [type] | off | on
    eq     <ch|in> <band 1-31> [f=<Hz>] [g=<dB>] [q=<Q>] [off|on]
    eqflat <ch|in>                      all bands to 0 dB
    limit  <ch> <dB> [<attack ms> <release ms>]
    mix    <ch> <IN1..IN6|BT_L|BT_R> <0-100>
    master <dB>
    gate   off | <dB>                   -120..-60
    srcatten <0-100>
    align  <ch>=<distance> ...          time alignment from speaker-to-ear distances,
                                        e.g. align 1=26in 2=49in 9,10=91in (in, cm, m)"""

SPEED_OF_SOUND = 343.0  # m/s at about 20 C
UNITS = {"in": 0.0254, "cm": 0.01, "mm": 0.001, "m": 1.0}


def _distance_m(tok: str) -> float:
    for unit in sorted(UNITS, key=len, reverse=True):
        if tok.lower().endswith(unit):
            try:
                return float(tok[: -len(unit)]) * UNITS[unit]
            except ValueError:
                break
    raise EditError(f"distance {tok!r} needs a unit: in, cm, mm or m (e.g. 26in)")


def align_delays(dist_m: dict[int, float]) -> dict[int, float]:
    """Delay each channel so every speaker's sound reaches the listener together:
    the farthest speaker gets 0 ms, nearer ones wait (d_max - d) / c."""
    far = max(dist_m.values())
    return {ch: round((far - d) / SPEED_OF_SOUND * 1000, 2) for ch, d in dist_m.items()}


class EditError(ValueError):
    pass


def _chs(tok: str, n: int) -> list[int]:
    try:
        chs = [int(x) - 1 for x in tok.split(",")]
    except ValueError:
        raise EditError(f"bad channel {tok!r}") from None
    if not all(0 <= c < n for c in chs):
        raise EditError(f"channel must be 1..{n}")
    return chs


def _num(tok: str, what: str) -> float:
    try:
        return float(tok.lower().removesuffix("db").removesuffix("hz").removesuffix("ms"))
    except ValueError:
        raise EditError(f"{what}: {tok!r} is not a number") from None


def _onoff(tok: str) -> bool:
    if tok.lower() in ("on", "yes", "1", "true"):
        return True
    if tok.lower() in ("off", "no", "0", "false"):
        return False
    raise EditError(f"expected on/off, got {tok!r}")


def edit(s: DspState, words: list[str]) -> DspState:
    """Apply one edit command to a copy of `s` and return the copy."""
    s = m.copy_state(s)
    if not words:
        raise EditError("empty command")
    op, a = words[0].lower(), words[1:]
    n = len(s.outputs)

    def need(k: int) -> None:
        if len(a) < k:
            raise EditError(f"`{op}` needs {k} argument(s); see `help`")

    if op == "align":
        need(2)
        dist: dict[int, float] = {}
        for tok in a:
            chs, eq, d = tok.partition("=")
            if not eq:
                raise EditError(f"expected <ch>=<distance>, got {tok!r}")
            for c in _chs(chs, n):
                dist[c] = _distance_m(d)
        for c, ms in align_delays(dist).items():
            s.outputs[c].delay_ms = ms
    elif op == "master":
        need(1)
        s.master.gain_db = _num(a[0], "dB")
    elif op == "mute":
        need(2)
        if a[0].lower() == "master":
            s.master.mute = _onoff(a[1])
        for c in ([] if a[0].lower() == "master" else _chs(a[0], n)):
            s.outputs[c].mute = _onoff(a[1])
    elif op == "gain":
        need(2)
        for c in _chs(a[0], n):
            s.outputs[c].gain_db = _num(a[1], "dB")
    elif op == "phase":
        need(2)
        if a[1] not in ("0", "180"):
            raise EditError("phase is 0 or 180")
        for c in _chs(a[0], n):
            s.outputs[c].phase_inverted = a[1] == "180"
    elif op == "delay":
        need(2)
        for c in _chs(a[0], n):
            s.outputs[c].delay_ms = round(_num(a[1], "ms"), 2)
    elif op in ("hpf", "lpf"):
        need(2)
        for c in _chs(a[0], n):
            f = getattr(s.outputs[c], op)
            if a[1].lower() in ("on", "off"):
                f.enabled = a[1].lower() == "on"
                continue
            f.freq, f.enabled = int(_num(a[1], "Hz")), True
            if len(a) > 2:
                if a[2].upper() not in m.FILTER_TYPES:
                    raise EditError(f"filter type must be one of {', '.join(m.FILTER_TYPES)}")
                f.type = m.FILTER_TYPES.index(a[2].upper())
    elif op in ("eq", "eqflat"):
        need(1 if op == "eqflat" else 3)
        targets = [s.input_eq] if a[0].lower() == "in" else [s.outputs[c].eq for c in _chs(a[0], n)]
        if op == "eqflat":
            for bands in targets:
                for b in bands:
                    b.gain_db = 0.0
        else:
            band = int(_num(a[1], "band")) - 1
            if not 0 <= band < len(targets[0]):
                raise EditError(f"band must be 1..{len(targets[0])}")
            for bands in targets:
                b = bands[band]
                for tok in a[2:]:
                    k, _, v = tok.partition("=")
                    k = k.lower()
                    if k in ("on", "off") and not v:
                        b.bypass = k == "off"
                    elif k in ("f", "freq"):
                        b.freq = int(_num(v, "Hz"))
                    elif k in ("g", "gain"):
                        b.gain_db = round(_num(v, "dB"), 2)
                    elif k == "q":
                        b.q = round(_num(v, "Q"), 2)
                    else:
                        raise EditError(f"unknown EQ field {tok!r}; use f=, g=, q=, on, off")
    elif op == "limit":
        need(2)
        for c in _chs(a[0], n):
            lim = s.outputs[c].limiter
            lim.threshold_db = int(_num(a[1], "dB"))
            if len(a) >= 4:
                lim.attack_ms, lim.release_ms = _num(a[2], "attack"), int(_num(a[3], "release"))
    elif op == "mix":
        need(3)
        src = a[1].upper()
        idx = m.INPUT_NAMES.index(src) if src in m.INPUT_NAMES else int(_num(src, "input")) - 1
        for c in _chs(a[0], n):
            if not 0 <= idx < len(s.outputs[c].mix):
                raise EditError(f"input must be one of {', '.join(m.INPUT_NAMES)}")
            s.outputs[c].mix[idx] = int(_num(a[2], "level"))
    elif op == "gate":
        need(1)
        if a[0].lower() == "off":
            s.noise_gate.enabled = False
        else:
            s.noise_gate.threshold_db, s.noise_gate.enabled = int(_num(a[0], "dB")), True
    elif op == "srcatten":
        need(1)
        s.source_atten = int(_num(a[0], "value"))
    else:
        raise EditError(f"unknown setting {op!r}; see `help`")

    errs = m.validate(s)
    if errs:
        raise EditError("; ".join(errs))
    return s


# --- commands ---------------------------------------------------------------------------

async def cmd_scan(args) -> None:
    from .ble import scan
    print(f"  Scanning for {args.timeout:g}s...")
    found = await scan(args.timeout)
    if not found:
        print("  No BLE devices found. Is Bluetooth on, and the DSP powered (ignition on)?")
        return
    for f in found:
        tag = "  <- probably your DSP" if f.has_ae30 or f.name.startswith("Car Music") else ""
        print(f"  {f.address}  {f.rssi:>4} dBm  {f.name or '(no name)'}{tag}")
    print("\n  Then: sixten --address <address> info   (the address is remembered)")


async def cmd_info(args) -> None:
    dsp = await connect(args, read=False)
    try:
        st = dsp.link.stats
        print(f"  Link OK after {st['connect_attempts']} connect attempt(s).")
    finally:
        await dsp.link.close()


async def cmd_backup(args) -> None:
    dsp = await connect(args, read=False)
    try:
        s = await read_with_progress(dsp)
        path = write_backup(s, "backup", Path(args.file) if args.file else None)
        print(f"  Saved {path}")
    finally:
        await dsp.link.close()


async def cmd_show(args) -> None:
    if args.file:
        show(load_settings(args.file), args.what)
        return
    dsp = await connect(args)
    try:
        show(dsp.state, args.what)
    finally:
        await dsp.link.close()


async def cmd_diff_apply(args) -> None:
    target = load_settings(args.file)
    dsp = await connect(args)
    try:
        why = m.same_shape(dsp.state, target)
        if why:
            sys.exit(f"  That file doesn't fit this DSP: {why}")
        changes = m.diff(dsp.state, target)
        print(f"  {len(changes)} setting(s) differ from {args.file}:")
        for c in changes:
            print(f"     - {c.desc}")
        if args.command == "diff" or not changes:
            return
        if not args.yes and input("  Write these to the DSP? [y/N] ").strip().lower() != "y":
            print("  Cancelled; nothing was sent.")
            return
        if not await apply_changes(dsp, changes):
            sys.exit(1)
    finally:
        await dsp.link.close()


async def cmd_set(args) -> None:
    dsp = await connect(args)
    try:
        new = edit(dsp.state, args.words)
        if not await apply_changes(dsp, m.diff(dsp.state, new)):
            sys.exit(1)
    except EditError as e:
        sys.exit(f"  {e}\n{EDIT_HELP}")
    finally:
        await dsp.link.close()


async def backup_memory(dsp: Dsp, slot: int, tag: str) -> Path:
    mem = await dsp.read_memory(slot)
    return write_backup(mem, f"memory{slot - 1}-{tag}")


async def cmd_preset(args) -> None:
    dsp = await connect(args, read=args.action not in ("list",))
    try:
        if args.action == "list":
            await dsp.read_group(("presets",))
            p = dsp.state.presets
            for slot in dsp.profile.preset_slots:
                mark = " (current)" if slot == p.current else ""
                print(f"  memory {slot - 1} (slot {slot}): {p.names.get(slot, '?')!r}{mark}")
        elif args.action == "load":
            await dsp.preset_load(args.memory + 1)
            print(f"  Loaded memory {args.memory}.")
        elif args.action == "save":
            slot = args.memory + 1
            name = args.name or dsp.state.presets.names.get(slot) or str(args.memory)
            if not args.yes and input(f"  Overwrite memory {args.memory} ({dsp.state.presets.names.get(slot, '?')!r}) "
                                      f"with the settings now on the DSP, named {name!r}? [y/N] ").strip().lower() != "y":
                print("  Cancelled; nothing was sent.")
                return
            print(f"  Backed up memory {args.memory} first: {await backup_memory(dsp, slot, 'before-save')}")
            problems = await dsp.preset_save(slot, name)
            if problems:
                print(f"!! Memory {args.memory} doesn't read back as expected:")
                for p in problems:
                    print(f"     - {p}")
                sys.exit(1)
            print(f"  OK - saved to memory {args.memory} as {name!r} and verified by read-back.")
        elif args.action == "genres":
            from . import genres as gm
            print(f"  Builds these from memory {gm.BASE_MEMORY} (its tuning plus a tone curve on the input EQ):")
            for mem, g in gm.DEFAULT_PLAN:
                old = dsp.state.presets.names.get(mem + 1, "?")
                print(f"     memory {mem} (now {old!r}) <- {gm.describe(g)}")
            if not args.yes and input("  Overwrite those memories? Each is backed up first. [y/N] ").strip().lower() != "y":
                print("  Cancelled; nothing was sent.")
                return
            for mem, _g in gm.DEFAULT_PLAN:
                print(f"  Backed up memory {mem}: {await backup_memory(dsp, mem + 1, 'before-genre')}")
            problems = await dsp.create_genre_presets(gm.DEFAULT_PLAN, lambda s: print(f"  {s}..."))
            if problems:
                print("!! Not everything verified:")
                for p in problems:
                    print(f"     - {p}")
                sys.exit(1)
            print("  OK - genre presets created and verified; your live settings are back as they were.")
        elif args.action == "backup":
            for slot in dsp.profile.preset_slots:
                print(f"  memory {slot - 1}: {await backup_memory(dsp, slot, 'backup')}")
    finally:
        await dsp.link.close()


async def cmd_password(args) -> None:
    dsp = await connect(args, read=False)
    try:
        if args.action == "show":
            print(f"  DSP password: {await dsp.password_get()}")
            print("  (The DSP doesn't enforce it; only the vendor phone app asks for it.)")
            return
        if args.action == "reset":
            new = dsp.DEFAULT_PASSWORD
        else:
            import getpass
            new = args.new or getpass.getpass("  New password (1-6 characters): ")
            if not args.new and getpass.getpass("  Repeat it: ") != new:
                sys.exit("  The two entries don't match; nothing was changed.")
        old = await dsp.password_get()
        await dsp.password_set(new)
        print(f"  OK - password changed from {old!r} to {new!r} and verified.")
    except ValueError as e:
        sys.exit(f"  {e}")
    finally:
        await dsp.link.close()


def parse_script(path: str) -> list[tuple[int, list[str]]]:
    lines = []
    for no, line in enumerate(Path(path).read_text(encoding="utf-8").splitlines(), 1):
        words = line.split("#", 1)[0].split()
        if words:
            lines.append((no, words))
    return lines


async def confirm_and_apply(dsp: Dsp, target: DspState, yes: bool, what: str) -> None:
    changes = m.diff(dsp.state, target)
    print(f"\n  {what}: {len(changes)} change(s):")
    for c in changes:
        print(f"     - {c.desc}")
    if not changes:
        print("  The DSP already matches; nothing to send.")
        return
    if not yes and input("\n  Write these to the DSP? [y/N] ").strip().lower() != "y":
        print("  Cancelled; nothing was sent.")
        return
    if not await apply_changes(dsp, changes):
        sys.exit(1)


async def cmd_run(args) -> None:
    script = parse_script(args.file)
    dsp = await connect(args)
    try:
        target = dsp.state
        for no, words in script:
            try:
                target = edit(target, words)
            except EditError as e:
                sys.exit(f"  {args.file} line {no} ({' '.join(words)}): {e}\n  Nothing was sent.")
        before = write_backup(dsp.state, "before-run")
        await confirm_and_apply(dsp, target, args.yes, f"{Path(args.file).name}")
        print(f"\n  To put everything back the way it was:  sixten undo   (restores {before.name})")
    finally:
        await dsp.link.close()


async def cmd_undo(args) -> None:
    backups = sorted((HOME / "backups").glob("*-before-run.json"))
    if not backups:
        sys.exit("  No `run` backup found to undo.")
    target = load_settings(str(backups[-1]))
    dsp = await connect(args)
    try:
        why = m.same_shape(dsp.state, target)
        if why:
            sys.exit(f"  Backup doesn't fit this DSP: {why}")
        await confirm_and_apply(dsp, target, args.yes, f"Restore {backups[-1].name}")
    finally:
        await dsp.link.close()


async def cmd_shell(args) -> None:
    dsp = await connect(args, keepalive=8.0)
    link = dsp.link
    print("\n  Type `help` for commands. Every change is confirmed by the DSP before it counts.\n")
    try:
        while True:
            unsaved = f", {len(dsp.pending)} UNSAVED" if dsp.pending else ""
            try:
                line = await asyncio.to_thread(input, f"[{STATE_TEXT[link.state]}{unsaved}] sixten> ")
            except EOFError:
                break
            words = line.split()
            if not words:
                continue
            op = words[0].lower()
            try:
                if op in ("quit", "exit", "q"):
                    if dsp.pending and input("  There are unsaved changes. Quit anyway? [y/N] ").lower() != "y":
                        continue
                    break
                elif op == "help":
                    print(EDIT_HELP)
                    print("    show [eq <ch|in>]   read   backup [file]   load <file>   retry   status   quit")
                elif op == "show":
                    show(dsp.state, words[1:])
                elif op == "read":
                    await read_with_progress(dsp)
                    show(dsp.state, [])
                elif op == "backup":
                    print(f"  Saved {write_backup(dsp.state, 'backup', Path(words[1]) if len(words) > 1 else None)}")
                elif op == "load":
                    target = load_settings(words[1])
                    why = m.same_shape(dsp.state, target)
                    if why:
                        print(f"  That file doesn't fit this DSP: {why}")
                        continue
                    changes = m.diff(dsp.state, target)
                    for c in changes:
                        print(f"     - {c.desc}")
                    if changes and input(f"  Write {len(changes)} change(s)? [y/N] ").lower() == "y":
                        await apply_changes(dsp, changes)
                elif op == "retry":
                    if dsp.pending:
                        await apply_changes(dsp, list(dsp.pending.values()))
                    else:
                        print("  Nothing waiting to be sent.")
                elif op == "status":
                    print(f"  {STATE_TEXT[link.state]}; stats {link.stats}")
                else:
                    new = edit(dsp.state, words)
                    await apply_changes(dsp, m.diff(dsp.state, new))
            except (EditError, ValueError, IndexError, OSError) as e:
                print(f"  {e}")
    finally:
        await link.close()


def main(argv: list[str] | None = None) -> None:
    ap = argparse.ArgumentParser(prog="sixten", description="Reliable control of a B2 Audio SixTen DSP over Bluetooth LE.")
    ap.add_argument("--address", help="DSP Bluetooth address (remembered after first use)")
    ap.add_argument("--sim", action="store_true", help="use a simulated DSP instead of Bluetooth")
    ap.add_argument("--sim-six12", action="store_true", help="simulate a Six Twelve instead of a SixTen")
    ap.add_argument("--sim-awful", action="store_true",
                    help="simulated DSP with realistic faults (failed connects, drops, lost replies)")
    ap.add_argument("-v", "--verbose", action="store_true", help="print link details")
    ap.add_argument("--version", action="version", version=f"{APP_NAME} {__version__}")
    sub = ap.add_subparsers(dest="command", required=True)
    p = sub.add_parser("scan", help="list nearby Bluetooth LE devices")
    p.add_argument("--timeout", type=float, default=8.0)
    sub.add_parser("info", help="connect and show device info")
    p = sub.add_parser("backup", help="read all settings to a JSON file")
    p.add_argument("file", nargs="?")
    p = sub.add_parser("show", help="show settings (from the DSP, or from a file with --file)")
    p.add_argument("what", nargs="*", help="e.g. `eq 3` or `eq in`")
    p.add_argument("--file")
    for name, hlp in (("diff", "show what a settings file would change"), ("apply", "write a settings file to the DSP")):
        p = sub.add_parser(name, help=hlp)
        p.add_argument("file")
        if name == "apply":
            p.add_argument("-y", "--yes", action="store_true", help="don't ask for confirmation")
    p = sub.add_parser("set", help="change one setting, e.g. `set gain 3 -6`", epilog=EDIT_HELP,
                       formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("words", nargs="+")
    p = sub.add_parser("preset", help="list / load / save / backup the DSP's memories 1-6")
    p.add_argument("action", choices=["list", "load", "save", "backup", "genres"])
    p.add_argument("memory", type=int, nargs="?", choices=range(1, 7), metavar="1-6")
    p.add_argument("name", nargs="?")
    p.add_argument("-y", "--yes", action="store_true", help="don't ask for confirmation")
    sub.add_parser("shell", help="interactive session that stays connected (best for tuning)")
    p = sub.add_parser("password", help="show / set / reset (to 000000) the DSP password the vendor app asks for")
    p.add_argument("action", choices=["show", "set", "reset"])
    p.add_argument("new", nargs="?", help="new password for `set` (asked for if left out)")
    p = sub.add_parser("run", help="apply a script of edit commands in one go (asks first; `undo` reverts)")
    p.add_argument("file")
    p.add_argument("-y", "--yes", action="store_true", help="don't ask for confirmation")
    p = sub.add_parser("undo", help="restore the settings from just before the last `run`")
    p.add_argument("-y", "--yes", action="store_true", help="don't ask for confirmation")
    args = ap.parse_args(argv)
    args.sim = "awful" if args.sim_awful else ("clean" if args.sim or args.sim_six12 else None)
    if args.command == "preset" and args.action in ("load", "save") and args.memory is None:
        ap.error("preset load/save needs a memory number 1-6")

    logfile = setup_logging(args.verbose)
    handler = {"scan": cmd_scan, "info": cmd_info, "backup": cmd_backup, "show": cmd_show, "diff": cmd_diff_apply,
               "apply": cmd_diff_apply, "set": cmd_set, "preset": cmd_preset, "shell": cmd_shell,
               "run": cmd_run, "undo": cmd_undo, "password": cmd_password}[args.command]
    try:
        asyncio.run(handler(args))
    except KeyboardInterrupt:
        print("\n  Interrupted.")
    except (LinkError, UnsupportedDevice, m.ProtocolError) as e:
        print(f"\n!! {e}\n   Full log: {logfile}")
        sys.exit(1)
    except Exception as e:
        if not type(e).__module__.startswith("bleak"):
            log.exception("unexpected error")
            raise
        hint = ("\n   This PC has no usable Bluetooth adapter. Use a laptop with Bluetooth 4.0+ or a USB "
                "Bluetooth 5 dongle, and check Bluetooth is turned on in Windows Settings."
                if "NotAvailable" in type(e).__name__ else "")
        if sys.platform == "darwin" and any(w in str(e).lower() for w in ("unauthorized", "powered off", "turned off")):
            hint = ("\n   Check Bluetooth is on, and that this app (or Terminal) is allowed under "
                    "System Settings > Privacy & Security > Bluetooth.")
        print(f"\n!! Bluetooth error: {e.args[0] if e.args else e}{hint}\n   Full log: {logfile}")
        sys.exit(1)


if __name__ == "__main__":
    main()
