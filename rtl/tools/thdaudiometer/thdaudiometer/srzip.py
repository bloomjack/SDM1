"""Minimal srzip (.sr) reader for sigrok captures.

Only what thdaudiometer needs: device 1 metadata, samplerate, probe count,
unitsize and the packed logic samples. The reader never guesses unitsize from
the channel count: sigrok writes it explicitly and the 8-channel/100 MHz case
uses unitsize=2.
"""
import re
import zipfile
from dataclasses import dataclass, field

import numpy as np


class SrError(Exception):
    pass


def parse_rate(text):
    """'50 MHz' / '1 GHz' / '500 kHz' / '25000000' -> Hz (float)."""
    if text is None:
        raise SrError("samplerate missing in metadata")
    s = str(text).strip().lower().replace("hz", "").strip()
    mult = 1.0
    if s.endswith("g"):
        mult, s = 1e9, s[:-1]
    elif s.endswith("m"):
        mult, s = 1e6, s[:-1]
    elif s.endswith("k"):
        mult, s = 1e3, s[:-1]
    try:
        return float(s.strip()) * mult
    except ValueError:
        raise SrError("cannot parse samplerate %r" % text)


@dataclass
class Capture:
    path: str
    rate: float
    probes: int
    unitsize: int
    data: np.ndarray
    probe_names: list = field(default_factory=list)
    metadata: str = ""

    @property
    def samples(self):
        return int(self.data.size)

    @property
    def duration_s(self):
        return self.samples / self.rate if self.rate else 0.0

    def bit(self, channel):
        if channel < 0 or channel >= self.probes:
            raise SrError("channel D%d out of range (capture has %d probes)"
                          % (channel, self.probes))
        if channel >= self.unitsize * 8:
            raise SrError("channel D%d is not represented by unitsize=%d"
                          % (channel, self.unitsize))
        return ((self.data >> channel) & 1).astype(np.uint8)


def load_srzip(path):
    try:
        zf = zipfile.ZipFile(path)
    except (IOError, OSError, zipfile.BadZipFile) as exc:
        raise SrError("cannot open %s: %s" % (path, exc))
    names = zf.namelist()
    if "metadata" not in names:
        raise SrError("metadata entry not found in %s" % path)
    meta = zf.read("metadata").decode("utf-8", "replace")

    devices = re.split(r"^\[device\s+\d+\]\s*$", meta, flags=re.MULTILINE)
    blocks = devices[1:] if len(devices) > 1 else [meta]
    chosen = None
    for block in blocks:
        if "capturefile=" in block:
            chosen = block
            break
    if chosen is None:
        raise SrError("no capturefile in metadata")

    def grab(key, default=None):
        m = re.search(r"^\s*%s\s*=\s*(.+?)\s*$" % re.escape(key), chosen, re.MULTILINE)
        return m.group(1) if m else default

    capturefile = grab("capturefile")
    if not capturefile:
        raise SrError("capturefile empty")
    member = None
    for name in names:
        if name == capturefile or name.startswith(capturefile + "-"):
            member = name
            break
    if member is None:
        raise SrError("capture member %r not found (have: %s)"
                      % (capturefile, ", ".join(names)))

    rate = parse_rate(grab("samplerate"))
    probes = int(grab("total probes", "0"))
    unitsize = int(grab("unitsize", "0"))
    if unitsize not in (1, 2):
        raise SrError("unsupported unitsize=%d (expected 1 or 2)" % unitsize)
    if probes <= 0:
        probes = unitsize * 8

    probe_names = []
    for i in range(1, probes + 1):
        name = grab("probe%d" % i)
        probe_names.append(name if name else "D%d" % (i - 1))

    raw = zf.read(member)
    dtype = np.uint8 if unitsize == 1 else "<u2"
    data = np.frombuffer(raw, dtype=dtype)
    if data.size == 0:
        raise SrError("capture %s contains no samples" % path)
    # sigrok pads the last byte block; keep only complete units
    return Capture(path=path, rate=rate, probes=probes, unitsize=unitsize,
                   data=data, probe_names=probe_names, metadata=meta)
