"""Frame encoding/decoding for the SixTen DSP protocol (PROTOCOL.md sections 2 and 4).

Frame layout, all integers little-endian:
    55 | b1 | addr u16 | cmd u16 | len u16 | payload[len] | checksum u16
checksum = -(sum of payload bytes) mod 65536. b1 is 0xFF from the host; the DSP
sends other values (0x7B..0x7D seen) whose meaning is unknown, so it is ignored.
"""

from __future__ import annotations

import struct
from dataclasses import dataclass

SYNC = 0x55
HOST_B1 = 0xFF
BROADCAST = 0xFFFF
HEADER_LEN = 8
MAX_PAYLOAD = 1024  # largest real reply is 252 bytes; anything bigger is garbage


class Cmd:
    ACK = 0x0001
    DEV_INFO_GET = 0x0003
    PASSWORD_GET = 0x0005
    PASSWORD_SET = 0x0006
    PRESET_INFO_GET = 0x0101
    PRESET_NAME_MULTI_GET = 0x0104
    PRESET_SAVE = 0x0105
    PRESET_LOAD = 0x0106
    GAIN_MULTI_GET = 0x0202
    GAIN_SET = 0x0301
    DELAY_MULTI_GET = 0x0402
    DELAY_SET = 0x0501
    EQ_MULTI_GET = 0x0602
    EQ_IN_MULTI_GET = 0x0604
    EQ_SET = 0x0701
    EQ_IN_SET = 0x0705
    HPF_MULTI_GET = 0x0802
    HPF_SET = 0x0901
    LPF_MULTI_GET = 0x0A02
    LPF_SET = 0x0B01
    MASTERVOL_GET = 0x1001
    MASTERVOL_SET = 0x1101
    NG_GET = 0x1401
    NG_SET = 0x1501
    MIXER_MULTI_GET = 0x1802
    MIXER_SET = 0x1901
    SRC_ATTEN_GET = 0x1B01
    SRC_ATTEN_SET = 0x1C01
    LIMIT_MULTI_GET = 0x1D02
    LIMIT_SET = 0x1E01
    LIMIT_STATUS_GET = 0x1F01
    VOLTAGE_GET = 0x2001


CMD_NAMES = {v: k for k, v in vars(Cmd).items() if not k.startswith("_")}

# Sets are answered by an ACK frame; gets by a frame with the same cmd.
SET_CMDS = {
    Cmd.PASSWORD_SET,
    Cmd.PRESET_SAVE, Cmd.PRESET_LOAD, Cmd.GAIN_SET, Cmd.DELAY_SET, Cmd.EQ_SET,
    Cmd.EQ_IN_SET, Cmd.HPF_SET, Cmd.LPF_SET, Cmd.MASTERVOL_SET, Cmd.NG_SET,
    Cmd.MIXER_SET, Cmd.SRC_ATTEN_SET, Cmd.LIMIT_SET,
}


def cmd_name(cmd: int) -> str:
    return CMD_NAMES.get(cmd, f"0x{cmd:04X}")


def expected_reply(cmd: int) -> int:
    return Cmd.ACK if cmd in SET_CMDS else cmd


def is_multi(cmd: int) -> bool:
    """Multi get/set commands and preset load get the longer timeout (BleOpt.java:258-351)."""
    if cmd in (Cmd.PRESET_LOAD, Cmd.EQ_IN_MULTI_GET):
        return True
    return cmd > 0x0100 and (cmd & 0xFF) == 0x02


def checksum(payload: bytes) -> int:
    return (-sum(payload)) & 0xFFFF


@dataclass(frozen=True)
class Frame:
    addr: int
    cmd: int
    payload: bytes = b""
    b1: int = HOST_B1

    def encode(self) -> bytes:
        return (
            struct.pack("<BBHHH", SYNC, self.b1, self.addr, self.cmd, len(self.payload))
            + self.payload
            + struct.pack("<H", checksum(self.payload))
        )

    def __str__(self) -> str:
        return f"{cmd_name(self.cmd)} addr={self.addr:04X} b1={self.b1:02X} len={len(self.payload)} [{self.payload.hex(' ')}]"


class FrameParser:
    """Byte-stream reassembler. Feed it notification chunks; it yields complete frames.

    Unlike the old app it keeps bytes that follow a frame, resyncs on bad data from
    the byte after the bad 0x55, and caps the length so garbage can't stall it.
    """

    def __init__(self) -> None:
        self.buf = bytearray()
        self.dropped = 0  # bytes discarded while resyncing (for diagnostics)
        self.bad_checksums = 0

    def reset(self) -> None:
        self.buf.clear()

    def feed(self, data: bytes) -> list[Frame]:
        self.buf += data
        frames: list[Frame] = []
        while True:
            start = self.buf.find(SYNC)
            if start < 0:
                self.dropped += len(self.buf)
                self.buf.clear()
                break
            if start:
                self.dropped += start
                del self.buf[:start]
            if len(self.buf) < HEADER_LEN:
                break
            _, b1, addr, cmd, length = struct.unpack_from("<BBHHH", self.buf)
            if length > MAX_PAYLOAD:
                self.dropped += 1
                del self.buf[:1]
                continue
            total = HEADER_LEN + length + 2
            if len(self.buf) < total:
                break
            payload = bytes(self.buf[HEADER_LEN:HEADER_LEN + length])
            (cs,) = struct.unpack_from("<H", self.buf, HEADER_LEN + length)
            if cs != checksum(payload):
                self.bad_checksums += 1
                self.dropped += 1
                del self.buf[:1]
                continue
            del self.buf[:total]
            frames.append(Frame(addr, cmd, payload, b1))
        return frames


def chunks(data: bytes, size: int) -> list[bytes]:
    return [data[i:i + size] for i in range(0, len(data), size)]
