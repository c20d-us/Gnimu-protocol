# Changelog

## 1.0.2 (2026-12-17)

- Spec JSON: `status` is now `released`.
- README: the spec badge no longer says "in progress", and the versioning section is in the present tense.
- Changelog: v1 is listed under its releases, 1.0.0 and 1.0.1.

## 1.0.1 (2026-12-17)

- README: added the repository versioning policy.

## 1.0.0 (2026-12-16)

The first release of the v1 frame.

- The Gnimu protocol frame: 115 bytes: a 6-byte header (device time, sequence, state), then GNSS, IMU, vehicle and power blocks holding 48 fields.
- Nothing but fields, back to back. A missing field is 0. The frame characteristic's UUID is the version, and any change to the frame is a new version.
- Per-block fill masks in the schema for the fields a device provides (bit *n* is the block's *n*th field).
- GNSS: position, altitude, speed, heading, accuracies, PDOP, fix, satellites, a UTC timestamp, time accuracy, and the GNSS time of week.
- IMU: filtered accelerations and rotation rates in ISO 8855 vehicle axes.
- Vehicle: engine, temperatures, pressures, boost, brake and clutch, steering, the car's own yaw and accelerations, wheel speeds, gear.
- Metric units, speeds in km/h.
- GNSS sets the pace: a device with GNSS sends one frame per GNSS solution, and stops if solutions stop; IMU and vehicle data ride along at their latest values. A device without GNSS sends at a fixed rate.
- A state byte with one meaning per value on every device: starting, running (normal operation), waiting (for an outside source it can't work without), fault. It describes the device, not its data.
- One set of BLE UUIDs for every Gnimu device, in the spec JSON and as constants in the C++ and Swift references; Schema and Device info characteristics; the standard Device Information Service, with `Gnimu Labs` as the manufacturer.
- One client at a time. Control requires a bonded connection, with new bonds only in a window after power-up.
- An open Console characteristic: the device's report-only console commands over BLE, replies as notifications that name their command on the first line and end in `0x04`, and the accepted commands listed in Device info. `D`, `E`, `V`, `P` and a number (live status) mean the same on every device.
- A Control characteristic for commands that change the device, over a bonded connection only: the Console's framing with fixed results (`ok`, `confirm`, `busy`, `error`), two writes for commands that erase something, and the accepted commands listed in Device info. `R` (restart), `O` (System OFF), `C` (clear counters), `B` (open the bonding window) and `U` (forget bonds) mean the same on every device.
- C++11 and Python reference encoders and decoders, a Swift reference decoder (also a Swift package), and six test vectors.

### Changed from the 140-byte draft

The draft frame that Gnimu-CAN v0.1.0 sends was slimmed down. Every offset from device state (7 → 5) onwards has moved, so firmware, app setups and decoders built against the draft need updating.

- Frame length 140 → 115 bytes; minimum ATT MTU 143 → 118.
- Removed each block's valid mask. A field a device doesn't have, or doesn't have right now, is 0; the schema's fill masks say which fields it provides, and the GNSS fields are sent as 0 when the receiver's status says they aren't valid.
- Removed every block's spare bytes. v1 no longer grows: any new field is a new version.
- Removed the four vehicle aux fields and the schema's `aux` key.
- Removed the spec version byte. Over BLE the frame characteristic's UUID is the version; the planned non-BLE record carries a version byte.
- Removed the capabilities byte. The schema's `fill` already lists the blocks a device fills.
- Removed GNSS epoch age.
- Added GNSS time of week (iTOW), `i32` in ms, at offset 48.
- Latitude moved from offset 10 to 6, engine speed from 75 to 64, supply voltage from 134 to 111.
