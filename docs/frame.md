# Gnimu protocol frame, v1 (in progress)

> [!NOTE]
> **In progress.** This is the telemetry frame definition for the whole Gnimu family of data acquisition devices: Gnimu (GNSS+IMU), Gnimu-CAN (vehicle data), and potentially an all-in-one device that merges them into one stream. v1 is complete enough to implement, and Gnimu-CAN is adopting it (Gnimu-CAN v0.1.0 sends an earlier 140-byte draft; see the [changelog](../CHANGELOG.md)), but v1 isn't published yet, so it can still change as Gnimu-CAN's implementation turns things up. The [versioning rules](#versioning) apply once v1 is released.

## The idea

**One fixed layout, the same on every device.** Every field has one offset, type, scale and meaning, everywhere. E.g., Latitude is always at offset 6, RPM always at offset 64, etc. A device fills the blocks it's capable of, and sends every other field as 0.

This makes one published table enough for everything:

- **Apps with a byte-offset schema** (such as AutoX Data Logger's custom BLE sensor) are configured the same way for any Gnimu device.
- **Gnimu tools** (such as Gnimu Monitor) parse one format.
- **An all-in-one device** is just a device that fills every block. Nothing about the frame changes.

It's built to what fixed-layout consumers can read, and nothing more: no validity flags, no spare bytes or multi-value packed bytes. Anything a Gnimu tool needs beyond the fields themselves comes from the [schema](#schema), which apps that only map fields never read.

---

## Rules

These apply to the frame and every field, because any field may be mapped by an app.

- **Fixed length: 115 bytes.** Every notification is exactly this long. Fixed-layout consumers drop any other length, so the length is part of the spec version and never changes within it.
- **Little-endian**, two's-complement signed values.
- **Types** only from what fixed-layout consumers support: `u8`, `i16`, `u16`, `i32`, `f64`.
- **One value per field.** No bitfields or packed flags for telemetry fields.
- **Scale** is a divisor from {1, 10, 100, 1000}. Each field's scale is chosen so the app shows the value in the listed unit.
- **Metric units only.** Converting to mph, °F or psi is the app's job. No field ever changes units. Speeds are in km/h, like OBD-II, vehicle CAN data and most motorsport loggers. A device whose GNSS receiver reports m/s or mm/s converts (mm/s × 0.0036 = km/h).
- **Unaligned fields are normal.** Encode with byte writes or `memcpy`, never pointer casts. The `f64` fields are not 8-byte aligned in the frame.
- **Encoders round half away from zero, and saturate** to the field's type: a value past the end of its range is sent as the type's limit, never wrapped.

### Missing values

A field the device doesn't have, or doesn't have right now, is **0**. Fixed-layout apps can't express "missing", and 0 is the least misleading placeholder.

The frame doesn't say which zeros are real. Where that matters, a client can read it from elsewhere:

- **Fields the device never provides** are clearly delineated in the [schema's](#schema) fill masks.
- **GNSS fields** follow the fix type and the receiver's status (see [GNSS](#gnss)).
- **The device as a whole** being up but without its data source(s) (e.g., Gnimu-CAN waiting for the car) is in the [device state](#header).

If a single field goes missing while its source works, such as one PID that a car stops answering, it will read 0 like any other missing value.

### Data rate

For a GNSS-capable device, the GNSS solution rate sets the pace. For non-GNSS devices, the rate of BLE frame emission is fixed by the configuration. While a client is subscribed:

- **A device that fills the GNSS block sends one frame per GNSS solution,** as soon as the solution arrives, so the frame rate is the receiver's navigation rate. This is how every GNSS device behaves and what apps that record GNSS data expect. The IMU and vehicle blocks in each frame carry their latest values at the moment it's sent, whether their own source runs faster or slower. How a device arrives at that latest value (filtering, or averaging since the previous frame) is its own business, as with [filtering](#filtering).
- **If GNSS solutions stop arriving, the device stops sending.** For lap timing, IMU and vehicle data without GNSS are of no use, so a GNSS device never sends frames paced by its own clock. A receiver without a fix still produces a solution every period, so "no fix yet" doesn't stop frame emission. The fix-type field indicates whether a solution is valid.
- **A device without GNSS** sends at a fixed rate of its own choosing, whether or not anything has changed, with each field carrying its latest value.

The frame isn't meant for data that genuinely needs a very high emission rate, such as an IMU's full sample rate.

At 115 bytes and an emission rate of 30 Hz, the frame is about 3.5 kB/s.

### Fitting in one notification

115 bytes needs a BLE packet size (ATT MTU) of at least 118. iOS negotiates 185 automatically, and the device must accept a negotiated MTU of at least 118. A frame must never be split across notifications.

---

## Conventions

### Axes

ISO 8855 vehicle axes: **x forward, y left, z up**, right-handed. Accelerations are specific force, which is what an accelerometer measures, so **at rest and level, a_z = +1 g**.

| Situation | a_x | a_y | a_z | Roll rate | Pitch rate | Yaw rate |
|---|---|---|---|---|---|---|
| Parked on level ground | 0 | 0 | +1.000 g | 0 | 0 | 0 |
| Accelerating forward | **+** | 0 | +1 g | 0 | 0 | 0 |
| Braking | **−** | 0 | +1 g | 0 | 0 | 0 |
| Steady left turn | 0 | **+** | +1 g | 0 | 0 | **+** |
| Steady right turn | 0 | **−** | +1 g | 0 | 0 | **−** |
| Body rolling onto its right side | | | | **+** | | |
| Nose diving under braking | | | | | **+** | |

Rates follow the right-hand rule about each axis: positive yaw is counter-clockwise seen from above (turning left), positive roll is right side down, and positive pitch is nose down.

The IMU values are intended to be in the vehicle frame, after applying any device mounting correction (i.e., Gnimu's trim function). A device must be mounted in the proper orientation so that emitted values align to the vehicle frame.

### Other signs

| Field | Positive means |
|---|---|
| Steering angle | Steering wheel turned left |
| Heading | Degrees clockwise from true north, 0 to 359.99. This is the navigation convention, the opposite sense to yaw rate. |
| Gear | Forward gears 1, 2, 3 …; 0 is neutral; −1 is reverse |

### Filtering

The IMU fields are assumed to be a device's **filtered** output, not raw values, unless explicitly designated as such in the device's documentation. How a device filters is its own business and isn't part of the protocol.

---

## Layout

The frame is a header followed by four blocks: GNSS, IMU, vehicle and power. Every field follows the one before it with no gaps, padding or flags.

### Blocks

A block is a group of fields from one source. It starts where the previous one ends. Within a block, each field has a number, the **Bit** column of the tables below, counting from 0. The field's bit is used in the block's fill mask in the [schema](#schema).

### Header

<!-- generated:header -->
*Offset 0, 6 bytes.*

| Offset | Type | Field | Meaning |
|---|---|---|---|
| 0 | i32 | Device time | ms since boot, monotonic, never adjusted; wraps after 2^31 ms (about 24.8 days) |
| 4 | u8 | Frame sequence | counts up by one per frame, wraps at 255; a gap means a lost frame |
| 5 | u8 | Device state | 0 unknown, 1 starting, 2 running, 3 waiting, 4 fault |
<!-- /generated -->

**State** is the device's own condition, in terms that mean the same on every Gnimu device:

| Value | State | Meaning |
|---|---|---|
| 0 | Unknown | Not set; a client treats it as "no information" |
| 1 | Starting | Booting; data isn't expected yet |
| 2 | Running | Normal operation |
| 3 | Waiting | Up, but waiting for an outside source it can't do its job without |
| 4 | Fault | Failed and not retrying |
| 5–255 | Reserved | |

State is about the device, not its data. A GNSS device that's running without a fix yet says so through the fix type, not through the state. On a device that reads a vehicle, running doesn't say whether the engine is running; the vehicle fields (engine speed, for one) say that.

**Device time** is the device's own monotonic clock, read when the frame is built. It's worth mapping in an app when possible. Fixed-layout apps typically stamp a sample when it arrives, which carries BLE timing jitter. With device time recorded as a channel, a log can be re-timed afterwards from the device's own clock.

### GNSS

<!-- generated:gnss -->
*Offset 6, 46 bytes.*

| Bit | Offset | Type | Scale | Field | Unit |
|---|---|---|---|---|---|
| 0 | 6 | f64 | 1 | Latitude | degrees, WGS84 |
| 1 | 14 | f64 | 1 | Longitude | degrees, WGS84 |
| 2 | 22 | i32 | 1000 | Altitude above mean sea level | m (mm resolution) |
| 3 | 26 | u16 | 100 | Ground speed | km/h (to 655.35) |
| 4 | 28 | u16 | 100 | Heading of motion | degrees clockwise from true north |
| 5 | 30 | u16 | 1000 | Horizontal accuracy | m (saturates at 65.535) |
| 6 | 32 | u16 | 1000 | Vertical accuracy | m (saturates at 65.535) |
| 7 | 34 | u8 | 10 | Speed accuracy | km/h (saturates at 25.5) |
| 8 | 35 | u8 | 10 | PDOP | — (saturates at 25.5) |
| 9 | 36 | u8 | 1 | Fix type | 0 none, 2 2D, 3 3D, 4 GNSS + dead reckoning, 5 time only |
| 10 | 37 | u8 | 1 | Satellites used | count |
| 11 | 38 | f64 | 1 | UTC timestamp | ms since 1970-01-01 00:00 UTC (Unix time; no leap seconds) |
| 12 | 46 | u16 | 1 | Time accuracy | ns, accuracy of the receiver's time (saturates at 65535) |
| 13 | 48 | i32 | 1 | GNSS time of week | ms since the start of the GPS week, in GPS time (the receiver's iTOW) |
<!-- /generated -->

**When GNSS fields are sent as 0.** The receiver's status flags have no fields of their own. They decide which fields carry the receiver's value and which are sent as 0:

| Fields | Sent when, otherwise 0 |
|---|---|
| Latitude, longitude, altitude, ground speed, speed accuracy | Fix type 2, 3, or 4, and the receiver reports gnssFixOK |
| Heading of motion | The receiver reports the heading valid. A device may also send 0 below a minimum speed, where GNSS heading is meaningless. |
| Horizontal and vertical accuracy, PDOP, fix type, satellites | Whenever the receiver has produced a solution, fix or not |
| GNSS time of week | The receiver reports its GPS time valid, whether or not it knows the leap seconds yet (on a u-blox receiver, NAV-PVT's `validTime`) |
| UTC timestamp, time accuracy | The receiver reports the date and time valid, and the time fully resolved (leap seconds known) |

A heading of 0 is also due north, so a client reads it together with the fix type and ground speed.

**Time of week and UTC** both place the epoch in time. The time of week is GPS time, with no leap seconds, and is available as soon as the receiver's time is, so it identifies each epoch even before leap seconds are known. The UTC timestamp adds the date and the leap seconds, once the receiver has them.

### IMU

<!-- generated:imu -->
*Offset 52, 12 bytes.*

| Bit | Offset | Type | Scale | Field | Unit |
|---|---|---|---|---|---|
| 0 | 52 | i16 | 1000 | Accel X | g (±32.767, 1 mg), filtered |
| 1 | 54 | i16 | 1000 | Accel Y | g, filtered |
| 2 | 56 | i16 | 1000 | Accel Z | g, filtered |
| 3 | 58 | i16 | 10 | Roll rate | °/s (±3276.7, 0.1), filtered; right side down positive |
| 4 | 60 | i16 | 10 | Pitch rate | °/s, filtered; nose down positive |
| 5 | 62 | i16 | 10 | Yaw rate | °/s, filtered; turning left positive |
<!-- /generated -->

### Vehicle

Standard channels with fixed meanings, regardless of whether the source is an OBD-II PID, a manufacturer identifier, or a value read off the bus. A vehicle profile maps its sources into these fields.

<!-- generated:vehicle -->
*Offset 64, 47 bytes.*

| Bit | Offset | Type | Scale | Field | Unit | Mode 0x01 PID |
|---|---|---|---|---|---|---|
| 0 | 64 | i16 | 1 | Engine speed | rpm | `0x0C` |
| 1 | 66 | i16 | 10 | Throttle position | % | `0x11` |
| 2 | 68 | i16 | 10 | Accelerator pedal position | % | `0x49` |
| 3 | 70 | i16 | 10 | Vehicle speed | km/h | `0x0D` |
| 4 | 72 | i16 | 10 | Coolant temperature | °C | `0x05` |
| 5 | 74 | i16 | 10 | Intake air temperature | °C | `0x0F` |
| 6 | 76 | i16 | 10 | Ambient air temperature | °C | `0x46` |
| 7 | 78 | i16 | 10 | Oil temperature | °C | `0x5C` |
| 8 | 80 | i16 | 10 | Transmission temperature | °C | — |
| 9 | 82 | i16 | 10 | Charge air cooler temperature | °C | `0x77` |
| 10 | 84 | i16 | 10 | Oil pressure | kPa | — |
| 11 | 86 | i16 | 10 | Boost pressure | kPa above atmospheric; negative under vacuum | `0x0B` − `0x33` |
| 12 | 88 | u8 | 1 | Fuel level | % | `0x2F` |
| 13 | 89 | i16 | 1 | Brake pressure | kPa | — |
| 14 | 91 | u8 | 1 | Brake switch | 0 released, 1 pressed | — |
| 15 | 92 | u8 | 1 | Clutch switch | 0 released, 1 pressed | — |
| 16 | 93 | i16 | 10 | Steering wheel angle | °, left positive | — |
| 17 | 95 | i16 | 10 | Vehicle yaw rate | °/s, turning left positive; from the car's own sensor | — |
| 18 | 97 | i16 | 1000 | Vehicle lateral acceleration | g, left positive; from the car's own sensor | — |
| 19 | 99 | i16 | 1000 | Vehicle longitudinal acceleration | g, forward positive; from the car's own sensor | — |
| 20 | 101 | i16 | 10 | Wheel speed, front left | km/h | — |
| 21 | 103 | i16 | 10 | Wheel speed, front right | km/h | — |
| 22 | 105 | i16 | 10 | Wheel speed, rear left | km/h | — |
| 23 | 107 | i16 | 10 | Wheel speed, rear right | km/h | — |
| 24 | 109 | i16 | 1 | Gear | −1 reverse, 0 neutral, 1 … | — |
<!-- /generated -->

**Mode 0x01 PID** names the OBD-II Service 0x01 PID that measures the same quantity, to pin down what a field means. It isn't necessarily where the value comes from. A manufacturer identifier or a value read off the bus fills the same field. The units match, though the resolution may not. Fields marked with "—" have no Service 0x01 equivalent and can come only from manufacturer data.

**Boost** is the value directly reported by the vehicle (if available), or a value computed from manifold and barometric pressure values.

**The vehicle's own yaw rate and accelerations** come from the car's stability-control sensors. They're separate from the IMU block, which is the device's own sensor, so a device with both sends both.

**Switches** are 0 or 1. Many cars report only whether the brake pedal is pressed, not the pressure, so the brake switch is separate from brake pressure.

### Power

<!-- generated:power -->
*Offset 111, 4 bytes.*

| Bit | Offset | Type | Scale | Field | Unit |
|---|---|---|---|---|---|
| 0 | 111 | u16 | 100 | Supply voltage | V: the fixed supply, or the battery on battery devices |
| 1 | 113 | u8 | 1 | Battery charge | %, battery devices only |
| 2 | 114 | u8 | 1 | Charging | 0 or 1 |
<!-- /generated -->

<!-- generated:summary -->
**Total: 115 bytes: a 6-byte header and 48 fields.**
<!-- /generated -->

### Which device fills what

Every device fills the header, and the power block if it can measure its supply. The schema's `fill` says which blocks it fills, and which of their fields.

| | Gnimu | Gnimu-CAN | All-in-one |
|---|---|---|---|
| Header | ✓ | ✓ | ✓ |
| GNSS | ✓ | | ✓ |
| IMU | ✓ | | ✓ |
| Vehicle | | ✓ (as its vehicle profile allows) | ✓ |
| Power | the battery on battery builds | vehicle supply | either |

---

## Service and characteristics

**Every Gnimu device uses the same UUIDs.** The product is in the advertised name and the Device Information Service, and what it provides is in its [schema](#schema), so the UUIDs don't need to vary, and an app set up for one Gnimu device works with any of them.

<!-- generated:uuids -->
| Item | UUID | Properties | Required |
|---|---|---|---|
| **Service** | `9074beb4-2f1a-4b5f-9818-fe2d2277ef05` | | Yes |
| **Frame, v1** | `0752d3c3-ceaf-462f-a944-bcc06c57284b` | Notify, Read | Yes |
| **Schema** | `1c9b3945-10eb-4fd0-a5a4-b9d80842380d` | Read | Yes |
| **Device info** | `6d0adfef-8218-488a-a5f9-1ba05f422c22` | Read | Yes |
| **Console** | `10c6ca42-2889-4c3e-aa00-25211918ec8f` | Write, Write without response, Notify | No |
| **Control** | `4a645ea2-aa0c-4854-9c5d-e8c60b38a3b1` | Write, Notify | No |
<!-- /generated -->

Every Gnimu device also provides the standard BLE **Device Information Service** (`0x180A`), described [below](#device-information-service).

The device advertises the service UUID. The advertised name is the device type plus its 10-digit device ID, such as `Gnimu 0301821570`.

A device running another protocol (such as Gnimu's RaceBox mode) may still provide this service without Frame and Schema, for Device info, Console and Control. It then advertises that protocol's service instead of this one, and a client tells the mode from Frame being absent.

### One client at a time

A device accepts **one connection at a time**, and stops advertising while connected. The sequence number therefore describes what that one client has received. When the client disconnects, the device advertises again.

### Security

**Frame, Schema, Device info, Console and the Device Information Service are open.** Telemetry is read-only, and any app can subscribe without pairing. The Console accepts only commands that report, never ones that change anything.

**Control requires an encrypted, bonded connection.** It carries commands such as restart and System OFF, and an unknown device shouldn't be able to send them. In practice:

- A receiving device's operating system should only ask to pair when an app first touches a protected characteristic. Apps that only read the frame never touch Control, so they should never see a pairing prompt.
- Gnimu devices have no screen or buttons, so pairing uses BLE "Just Works": one tap on the receiver's prompt, and no PIN. After that the receiver is bonded and should reconnect silently.
- Just Works on its own would let any receiver pair. A device will accept **new** bonds only during a short [bonding window](#bonding): for 2 minutes after the device powers up, or when explicitly asked. A receiver already bonded can use Control at any time, but a new one has to pair while the device's owner is plainly in control of it.

### Schema

The layout is fixed, so the schema only has to say what varies by device: which fields it fills and its frame rate. It's compact UTF-8 JSON, at most 512 bytes (one BLE long read):

```json
{"v":1,"d":"Gnimu-CAN","r":20,
 "fill":{"vehicle":3,"power":1}}
```

| Key | Meaning |
|---|---|
| `v` | Spec version |
| `d` | Product name |
| `r` | Frame rate, in Hz: the GNSS navigation rate on a device that fills the GNSS block, the fixed frame rate otherwise |
| `fill` | A **fill mask** per block the device fills, keyed by block name (`gnss`, `imu`, `vehicle`, `power`): bit *n* is set when the device provides the block's field on bit *n*, as the [tables](#blocks) number them. Blocks the device doesn't fill are left out. |

A field whose fill bit is clear is one the device never provides, so its 0 means nothing. A field whose fill bit is set is one the device provides, and its 0 is a value, or the field is [missing right now](#missing-values). In the example, a Gnimu-CAN device fills engine speed and throttle position (vehicle bits 0 and 1, so 3) and the supply voltage (power bit 0).

Fill masks describe the device as it's currently set up, not just its build: a device may clear bits for fields it has found unavailable, such as PIDs a car doesn't support.

A device's console can print the same information as an app-setup table: the service and frame UUIDs, the packet length, and the offset, type and scale of each field it fills.

### Device info

Device info describes what the device is and how it's set up, the build it runs, and its current settings. The [Schema](#schema) is for software reading the frame. Device info is for people and diagnostics, and for tools that show or, later, change a device's settings. It's the same information the device's `V` console command prints.

The data is compact UTF-8 JSON, at most 512 bytes (one BLE long read). Three keys are common to every device, plus optional `console` and `control`. Everything under `cfg` is device-specific:

```json
{"v":1,
 "build":{"rev":"7f7efe5f4d6a","utc":"2026-10-30T17:27:43Z","target":"esp32c6"},
 "cfg":{"vehicle":"obd2","can":"auto 500/250","emit_hz":20,"run_v":13.2}}
```

| Key | Meaning |
|---|---|
| `v` | Device info format version, `1` |
| `build` | The firmware build: git revision `rev`, build time `utc`, and the `target` board |
| `cfg` | The device's settings, as a flat object of names to strings, numbers or booleans. Free-form per device type, documented by each device. |
| `console` | Optional: the [Console](#console) commands this device accepts over BLE, as an array of strings, such as `["D","E","E 10","V","P","20"]`. Absent when the device has no Console. |
| `control` | Optional: the [Control](#control) commands this device accepts, as an array of strings, such as `["R","O","C","B","U"]`. Absent when the device has no Control. |

Rules:

- **Values are current, not build-time.** Today every setting is fixed at boot, so the values never change while the device runs. If settings become changeable through [Control](#control) later, Device info shows the value in effect, and a client should re-read it after making a change.
- **Clients should ignore keys they don't recognize,** so a device can add settings without breaking anything.
- **Identity isn't repeated here.** The device ID, model, firmware version and hardware are in the Device Information Service, where generic BLE tools can show them too.

### Device Information Service

The standard BLE service `0x180A`, which generic BLE tools (nRF Connect, LightBlue) display without knowing anything about Gnimu. Every Gnimu device provides these characteristics:

| Characteristic | UUID | Value |
|---|---|---|
| Manufacturer Name | `0x2A29` | `Gnimu Labs` |
| Model Number | `0x2A24` | The device type name, such as `Gnimu-CAN` |
| Serial Number | `0x2A25` | The 10-digit device ID, as in the advertised name |
| Firmware Revision | `0x2A26` | The firmware version, such as `0.1.0` |
| Hardware Revision | `0x2A27` | The board and hardware profile, such as `XIAO ESP32C6, 12V carrier v1.0` |

A device that also emulates another protocol (such as with Gnimu's RaceBox mode) may have to fill these with that protocol's expected values while it's in that mode. A device can only have one Device Information Service, so it always describes the mode the device is in.

### Console

This is the device's text console over BLE. It shows the same reports that the USB console prints, readable without having to connect USB serial. Generic BLE tools (nRF Connect, LightBlue) can use it as they are.

- **Commands** are written to the characteristic as UTF-8 text, one command per write: a command letter, optionally followed by a space and a number, or just a number. Upper or lower case; a trailing CR or LF is ignored.
- **Replies** come back as notifications on the same characteristic: UTF-8 text with `\n` between lines, split into notifications of at most MTU − 3 bytes. A client turns on notifications before writing a command. Every reply ends with the byte `0x04` (ASCII EOT), so a client knows it has all of it. Notifications on a connection arrive in order or not at all, so the reply needs no other framing.
- **The first line of every reply names what it answers:** `> ` followed by the command, upper-cased and without a trailing CR or LF, such as `> D`, `> E 20` or `> 0`. A command the device doesn't recognise is echoed too, cut to 32 bytes, with any byte that isn't printable ASCII shown as `?`. [Live status](#live-status) lines start with `> n`: a literal lower-case `n`, not the number, so they can't be mistaken for an echo. A client ignores a reply that answers something other than what it's waiting for.
- **One reply at a time.** A command that arrives while a reply is still being sent, or sooner than half a second after the last, is refused with a `busy` reply, sent once the current reply has finished: its `> ` line, then exactly `busy` followed by `\n`. If several commands arrive during one reply, only the last of them is answered.
- **Report-only.** A command that would change the device (restart, clear counters, change a setting) is refused with `not available over BLE without bonding`. Those belong to [Control](#control), which requires a bonded connection.
- A reply in progress is dropped if the client disconnects.
- Device info's `console` key lists the commands the device accepts, so a client can show only those.

#### Commands

A device with a Console gives these commands these meanings, and lists the ones it accepts in `console`:

| Command | In `console` | Reply |
|---|---|---|
| `D` | `"D"` | The diagnostics report |
| `E`, `E n` | `"E"`, `"E 10"` | The event log, or the last *n* events |
| `V` | `"V"` | Version and settings |
| `P` | `"P"` | Protocol setup for an app |
| `S` | `"S"` | [Bond status](#bond-status), for a device with [Control](#control) |
| a number *n* | `"20"` | [Live status](#live-status) |

Other commands are device-specific, and documented by that device. The text of a reply is for people: its content and layout may change between firmware versions. `S` is the exception, with fixed wording for apps to read.

#### Bond status

`S` tells a client whether it's bonded without touching Control, so asking never brings up the phone's pairing prompt. The device tells from the client's identity address, which its private address resolves to once a bond is kept for it, so no encryption is needed. Its reply is one line:

```
> S
not bonded - bonding window open for 87 s, 1 of 3 bonds kept
```

- `bonded - ` or `not bonded - `: whether the device keeps a bond for this client.
- `bonding window open for n s` (the seconds left) or `bonding window closed`.
- `, k of m bonds kept`: the bonds kept, and the most the device keeps.

Over the device's USB console, where there's no client, the line starts at the bonding window. The answer is the device's side of the bond: if the receiver has deleted its own half, `S` still says `bonded` until the receiver next uses Control and has to pair again. With it a client can offer the next step: nothing when bonded; pairing (by turning on Control's notifications) while the window is open; otherwise `B`, or with every bond slot taken `U`, from a phone that's already bonded.

#### Live status

A number *n* is first answered with an acknowledgement (`> 60` for `60`). Up to *n* status lines then follow, about one a second, each a separate reply: `> n` (the letter), the line, and `0x04`. A line that falls due while another reply is being sent is skipped, and still counts toward *n*. `0` stops the lines, and so does disconnecting. Its acknowledgement, `> 0`, confirms they have stopped.

### Control

Commands that change the device: restart, System OFF, clearing counters, and managing bonds. It works like the [Console](#console), but only over an encrypted, bonded connection (see [Security](#security)), and its replies are short and fixed, for software to act on.

- **Bonded only.** Writing to Control, or turning on its notifications, requires an encrypted connection with a bonded client. A client that hasn't paired gets the ATT error *Insufficient Authentication*, which makes the phone's operating system offer to pair. A bond is made only while the device's [bonding window](#bonding) is open; a client that isn't bonded gets `error not bonded` for every command.
- **Commands** are written as UTF-8 text, one command per write, in the Console's form: a command letter, optionally followed by a space and a number. Upper or lower case; a trailing CR or LF is ignored. The letters are the same as on the device's USB console, so `R` restarts the device from either.
- **Replies** are notifications on Control, framed as on the Console: the `> ` line naming the command, the result, and `0x04`. The result is exactly one of:

| Result | Meaning |
|---|---|
| `ok` | Done, or for a command that ends the connection, about to be done |
| `confirm` | The command erases something; send it again within 10 seconds to go ahead (see [below](#confirming)) |
| `busy` | Refused because it came too soon, as on the Console |
| `error ` and a reason | Refused, such as `error unrecognised command` or `error not available` |

A reason is lower-case ASCII, for people; a client acts on the result word, not the reason.

- **One reply at a time,** with the same half-second spacing and `busy` rule as the Console.
- **Device info lists the commands** under a `control` key, as an array of strings, such as `["R","O","C","B","U"]`, so a client can offer only those. The key is absent when the device has no Control.
- **No other characteristic of the Gnimu service accepts commands that change the device.** Gnimu's RaceBox mode, which takes commands on the RaceBox RX characteristic, is a different protocol and outside this spec.

#### Commands

A device with Control gives these commands these meanings, and lists the ones it accepts in `control`:

| Command | Action | Reply |
|---|---|---|
| `R` | Restart the device | `ok`, then the device restarts |
| `O` | Enter System OFF, on devices that have it; it stays off until its switch or USB is cycled | `ok`, then the device turns off |
| `C` | Clear the statistics counters, so the next diagnostics report covers only what happens from now on | `ok` |
| `B` | Open the [bonding window](#bonding), so another phone can pair | `ok`, or `error no room for another bond` when every bond slot is taken |
| `U` | Forget every bond except this client's | `confirm`; repeated, `ok` |

Other commands are device-specific and documented by that device, such as Gnimu's `T` (re-trim the IMU) and `G` (reset the GNSS receiver). Changing settings, such as the frame rate, isn't defined yet.

**A command that ends the connection replies first.** For `R` and `O`, the device sends the whole reply, then waits at least 250 ms before acting, so the client receives it. The client should then expect the disconnect, not treat it as a fault.

#### Confirming

A command that erases something (`U`, and device-specific ones such as Gnimu's `G`) takes two writes. The first gets `confirm` and does nothing else. The same command again within 10 seconds goes ahead and gets `ok`. Any other command in between, or running out the 10 seconds, cancels it, and the next write of that command starts over. A client asks its user before sending the second.

The device's USB console asks for the same: a command that takes two writes over Control takes two there too, within the same 10 seconds, and any other command in between cancels it. The first prints what the second will do. The two are held apart, so a first write over Control can't be confirmed on USB, or the other way round.

#### Bonding

The bonding window is when a device accepts a **new** bond. It opens for 2 minutes each time the device powers up, and otherwise only when asked: by `B` over Control from a client that's already bonded, or from the device's USB console. It closes after 2 minutes, or as soon as a new bond is made, so each opening lets in one receiver. Outside it, the device makes no new bond: depending on its BLE stack, it either rejects the pairing request or pairs without bonding, so nothing is kept on either side and Control answers `error not bonded`. A client that's already bonded can use Control at any time.

How many bonds a device keeps is its own business, as long as it keeps at least three. When it has no room left, it doesn't open the window, and `B` gets `error no room for another bond`, until bonds are cleared; it never silently replaces one. `U` over Control makes room while keeping the receiver that sends it; the USB console's `U`, sent twice, clears every bond. A receiver whose bond was forgotten still holds its own half, and must remove it (on iOS, Forget This Device) before it can pair again.

### Other transports

To be defined if a device ever sends frames over something other than BLE, such as serial or HTTP. The frame has no checksum of its own as BLE checks every packet at the link layer. Any future non-BLE transports would require an envelope around the frame instead:

- **Record:** the spec version (one byte), the frame, then a CRC-32 (IEEE, as in zlib) of both, 4 bytes little-endian. Over BLE the frame characteristic's UUID says the version; anywhere else, the record does.
- **Serial:** each record [COBS-encoded](https://en.wikipedia.org/wiki/Consistent_Overhead_Byte_Stuffing) and followed by a `0x00` delimiter, so a receiver finds the next record after any lost or corrupted byte.
- **File:** records back to back, or the serial form.
- **HTTP or WebSocket:** records as they are; TCP and TLS already check the transfer, and the CRC covers the frame end to end.

---

## Versioning

Once v1 is released:

- **Any change to the frame is a new version** with a new frame characteristic UUID: adding, moving, resizing, re-scaling or removing a field, or changing the frame length. The frame has no spare bytes, so v1 never grows.
- **The schema, Device info, Console and Control** can gain keys and commands within v1, since clients ignore what they don't recognise.

The service UUID never changes. The frame carries no version number: over BLE the frame characteristic's UUID is the version, and the schema's `v` repeats it. Off BLE, the [record](#other-transports) carries it.
