"""Reliable request/response session over an unreliable BLE transport.

Fixes for the old app's failure modes (PROTOCOL.md section 6):
- connect attempts have a hard timeout and are retried with backoff;
- notifications are enabled (by the transport) before any frame is written;
- exactly one command in flight, and a reply only counts if its cmd matches
  (a get expects the same cmd, a set expects ACK);
- a frame whose chunk write fails is abandoned and resent whole;
- unanswered commands are retried, then the link is torn down and rebuilt at the
  BLE level, then the command is retried again; it never just gets dropped;
- a link drop is noticed immediately and the state is always visible.
"""

from __future__ import annotations

import asyncio
import enum
import logging
import time
from collections.abc import Callable
from dataclasses import dataclass
from typing import Protocol

from .model import DeviceInfo
from .protocol import BROADCAST, Cmd, Frame, FrameParser, chunks, cmd_name, expected_reply, is_multi

log = logging.getLogger("sixten.link")


class Transport(Protocol):
    """A connection to one DSP. `connect` must have notifications enabled before it returns."""

    description: str
    chunk_size: int

    async def connect(self, on_data: Callable[[bytes], None], on_disconnect: Callable[[], None]) -> None: ...
    async def write(self, chunk: bytes) -> None: ...
    async def disconnect(self) -> None: ...


class LinkState(enum.Enum):
    DISCONNECTED = "disconnected"
    CONNECTING = "connecting"
    HANDSHAKE = "handshake"
    READY = "ready"
    RECONNECTING = "reconnecting"
    CLOSED = "closed"


class LinkError(Exception):
    pass


class _Dropped(Exception):
    """The BLE link went down while a command was waiting."""


class WriteFailed(Exception):
    pass


class Rejected(LinkError):
    """The DSP answered, but refused the command. Resending won't help."""


@dataclass
class LinkConfig:
    connect_timeout: float = 15.0
    connect_attempts: int = 20
    backoff: tuple[float, ...] = (0.5, 1.0, 2.0, 3.0, 4.0)
    handshake_attempts: int = 5
    handshake_timeout: float = 1.5
    timeout_single: float = 2.0
    timeout_multi: float = 3.5
    resends: int = 2  # per connection; same as the old app (3 sends total)
    reconnect_cycles: int = 3  # BLE-level reconnects to try for one command
    chunk_gap: float = 0.015  # pause between 20-byte chunks of one frame
    frame_gap: float = 0.03  # pause between frames
    keepalive: float | None = None  # seconds of idle before a VOLTAGE_GET probe; None = off


class Link:
    def __init__(self, transport: Transport, cfg: LinkConfig | None = None,
                 on_state: Callable[[LinkState, str], None] | None = None) -> None:
        self.t = transport
        self.cfg = cfg or LinkConfig()
        self.on_state = on_state
        self.state = LinkState.DISCONNECTED
        self.info: DeviceInfo | None = None
        self.addr = BROADCAST
        self.stats = {"connect_attempts": 0, "connects": 0, "drops": 0, "timeouts": 0,
                      "resends": 0, "write_failures": 0, "unsolicited": 0, "commands": 0}
        self._parser = FrameParser()
        self._pending: tuple[int, asyncio.Future[Frame]] | None = None
        self._cmd_lock = asyncio.Lock()
        self._conn_lock = asyncio.Lock()
        self._connected = False
        self._last_activity = time.monotonic()
        self._keepalive_task: asyncio.Task | None = None

    # --- state ----------------------------------------------------------------

    def _set_state(self, st: LinkState, detail: str = "") -> None:
        if st != self.state or detail:
            log.info("state %s%s", st.value, f" ({detail})" if detail else "")
        self.state = st
        if self.on_state:
            self.on_state(st, detail)

    @property
    def ready(self) -> bool:
        return self.state == LinkState.READY

    # --- transport callbacks ----------------------------------------------------

    def _on_data(self, data: bytes) -> None:
        log.debug("RX chunk %s", data.hex(" "))
        for f in self._parser.feed(data):
            log.debug("RX frame %s", f)
            if self._pending and f.cmd == self._pending[0] and not self._pending[1].done():
                self._pending[1].set_result(f)
            else:
                self.stats["unsolicited"] += 1
                log.debug("ignoring unsolicited/late frame %s", cmd_name(f.cmd))

    def _on_disconnect(self) -> None:
        if not self._connected:
            return
        self._connected = False
        self.stats["drops"] += 1
        log.warning("BLE link dropped")
        if self.state != LinkState.CLOSED:
            self._set_state(LinkState.DISCONNECTED, "link dropped")
        if self._pending and not self._pending[1].done():
            self._pending[1].set_exception(_Dropped())

    # --- connection -------------------------------------------------------------

    async def open(self) -> DeviceInfo:
        """Connect and handshake, retrying until it works or attempts run out."""
        await self._establish(LinkState.CONNECTING)
        if self.cfg.keepalive and not self._keepalive_task:
            self._keepalive_task = asyncio.create_task(self._keepalive_loop())
        assert self.info
        return self.info

    async def close(self) -> None:
        self._set_state(LinkState.CLOSED)
        if self._keepalive_task:
            self._keepalive_task.cancel()
        self._connected = False
        try:
            await self.t.disconnect()
        except Exception as e:  # closing must never raise
            log.debug("disconnect error: %s", e)

    async def _establish(self, st: LinkState) -> None:
        async with self._conn_lock:
            if self._connected and self.ready:
                return
            last: Exception | None = None
            for attempt in range(1, self.cfg.connect_attempts + 1):
                if self.state == LinkState.CLOSED:
                    raise LinkError("link closed")
                self._set_state(st, f"attempt {attempt}/{self.cfg.connect_attempts}")
                self.stats["connect_attempts"] += 1
                try:
                    await self._teardown()
                    self._parser.reset()
                    await asyncio.wait_for(self.t.connect(self._on_data, self._on_disconnect),
                                           self.cfg.connect_timeout)
                    self._connected = True
                    self._set_state(LinkState.HANDSHAKE)
                    await self._handshake()
                    self.stats["connects"] += 1
                    self._set_state(LinkState.READY, f"{self.t.description}, {self.info.firmware if self.info else ''}")
                    return
                except LinkError:
                    raise
                except (asyncio.TimeoutError, TimeoutError) as e:
                    last = e
                    log.warning("connect attempt %d timed out", attempt)
                except Exception as e:  # BleakError, OSError, WinRT errors...
                    last = e
                    log.warning("connect attempt %d failed: %s", attempt, e)
                await self._teardown()
                await asyncio.sleep(self.cfg.backoff[min(attempt - 1, len(self.cfg.backoff) - 1)])
            self._set_state(LinkState.DISCONNECTED, "gave up connecting")
            raise LinkError(f"could not connect after {self.cfg.connect_attempts} attempts: {last}")

    async def _teardown(self) -> None:
        self._connected = False
        try:
            await self.t.disconnect()
        except Exception as e:
            log.debug("teardown: %s", e)

    async def _handshake(self) -> None:
        """Broadcast DEV_INFO_GET and adopt the ProId as the address (PROTOCOL.md 2, 3.4-3.5)."""
        known = self.info
        for attempt in range(1, self.cfg.handshake_attempts + 1):
            try:
                f = await self._exchange(Frame(BROADCAST, Cmd.DEV_INFO_GET), self.cfg.handshake_timeout)
            except asyncio.TimeoutError:
                log.info("handshake attempt %d: no reply", attempt)
                continue
            info = DeviceInfo.decode(f.payload)
            if known and info.proid != known.proid:
                raise LinkError(f"reconnected to a different device (ProId {info.proid:04X}, "
                                f"expected {known.proid:04X}); refusing to continue")
            self.info, self.addr = info, info.proid
            log.info("device ProId=0x%04X addr=%d firmware %s (%s)", info.proid, info.addr, info.firmware, info.date)
            return
        raise ConnectionError("DSP did not answer the device-info handshake")

    # --- commands -------------------------------------------------------------

    async def request(self, cmd: int, payload: bytes = b"", *, timeout: float | None = None) -> Frame:
        """Send one command and return its matching reply. Retries, then rebuilds the
        BLE link and retries again. Raises LinkError only when all of that fails."""
        async with self._cmd_lock:
            self.stats["commands"] += 1
            timeout = timeout or (self.cfg.timeout_multi if is_multi(cmd) else self.cfg.timeout_single)
            last = ""
            for cycle in range(self.cfg.reconnect_cycles + 1):
                if cycle or not (self._connected and self.ready):
                    await self._establish(LinkState.RECONNECTING)  # raises LinkError when it gives up
                for send in range(self.cfg.resends + 1):
                    if send:
                        self.stats["resends"] += 1
                        log.info("resending %s (%d/%d)", cmd_name(cmd), send, self.cfg.resends)
                    try:
                        return await self._exchange(Frame(self.addr, cmd, payload), timeout)
                    except asyncio.TimeoutError:
                        self.stats["timeouts"] += 1
                        last = f"no reply within {timeout:g}s"
                        log.warning("%s: %s", cmd_name(cmd), last)
                        await asyncio.sleep(0.2)  # let any late reply arrive and be discarded
                    except _Dropped:
                        last = "link dropped"
                        break
                    except WriteFailed as e:
                        last = f"write failed: {e}"
                        if not self._connected:
                            break
                        await asyncio.sleep(0.2)
                if self.state == LinkState.CLOSED:
                    break
                log.warning("%s still unanswered (%s); rebuilding the BLE link", cmd_name(cmd), last)
                was_connected = self._connected
                await self._teardown()
                if was_connected:
                    self._set_state(LinkState.DISCONNECTED, last)
            raise LinkError(f"{cmd_name(cmd)} failed: {last}")

    async def _exchange(self, frame: Frame, timeout: float) -> Frame:
        loop = asyncio.get_running_loop()
        fut: asyncio.Future[Frame] = loop.create_future()
        self._pending = (expected_reply(frame.cmd), fut)
        try:
            await self._send(frame)
            reply = await asyncio.wait_for(fut, timeout)
            self._last_activity = time.monotonic()
            if reply.cmd == Cmd.ACK and reply.payload and reply.payload[0] != 0:
                # real DSP (fw 1.0.15) acks with a single 00 byte; anything else is a refusal
                raise Rejected(f"{cmd_name(frame.cmd)} rejected by the DSP (status {reply.payload.hex(' ')})")
            await asyncio.sleep(self.cfg.frame_gap)
            return reply
        finally:
            self._pending = None

    async def _send(self, frame: Frame) -> None:
        data = frame.encode()
        log.debug("TX frame %s", frame)
        for i, c in enumerate(chunks(data, self.t.chunk_size)):
            if i:
                await asyncio.sleep(self.cfg.chunk_gap)
            if not self._connected:
                raise _Dropped()
            try:
                await self.t.write(c)
            except Exception as e:
                self.stats["write_failures"] += 1
                raise WriteFailed(str(e) or type(e).__name__) from e
            log.debug("TX chunk %s", c.hex(" "))

    # --- keepalive --------------------------------------------------------------

    async def _keepalive_loop(self) -> None:
        assert self.cfg.keepalive
        while self.state != LinkState.CLOSED:
            await asyncio.sleep(1)
            idle = time.monotonic() - self._last_activity
            if idle < self.cfg.keepalive or self._cmd_lock.locked():
                continue
            try:
                await self.request(Cmd.VOLTAGE_GET)
            except LinkError as e:
                log.warning("keepalive: %s", e)
                self._last_activity = time.monotonic()
            except asyncio.CancelledError:
                raise
            except Exception as e:
                log.warning("keepalive error: %s", e)
