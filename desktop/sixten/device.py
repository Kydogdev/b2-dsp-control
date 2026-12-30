"""High-level DSP operations on top of Link: read, apply changes, verify by read-back."""

from __future__ import annotations

import logging
from collections.abc import Callable

from . import model as m
from .link import Link, LinkError, Rejected
from .model import Change, DspState, Profile, ProtocolError
from .protocol import Cmd

log = logging.getLogger("sixten.device")

Group = tuple  # ("gain",) / ("eq", ch) / ("eq", None) ...


class UnsupportedDevice(Exception):
    pass


class Stopped(Exception):
    """flush() was asked to stop between commands; the unsent edits stay in `pending`."""


class VerifyError(Exception):
    def __init__(self, mismatched: list[Change]) -> None:
        self.mismatched = mismatched
        super().__init__("the DSP did not take these changes: " + "; ".join(c.desc for c in mismatched))


def group_of(key: tuple) -> Group:
    return ("eq", key[1]) if key[0] == "eq" else (key[0],)


class Dsp:
    def __init__(self, link: Link) -> None:
        self.link = link
        self.state: DspState | None = None  # what the device holds, as last read back
        self.pending: dict[tuple, Change] = {}  # edits not yet confirmed, newest value per parameter

    @property
    def profile(self) -> Profile:
        info = self.link.info
        if not info:
            raise RuntimeError("not connected")
        p = m.PROFILES.get(info.proid)
        if not p:
            raise UnsupportedDevice(
                f"unknown device ProId 0x{info.proid:04X} (the SixTen is 0xF135). Reading and writing are "
                "disabled so nothing is sent with the wrong channel layout; see PROTOCOL.md 5.2.")
        return p

    def _base_state(self) -> DspState:
        if self.state is None:
            p = self.profile
            self.state = DspState(info=self.link.info, outputs=[m.Output() for _ in range(p.outputs)])
        return self.state

    async def _get(self, cmd: int, payload: bytes = b"") -> bytes:
        return (await self.link.request(cmd, payload)).payload

    # --- reading ---------------------------------------------------------------------

    def all_groups(self) -> list[Group]:
        p = self.profile
        return ([("presets",), ("gain",), ("delay",), ("hpf",), ("lpf",), ("limiter",), ("mix",)]
                + [("eq", ch) for ch in range(p.outputs)]
                + [("eq", None), ("master",), ("ng",), ("src_atten",), ("voltage",)])

    async def read_all(self, progress: Callable[[str], None] | None = None) -> DspState:
        self.state = None
        s = self._base_state()
        for g in self.all_groups():
            if progress:
                progress(_group_label(g))
            await self.read_group(g)
        return s

    async def read_group(self, g: Group, pst: int = m.PST_LIVE, into: DspState | None = None) -> None:
        """Read one group of parameters into self.state (or `into`). `pst` selects live
        settings (0) or a stored memory slot (2..7) for the per-memory groups."""
        p, s = self.profile, into if into is not None else self._base_state()
        kind, n = g[0], p.outputs
        if kind == "presets":
            s.presets.startup, s.presets.current, s.presets.valid_mask = m.decode_preset_info(
                await self._get(Cmd.PRESET_INFO_GET))
            s.presets.names = m.decode_preset_names(await self._get(Cmd.PRESET_NAME_MULTI_GET))
        elif kind == "gain":
            rows = _count("gain", m.decode_gains(await self._get(Cmd.GAIN_MULTI_GET, bytes([pst, n]))), n)
            for o, (gain, mute, ph) in zip(s.outputs, rows):
                o.gain_db, o.mute, o.phase_inverted = gain, mute, ph
        elif kind == "delay":
            rows = _count("delay", m.decode_delays(await self._get(Cmd.DELAY_MULTI_GET, bytes([pst, n]))), n)
            for o, (t, byp) in zip(s.outputs, rows):
                o.delay_ms, o.delay_bypass = t, byp
        elif kind in ("hpf", "lpf"):
            cmd = Cmd.HPF_MULTI_GET if kind == "hpf" else Cmd.LPF_MULTI_GET
            rows = _count(kind, m.decode_filters(await self._get(cmd, bytes([pst, n]))), n)
            for o, f in zip(s.outputs, rows):
                setattr(o, kind, f)
        elif kind == "limiter":
            rows = _count("limiter", m.decode_limiters(await self._get(Cmd.LIMIT_MULTI_GET, bytes([pst, n]))), n)
            for o, lim in zip(s.outputs, rows):
                o.limiter = lim
        elif kind == "mix":
            rows = _count("mixer", m.decode_mixer(await self._get(Cmd.MIXER_MULTI_GET)), n)
            for o, row in zip(s.outputs, rows):
                o.mix = row
        elif kind == "eq":
            ch = g[1]
            if ch is None:
                _, bands = m.decode_eq(await self._get(Cmd.EQ_IN_MULTI_GET, bytes([pst, 0, p.eq_bands, 0])))
                s.input_eq = _count("input EQ", bands, p.eq_bands)
            else:
                got, bands = m.decode_eq(await self._get(Cmd.EQ_MULTI_GET, bytes([pst, ch, p.eq_bands, 0])))
                if got != ch:
                    raise ProtocolError(f"asked for CH{ch + 1} EQ, got CH{got + 1}")
                s.outputs[ch].eq = _count(f"CH{ch + 1} EQ", bands, p.eq_bands)
        elif kind == "master":
            s.master = m.decode_master(await self._get(Cmd.MASTERVOL_GET))
        elif kind == "ng":
            s.noise_gate = m.decode_noise_gate(await self._get(Cmd.NG_GET))
        elif kind == "src_atten":
            raw = await self._get(Cmd.SRC_ATTEN_GET)
            if not raw:
                raise ProtocolError("SRC_ATTEN reply is empty")
            s.source_atten = raw[0]
        elif kind == "voltage":
            s.voltage = m.decode_voltage(await self._get(Cmd.VOLTAGE_GET))
        else:
            raise KeyError(g)

    # --- writing -----------------------------------------------------------------------

    def queue(self, changes: list[Change]) -> None:
        for c in changes:
            self.pending.pop(c.key, None)  # re-insert so order follows the latest edit
            self.pending[c.key] = c

    async def flush(self, progress: Callable[[int, int, Change], None] | None = None,
                    verify: bool = True, rounds: int = 3, stop: Callable[[], bool] | None = None) -> int:
        """Send queued edits, then read the affected settings back and resend any that
        didn't take. An edit leaves `pending` only once it is acknowledged; with verify,
        it is also re-queued if the read-back disagrees. Returns the number of commands sent."""
        self.profile  # refuse unknown devices before sending anything
        sent_total = 0
        for rnd in range(1, rounds + 1):
            if not self.pending:
                return sent_total
            sent: dict[tuple, Change] = {}
            total, done = len(self.pending), 0
            while self.pending:
                if stop and stop():
                    raise Stopped(len(self.pending))
                key, c = next(iter(self.pending.items()))
                if progress:
                    progress(done + 1, total, c)
                await self.link.request(c.cmd, c.payload)
                if self.pending.get(key) is c:  # a newer edit of the same parameter may have arrived
                    del self.pending[key]
                sent[key] = c
                done += 1
                sent_total += 1
                log.info("acknowledged: %s", c.desc)
            if not verify:
                return sent_total
            for g in dict.fromkeys(group_of(k) for k in sent):
                await self.read_group(g)
            assert self.state
            bad = [c for k, c in sent.items()
                   if k not in self.pending and m.change_for(k, self.state).payload != c.payload]
            if not bad:
                log.info("verified %d change(s) by read-back", len(sent))
                if not self.pending:
                    return sent_total
                continue
            log.warning("round %d: %d change(s) not applied on the device, resending: %s",
                        rnd, len(bad), "; ".join(c.desc for c in bad))
            for c in bad:
                self.pending.setdefault(c.key, c)
            if rnd == rounds:
                raise VerifyError(bad)
        if self.pending:
            raise VerifyError(list(self.pending.values()))
        return sent_total

    async def apply(self, changes: list[Change], progress=None, verify: bool = True, stop=None) -> int:
        self.queue(changes)
        return await self.flush(progress, verify, stop=stop)

    async def compare(self, expected: DspState) -> list[str]:
        """Re-read the whole device and describe every setting that differs from `expected`."""
        actual = await self.read_all()
        return [c.desc for c in m.diff(actual, expected)]

    # --- presets -------------------------------------------------------------------------

    def memory_groups(self) -> list[Group]:
        """Groups each memory stores its own copy of (CCommon.GetDevPresetData). The mixer,
        master volume, noise gate and source attenuation are global, shared by all memories."""
        p = self.profile
        return ([("delay",)] + [("eq", ch) for ch in range(p.outputs)]
                + [("eq", None), ("gain",), ("hpf",), ("lpf",), ("limiter",)])

    async def read_memory(self, slot: int) -> DspState:
        """A memory's stored settings, without loading it. Global settings come from the
        live state, since memories don't hold their own copy of those."""
        self._check_slot(slot)
        if self.state is None or not self.state.input_eq:
            await self.read_all()
        mem = m.copy_state(self.state)
        for g in self.memory_groups():
            await self.read_group(g, pst=slot, into=mem)
        return mem

    async def create_genre_presets(self, plan: list[tuple[int, str]],
                                   progress: Callable[[str], None] | None = None) -> list[str]:
        """Build genre presets from memory 1 (see genres.py) and save each to its memory.
        `plan` is [(memory number 1-6, genre name)]. Every preset is checked before anything is
        written, each save is verified by read-back, and the live settings are put back as they
        were at the end. Returns what didn't verify (empty list = all good). Back up the target
        memories before calling this."""
        from . import genres as gm
        say = progress or (lambda _m: None)
        if self.pending:
            raise ValueError("there are unsent changes; apply them first")
        for mem, genre in plan:
            if genre not in gm.GENRES:
                raise ValueError(f"unknown genre {genre!r}")
            if mem == gm.BASE_MEMORY:
                raise ValueError(f"memory {gm.BASE_MEMORY} is the base; it can't hold a genre preset")
            self._check_slot(mem + 1)
        say("reading the current settings and memory 1")
        await self.read_all()
        original = m.copy_state(self.state)
        base_slot = gm.BASE_MEMORY + 1
        base = await self.read_memory(base_slot)
        built = [(mem, genre, gm.apply_genre(base, genre)) for mem, genre in plan]  # all-or-nothing check
        problems: list[str] = []
        try:
            for mem, genre, res in built:
                say(f"building {genre} for memory {mem}")
                await self.apply(m.diff(self.state, res.state))
                say(f"saving memory {mem} as {genre}")
                problems += [f"memory {mem} ({genre}): {p}" for p in await self.preset_save(mem + 1, genre)]
        finally:
            say("putting your live settings back")
            if not m.diff(original, base):
                await self.preset_load(base_slot)  # live was memory 1 unchanged: just reload it
                await self.read_all()
            else:
                await self.apply(m.diff(self.state, original))
        return problems

    # --- password -----------------------------------------------------------------------
    # The DSP doesn't enforce its password: it hands it to anyone who asks (0x0005) and
    # accepts every command without it. Only the vendor app checks it, locally. We just
    # let the user see, change or reset it so the vendor app keeps working.

    DEFAULT_PASSWORD = "000000"

    async def password_get(self) -> str:
        raw = await self._get(Cmd.PASSWORD_GET)
        return raw[:8].split(b"\0", 1)[0].decode("latin-1").strip()

    async def password_set(self, new: str) -> None:
        """Set the password (1-6 printable ASCII characters, as the vendor app allows) and
        verify it by reading it back."""
        if not 1 <= len(new) <= 6 or not all(33 <= ord(c) < 127 for c in new):
            raise ValueError("the password must be 1-6 letters, digits or symbols (no spaces)")
        await self.link.request(Cmd.PASSWORD_SET, new.encode("ascii").ljust(8, b"\0"))
        got = await self.password_get()
        if got != new:
            raise ProtocolError(f"the DSP reports the password as {got!r} after setting it")

    async def preset_load(self, slot: int) -> None:
        self._check_slot(slot)
        await self.link.request(Cmd.PRESET_LOAD, bytes([slot]))
        self.state = None  # everything live just changed

    async def preset_save(self, slot: int, name: str) -> list[str]:
        """Store the live settings in memory `slot` under `name`, then read the memory back
        and return what doesn't match (an empty list means verified)."""
        self._check_slot(slot)
        if self.pending:
            raise ValueError("there are unsent changes; apply them before saving to a memory")
        clean = "".join(c for c in name if 32 <= ord(c) < 127).strip()[:20] or str(slot - 1)
        raw = clean.encode("ascii").ljust(20, b" ")
        try:
            await self.link.request(Cmd.PRESET_SAVE, bytes([slot]) + raw)
        except Rejected:
            # The old app sent the name as Java's encoder buffer, which can carry 2 extra zero bytes.
            log.info("PRESET_SAVE with a 20-byte name was refused; retrying the old app's 22-byte form")
            await self.link.request(Cmd.PRESET_SAVE, bytes([slot]) + raw + b"\0\0")
        await self.read_group(("presets",))
        mem = await self.read_memory(slot)
        problems = [c.desc for c in m.diff(self.state, mem)]
        got = self.state.presets.names.get(slot)
        if got != clean:
            problems.append(f"memory name reads back as {got!r}, expected {clean!r}")
        return problems

    def _check_slot(self, slot: int) -> None:
        if slot not in self.profile.preset_slots:
            raise ValueError(f"preset slot must be one of {self.profile.preset_slots}")


def _count(what: str, items: list, expected: int) -> list:
    if len(items) != expected:
        raise ProtocolError(f"{what}: device returned {len(items)} entries, expected {expected}")
    return items


def _group_label(g: Group) -> str:
    if g[0] == "eq":
        return "input EQ" if g[1] is None else f"EQ CH{g[1] + 1}"
    return g[0]


__all__ = ["Dsp", "LinkError", "UnsupportedDevice", "VerifyError"]
