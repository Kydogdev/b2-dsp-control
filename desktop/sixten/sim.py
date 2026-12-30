"""Simulated SixTen DSP with fault injection, for testing without the car.

It speaks the device side of PROTOCOL.md and can misbehave the way the real link
does: failed or hung connects, lost write chunks, lost or late replies, and links
that drop mid-session.
"""

from __future__ import annotations

import asyncio
import logging
import random
import struct
from collections.abc import Callable
from dataclasses import dataclass

from . import model as m
from .protocol import BROADCAST, Cmd, Frame, FrameParser, chunks

log = logging.getLogger("sixten.sim")

EQ_FREQS = m.EQ_FREQS


@dataclass
class Faults:
    connect_fail: float = 0.0  # probability a connect attempt errors out
    connect_hang: float = 0.0  # probability a connect attempt never completes
    chunk_drop: float = 0.0  # probability an incoming 20-byte write is lost
    reply_drop: float = 0.0  # probability a whole reply is never sent
    reply_late: float = 0.0  # probability a reply arrives after the host's timeout
    link_drop: float = 0.0  # probability the link drops after each received frame
    latency: float = 0.01
    late_delay: float = 5.0  # how late a "late" reply is

    @classmethod
    def awful(cls) -> Faults:
        """Roughly what the user sees: ~1 in 5 connects work, drops after a few changes."""
        return cls(connect_fail=0.6, connect_hang=0.2, chunk_drop=0.03, reply_drop=0.05,
                   reply_late=0.03, link_drop=0.04)


class SimDsp:
    def __init__(self, proid: int = 0xF135, seed: int | None = None) -> None:
        self.proid = proid
        self.rng = random.Random(seed)
        self.b1 = 0  # real DSP: reply sequence counter, +1 per reply
        self.s = self._defaults()
        self.password = "000000"
        # stored memories 2..7: each keeps its own per-memory groups (outputs + input EQ)
        self.mem = {slot: m.copy_state(self.s) for slot in range(2, 8)}
        self.applied: list[tuple[int, bytes]] = []  # every set command that took effect

    def _defaults(self) -> m.DspState:
        s = m.factory_defaults(self.proid if self.proid in m.DEFAULTS else 0xF135)
        s.presets = m.Presets(startup=2, current=2, valid_mask=0b11111100,
                              names={i: str(i - 1) for i in range(2, 8)})
        return s

    def handle(self, f: Frame) -> Frame | None:
        """Process one host frame; return the reply (None if the device would stay silent)."""
        if f.addr not in (BROADCAST, self.proid):
            return None
        c, p, s = f.cmd, f.payload, self.s
        # per-memory reads carry the slot in byte 0 (0 = live settings)
        if c in (Cmd.GAIN_MULTI_GET, Cmd.DELAY_MULTI_GET, Cmd.HPF_MULTI_GET, Cmd.LPF_MULTI_GET,
                 Cmd.LIMIT_MULTI_GET, Cmd.EQ_MULTI_GET, Cmd.EQ_IN_MULTI_GET) and p and p[0] in self.mem:
            s = self.mem[p[0]]
        u8 = lambda v: bytes([v & 0xFF])  # noqa: E731
        out = s.outputs

        if c == Cmd.DEV_INFO_GET:
            return self._reply(c, struct.pack("<HB", self.proid, 1) + bytes([1, 0, 7, 23, 5, 10]))
        if f.addr == BROADCAST:
            return None
        if c == Cmd.PRESET_INFO_GET:
            return self._reply(c, struct.pack("<BBH", s.presets.startup, s.presets.current, s.presets.valid_mask))
        if c == Cmd.PRESET_NAME_MULTI_GET:
            body = b"".join(u8(i) + n.encode().ljust(20, b" ") for i, n in s.presets.names.items())
            return self._reply(c, u8(len(s.presets.names)) + body)
        if c == Cmd.GAIN_MULTI_GET:
            return self._reply(c, bytes([p[0], len(out)]) + b"".join(
                struct.pack("<hBB", round(o.gain_db * 100), o.mute, o.phase_inverted) for o in out))
        if c == Cmd.DELAY_MULTI_GET:
            return self._reply(c, bytes([p[0], len(out)]) + b"".join(
                struct.pack("<HB", round(o.delay_ms * 100), o.delay_bypass) for o in out))
        if c in (Cmd.HPF_MULTI_GET, Cmd.LPF_MULTI_GET):
            kind = "hpf" if c == Cmd.HPF_MULTI_GET else "lpf"
            return self._reply(c, bytes([p[0], len(out)]) + b"".join(getattr(o, kind).raw() for o in out))
        if c == Cmd.LIMIT_MULTI_GET:
            return self._reply(c, bytes([p[0], len(out)]) + b"".join(o.limiter.raw() for o in out))
        if c == Cmd.MIXER_MULTI_GET:
            return self._reply(c, u8(len(out)) + b"".join(u8(len(o.mix)) + bytes(o.mix) for o in out))
        if c in (Cmd.EQ_MULTI_GET, Cmd.EQ_IN_MULTI_GET):
            bands = out[p[1]].eq if c == Cmd.EQ_MULTI_GET else s.input_eq
            return self._reply(c, bytes([p[0], p[1], len(bands), 0]) + b"".join(b.raw() for b in bands))
        if c == Cmd.MASTERVOL_GET:
            return self._reply(c, struct.pack("<hBB", round(s.master.gain_db * 100), s.master.mute, s.master.phase_inverted))
        if c == Cmd.NG_GET:
            return self._reply(c, struct.pack("<hB", s.noise_gate.threshold_db, 0 if s.noise_gate.enabled else 1))
        if c == Cmd.SRC_ATTEN_GET:
            return self._reply(c, u8(s.source_atten))
        if c == Cmd.VOLTAGE_GET:
            return self._reply(c, struct.pack("<H", 1384))
        if c == Cmd.PASSWORD_GET:
            return self._reply(c, self.password.encode().ljust(8, b"\0"))

        # sets
        try:
            if c == Cmd.GAIN_SET:
                g, mu, ph = struct.unpack_from("<hBB", p, 2)
                o = out[p[1]]
                o.gain_db, o.mute, o.phase_inverted = g / 100, bool(mu), bool(ph)
            elif c == Cmd.DELAY_SET:
                t, byp = struct.unpack_from("<HB", p, 2)
                out[p[1]].delay_ms, out[p[1]].delay_bypass = t / 100, bool(byp)
            elif c in (Cmd.HPF_SET, Cmd.LPF_SET):
                setattr(out[p[1]], "hpf" if c == Cmd.HPF_SET else "lpf", m.Filter.unpack(p, 2))
            elif c == Cmd.LIMIT_SET:
                out[p[1]].limiter = m.Limiter.unpack(p, 2)
            elif c == Cmd.EQ_SET:
                out[p[1]].eq[p[2]] = m.EqBand.unpack(p, 4)
            elif c == Cmd.EQ_IN_SET:
                s.input_eq[p[2]] = m.EqBand.unpack(p, 4)
            elif c == Cmd.MIXER_SET:
                out[p[0]].mix = list(p[2:2 + p[1]])
            elif c == Cmd.MASTERVOL_SET:
                s.master = m.decode_master(p)
            elif c == Cmd.NG_SET:
                s.noise_gate = m.decode_noise_gate(p)
            elif c == Cmd.SRC_ATTEN_SET:
                s.source_atten = p[0]
            elif c == Cmd.PASSWORD_SET:
                self.password = p[:8].split(b"\0", 1)[0].decode()
            elif c == Cmd.PRESET_LOAD:
                src = m.copy_state(self.mem[p[0]])
                for o, so in zip(s.outputs, src.outputs):  # per-memory groups only; mixer stays
                    so.mix = o.mix
                s.outputs, s.input_eq = src.outputs, src.input_eq
                s.presets.current = p[0]
            elif c == Cmd.PRESET_SAVE:
                if len(p) != 21:
                    return self._reply(Cmd.ACK, b"\x01")  # the real name length is unconfirmed; be strict
                self.mem[p[0]] = m.copy_state(s)
                s.presets.names[p[0]] = p[1:21].decode().strip()
                s.presets.current = p[0]
            else:
                log.info("sim: unknown cmd 0x%04X", c)
                return None
        except (IndexError, struct.error):
            return None
        self.applied.append((c, p))
        return self._reply(Cmd.ACK, b"\0")

    def _reply(self, cmd: int, payload: bytes) -> Frame:
        self.b1 = (self.b1 + 1) & 0xFF
        return Frame(self.proid, cmd, payload, self.b1)


class SimTransport:
    """In-process Transport backed by a SimDsp. The device state survives reconnects."""

    chunk_size = 20

    def __init__(self, dev: SimDsp | None = None, faults: Faults | None = None, seed: int | None = None) -> None:
        self.dev = dev or SimDsp(seed=seed)
        self.f = faults or Faults()
        self.rng = random.Random(seed)
        self.description = "simulated SixTen"
        self.connected = False
        self._on_data: Callable[[bytes], None] | None = None
        self._on_disc: Callable[[], None] | None = None
        self._rx = FrameParser()
        self._session = 0

    async def connect(self, on_data, on_disconnect) -> None:
        await asyncio.sleep(self.f.latency)
        r = self.rng.random()
        if r < self.f.connect_hang:
            await asyncio.sleep(3600)  # the host's connect timeout must rescue this
        if r < self.f.connect_hang + self.f.connect_fail:
            raise ConnectionError("simulated connect failure (HCI 0x3E)")
        self._on_data, self._on_disc = on_data, on_disconnect
        self._rx = FrameParser()
        self._session += 1
        self.connected = True

    async def disconnect(self) -> None:
        self.connected = False
        self._session += 1

    async def write(self, chunk: bytes) -> None:
        if not self.connected:
            raise ConnectionError("not connected")
        await asyncio.sleep(0)
        if self.rng.random() < self.f.chunk_drop:
            return  # lost on air; write-without-response gives no error
        for frame in self._rx.feed(chunk):
            reply = self.dev.handle(frame)
            if self.rng.random() < self.f.link_drop:
                asyncio.get_running_loop().call_soon(self._drop)
                return
            if reply is None or self.rng.random() < self.f.reply_drop:
                continue
            delay = self.f.latency + (self.f.late_delay if self.rng.random() < self.f.reply_late else 0)
            asyncio.get_running_loop().call_later(delay, self._notify, self._session, reply.encode())

    def _notify(self, session: int, data: bytes) -> None:
        if not self.connected or session != self._session or not self._on_data:
            return
        for c in chunks(data, 20):
            self._on_data(c)

    def _drop(self) -> None:
        if self.connected:
            self.connected = False
            self._session += 1
            if self._on_disc:
                self._on_disc()
