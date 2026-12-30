import numpy as np
import pytest

from sixten import autoeq as a
from sixten.model import EQ_FREQS

REW_FILTERS = """Filter Settings file

Room EQ V5.31
Dated: Oct 8, 2026 1:23:45 AM

Notes:

Equaliser: Generic
Average 1
Filter  1: ON  PK       Fc   63.70 Hz  Gain  -6.40 dB  Q  4.360
Filter  2: ON  PK       Fc   1.25 kHz  Gain   2.00 dB  Q  1.000
Filter  3: ON  LS       Fc   100.0 Hz  Gain   3.00 dB
Filter  4: OFF None
Filter  5: ON  PK       Fc   25000 Hz  Gain -20.00 dB  Q  20.00
Filter  6: ON  PK       Fc   250,5 Hz  Gain  -3,0 dB  Q  2,5
"""


def test_parse_rew_filters():
    bands, warn = a.parse_rew_filters(REW_FILTERS)
    assert [(b.freq, b.gain_db, b.q) for b in bands] == [(64, -6.4, 4.36), (250, -3.0, 2.5), (1250, 2.0, 1.0), (20000, -15.0, 15.0)]
    assert any("LS" in w for w in warn) and any("limited" in w for w in warn)


def test_parse_rew_filters_rejects_other_files():
    with pytest.raises(a.RewImportError):
        a.parse_rew_filters("* freq spl\n20 80\n")


def test_parse_measurement_rew_export():
    lines = ["* Measurement data measured by REW V5.31", "* Source: UMIK-1", "* Format: 1/48 octave", "* Freq(Hz), SPL(dB), Phase(degrees)"]
    lines += [f"{f:.3f} {70 + np.sin(f / 300):.3f} 0.0" for f in np.geomspace(15, 22000, 400)]
    f, db = a.parse_measurement("\n".join(lines))
    assert len(f) == 400 and f[0] == pytest.approx(15, abs=0.01)
    # European decimal commas, tab separated
    f2, _ = a.parse_measurement("\n".join(l.replace(".", ",").replace(" ", "\t") for l in lines))
    assert np.allclose(f, f2)


def synth(peaks, target, noise=0.3, seed=1):
    rng = np.random.default_rng(seed)
    f = np.geomspace(15, 22000, 600)
    db = 75 + target.curve(f) + rng.normal(0, noise, f.size)
    for fc, g, q in peaks:
        db += a.peaking_db(f, fc, g, q)
    return f, db


@pytest.mark.parametrize("kind", ["flat", "house"])
def test_fit_flattens_known_problems(kind):
    t = a.Target(kind=kind)
    f, db = synth([(300, 8, 4), (2000, -6, 6), (5000, 5, 2), (90, 6, 3)], t)
    r = a.fit(f, db, a.FitOptions(lo=40, hi=16000, target=t))
    assert r["rms_before"] > 1.8
    assert r["rms_after"] < 1.6, r  # the narrow 2 kHz dip is deliberately left alone
    assert len(r["bands"]) <= 12
    assert not any(1700 <= b["freq"] <= 2400 and b["gain_db"] > 1 for b in r["bands"]), r["bands"]
    for b in r["bands"]:
        assert -12 <= b["gain_db"] <= 3.0
        if b["gain_db"] > 0:
            assert b["q"] <= 2.5  # boosts stay wide
    assert sum(b["gain_db"] for b in r["bands"] if 250 <= b["freq"] <= 360) < -6, r["bands"]  # the +8 dB peak at 300 Hz


def test_fit_does_not_chase_a_deep_narrow_dip():
    t = a.Target(kind="flat")
    f, db = synth([(800, -18, 10)], t)
    r = a.fit(f, db, a.FitOptions(lo=100, hi=10000, target=t))
    assert all(b["gain_db"] <= 3.0 for b in r["bands"])


def test_subtracting_the_eq_active_during_measurement():
    t = a.Target(kind="flat")
    f, db = synth([(300, 8, 4)], t)
    active = [{"freq": 1000, "gain_db": -6.0, "q": 1.0}]
    measured_with_eq = db + a.peaking_db(f, 1000, -6.0, 1.0)
    r = a.fit(f, measured_with_eq, a.FitOptions(lo=40, hi=16000, target=t, subtract=active))
    assert r["rms_after"] < 1.0
    assert not any(800 < b["freq"] < 1250 and b["gain_db"] > 2 for b in r["bands"])  # 1 kHz was the old EQ, not the speaker


def test_to_bands31():
    out = a.to_bands31([{"freq": 300, "gain_db": -6, "q": 4}, {"freq": 4200, "gain_db": -3, "q": 2}], EQ_FREQS)
    assert len(out) == 31
    assert [b["freq"] for b in out] == sorted(b["freq"] for b in out)
    assert out[0] == {"freq": 20, "gain_db": 0.0, "q": 4.32}
    assert out[12] == {"freq": 300, "gain_db": -6, "q": 4}  # nearest slot to 315 Hz
    assert any(b == {"freq": 4200, "gain_db": -3, "q": 2} for b in out)


XO = {"hpf": {"enabled": True, "freq": 80, "type": "LR24"}, "lpf": {"enabled": True, "freq": 500, "type": "LR24"}}


def midbass():
    f = np.geomspace(10, 24000, 1200)
    db = 82 + a.xo_db(f, XO) + a.peaking_db(f, 120, 7, 4) + a.peaking_db(f, 330, 5, 3)
    return f, db


def test_crossover_aware_fit():
    """Door midbass measured with its 80-500 Hz LR24 crossover active (what the GUI sends)."""
    f, db = midbass()
    r = a.fit(f, db, a.FitOptions(target=a.Target(kind="flat"), xo_ref=XO))
    assert r["rms_after"] < 0.6, r
    assert all(b["gain_db"] <= 0 for b in r["bands"]), r["bands"]  # nothing to boost: roll-offs are expected
    assert any(110 <= b["freq"] <= 130 and b["gain_db"] < -5 for b in r["bands"]), r["bands"]
    assert any(300 <= b["freq"] <= 360 and b["gain_db"] < -3 for b in r["bands"]), r["bands"]


def test_crossover_changed_after_measuring():
    """Measured with HPF 80, planning HPF 60: the fit still sees the speaker correctly."""
    f, db = midbass()
    new = {"hpf": {**XO["hpf"], "freq": 60}, "lpf": XO["lpf"]}
    r = a.fit(f, db, a.FitOptions(target=a.Target(kind="flat"), xo_ref=XO, xo_new=new))
    assert r["rms_after"] < 0.8 and r["range"][0] < 60


def test_without_crossover_info_it_stays_safe():
    """No crossover given: roll-offs fall inside the range, but boosts never stack or exceed the cap."""
    f, db = midbass()
    r = a.fit(f, db, a.FitOptions(lo=20, hi=500, target=a.Target(kind="flat")))
    assert r["trimmed"] and r["max_boost_total"] <= 3.1
    freqs = [b["freq"] for b in r["bands"]]
    assert len(freqs) == len(set(freqs))
    assert any(100 <= b["freq"] <= 140 and b["gain_db"] < -4 for b in r["bands"]), r["bands"]


def test_filter_shapes():
    f = np.array([500.0])
    for t in ("BW12", "BW24", "BS24", "LR24"):
        v = a.filter_db(f, {"enabled": True, "freq": 500, "type": t}, False)[0]
        assert (-6.1 if t.startswith("LR") else -3.1) < v < (-5.9 if t.startswith("LR") else -2.9), (t, v)
    assert a.filter_db(f, {"enabled": False, "freq": 500, "type": "LR24"}, True)[0] == 0


def test_gui_like_midbass_with_narrow_dip_and_house_curve():
    rng = np.random.default_rng(7)
    f = np.geomspace(10, 24000, 1200)
    db = 82 + a.xo_db(f, XO) + a.peaking_db(f, 120, 7, 4) + a.peaking_db(f, 210, -5, 8) + a.peaking_db(f, 330, 5, 3) + rng.normal(0, 0.4, f.size)
    r = a.fit(f, db, a.FitOptions(xo_ref=XO))
    assert not any(180 <= b["freq"] <= 250 and b["gain_db"] > 0.5 for b in r["bands"]), r["bands"]  # dip not boosted
    assert any(110 <= b["freq"] <= 130 and b["gain_db"] < -4 for b in r["bands"])
    assert any(300 <= b["freq"] <= 360 and b["gain_db"] < -2.5 for b in r["bands"])
    assert len(r["bands"]) <= 6, r["bands"]
