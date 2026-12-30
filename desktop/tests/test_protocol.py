import struct

from sixten import model as m
from sixten.protocol import BROADCAST, Cmd, Frame, FrameParser, checksum, chunks


def h(s: str) -> bytes:
    return bytes.fromhex(s)


def test_frames_seen_in_real_capture():
    assert Frame(BROADCAST, Cmd.DEV_INFO_GET).encode() == h("55 ff ff ff 03 00 00 00 00 00")
    assert Frame(0xF135, Cmd.PRESET_INFO_GET).encode() == h("55 ff 35 f1 01 01 00 00 00 00")
    assert Frame(0xF135, Cmd.PRESET_NAME_MULTI_GET).encode() == h("55 ff 35 f1 04 01 00 00 00 00")
    pw = Frame(0xF135, 0x0006, b"000000\0\0").encode()
    assert pw == h("55 ff 35 f1 06 00 08 00 30 30 30 30 30 30 00 00 e0 fe")


def test_eq_multi_set_block_header_matches_capture():
    band0 = m.EqBand(20, 0.0, 4.32).raw()
    payload = bytes([0, 3, 31, 0]) + band0 + bytes(8 * 30)
    f = Frame(0xF135, 0x0702, payload).encode()
    assert f[:20] == h("55 ff 35 f1 02 07 fc 00 00 03 1f 00 14 00 00 00 b0 01 00 00")


def test_spec_worked_examples():
    o = m.Output(gain_db=-10)
    c = m.set_output_gain(0, o)
    assert Frame(0xF135, c.cmd, c.payload).encode() == h("55 FF 35 F1 01 03 06 00 00 00 18 FC 00 00 EC FE")
    c = m.set_eq_band(2, 10, m.EqBand(250, 3.0, 4.32))
    assert Frame(0xF135, c.cmd, c.payload).encode() == h(
        "55 FF 35 F1 01 07 0C 00 00 02 0A 00 FA 00 2C 01 B0 01 00 00 1C FE")
    assert Frame(0xF135, Cmd.EQ_MULTI_GET, bytes([0, 0, 31, 0])).encode() == h("55 FF 35 F1 02 06 04 00 00 00 1F 00 E1 FF")


def test_parser_reassembles_chunks_and_keeps_trailing_frames():
    a = Frame(0xF135, Cmd.EQ_MULTI_GET, bytes(range(252)), b1=0x7B).encode()
    b = Frame(0xF135, Cmd.ACK, b"\0\0", b1=0x7C).encode()
    p = FrameParser()
    got = []
    for c in chunks(a + b, 20):
        got += p.feed(c)
    assert [f.cmd for f in got] == [Cmd.EQ_MULTI_GET, Cmd.ACK]
    assert got[0].payload == bytes(range(252)) and got[0].b1 == 0x7B


def test_parser_resyncs_after_garbage_and_corruption():
    good = Frame(0xF135, Cmd.VOLTAGE_GET, struct.pack("<H", 1384)).encode()
    corrupt = bytearray(good)
    corrupt[9] ^= 0xFF
    huge_len = b"\x55\xff\x35\xf1\x01\x20\xff\xff"  # bogus length must not stall the parser
    p = FrameParser()
    got = p.feed(b"\x00\x13" + bytes(corrupt) + huge_len + b"junk" + good)
    assert len(got) == 1 and got[0].payload == struct.pack("<H", 1384)
    assert p.bad_checksums >= 1


def test_checksum_empty():
    assert checksum(b"") == 0
