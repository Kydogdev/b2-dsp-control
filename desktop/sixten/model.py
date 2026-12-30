"""DSP state, reply decoders, set-command encoders and JSON conversion.

Raw encodings follow PROTOCOL.md section 4. JSON uses human units (dB, ms, Hz, Q)
and 1-based channel numbers to match the old app's "CH 1".."CH 10" labels.
"""

from __future__ import annotations

import copy
import struct
from dataclasses import dataclass, field
from typing import Any

from .protocol import Cmd

PST_LIVE = 0  # preset/slot selector used for live edits

FILTER_TYPES = [
    "BW6", "BW12", "BW18", "BW24", "BW36", "BW48",
    "BS12", "BS24", "BS36", "BS48",
    "LR12", "LR24", "LR36", "LR48",
]
INPUT_NAMES = ["IN1", "IN2", "IN3", "IN4", "IN5", "IN6", "BT_L", "BT_R"]


class ProtocolError(Exception):
    pass


@dataclass(frozen=True)
class Profile:
    proid: int
    name: str
    outputs: int
    inputs: int
    eq_bands: int = 31
    preset_slots: tuple[int, ...] = (2, 3, 4, 5, 6, 7)


PROFILES = {
    0xF135: Profile(0xF135, "SixTen", outputs=10, inputs=8),
    0xF137: Profile(0xF137, "Six Twelve", outputs=12, inputs=8),  # vendor app 1.2.4 devs_app.xml
}
MODEL_BY_OUTPUTS = {p.outputs: p for p in PROFILES.values()}


# --- state ------------------------------------------------------------------

@dataclass
class EqBand:
    freq: int
    gain_db: float
    q: float
    type: int = 0
    bypass: bool = False

    RAW = struct.Struct("<HhHBB")

    def raw(self) -> bytes:
        return self.RAW.pack(self.freq, _x100(self.gain_db), _x100(self.q), self.type, int(self.bypass))

    @classmethod
    def unpack(cls, b: bytes, off: int) -> EqBand:
        f, g, q, t, byp = cls.RAW.unpack_from(b, off)
        return cls(f, g / 100, q / 100, t, bool(byp))


@dataclass
class Filter:
    freq: int
    type: int  # index into FILTER_TYPES
    enabled: bool

    RAW = struct.Struct("<HBB")

    def raw(self) -> bytes:
        return self.RAW.pack(self.freq, self.type, 0 if self.enabled else 1)

    @classmethod
    def unpack(cls, b: bytes, off: int) -> Filter:
        f, t, byp = cls.RAW.unpack_from(b, off)
        return cls(f, t, byp == 0)


@dataclass
class Limiter:
    threshold_db: int
    attack_ms: float  # raw = attack_ms * 10 (unit inferred, PROTOCOL.md 4.13)
    release_ms: int

    RAW = struct.Struct("<hHH")

    def raw(self) -> bytes:
        return self.RAW.pack(self.threshold_db, round(self.attack_ms * 10), self.release_ms)

    @classmethod
    def unpack(cls, b: bytes, off: int) -> Limiter:
        t, a, r = cls.RAW.unpack_from(b, off)
        return cls(t, a / 10, r)


@dataclass
class Output:
    gain_db: float = 0.0
    mute: bool = False
    phase_inverted: bool = False
    delay_ms: float = 0.0
    delay_bypass: bool = False
    hpf: Filter = field(default_factory=lambda: Filter(20, 1, False))
    lpf: Filter = field(default_factory=lambda: Filter(20000, 1, False))
    limiter: Limiter = field(default_factory=lambda: Limiter(0, 0.1, 1))
    eq: list[EqBand] = field(default_factory=list)
    mix: list[int] = field(default_factory=list)


@dataclass
class Master:
    gain_db: float = 0.0
    mute: bool = False
    phase_inverted: bool = False


@dataclass
class NoiseGate:
    threshold_db: int = -120
    enabled: bool = False


@dataclass
class Presets:
    startup: int = 0
    current: int = 0
    valid_mask: int = 0
    names: dict[int, str] = field(default_factory=dict)


@dataclass
class DeviceInfo:
    proid: int
    addr: int
    firmware: str
    date: str

    @classmethod
    def decode(cls, p: bytes) -> DeviceInfo:
        _need(p, 9, "DEV_INFO")
        proid, addr = struct.unpack_from("<HB", p)
        return cls(proid, addr, f"{p[3]}.{p[4]}.{p[5]}", f"20{p[6]:02d}-{p[7]:02d}-{p[8]:02d}")


@dataclass
class DspState:
    info: DeviceInfo | None = None
    master: Master = field(default_factory=Master)
    outputs: list[Output] = field(default_factory=list)
    input_eq: list[EqBand] = field(default_factory=list)
    noise_gate: NoiseGate = field(default_factory=NoiseGate)
    source_atten: int = 0
    presets: Presets = field(default_factory=Presets)
    voltage: float | None = None


# --- reply decoders (payload -> values); every field is bounds-checked ----------

def _need(p: bytes, n: int, what: str) -> None:
    if len(p) < n:
        raise ProtocolError(f"{what} reply too short: {len(p)} < {n} bytes")


def _x100(v: float) -> int:
    return round(v * 100)


def decode_gains(p: bytes) -> list[tuple[float, bool, bool]]:
    _need(p, 2, "GAIN_MULTI")
    n = p[1]
    _need(p, 2 + 4 * n, "GAIN_MULTI")
    out = []
    for i in range(n):
        g, m, ph = struct.unpack_from("<hBB", p, 2 + 4 * i)
        out.append((g / 100, bool(m), bool(ph)))
    return out


def decode_delays(p: bytes) -> list[tuple[float, bool]]:
    _need(p, 2, "DELAY_MULTI")
    n = p[1]
    _need(p, 2 + 3 * n, "DELAY_MULTI")
    return [(t / 100, bool(b)) for t, b in (struct.unpack_from("<HB", p, 2 + 3 * i) for i in range(n))]


def decode_eq(p: bytes) -> tuple[int, list[EqBand]]:
    """Returns (channel, bands). Same layout for output and input EQ."""
    _need(p, 4, "EQ_MULTI")
    ch, n = p[1], p[2]
    _need(p, 4 + 8 * n, "EQ_MULTI")
    return ch, [EqBand.unpack(p, 4 + 8 * i) for i in range(n)]


def decode_filters(p: bytes) -> list[Filter]:
    _need(p, 2, "HPF/LPF_MULTI")
    n = p[1]
    _need(p, 2 + 4 * n, "HPF/LPF_MULTI")
    return [Filter.unpack(p, 2 + 4 * i) for i in range(n)]


def decode_limiters(p: bytes) -> list[Limiter]:
    _need(p, 2, "LIMIT_MULTI")
    n = p[1]
    _need(p, 2 + 6 * n, "LIMIT_MULTI")
    return [Limiter.unpack(p, 2 + 6 * i) for i in range(n)]


def decode_mixer(p: bytes) -> list[list[int]]:
    _need(p, 1, "MIXER_MULTI")
    n_out, off, rows = p[0], 1, []
    for _ in range(n_out):
        _need(p, off + 1, "MIXER_MULTI")
        n_in = p[off]
        _need(p, off + 1 + n_in, "MIXER_MULTI")
        rows.append(list(p[off + 1:off + 1 + n_in]))
        off += 1 + n_in
    return rows


def decode_master(p: bytes) -> Master:
    _need(p, 4, "MASTERVOL")
    g, m, ph = struct.unpack_from("<hBB", p)
    return Master(g / 100, bool(m), bool(ph))


def decode_noise_gate(p: bytes) -> NoiseGate:
    _need(p, 3, "NG")
    t, byp = struct.unpack_from("<hB", p)
    return NoiseGate(t, byp == 0)


def decode_preset_info(p: bytes) -> tuple[int, int, int]:
    _need(p, 4, "PRESET_INFO")
    return struct.unpack_from("<BBH", p)


def decode_preset_names(p: bytes) -> dict[int, str]:
    """count, then count x {idx, name}. Record size is derived from the length
    because the name width (20 or 22 bytes) is unconfirmed (PROTOCOL.md 4.1)."""
    _need(p, 1, "PRESET_NAMES")
    n = p[0]
    if n == 0:
        return {}
    rec = (len(p) - 1) // n
    if rec < 2:
        raise ProtocolError(f"PRESET_NAMES record size {rec} is too small")
    names = {}
    for i in range(n):
        r = p[1 + rec * i:1 + rec * (i + 1)]
        names[r[0]] = r[1:].split(b"\0", 1)[0].decode("utf-8", "replace").strip()
    return names


def decode_voltage(p: bytes) -> float:
    _need(p, 2, "VOLTAGE")
    return struct.unpack_from("<H", p)[0] / 100


# --- set commands --------------------------------------------------------------

@dataclass(frozen=True)
class Change:
    """One set command. `key` identifies the parameter so a newer edit of the same
    parameter replaces an older unsent one."""

    key: tuple
    cmd: int
    payload: bytes
    desc: str


def set_output_gain(ch: int, o: Output) -> Change:
    p = struct.pack("<BBhBB", PST_LIVE, ch, _x100(o.gain_db), int(o.mute), int(o.phase_inverted))
    return Change(("gain", ch), Cmd.GAIN_SET, p,
                  f"CH{ch + 1} gain {o.gain_db:+g} dB{' MUTED' if o.mute else ''}{' phase 180' if o.phase_inverted else ''}")


def set_delay(ch: int, o: Output) -> Change:
    p = struct.pack("<BBHB", PST_LIVE, ch, _x100(o.delay_ms), int(o.delay_bypass))
    return Change(("delay", ch), Cmd.DELAY_SET, p, f"CH{ch + 1} delay {o.delay_ms:g} ms")


def set_filter(kind: str, ch: int, f: Filter) -> Change:
    cmd = Cmd.HPF_SET if kind == "hpf" else Cmd.LPF_SET
    state = f"{f.freq} Hz {FILTER_TYPES[f.type]}" if f.enabled else "off"
    return Change((kind, ch), cmd, bytes([PST_LIVE, ch]) + f.raw(), f"CH{ch + 1} {kind.upper()} {state}")


def set_limiter(ch: int, lim: Limiter) -> Change:
    return Change(("limiter", ch), Cmd.LIMIT_SET, bytes([PST_LIVE, ch]) + lim.raw(),
                  f"CH{ch + 1} limiter {lim.threshold_db} dB atk {lim.attack_ms:g} rel {lim.release_ms}")


def set_eq_band(ch: int | None, band: int, b: EqBand) -> Change:
    """ch=None means the input EQ."""
    cmd = Cmd.EQ_IN_SET if ch is None else Cmd.EQ_SET
    p = bytes([PST_LIVE, ch or 0, band, 0]) + b.raw()
    where = "Input" if ch is None else f"CH{ch + 1}"
    state = f"{b.freq} Hz {b.gain_db:+g} dB Q {b.q:g}" + (" bypassed" if b.bypass else "")
    return Change(("eq", ch, band), cmd, p, f"{where} EQ band {band + 1}: {state}")


def set_mix(ch: int, gains: list[int]) -> Change:
    return Change(("mix", ch), Cmd.MIXER_SET, bytes([ch, len(gains), *gains]),
                  f"CH{ch + 1} mix {gains}")


def set_master(m: Master) -> Change:
    p = struct.pack("<hBB", _x100(m.gain_db), int(m.mute), int(m.phase_inverted))
    return Change(("master",), Cmd.MASTERVOL_SET, p, f"Master {m.gain_db:+g} dB{' MUTED' if m.mute else ''}")


def set_noise_gate(ng: NoiseGate) -> Change:
    return Change(("ng",), Cmd.NG_SET, struct.pack("<hB", ng.threshold_db, 0 if ng.enabled else 1),
                  f"Noise gate {ng.threshold_db} dB {'on' if ng.enabled else 'off'}")


def set_source_atten(v: int) -> Change:
    return Change(("src_atten",), Cmd.SRC_ATTEN_SET, bytes([v]), f"Source attenuation {v}")


def diff(cur: DspState, new: DspState) -> list[Change]:
    """Changes needed to turn `cur` into `new`, using small single-parameter sets
    (short frames are far less likely to be corrupted than 262-byte multi-sets)."""
    out: list[Change] = []
    if (cur.master.gain_db, cur.master.mute, cur.master.phase_inverted) != (
            new.master.gain_db, new.master.mute, new.master.phase_inverted):
        out.append(set_master(new.master))
    for ch, (a, b) in enumerate(zip(cur.outputs, new.outputs)):
        if (a.gain_db, a.mute, a.phase_inverted) != (b.gain_db, b.mute, b.phase_inverted):
            out.append(set_output_gain(ch, b))
        if (a.delay_ms, a.delay_bypass) != (b.delay_ms, b.delay_bypass):
            out.append(set_delay(ch, b))
        if a.hpf != b.hpf:
            out.append(set_filter("hpf", ch, b.hpf))
        if a.lpf != b.lpf:
            out.append(set_filter("lpf", ch, b.lpf))
        if a.limiter != b.limiter:
            out.append(set_limiter(ch, b.limiter))
        if a.mix != b.mix:
            out.append(set_mix(ch, b.mix))
        out += [set_eq_band(ch, i, nb) for i, (ob, nb) in enumerate(zip(a.eq, b.eq)) if ob != nb]
    out += [set_eq_band(None, i, nb) for i, (ob, nb) in enumerate(zip(cur.input_eq, new.input_eq)) if ob != nb]
    if cur.noise_gate != new.noise_gate:
        out.append(set_noise_gate(new.noise_gate))
    if cur.source_atten != new.source_atten:
        out.append(set_source_atten(new.source_atten))
    return out


# --- validation ----------------------------------------------------------------

def validate(s: DspState) -> list[str]:
    """Range checks taken from the old app's UI limits (PROTOCOL.md section 4)."""
    errs = []

    def rng(what, v, lo, hi):
        if not lo <= v <= hi:
            errs.append(f"{what} = {v} is outside {lo}..{hi}")

    rng("Master gain dB", s.master.gain_db, -60, 6)
    for ch, o in enumerate(s.outputs, 1):
        rng(f"CH{ch} gain dB", o.gain_db, -60, 6)
        rng(f"CH{ch} delay ms", o.delay_ms, 0, 20)
        for kind in ("hpf", "lpf"):
            f = getattr(o, kind)
            rng(f"CH{ch} {kind} Hz", f.freq, 20, 20000)
            rng(f"CH{ch} {kind} type", f.type, 0, len(FILTER_TYPES) - 1)
        if o.hpf.enabled and o.lpf.enabled and o.hpf.freq > o.lpf.freq:
            errs.append(f"CH{ch} HPF {o.hpf.freq} Hz is above LPF {o.lpf.freq} Hz")
        rng(f"CH{ch} limiter dB", o.limiter.threshold_db, -60, 6)
        rng(f"CH{ch} limiter attack ms", o.limiter.attack_ms, 0, 200)
        rng(f"CH{ch} limiter release ms", o.limiter.release_ms, 0, 990)
        for i, v in enumerate(o.mix):
            rng(f"CH{ch} mix {INPUT_NAMES[i] if i < len(INPUT_NAMES) else i}", v, 0, 100)
        for i, b in enumerate(o.eq, 1):
            _check_band(rng, f"CH{ch} EQ{i}", b)
    for i, b in enumerate(s.input_eq, 1):
        _check_band(rng, f"Input EQ{i}", b)
    rng("Noise gate dB", s.noise_gate.threshold_db, -120, -60)
    rng("Source attenuation", s.source_atten, 0, 100)
    return errs


def _check_band(rng, what: str, b: EqBand) -> None:
    rng(f"{what} Hz", b.freq, 20, 20000)
    rng(f"{what} gain dB", b.gain_db, -15, 15)
    rng(f"{what} Q", b.q, 0.3, 15)


# --- JSON ------------------------------------------------------------------------

def _band_json(b: EqBand) -> dict:
    d = {"freq": b.freq, "gain_db": b.gain_db, "q": b.q}
    if b.type:
        d["type"] = b.type
    if b.bypass:
        d["bypass"] = True
    return d


def _filter_json(f: Filter) -> dict:
    return {"enabled": f.enabled, "freq": f.freq, "type": FILTER_TYPES[f.type] if f.type < len(FILTER_TYPES) else f.type}


def to_json(s: DspState) -> dict[str, Any]:
    d: dict[str, Any] = {"format": "sixten-settings/1"}
    if s.info:
        d["device"] = {"proid": f"0x{s.info.proid:04X}", "firmware": s.info.firmware, "date": s.info.date}
    d["master"] = {"gain_db": s.master.gain_db, "mute": s.master.mute, "phase_inverted": s.master.phase_inverted}
    d["outputs"] = [
        {
            "ch": i + 1,
            "gain_db": o.gain_db, "mute": o.mute, "phase_inverted": o.phase_inverted,
            "delay_ms": o.delay_ms, "delay_bypass": o.delay_bypass,
            "hpf": _filter_json(o.hpf), "lpf": _filter_json(o.lpf),
            "limiter": {"threshold_db": o.limiter.threshold_db, "attack_ms": o.limiter.attack_ms,
                        "release_ms": o.limiter.release_ms},
            "mix": {(INPUT_NAMES[j] if j < len(INPUT_NAMES) else str(j)): v for j, v in enumerate(o.mix)},
            "eq": [_band_json(b) for b in o.eq],
        }
        for i, o in enumerate(s.outputs)
    ]
    d["input_eq"] = [_band_json(b) for b in s.input_eq]
    d["noise_gate"] = {"enabled": s.noise_gate.enabled, "threshold_db": s.noise_gate.threshold_db}
    d["source_atten"] = s.source_atten
    d["presets"] = {"current": s.presets.current, "startup": s.presets.startup,
                    "names": {str(k): v for k, v in sorted(s.presets.names.items())}}
    return d


def _filter_from(d: dict) -> Filter:
    t = d["type"]
    if isinstance(t, str):
        if t.upper() not in FILTER_TYPES:
            raise ValueError(f"unknown filter type {t!r}; use one of {', '.join(FILTER_TYPES)}")
        t = FILTER_TYPES.index(t.upper())
    return Filter(int(d["freq"]), int(t), bool(d["enabled"]))


def _band_from(d: dict) -> EqBand:
    return EqBand(int(d["freq"]), float(d["gain_db"]), float(d["q"]), int(d.get("type", 0)), bool(d.get("bypass", False)))


def from_json(d: dict[str, Any]) -> DspState:
    if d.get("format") != "sixten-settings/1":
        raise ValueError("not a sixten settings file (missing \"format\": \"sixten-settings/1\")")
    s = DspState()
    if dev := d.get("device"):
        s.info = DeviceInfo(int(dev["proid"], 16), 0, dev.get("firmware", "?"), dev.get("date", "?"))
    m = d["master"]
    s.master = Master(float(m["gain_db"]), bool(m["mute"]), bool(m.get("phase_inverted", False)))
    for o in sorted(d["outputs"], key=lambda o: o["ch"]):
        lim = o["limiter"]
        mix = o["mix"]
        s.outputs.append(Output(
            gain_db=float(o["gain_db"]), mute=bool(o["mute"]), phase_inverted=bool(o["phase_inverted"]),
            delay_ms=float(o["delay_ms"]), delay_bypass=bool(o.get("delay_bypass", False)),
            hpf=_filter_from(o["hpf"]), lpf=_filter_from(o["lpf"]),
            limiter=Limiter(int(lim["threshold_db"]), float(lim["attack_ms"]), int(lim["release_ms"])),
            mix=list(mix.values()) if isinstance(mix, dict) else list(mix),
            eq=[_band_from(b) for b in o["eq"]],
        ))
    s.input_eq = [_band_from(b) for b in d["input_eq"]]
    ng = d["noise_gate"]
    s.noise_gate = NoiseGate(int(ng["threshold_db"]), bool(ng["enabled"]))
    s.source_atten = int(d["source_atten"])
    return s


def same_shape(a: DspState, b: DspState) -> str | None:
    """Returns why two states can't be diffed, or None if they line up."""
    if len(a.outputs) != len(b.outputs):
        return f"output count differs ({len(a.outputs)} vs {len(b.outputs)})"
    for ch, (x, y) in enumerate(zip(a.outputs, b.outputs), 1):
        if len(x.eq) != len(y.eq):
            return f"CH{ch} EQ band count differs ({len(x.eq)} vs {len(y.eq)})"
        if len(x.mix) != len(y.mix):
            return f"CH{ch} mixer input count differs ({len(x.mix)} vs {len(y.mix)})"
    if len(a.input_eq) != len(b.input_eq):
        return "input EQ band count differs"
    return None


def copy_state(s: DspState) -> DspState:
    return copy.deepcopy(s)


def change_for(key: tuple, s: DspState) -> Change:
    """The set command that would put parameter `key` at its value in `s`. Comparing
    its payload with a queued Change's payload tells whether the device holds that value."""
    kind = key[0]
    if kind == "gain":
        return set_output_gain(key[1], s.outputs[key[1]])
    if kind == "delay":
        return set_delay(key[1], s.outputs[key[1]])
    if kind in ("hpf", "lpf"):
        return set_filter(kind, key[1], getattr(s.outputs[key[1]], kind))
    if kind == "limiter":
        return set_limiter(key[1], s.outputs[key[1]].limiter)
    if kind == "mix":
        return set_mix(key[1], s.outputs[key[1]].mix)
    if kind == "eq":
        ch, band = key[1], key[2]
        return set_eq_band(ch, band, (s.input_eq if ch is None else s.outputs[ch].eq)[band])
    if kind == "master":
        return set_master(s.master)
    if kind == "ng":
        return set_noise_gate(s.noise_gate)
    if kind == "src_atten":
        return set_source_atten(s.source_atten)
    raise KeyError(key)


# --- factory defaults (devs_app.xml rows; PROTOCOL.md 5.3 and 9) ------------------------------

EQ_FREQS = [20, 25, 31, 40, 50, 63, 80, 100, 125, 160, 200, 250, 315, 400, 500, 630, 800,
            1000, 1250, 1600, 2000, 2500, 3150, 4000, 5000, 6300, 8000, 10000, 12500, 16000, 20000]


@dataclass(frozen=True)
class Defaults:
    """One devs_app.xml row: per-output crossover defaults and speaker placement.
    site: 0 front, 1 rear, 2 centre, 3 sub. side: 1 left, 2 right, 3 both. bypass 1 = filter off."""

    hfc: tuple[int, ...]
    htype: tuple[int, ...]
    hbp: tuple[int, ...]
    lfc: tuple[int, ...]
    ltype: tuple[int, ...]
    lbp: tuple[int, ...]
    site: tuple[int, ...]
    side: tuple[int, ...]


DEFAULTS = {
    0xF135: Defaults(  # SixTen, vendor app 1.0.7 and 1.2.4
        hfc=(2200, 2200, 600, 600, 20, 20, 20, 20, 20, 25), htype=(1, 1, 0, 0, 0, 0, 1, 1, 1, 0),
        hbp=(0, 0, 0, 0, 1, 1, 1, 1, 1, 0),
        lfc=(20000, 20000, 1500, 1500, 500, 500, 20000, 20000, 20000, 100), ltype=(1, 1, 1, 1, 1, 1, 1, 1, 1, 3),
        lbp=(1, 1, 0, 0, 0, 0, 1, 1, 1, 0),
        site=(0, 0, 0, 0, 0, 0, 1, 1, 2, 3), side=(1, 2, 1, 2, 1, 2, 1, 2, 3, 3)),
    0xF137: Defaults(  # Six Twelve, vendor app 1.2.4 (com.dsp.sixten)
        hfc=(5000, 5000, 600, 600, 20, 20, 5000, 5000, 20, 20, 20, 20), htype=(1, 1, 0, 0, 0, 0, 1, 1, 0, 0, 0, 0),
        hbp=(0, 0, 0, 0, 1, 1, 0, 0, 1, 1, 1, 1),
        lfc=(20000, 20000, 1500, 1500, 500, 500, 20000, 20000, 500, 500, 95, 95),
        ltype=(1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 3, 3), lbp=(1, 1, 0, 0, 0, 0, 1, 1, 0, 0, 0, 0),
        site=(0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 3, 3), side=(1, 2, 1, 2, 1, 2, 1, 2, 1, 2, 1, 2)),
}


def _default_mix(site: int, side: int) -> list[int]:
    """The vendor app's "mix default" (CCommon.SetMixDefault) for input groups
    In0-In5 (analog) and In6-In7 (Bluetooth), from an output's site and side."""
    analog, bt = [0, 1, 2, 3, 4, 5], [6, 7]
    mix = [0] * 8
    for grp in (analog, bt):
        if site == 0 or (site == 3 and side != 3):
            mix[grp[side - 1]] = 100
        elif site == 1:
            mix[(grp[2:4] if len(grp) >= 4 else grp)[side - 1]] = 100
        elif site == 2:
            mix[grp[0]] = mix[grp[1]] = 50
        else:  # sub, both sides
            mix[grp[0]] = mix[grp[1]] = 100
    return mix


def factory_defaults(proid: int = 0xF135) -> DspState:
    d = DEFAULTS[proid]
    s = DspState()
    for ch in range(len(d.site)):
        s.outputs.append(Output(
            hpf=Filter(d.hfc[ch], d.htype[ch], d.hbp[ch] == 0),
            lpf=Filter(d.lfc[ch], d.ltype[ch], d.lbp[ch] == 0),
            limiter=Limiter(0, 0.1, 1),
            eq=[EqBand(f, 0.0, 4.32) for f in EQ_FREQS],
            mix=_default_mix(d.site[ch], d.side[ch])))
    s.input_eq = [EqBand(f, 0.0, 4.32) for f in EQ_FREQS]
    s.noise_gate = NoiseGate(-120, False)
    return s
