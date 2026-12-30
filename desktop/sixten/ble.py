"""Bleak transport (WinRT on Windows, CoreBluetooth on macOS) for the DSP's AE30 service.

Only AE30 / AE01 / AE02 (and AE02's CCCD, via start_notify) are ever touched. The
second vendor service AE3A is never read, written or subscribed to (PROTOCOL.md 1.6).
"""

from __future__ import annotations

import asyncio
import logging
from dataclasses import dataclass

from bleak import BleakClient, BleakScanner
from bleak.backends.device import BLEDevice

log = logging.getLogger("sixten.ble")

SERVICE = "0000ae30-0000-1000-8000-00805f9b34fb"
WRITE_CHAR = "0000ae01-0000-1000-8000-00805f9b34fb"
NOTIFY_CHAR = "0000ae02-0000-1000-8000-00805f9b34fb"
DSP_NAME = "Car Music"  # advertised as "Car Music(BLE)" (seen 2026-10-07)


@dataclass
class Found:
    address: str
    name: str
    rssi: int
    has_ae30: bool
    device: BLEDevice


async def scan(timeout: float = 8.0) -> list[Found]:
    """List nearby BLE devices, likeliest DSP first (AE30 in the advert, or the "Car Music" name)."""
    seen = await BleakScanner.discover(timeout=timeout, return_adv=True)
    out = []
    for dev, adv in seen.values():
        uuids = [u.lower() for u in adv.service_uuids or []]
        out.append(Found(dev.address, adv.local_name or dev.name or "", adv.rssi, SERVICE in uuids, dev))
    out.sort(key=lambda f: (not (f.has_ae30 or f.name.startswith(DSP_NAME)), not f.name, -f.rssi))
    return out


# On macOS, CoreBluetooth hides MAC addresses: the address is a UUID this Mac made up for the
# device. It's stable on that Mac but differs from the Windows address and between Macs.


class BleTransport:
    def __init__(self, address: str, chunk_size: int = 20, scan_timeout: float = 10.0) -> None:
        self.address = address
        self.chunk_size = chunk_size
        self.scan_timeout = scan_timeout
        self.description = address
        self._client: BleakClient | None = None
        self._write_char = None

    async def connect(self, on_data, on_disconnect) -> None:
        dev = await BleakScanner.find_device_by_address(self.address, timeout=self.scan_timeout)
        if dev is None:
            raise ConnectionError(f"{self.address} not found; is the DSP powered and in range?")
        await asyncio.sleep(0.3)  # gap between stopping the scan and connecting
        def disconnected(c: BleakClient) -> None:
            if c is self._client:  # ignore late events from an older, already-replaced client
                on_disconnect()

        client = BleakClient(dev, disconnected_callback=disconnected)
        self._client = client
        await client.connect()
        svc = client.services.get_service(SERVICE)
        if svc is None:
            raise ConnectionError("device has no AE30 service; is this the DSP?")
        wc, nc = svc.get_characteristic(WRITE_CHAR), svc.get_characteristic(NOTIFY_CHAR)
        if wc is None or nc is None:
            raise ConnectionError("AE30 service is missing AE01/AE02")
        log.info("connected to %s, MTU %s, AE01 properties %s", self.address, client.mtu_size, wc.properties)
        if "write-without-response" not in wc.properties:
            log.warning("AE01 has no write-without-response; using write-with-response")
        self._write_char = wc
        # start_notify writes the CCCD and returns once it is acknowledged, so no frame
        # can be sent before replies are able to arrive.
        await client.start_notify(nc, lambda _c, data: on_data(bytes(data)))
        self.description = f"{dev.name or 'DSP'} {self.address}"

    async def write(self, chunk: bytes) -> None:
        c = self._client
        if c is None or not c.is_connected:
            raise ConnectionError("not connected")
        wc = self._write_char
        await c.write_gatt_char(wc, chunk, response="write-without-response" not in wc.properties)

    async def disconnect(self) -> None:
        c, self._client = self._client, None
        if c is not None:
            try:
                await asyncio.wait_for(c.disconnect(), 5)
            except Exception as e:
                log.debug("disconnect: %s", e)
