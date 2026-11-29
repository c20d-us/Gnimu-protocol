// Gnimu protocol - one telemetry frame for the Gnimu family
// Copyright 2026 Chris Halstead
// SPDX-License-Identifier: Apache-2.0

// Checks the C++ reference encoder and decoder against the same test vectors
// as the Python reference. Built and run by tests/run.sh.

#include <stdio.h>
#include <string.h>

#include "../include/gnimu_frame/frame_v1.h"

using namespace gnimu_frame::v1;

namespace {

// `value` is what the vector sets; `decoded` is what its bytes decode to.
struct VectorValue {
  Field field;
  double value;
  double decoded;
};

struct Vector {
  const char *name;
  int32_t deviceTimeMs;
  uint8_t sequence;
  uint8_t capabilities;
  uint8_t state;
  const VectorValue *values;
  size_t count;
  const char *hex;
};

#include "vectors_v1.inc"

int failures = 0;

void check(bool ok, const char *vector, const char *what) {
  if (!ok) {
    printf("FAIL %s: %s\n", vector, what);
    failures++;
  }
}

void toHex(const uint8_t *p, size_t n, char *out) {
  for (size_t i = 0; i < n; i++) snprintf(out + 2 * i, 3, "%02x", p[i]);
}

void testVector(const Vector &v) {
  Encoder enc;
  enc.begin(v.deviceTimeMs, v.sequence, v.capabilities, v.state);
  for (size_t i = 0; i < v.count; i++) enc.set(v.values[i].field, v.values[i].value);
  const uint8_t *frame = enc.finish();

  char hex[2 * kFrameBytes + 1];
  toHex(frame, kFrameBytes, hex);
  check(strcmp(hex, v.hex) == 0, v.name, "encoded bytes differ from the vector");

  Decoder dec(frame);
  check(dec.deviceTimeMs() == v.deviceTimeMs, v.name, "device time");
  check(dec.sequence() == v.sequence, v.name, "sequence");
  check(dec.specVersion() == kSpecVersion, v.name, "spec version");
  check(dec.capabilities() == v.capabilities, v.name, "capabilities");
  check(dec.state() == v.state, v.name, "state");
  for (size_t i = 0; i < v.count; i++) {
    check(dec.valid(v.values[i].field), v.name, "valid bit");
    check(dec.value(v.values[i].field) == v.values[i].decoded, v.name, "decoded value");
  }
  // Every field the vector doesn't set reads as not valid.
  for (uint8_t f = 0; f < kFieldCount; f++) {
    bool set = false;
    for (size_t i = 0; i < v.count; i++) set = set || static_cast<uint8_t>(v.values[i].field) == f;
    if (!set) check(!dec.valid(static_cast<Field>(f)), v.name, "unset field marked valid");
  }
}

void testDecoderUnits() {
  Encoder enc;
  enc.begin(0, 0, kCapGnss | kCapImu | kCapVehicle, 2);
  enc.set(Field::AccelY, -0.85);
  enc.set(Field::Latitude, 47.6205063);
  enc.set(Field::Gear, -1);
  Decoder dec(enc.finish());
  check(dec.value(Field::AccelY) == -0.85, "units", "accel y");
  check(dec.value(Field::Latitude) == 47.6205063, "units", "latitude");
  check(dec.value(Field::Gear) == -1, "units", "gear");
  check(!dec.valid(Field::EngineSpeed) && dec.value(Field::EngineSpeed) == 0, "units", "unset field");
}

}  // namespace

int main() {
  for (const Vector &v : kVectors) testVector(v);
  testDecoderUnits();
  if (failures) return 1;
  printf("C++ reference: %u vectors passed\n", static_cast<unsigned>(sizeof(kVectors) / sizeof(kVectors[0])));
  return 0;
}
