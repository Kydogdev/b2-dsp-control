import json
import random

import pytest

from sixten import model as m
from sixten.device import Dsp
from sixten.link import Link, LinkConfig
from sixten.sim import Faults, SimDsp, SimTransport

FAST = dict(connect_timeout=0.5, connect_attempts=40, backoff=(0.01, 0.02, 0.05),
            handshake_timeout=0.2, timeout_single=0.15, timeout_multi=0.25,
            chunk_gap=0, frame_gap=0, reconnect_cycles=10)


def make(faults=None, seed=1, **cfg):
    t = SimTransport(SimDsp(seed=seed), faults or Faults(latency=0.001), seed=seed)
    return t, Dsp(Link(t, LinkConfig(**{**FAST, **cfg})))


async def test_read_all_and_json_roundtrip():
    t, dsp = make()
    await dsp.link.open()
    s = await dsp.read_all()
    assert len(s.outputs) == 10 and len(s.outputs[0].eq) == 31 and len(s.input_eq) == 31
    assert s.outputs[0].hpf == m.Filter(2200, 1, True)
    assert s.presets.names[2] == "1"
    back = m.from_json(json.loads(json.dumps(m.to_json(s))))
    assert m.diff(s, back) == []
    assert m.validate(back) == []


def random_edit(rng: random.Random, s: m.DspState) -> None:
    o = s.outputs[rng.randrange(10)]
    k = rng.randrange(6)
    if k == 0:
        o.gain_db = float(rng.randint(-60, 6))
        o.mute = rng.random() < 0.2
    elif k == 1:
        o.delay_ms = rng.randint(0, 2000) / 100
    elif k == 2:
        o.hpf = m.Filter(rng.randint(20, 400), rng.randrange(14), rng.random() < 0.5)
    elif k == 3:
        b = o.eq[rng.randrange(31)]
        b.gain_db, b.q = rng.randint(-1500, 1500) / 100, rng.randint(30, 1500) / 100
    elif k == 4:
        o.mix = [rng.randint(0, 100) for _ in range(8)]
    else:
        s.master.gain_db = float(rng.randint(-60, 0))


async def test_clean_link_applies_and_verifies():
    t, dsp = make()
    await dsp.link.open()
    target = m.copy_state(await dsp.read_all())
    rng = random.Random(5)
    for _ in range(30):
        random_edit(rng, target)
    await dsp.apply(m.diff(dsp.state, target))
    assert m.diff(t.dev.s, target) == []
    assert dsp.link.stats["resends"] == 0


@pytest.mark.parametrize("seed", range(6))
async def test_awful_link_loses_nothing(seed):
    """Same misbehaviour the user reports: most connects fail, replies and chunks get
    lost, late replies, and the link drops every ~25 frames. Every edit must still land."""
    f = Faults.awful()
    f.latency, f.late_delay = 0.001, 0.4
    t, dsp = make(f, seed=seed)
    await dsp.link.open()
    await dsp.read_all()
    target = m.copy_state(dsp.state)
    rng = random.Random(seed)
    for _ in range(40):
        random_edit(rng, target)
    await dsp.apply(m.diff(dsp.state, target))
    assert m.diff(t.dev.s, target) == [], "device state differs from what was requested"
    assert dsp.pending == {}
    st = dsp.link.stats
    assert st["drops"] + st["timeouts"] > 0  # the faults really happened
    print(seed, st)


async def test_unknown_device_refuses_writes():
    t, dsp = make()
    t.dev.proid = 0xF136
    await dsp.link.open()
    with pytest.raises(Exception, match="unknown device"):
        await dsp.apply([m.set_master(m.Master(-10))])
    assert t.dev.applied == []


async def test_coalescing_keeps_latest_value():
    t, dsp = make()
    await dsp.link.open()
    await dsp.read_all()
    for g in (-20, -15, -12):
        dsp.queue([m.set_master(m.Master(g))])
    assert len(dsp.pending) == 1
    await dsp.flush()
    assert t.dev.s.master.gain_db == -12


async def test_rejected_ack_is_reported_not_retried():
    t, dsp = make()
    await dsp.link.open()
    await dsp.read_all()
    orig = t.dev.handle

    def refuse(f):
        r = orig(f)
        if r is not None and r.cmd == 0x0001:
            return r.__class__(r.addr, r.cmd, b"\x03", r.b1)
        return r

    t.dev.handle = refuse
    with pytest.raises(Exception, match="rejected by the DSP"):
        await dsp.apply([m.set_master(m.Master(-10))])
    assert dsp.link.stats["resends"] == 0
    assert list(dsp.pending) == [("master",)]  # still listed as unsaved


async def test_memories_save_read_load():
    t, dsp = make()
    await dsp.link.open()
    await dsp.read_all()
    live_before = m.copy_state(dsp.state)
    # tune something, save it into memory 3 (slot 4)
    target = m.copy_state(dsp.state)
    target.outputs[0].gain_db = -7.0
    target.outputs[4].eq[3].gain_db = -4.5
    await dsp.apply(m.diff(dsp.state, target))
    problems = await dsp.preset_save(4, "Daily driver")
    assert problems == []
    assert dsp.state.presets.names[4] == "Daily driver"
    # reading another memory must not touch the live settings
    mem2 = await dsp.read_memory(2)
    assert mem2.outputs[0].gain_db == live_before.outputs[0].gain_db
    assert t.dev.s.outputs[0].gain_db == -7.0
    # load memory 1 (slot 2), then memory 3 again
    await dsp.preset_load(2)
    await dsp.read_all()
    assert dsp.state.outputs[0].gain_db == live_before.outputs[0].gain_db
    await dsp.preset_load(4)
    await dsp.read_all()
    assert dsp.state.outputs[0].gain_db == -7.0 and dsp.state.outputs[4].eq[3].gain_db == -4.5
    assert dsp.state.presets.current == 4


async def test_memory_save_refuses_with_unsent_changes():
    t, dsp = make()
    await dsp.link.open()
    await dsp.read_all()
    dsp.queue([m.set_master(m.Master(-20))])
    with pytest.raises(ValueError, match="unsent"):
        await dsp.preset_save(3, "x")


async def test_memory_save_falls_back_to_old_app_name_length():
    t, dsp = make()
    await dsp.link.open()
    await dsp.read_all()
    orig = t.dev.handle

    def wants_22(f):
        if f.cmd == 0x0105:
            if len(f.payload) == 21:
                return t.dev._reply(0x0001, b"\x02")  # refuse
            f = f.__class__(f.addr, f.cmd, f.payload[:21], f.b1)  # accept the 23-byte form
        return orig(f)

    t.dev.handle = wants_22
    assert await dsp.preset_save(3, "Test") == []
    assert dsp.state.presets.names[3] == "Test"


async def test_password_show_change_reset():
    t, dsp = make()
    await dsp.link.open()
    assert await dsp.password_get() == "000000"
    await dsp.password_set("4321")
    assert t.dev.password == "4321" and await dsp.password_get() == "4321"
    await dsp.password_set(dsp.DEFAULT_PASSWORD)
    assert t.dev.password == "000000"
    for bad in ("", "1234567", "12 4"):
        with pytest.raises(ValueError):
            await dsp.password_set(bad)
    assert t.dev.password == "000000"


def test_password_set_frame_matches_capture():
    from sixten.protocol import Frame, Cmd
    assert Frame(0xF135, Cmd.PASSWORD_SET, b"000000".ljust(8, b"\0")).encode() == bytes.fromhex(
        "55 ff 35 f1 06 00 08 00 30 30 30 30 30 30 00 00 e0 fe")


def make12(faults=None, seed=1):
    t = SimTransport(SimDsp(proid=0xF137, seed=seed), faults or Faults(latency=0.001), seed=seed)
    return t, Dsp(Link(t, LinkConfig(**FAST)))


async def test_six_twelve_read_apply_memory():
    t, dsp = make12()
    await dsp.link.open()
    assert dsp.profile.name == "Six Twelve"
    s = await dsp.read_all()
    assert len(s.outputs) == 12 and all(len(o.eq) == 31 for o in s.outputs)
    assert s.outputs[10].lpf == m.Filter(95, 3, True)  # sub defaults from devs_app.xml
    target = m.copy_state(s)
    target.outputs[11].gain_db = -3.0
    target.outputs[11].eq[4].gain_db = -6.0
    target.outputs[8].delay_ms = 1.25
    await dsp.apply(m.diff(dsp.state, target))
    assert m.diff(t.dev.s, target) == []
    assert await dsp.preset_save(5, "Six12 test") == []


async def test_six_twelve_awful_link():
    f = Faults.awful()
    f.latency, f.late_delay = 0.001, 0.4
    t, dsp = make12(f, seed=3)
    await dsp.link.open()
    await dsp.read_all()
    target = m.copy_state(dsp.state)
    rng = random.Random(3)
    for _ in range(25):
        o = target.outputs[rng.randrange(12)]
        o.gain_db = float(rng.randint(-30, 0))
        o.eq[rng.randrange(31)].gain_db = rng.randint(-600, 600) / 100
    await dsp.apply(m.diff(dsp.state, target))
    assert m.diff(t.dev.s, target) == []


def test_six_twelve_file_does_not_fit_sixten():
    a, b = m.factory_defaults(0xF135), m.factory_defaults(0xF137)
    assert "output count differs" in m.same_shape(a, b)
    back = m.from_json(m.to_json(b))
    assert len(back.outputs) == 12 and m.diff(b, back) == []


async def test_genre_presets_from_memory_1():
    from sixten import genres as gm
    t, dsp = make()
    await dsp.link.open()
    await dsp.read_all()
    # memory 1 (slot 2) is the tuned baseline, with a bass lift already on the input EQ
    base = m.copy_state(dsp.state)
    base.outputs[0].gain_db = -4.0
    base.input_eq[0] = m.EqBand(20, 8.0, 4.32)
    await dsp.apply(m.diff(dsp.state, base))
    assert await dsp.preset_save(2, "Tuned") == []
    live_before = m.copy_state(t.dev.s)
    problems = await dsp.create_genre_presets(gm.DEFAULT_PLAN)
    assert problems == []
    names = dsp.state.presets.names
    assert [names[s] for s in (3, 4, 5, 6)] == ["Rock", "Rap", "Pop", "Acoustic"]
    rock = await dsp.read_memory(3)
    trim = gm.trim_db(gm.GENRES["Rock"])
    assert rock.outputs[0].gain_db == -4.0 - trim             # per-speaker tuning kept, trimmed
    assert rock.input_eq[0] == m.EqBand(20, 8.0, 4.32)        # the existing input EQ kept
    assert sorted(b.freq for b in rock.input_eq if b.gain_db and b.freq != 20) == [60, 400, 3000, 10000]
    assert rock.outputs[3].hpf == base.outputs[3].hpf and rock.outputs[3].eq == base.outputs[3].eq
    # live settings restored (memory 1 reloaded), memory 1 untouched
    assert m.diff(t.dev.s, live_before) == []
    assert m.diff(await dsp.read_memory(2), base) == []


async def test_genre_presets_refuse_bad_plans():
    t, dsp = make()
    await dsp.link.open()
    await dsp.read_all()
    with pytest.raises(ValueError):
        await dsp.create_genre_presets([(1, "Rock")])   # memory 1 is the base
    with pytest.raises(ValueError):
        await dsp.create_genre_presets([(2, "Polka")])
    assert t.dev.applied == []
