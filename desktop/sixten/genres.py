"""Genre presets: memory 1's tuning plus a gentle "tone" curve on the input EQ.

The input EQ feeds every output, so a genre curve there changes the overall tone while the
per-speaker tuning (crossovers, delays, per-channel EQ, gains) stays exactly as in the base
memory. The DSP's EQ bands are peaking filters, so the curves use wide peaks (low Q) for
shelf-like shapes. Each preset is trimmed by its largest boost (all channel gains go down
by that much), so peak loudness stays the same as the base memory and only the tone changes.
"""

from __future__ import annotations

import math
from dataclasses import dataclass

from . import model as m

# (centre Hz, gain dB, Q) - deliberately gentle, wide filters
GENRES: dict[str, list[tuple[int, float, float]]] = {
    "Rock": [(60, 4.0, 0.7), (400, -2.0, 0.9), (3000, 1.5, 1.0), (10000, 3.5, 0.7)],
    "Rap": [(45, 5.0, 0.8), (100, 2.5, 0.9), (2500, -1.5, 1.2), (12000, 2.0, 0.8)],
    "Pop": [(80, 2.5, 0.8), (300, -1.5, 1.0), (2500, 2.0, 1.0), (12000, 2.5, 0.8)],
    "Acoustic": [(100, 1.5, 0.8), (250, -1.0, 1.0), (3000, 2.0, 0.9), (9000, 2.0, 0.8)],
}
# memory number (1-6, as shown) -> genre; memory 1 is the base
DEFAULT_PLAN = [(2, "Rock"), (3, "Rap"), (4, "Pop"), (5, "Acoustic")]
BASE_MEMORY = 1


def _peak_db(f: float, fc: float, gain: float, q: float) -> float:
    a = 10 ** (gain / 40)
    x = f / fc
    re = 1 - x * x
    return 20 * math.log10(math.hypot(re, x * a / q) / math.hypot(re, x / (a * q)))


def curve_db(filters, freqs=None) -> list[float]:
    freqs = freqs or [20 * 1000 ** (i / 199) for i in range(200)]
    return [sum(_peak_db(f, fc, g, q) for fc, g, q in filters) for f in freqs]


def trim_db(filters) -> float:
    """How much to lower the channel gains so the curve's largest boost adds no loudness
    (rounded up to 0.5 dB)."""
    peak = max(0.0, max(curve_db(filters)))
    return math.ceil(peak * 2) / 2


@dataclass
class GenreResult:
    state: m.DspState
    trim: float
    bands_used: list[int]


def apply_genre(base: m.DspState, genre: str) -> GenreResult:
    """A copy of `base` with the genre curve added to free input-EQ bands and every channel
    gain lowered by the trim. Raises ValueError if it can't be done safely."""
    filters = GENRES[genre]
    s = m.copy_state(base)
    free = [i for i, b in enumerate(s.input_eq) if b.gain_db == 0 and not b.bypass]
    if len(free) < len(filters):
        raise ValueError(f"memory {BASE_MEMORY}'s input EQ has only {len(free)} unused bands; "
                         f"{genre} needs {len(filters)}")
    for i, (fc, g, q) in zip(free, filters):
        s.input_eq[i] = m.EqBand(fc, g, q, 0, False)
    trim = trim_db(filters)
    for o in s.outputs:
        if o.gain_db - trim < -60:
            raise ValueError(f"lowering the gains by {trim} dB would take a channel below -60 dB")
        o.gain_db = round(o.gain_db - trim, 2)
    return GenreResult(s, trim, free[:len(filters)])


def describe(genre: str) -> str:
    parts = [f"{fc}Hz {g:+g}dB" for fc, g, _ in GENRES[genre]]
    return f"{genre}: " + ", ".join(parts) + f"; channel gains -{trim_db(GENRES[genre]):g} dB"
