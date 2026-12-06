# Changelog

## v1 (in progress, unreleased)

- The Gnimu protocol frame: 140 bytes: an 8-byte header, then GNSS, IMU, vehicle and power blocks holding 52 fields.
- Each block starts with its own valid mask (bit *n* is the block's *n*th field) and ends with spare bytes; fields added later take the next bit.
- A capabilities byte for the blocks a device fills, and per-block fill masks in the schema for the fields it provides.
- GNSS: position, altitude, speed, heading, accuracies, PDOP, fix, satellites, a UTC timestamp, time accuracy, and the epoch age that places each fix on the device's clock.
- IMU: filtered accelerations and rotation rates in ISO 8855 vehicle axes.
- Vehicle: engine, temperatures, pressures, boost, brake and clutch, steering, the car's own yaw and accelerations, wheel speeds, gear, and four aux fields.
- Metric units, speeds in km/h.
- GNSS sets the pace: a device with GNSS sends one frame per GNSS solution, and stops if solutions stop; IMU and vehicle data ride along at their latest values. A device without GNSS sends at a fixed rate.
- A state byte with one meaning per value on every device: starting, running (normal operation), waiting (for an outside source it can't work without), fault. It describes the device; the valid masks describe the data.
- One set of BLE UUIDs for every Gnimu device; Schema and Device info characteristics; the standard Device Information Service, with `Gnimu Labs` as the manufacturer.
- One client at a time. Control requires a bonded connection, with new bonds only in a window after power-up.
- An open Console characteristic: the device's report-only console commands over BLE, replies as notifications that name their command on the first line and end in `0x04`, and the accepted commands listed in Device info. `D`, `E`, `V`, `P` and a number (live status) mean the same on every device.
- A Control characteristic for commands that change the device, over a bonded connection only: the Console's framing with fixed results (`ok`, `confirm`, `busy`, `error`), two writes for commands that erase something, and the accepted commands listed in Device info. `R` (restart), `O` (System OFF), `C` (clear counters), `B` (open the bonding window) and `U` (forget bonds) mean the same on every device.
- C++11 and Python reference encoders and decoders, a Swift reference decoder (also a Swift package), and six test vectors.
