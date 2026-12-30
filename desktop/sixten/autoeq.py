"""REW import and automatic EQ fitting.

Two ways in:
  * parse_rew_filters(): REW's "Export filter settings as text" (also Equalizer APO
    configs, same syntax). REW did the maths; we just map its peaking filters onto bands.
  * fit(): a REW measurement export ("Export measurement as text": freq, SPL[, phase]).
    We fit up to N peaking filters so measured + EQ follows a target curve, within the
    DSP's limits and with boosts held back (car-cabin dips are mostly cancellations
    that boosting can't fill).

EQ responses are modelled with the analog peaking prototype, which matches a 48 kHz
digital biquad closely below ~10 kHz (the DSP's sample rate isn't known).
"""

from __future__ import annotations

import math
import re
from dataclasses import dataclass, field

import numpy as np
from scipy.optimize import least_squares

PPO = 48  # analysis grid points per octave
GRID = np.geomspace(20, 20000, int(round(math.log2(1000) * PPO)) + 1)
DISPLAY = 20 * 1000 ** (np.arange(240) / 239)  # same points the GUI draws

# DSP limits (PROTOCOL.md 4.5)
F_MIN, F_MAX = 20, 20000
G_MIN, G_MAX = -15.0, 15.0
Q_MIN, Q_MAX = 0.3, 15.0
BANDS = 31


class RewImportError(ValueError):
    pass


# --- parsing -------------------------------------------------------------------------

def _floats(line: str) -> list[float] | None:
    s = line.strip()
    if not s or s[0] in "*#;\"'" or s[0].isalpha():
        return None
    toks = [t for t in re.split(r"[\t ;]+", s) if t]
    if len(toks) == 1 and "," in s:  # comma-separated
        toks = s.split(",")
    try:
        return [float(t.replace(",", ".")) for t in toks]
    except ValueError:
        return None


def parse_measurement(text: str) -> tuple[np.ndarray, np.ndarray]:
    """REW 'Export measurement as text': lines of 'freq spl [phase]', '*' comments."""
    rows = [v for v in (_floats(line) for line in text.splitlines()) if v and len(v) >= 2 and v[0] > 0]
    if len(rows) < 10:
        raise RewImportError("no measurement data found. In REW use File → Export → Export measurement as text.")
    a = np.array([r[:2] for r in rows], dtype=float)
    a = a[np.argsort(a[:, 0])]
    f, db = a[:, 0], a[:, 1]
    keep = np.concatenate([[True], np.diff(f) > 0])
    f, db = f[keep], db[keep]
    if f[-1] / f[0] < 4:
        raise RewImportError("measurement covers too narrow a frequency range")
    return f, db


_FILTER_RE = re.compile(
    r"Filter\s*(\d+)\s*:\s*(ON|OFF)\s+(\w+)"
    r"(?:\s+Fc\s+([\d.,]+)\s*(k?Hz))?"
    r"(?:\s+Gain\s+([-+\d.,]+)\s*dB)?"
    r"(?:\s+Q\s+([\d.,]+))?", re.I)


@dataclass
class Band:
    freq: int
    gain_db: float
    q: float

    def as_json(self) -> dict:
        return {"freq": self.freq, "gain_db": self.gain_db, "q": self.q}


def parse_rew_filters(text: str) -> tuple[list[Band], list[str]]:
    """REW 'Export filter settings as text' / Equalizer APO 'Filter N: ON PK Fc .. Gain .. Q ..'."""
    bands, warnings = [], []
    found = 0
    for line in text.splitlines():
        m = _FILTER_RE.search(line)
        if not m:
            continue
        found += 1
        num, on, kind, fc, unit, gain, q = m.groups()
        if on.upper() == "OFF" or kind.upper() in ("NONE",):
            continue
        if kind.upper() not in ("PK", "PEQ", "PEAK", "MODAL"):
            warnings.append(f"filter {num}: type {kind} isn't supported (peaking only); skipped")
            continue
        if fc is None or gain is None or q is None:
            warnings.append(f"filter {num}: missing Fc/Gain/Q; skipped")
            continue
        f = float(fc.replace(",", ".")) * (1000 if unit.lower() == "khz" else 1)
        g = float(gain.replace(",", "."))
        qq = float(q.replace(",", "."))
        b = _clamp_band(f, g, qq, warnings, f"filter {num}")
        if b.gain_db != 0:
            bands.append(b)
    if not found:
        raise RewImportError("no filters found. In REW's EQ window use 'Export filter settings as text' (Generic equaliser).")
    if len(bands) > BANDS:
        raise RewImportError(f"{len(bands)} filters, but a channel has only {BANDS} bands")
    return sorted(bands, key=lambda b: b.freq), warnings


def _clamp_band(f: float, g: float, q: float, warnings: list[str], what: str) -> Band:
    cf, cg, cq = min(F_MAX, max(F_MIN, f)), min(G_MAX, max(G_MIN, g)), min(Q_MAX, max(Q_MIN, q))
    if (round(cf), round(cg, 1), round(cq, 2)) != (round(f), round(g, 1), round(q, 2)):
        warnings.append(f"{what}: limited to the DSP's range ({f:g} Hz {g:+g} dB Q{q:g} → {cf:g} Hz {cg:+g} dB Q{cq:g})")
    return Band(int(round(cf)), round(cg, 1), round(cq, 2))


def parse_curve(text: str) -> tuple[np.ndarray, np.ndarray]:
    """A REW target/house curve file: 'freq dB' lines."""
    return parse_measurement(text)


# --- responses -------------------------------------------------------------------------

def peaking_db(f: np.ndarray, fc: float, gain: float, q: float) -> np.ndarray:
    if gain == 0:
        return np.zeros_like(f)
    a = 10 ** (gain / 40)
    x = f / fc
    re_ = 1 - x * x
    return 20 * np.log10(np.hypot(re_, x * a / q) / np.hypot(re_, x / (a * q)))


def eq_db(f: np.ndarray, bands) -> np.ndarray:
    out = np.zeros_like(f)
    for b in bands:
        if isinstance(b, dict):
            if b.get("bypass") or not b.get("gain_db"):
                continue
            out += peaking_db(f, b["freq"], b["gain_db"], b["q"])
        else:
            out += peaking_db(f, b.freq, b.gain_db, b.q)
    return out


def smooth(db: np.ndarray, frac: float) -> np.ndarray:
    """1/frac-octave smoothing on the log grid (NaN-aware)."""
    if not frac:
        return db
    w = max(1, int(round(PPO / frac)))
    k = np.ones(w)
    ok = ~np.isnan(db)
    num = np.convolve(np.where(ok, db, 0), k, mode="same")
    den = np.convolve(ok.astype(float), k, mode="same")
    with np.errstate(invalid="ignore", divide="ignore"):
        out = num / den
    out[~ok] = np.nan
    return out


@dataclass
class Target:
    kind: str = "house"  # flat | house | custom
    bass_db: float = 6.0  # house: bass lift below bass_hz
    bass_hz: float = 120.0
    tilt_db_oct: float = -0.5  # house: slope above 1 kHz... applied across the band, pivot 1 kHz
    custom: tuple[np.ndarray, np.ndarray] | None = None

    def curve(self, f: np.ndarray) -> np.ndarray:
        if self.kind == "flat":
            return np.zeros_like(f)
        if self.kind == "custom" and self.custom is not None:
            cf, cd = self.custom
            return np.interp(np.log10(f), np.log10(cf), cd)
        shelf = self.bass_db / (1 + (f / self.bass_hz) ** 2)  # 2nd-order-ish low shelf
        return shelf + self.tilt_db_oct * np.log2(f / 1000)


_ORDER = {6: 1, 12: 2, 18: 3, 24: 4, 36: 6, 48: 8}
_BESSEL = {2: [1, 3, 3], 4: [1, 10, 45, 105, 105], 6: [1, 21, 210, 1260, 4725, 10395, 10395],
           8: [1, 36, 630, 6930, 51975, 270270, 945945, 2027025, 2027025]}
_BESSEL_NORM = {2: 1.36165, 4: 2.11391, 6: 2.70339, 8: 3.17961}
FILTER_TYPES = ["BW6", "BW12", "BW18", "BW24", "BW36", "BW48", "BS12", "BS24", "BS36", "BS48",
                "LR12", "LR24", "LR36", "LR48"]


def filter_db(f: np.ndarray, flt: dict | None, high: bool) -> np.ndarray:
    """Magnitude of one crossover filter ({enabled, freq, type}) in dB; 0 when it's off."""
    if not flt or not flt.get("enabled"):
        return np.zeros_like(f)
    t = flt["type"] if isinstance(flt["type"], str) else FILTER_TYPES[int(flt["type"])]
    fam, n = t[:2].upper(), _ORDER[int(t[2:])]
    x = flt["freq"] / f if high else f / flt["freq"]
    if fam == "BW":
        return -10 * np.log10(1 + x ** (2 * n))
    if fam == "LR":
        return -20 * np.log10(1 + x ** n)
    c, k = _BESSEL[n], _BESSEL_NORM[n]
    s = (-1j * k * flt["freq"] / f) if high else (1j * k * f / flt["freq"])
    return 20 * np.log10(c[-1] / np.abs(np.polyval(c, s)))


def xo_db(f: np.ndarray, xo: dict | None) -> np.ndarray:
    if not xo:
        return np.zeros_like(f)
    return filter_db(f, xo.get("hpf"), True) + filter_db(f, xo.get("lpf"), False)


@dataclass
class FitOptions:
    lo: float = 20
    hi: float = 18000
    max_bands: int = 12
    max_boost: float = 3.0
    max_cut: float = 12.0
    q_max_cut: float = 8.0
    q_max_boost: float = 2.0  # boosts must be wide
    smoothing: float = 6.0  # 1/6 octave
    target: Target = field(default_factory=Target)
    subtract: list = field(default_factory=list)  # EQ bands that were active while measuring
    xo_ref: dict | None = None  # crossover active while measuring: {"hpf": {...}, "lpf": {...}}
    xo_new: dict | None = None  # crossover the result will be used with (default: xo_ref)


def _largest_run(flags: np.ndarray) -> tuple[int, int] | None:
    runs, start = [], None
    for i, v in enumerate(np.append(flags, False)):
        if v and start is None:
            start = i
        elif not v and start is not None:
            runs.append((start, i))
            start = None
    return max(runs, key=lambda r: r[1] - r[0]) if runs else None


def fit(f_meas: np.ndarray, db_meas: np.ndarray, opt: FitOptions) -> dict:
    """Fit peaking filters so that  speaker + crossover + EQ  follows  target + crossover.

    "speaker" is the measurement minus the EQ and crossover that were active while
    measuring, so the result stays right if the crossover is changed afterwards. Only
    the range where the planned crossover lets this speaker play (within 12 dB) counts,
    weighted by how much it plays, and only where the speaker itself has output (within
    10 dB of its typical level): its natural roll-off is never "fixed" with boosts.
    """
    g = GRID
    meas = np.interp(np.log10(g), np.log10(f_meas), db_meas, left=np.nan, right=np.nan)
    speaker = smooth(meas - eq_db(g, opt.subtract) - xo_db(g, opt.xo_ref), opt.smoothing)
    xo = xo_db(g, opt.xo_new if opt.xo_new is not None else opt.xo_ref)

    lo, hi = max(opt.lo, f_meas[0], F_MIN), min(opt.hi, f_meas[-1], F_MAX)
    mask = (g >= lo) & (g <= hi) & ~np.isnan(speaker) & (xo >= -12)
    if mask.sum() < PPO / 2:
        raise RewImportError("the measurement doesn't cover this channel's crossover / fit range")
    level = smooth(np.where(mask, speaker, np.nan), 3)
    run = _largest_run(mask & (level >= np.nanmedian(level[mask]) - 10))
    if run is None or g[run[1] - 1] / g[run[0]] < 1.5:
        raise RewImportError("too little usable range in this measurement to fit")
    a0, a1 = run
    trimmed = bool(g[a0] > lo * 1.05 or g[a1 - 1] < hi / 1.05)
    mask = np.zeros_like(mask)
    mask[a0:a1] = True
    lo, hi = float(g[a0]), float(g[a1 - 1])

    tgt = opt.target.curve(g)
    # sit the target at the speaker's typical level, leaning low so the EQ is mostly cuts
    offset = float(np.percentile(speaker[mask] - tgt[mask], 40))
    tgt_al = tgt + offset
    # Narrow dips (narrower than ~1/2 octave) are mostly cancellations: boosting them wastes
    # power and doesn't fill them. Fill them up to the local 1/2-octave average for the fit.
    raw = np.maximum(speaker, smooth(speaker, 2))
    err0 = raw - tgt_al  # positive = too loud

    # dips are often cancellations: weight them less; crossover slopes count less too
    w = np.where(err0 < -3, 0.4, 1.0) * np.clip(10 ** (xo / 20) * 1.4, 0, 1) * mask

    # greedy start: biggest (weighted, smoothed) deviation first
    bands: list[list[float]] = []
    r = np.where(mask, err0, 0.0)
    blocked = np.zeros_like(mask)
    lg = np.log2(g)
    for _ in range(opt.max_bands):
        rs = smooth(np.where(mask, r, np.nan), 3)
        score = np.nan_to_num(np.abs(rs) * np.where(rs > 0, 1.0, 0.6) * w) * ~blocked
        i = int(np.argmax(score))
        if score[i] == 0 or abs(rs[i]) < 0.75:
            break
        gain = float(np.clip(-rs[i], -opt.max_cut, opt.max_boost))
        half = abs(rs[i]) / 2
        j0 = i
        while j0 > 0 and mask[j0 - 1] and abs(rs[j0 - 1]) > half and np.sign(rs[j0 - 1]) == np.sign(rs[i]):
            j0 -= 1
        j1 = i
        while j1 < len(g) - 1 and mask[j1 + 1] and abs(rs[j1 + 1]) > half and np.sign(rs[j1 + 1]) == np.sign(rs[i]):
            j1 += 1
        bw = max(math.log2(g[j1] / g[j0]), 1 / 12)
        q = math.sqrt(2 ** bw) / (2 ** bw - 1)
        q = float(np.clip(q, 0.5, opt.q_max_boost if gain > 0 else opt.q_max_cut))
        bands.append([float(g[i]), gain, q])
        r = r + peaking_db(g, g[i], gain, q)
        # one filter per spot; a spot whose filter hit its limit is done (no stacking)
        width = 1 / 3 if gain in (opt.max_boost, -opt.max_cut) else 1 / 12
        blocked |= np.abs(lg - lg[i]) < width

    if bands:
        bands = _refine(g, raw, tgt_al, w, bands, opt, lo, hi)
    bands = _merge(_prune(g, raw, tgt_al, w, bands), opt)
    out = [Band(int(round(b[0])), round(float(b[1]), 1), round(float(b[2]), 2)) for b in bands if abs(b[1]) >= 0.3]
    out = _hard_limit(g, mask, out, opt)
    out.sort(key=lambda b: b.freq)
    eq = eq_db(g, out)
    pred = speaker + eq
    rms = lambda e: float(np.sqrt(np.average(e[mask] ** 2, weights=w[mask])))  # noqa: E731

    def disp(arr):
        v = np.interp(np.log10(DISPLAY), np.log10(g), arr)
        v[(DISPLAY < g[mask][0]) | (DISPLAY > g[mask][-1])] = np.nan
        return [None if np.isnan(x) else round(float(x), 2) for x in v]

    return {
        "bands": [b.as_json() for b in out],
        "rms_before": round(rms(speaker - tgt_al), 2),
        "rms_after": round(rms(pred - tgt_al), 2),
        "range": [round(lo), round(hi)],
        "trimmed": trimmed,
        "max_boost_total": round(float(np.max(eq[mask])) if out else 0.0, 1),
        "offset_db": round(offset, 1),
        "curves": {  # relative to the target level, with the planned crossover, for the EQ graph
            "measured": disp(speaker - offset + xo),
            "target": disp(tgt + xo),
            "predicted": disp(pred - offset + xo),
        },
    }


def _merge(bands: list[list[float]], opt: FitOptions) -> list[list[float]]:
    """Fold same-direction filters less than 1/4 octave apart into one (fewer, cleaner bands)."""
    bands = sorted(bands, key=lambda b: b[0])
    out: list[list[float]] = []
    for b in bands:
        if out and (out[-1][1] > 0) == (b[1] > 0) and math.log2(b[0] / out[-1][0]) < 0.25:
            p = out[-1]
            wsum = abs(p[1]) + abs(b[1])
            f = 2 ** ((math.log2(p[0]) * abs(p[1]) + math.log2(b[0]) * abs(b[1])) / wsum)
            gain = float(np.clip(p[1] + b[1], -opt.max_cut, opt.max_boost))
            out[-1] = [f, gain, min(p[2], b[2])]
        else:
            out.append(list(b))
    return out


def _hard_limit(g, mask, bands: list[Band], opt: FitOptions) -> list[Band]:
    """Make sure the combined EQ never boosts more than max_boost anywhere in the fit range."""
    bands = list(bands)
    for _ in range(300):
        eq = eq_db(g, bands)
        i = int(np.argmax(np.where(mask, eq, -np.inf)))
        if eq[i] <= opt.max_boost + 0.05:
            break
        pos = [k for k, b in enumerate(bands) if b.gain_db > 0]
        if not pos:
            break
        k = max(pos, key=lambda k: peaking_db(g[i:i + 1], bands[k].freq, bands[k].gain_db, bands[k].q)[0])
        b = bands[k]
        bands[k] = Band(b.freq, round(b.gain_db - 0.1, 1), b.q)
    return [b for b in bands if abs(b.gain_db) >= 0.3]


def _refine(g, raw, tgt, w, bands, opt: FitOptions, lo: float, hi: float) -> list[list[float]]:
    n = len(bands)
    x0, lb, ub = [], [], []
    for f, gain, q in bands:
        x0 += [math.log10(f), gain, math.log10(q)]
        lb += [math.log10(lo), -opt.max_cut, math.log10(0.5)]
        ub += [math.log10(hi), opt.max_boost, math.log10(max(opt.q_max_cut, opt.q_max_boost))]
    x0 = np.clip(x0, np.array(lb) + 1e-9, np.array(ub) - 1e-9)
    sw = np.sqrt(w)
    boost_cost = 2.0 * math.sqrt(max(1, int((w > 0).sum())) / 100)  # every dB of boost must earn its place

    def resid(x):
        eq = np.zeros_like(g)
        pen = []
        for k in range(n):
            f, gain, q = 10 ** x[3 * k], x[3 * k + 1], 10 ** x[3 * k + 2]
            eq += peaking_db(g, f, gain, q)
            # narrow boosts are penalised: they fight cancellations and eat headroom
            pen.append(max(0.0, gain) * max(0.0, q - opt.q_max_boost) * 3)
            pen.append(max(0.0, gain) * boost_cost)
        e = np.where(w > 0, raw + eq - tgt, 0.0) * sw
        # the combined EQ must respect the boost/cut limits too, not just each filter
        over = np.where(mask, np.maximum(0, eq - opt.max_boost) + np.maximum(0, -opt.max_cut - eq), 0.0) * 4
        # keep filters at least 1/6 octave apart so they don't pile onto one problem
        lf = x[0::3] / math.log10(2)
        d = np.abs(lf[:, None] - lf[None, :])[np.triu_indices(n, 1)]
        crowd = np.maximum(0, 1 / 6 - d) * 30
        return np.concatenate([np.nan_to_num(e), pen, over, crowd])

    mask = w > 0
    res = least_squares(resid, x0, bounds=(lb, ub), max_nfev=200 * n, x_scale="jac")
    x = res.x
    return [[10 ** x[3 * k], float(x[3 * k + 1]), 10 ** x[3 * k + 2]] for k in range(n)]


def _prune(g, raw, tgt, w, bands: list[list[float]], min_gain_db: float = 0.1, min_gain_boost_db: float = 0.3) -> list[list[float]]:
    """Drop filters whose removal costs less than `min_gain_db` of weighted RMS error
    (boosts must be worth more: `min_gain_boost_db`)."""
    m = w > 0

    def err(bs):
        eq = sum((peaking_db(g, *b) for b in bs), np.zeros_like(g))
        e = (raw + eq - tgt)[m]
        return float(np.sqrt(np.average(e ** 2, weights=w[m])))

    bands = list(bands)
    while len(bands) > 1:
        base = err(bands)
        costs = [err(bands[:k] + bands[k + 1:]) - base - (min_gain_boost_db if bands[k][1] > 0 else min_gain_db)
                 for k in range(len(bands))]
        k = int(np.argmin(costs))
        if costs[k] >= 0:
            break
        bands.pop(k)
    return bands


def to_bands31(bands: list[dict], freqs_default: list[int]) -> list[dict]:
    """Place fitted filters into their nearest 1/3-octave slots, keeping all 31 bands sorted by frequency."""
    out = [{"freq": f, "gain_db": 0.0, "q": 4.32} for f in freqs_default[:BANDS]]
    used = [False] * BANDS
    for b in sorted(bands[:BANDS], key=lambda x: x["freq"]):
        lf = math.log(max(F_MIN, b["freq"]))
        best = min((i for i in range(BANDS) if not used[i]),
                   key=lambda i: abs(math.log(freqs_default[i]) - lf))
        used[best] = True
        out[best] = {"freq": b["freq"], "gain_db": b["gain_db"], "q": b["q"]}
    out.sort(key=lambda x: x["freq"])
    return out
