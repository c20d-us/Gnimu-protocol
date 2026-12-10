# Gnimu protocol - one telemetry frame for the Gnimu family
# Copyright 2026 Chris Halstead
# SPDX-License-Identifier: Apache-2.0

"""Reference encoder and decoder for the Gnimu protocol frame, from spec/frame-v1.json.

Values are in the units the spec lists (degrees, km/h, g, ...). Encoding
multiplies by the field's scale, rounds half away from zero, and saturates to
the field's type. A field that isn't given is sent as 0.
"""

import json
import math
import os
import struct

SPEC_PATH = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "spec", "frame-v1.json")

# struct format and integer range per wire type.
TYPES = {
    "u8": ("<B", 0, 0xFF),
    "i16": ("<h", -0x8000, 0x7FFF),
    "u16": ("<H", 0, 0xFFFF),
    "i32": ("<i", -0x80000000, 0x7FFFFFFF),
    "f64": ("<d", None, None),
}


def load_spec(path=SPEC_PATH):
    with open(path, encoding="utf-8") as f:
        return json.load(f)


def data_fields(spec):
    """Every field after the header as (block, field), in frame order."""
    return [(b, f) for b in spec["blocks"] for f in b["fields"]]


def _round_half_away(x):
    return int(math.floor(abs(x) + 0.5)) * (1 if x >= 0 else -1)


def to_raw(field, value):
    """Engineering value to the integer (or float) that goes on the wire."""
    fmt, lo, hi = TYPES[field["type"]]
    if field["type"] == "f64":
        return float(value)
    raw = _round_half_away(value * field["scale"])
    return max(lo, min(hi, raw))


def from_raw(field, raw):
    if field["type"] == "f64":
        return raw
    return raw / field["scale"]


def encode(header, values, spec=None):
    """Builds one frame.

    header: device_time_ms, sequence, state.
    values: {field key: value}; every field not given is sent as 0.
    """
    spec = spec or load_spec()
    frame = bytearray(spec["frame_bytes"])
    by_key = {f["key"]: f for b, f in data_fields(spec)}
    for f in spec["header"]:
        struct.pack_into(TYPES[f["type"]][0], frame, f["offset"], header[f["key"]])
    for key, value in values.items():
        field = by_key[key]
        struct.pack_into(TYPES[field["type"]][0], frame, field["offset"], to_raw(field, value))
    return bytes(frame)


def decode(frame, spec=None):
    """Returns (header dict, {key: value} for every field)."""
    spec = spec or load_spec()
    if len(frame) != spec["frame_bytes"]:
        raise ValueError("frame is %d bytes, expected %d" % (len(frame), spec["frame_bytes"]))
    header = {f["key"]: struct.unpack_from(TYPES[f["type"]][0], frame, f["offset"])[0] for f in spec["header"]}
    values = {}
    for b, field in data_fields(spec):
        raw = struct.unpack_from(TYPES[field["type"]][0], frame, field["offset"])[0]
        values[field["key"]] = from_raw(field, raw)
    return header, values
