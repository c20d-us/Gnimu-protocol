# Gnimu protocol frame, v1 (in progress)

> [!NOTE]
> **In progress.** This is one telemetry frame for the whole Gnimu family: Gnimu (GNSS+IMU), Gnimu-CAN (vehicle data), and potentially an all-in-one device that merges them into one stream. v1 is complete enough to implement, and Gnimu-CAN uses it now (from v0.1.0), but v1 isn't published yet, so it can still change as Gnimu-CAN's implementation turns things up. The [versioning rules](#versioning) apply once v1 is released.

## The idea

**One fixed layout, the same on every device.** Every field has one offset, type, scale and meaning, everywhere. E.g., Latitude is always at offset 10, RPM always at offset 75, etc. A device fills the blocks it's capable of, and sends every other field as 0 with its valid bit clear.

This makes one published table enough for everything:

- **Apps with a byte-offset schema** (such as AutoX Data Logger's custom BLE sensor) are configured the same way for any Gnimu device.
- **Gnimu tools** (such as Gnimu Monitor) parse one format.
- **An all-in-one device** is just a device that fills every block. Nothing about the frame changes.

It's built to what fixed-layout consumers can read, and it's extended only in ways they'll ignore: fields an app isn't told to map, and characteristics it doesn't subscribe to.

---

## Rules

These apply to the frame and every field, because any field may be mapped by an app.

- **Fixed length: 140 bytes.** Every notification is exactly this long. Fixed-layout consumers drop any other length, so the length is part of the spec version and never changes within it.
- **Little-endian**, two's-complement signed values.
- **Types** only from what fixed-layout consumers support: `u8`, `i16`, `u16`, `i32`, `f64`.
- **One value per field.** No bitfields or packed flags for telemetry fields.
- **Scale** is a divisor from {1, 10, 100, 1000}. Each field's scale is chosen so the app shows the value in the listed unit.
- **Metric units only.** Converting to mph, °F or psi is the app's job. No field ever changes units. Speeds are in km/h, like OBD-II, vehicle CAN data and most motorsport loggers. A device whose GNSS receiver reports m/s or mm/s converts (mm/s × 0.0036 = km/h).
- **Unaligned fields are normal.** Encode with byte writes or `memcpy`, never pointer casts. The `f64` fields are not 8-byte aligned in the frame.
- **Encoders round half away from zero, and saturate** to the field's type: a value past the end of its range is sent as the type's limit, never wrapped.
- **Spare bytes.** Every block ends with a few spare bytes, sent as 0, for fields to be added later. See [Blocks](#blocks).

### Missing values

A field the device doesn't have, or doesn't have yet, is **0** with its `valid` bit clear. Fixed-layout apps can't express "missing", and 0 is the least misleading placeholder.

### Rate

GNSS sets the pace. While a client is subscribed:

- **A device that fills the GNSS block sends one frame per GNSS solution,** as soon as the solution arrives, so the frame rate is the receiver's navigation rate. This is how every GNSS device behaves and what apps that record GNSS data expect. The IMU and vehicle blocks in each frame carry their latest values at the moment it's sent: that's how they're aligned to the GNSS rate, whether their own source runs faster or slower. How a device arrives at that latest value (filtering, or averaging since the previous frame) is its own business, as with [filtering](#filtering).
- **If GNSS solutions stop arriving, the device stops sending.** For lap timing, IMU and vehicle data without GNSS are of no use, so a GNSS device never sends frames paced by its own clock. A receiver without a fix still produces a solution every period, so "no fix yet" doesn't stop the frames: it shows in the fix type and the GNSS valid bits.
- **A device without GNSS** (Gnimu-CAN) sends at a fixed rate of its own choosing, whether or not anything changed, with each field carrying its latest value. Apps like AutoX Data Logger align it to their own GNSS source's cadence, so the rate should be at or above that source's rate.

The frame isn't meant for data that genuinely needs a higher rate than this, such as the IMU's full sample rate; v1 has no place for it.

At 140 bytes and 30 Hz, the frame is about 4.2 kB/s.

### Fitting in one notification

140 bytes needs a BLE packet size (ATT MTU) of at least 143. iOS negotiates 185 automatically, and the device must accept a negotiated MTU of at least 143. A frame must never be split across notifications. The spec's length cap is **182 bytes** (MTU 185 minus 3), which leaves 42 bytes of headroom.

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

The IMU values are in the vehicle frame, after the device's mounting correction (Gnimu's trim). The device's own orientation never shows through.

### Other signs

| Field | Positive means |
|---|---|
| Steering angle | Steering wheel turned left |
| Heading | Degrees clockwise from true north, 0 to 359.99. This is the navigation convention, the opposite sense to yaw rate. |
| Gear | Forward gears 1, 2, 3 …; 0 is neutral; −1 is reverse |

### Filtering

The IMU fields are assumed to be a device's **filtered** output, not raw values, unless explicitly designated as such in the device's documentation. How a device filters is its own business and isn't part of the protocol.

Raw IMU data at the sensor's full rate (100Hz, 400Hz, or higher) doesn't belong in the frame, and v1 has no place for it.

---

## Layout

The frame is a header followed by four blocks: GNSS, IMU, vehicle and power. The header is always present and has no validity bits.

### Blocks

Every block follows the same three rules:

1. **It starts with its valid mask.** Bit *n* of the mask (little-endian, bit 0 the lowest) is set when the block's field on bit *n* holds a real value.
2. **Its fields follow in bit order,** contiguous from bit 0: the first field after the mask is bit 0, the next is bit 1, and so on. The tables below list each field's bit.
3. **It ends with spare bytes,** and the mask is the smallest of `u8`, `u16` or `u32` that has at least one free bit per spare byte. A field added later goes into the spare bytes and takes the block's next bit, so bit order and byte order always match, and nothing already in the block moves.

A client checks a field's valid bit in its own block's mask. A device that doesn't fill a block at all sends the block's mask as 0.

### Header

<!-- generated:header -->
*Offset 0, 8 bytes.*

| Offset | Type | Field | Meaning |
|---|---|---|---|
| 0 | i32 | Device time | ms since boot, monotonic, never adjusted; wraps after 2^31 ms (about 24.8 days) |
| 4 | u8 | Frame sequence | counts up by one per frame, wraps at 255; a gap means a lost frame |
| 5 | u8 | Spec version | 1 |
| 6 | u8 | Device capabilities | bits for the blocks the device fills: 1 GNSS, 2 IMU, 4 vehicle, 8 power; 16–128 reserved |
| 7 | u8 | Device state | 0 unknown, 1 starting, 2 running, 3 waiting, 4 fault |
<!-- /generated -->

**Capabilities** says which blocks the device fills, one bit each:

| Bit | Value | Capability | The device fills |
|---|---|---|---|
| 0 | 1 | GNSS | The GNSS block |
| 1 | 2 | IMU | The IMU block |
| 2 | 4 | Vehicle | The vehicle block, from whatever source it reads the car |
| 3 | 8 | Power | The power block |
| 4–7 | | Reserved | Sent as 0 |

It describes the device's potential, not its current state: a GNSS device without a valid fix still sets the GNSS bit, and Gnimu-CAN sets the Vehicle bit while it waits for the car to respond or broadcast. Each block's valid mask says what's available right now, and the [schema's](#schema) fill masks say exactly which fields of each block the device will provide. Like the valid masks, this data is present for diagnostic tools rather than for mapping in an app. The product name (Gnimu, Gnimu-CAN, ...) is in the advertised name, the schema and the Device Information Service.

**State** is the device's own condition, in terms that mean the same on every Gnimu device:

| Value | State | Meaning | Gnimu | Gnimu-CAN |
|---|---|---|---|---|
| 0 | Unknown | Not set; a client treats it as "no information" | | |
| 1 | Starting | Booting; data isn't expected yet | Starting | Starting |
| 2 | Running | Normal operation | Running, collecting data from the GNSS and IMU (if present), even if the data is not yet valid | Reading the vehicle: an ECU is answering polls or broadcasting |
| 3 | Waiting | Up, but waiting for an outside source it can't do its job without | Not used | Waiting for the vehicle to respond or broadcast |
| 4 | Fault | Failed and not retrying | Fault | Fault |
| 5–255 | Reserved | | | |

State is about the device, not its data. Whether a field holds a value is in its block's valid mask: a GNSS device that's running without a fix yet says so through the fix field and the GNSS valid bits, not through the state. And on a device that reads a vehicle, running doesn't say whether the engine is running; the vehicle fields (engine speed, for one) say that.

**Device time is worth mapping in an app.** Fixed-layout apps typically stamp a sample when it arrives, which carries BLE timing jitter. With device time recorded as a channel, a log can be re-timed afterwards from the device's own clock.

### GNSS

<!-- generated:gnss -->
*Offset 8, 48 bytes.*

| Bit | Offset | Type | Scale | Field | Unit |
|---|---|---|---|---|---|
| — | 8 | u16 | — | **Valid mask** | bit *n* set: the field on bit *n* holds a real value |
| 0 | 10 | f64 | 1 | Latitude | degrees, WGS84 |
| 1 | 18 | f64 | 1 | Longitude | degrees, WGS84 |
| 2 | 26 | i32 | 1000 | Altitude above mean sea level | m (mm resolution) |
| 3 | 30 | u16 | 100 | Ground speed | km/h (to 655.35) |
| 4 | 32 | u16 | 100 | Heading of motion | degrees clockwise from true north |
| 5 | 34 | u16 | 1000 | Horizontal accuracy | m (saturates at 65.535) |
| 6 | 36 | u16 | 1000 | Vertical accuracy | m (saturates at 65.535) |
| 7 | 38 | u8 | 10 | Speed accuracy | km/h (saturates at 25.5) |
| 8 | 39 | u8 | 10 | PDOP | — (saturates at 25.5) |
| 9 | 40 | u8 | 1 | Fix type | 0 none, 2 2D, 3 3D, 4 GNSS + dead reckoning, 5 time only |
| 10 | 41 | u8 | 1 | Satellites used | count |
| 11 | 42 | f64 | 1 | UTC timestamp | ms since 1970-01-01 00:00 UTC (Unix time; no leap seconds) |
| 12 | 50 | u16 | 1 | Time accuracy | ns, accuracy of the UTC timestamp (saturates at 65535) |
| 13 | 52 | u16 | 1 | GNSS epoch age | ms from the GNSS solution's arrival to this frame (saturates at 65535) |
| — | 54 | 2 bytes | — | *Spare* | for fields added later |
<!-- /generated -->

Lat/lon are `f64` because that's the only type a divisor-only scale can map to degrees at useful resolution.

**Determining when GNSS fields are valid.** The receiver's status flags have no fields of their own; they decide the valid bits instead:

| Fields | Valid when |
|---|---|
| Latitude, longitude, altitude, ground speed, speed accuracy | Fix type 2, 3, or 4, and the receiver reports gnssFixOK |
| Heading of motion | The receiver reports the heading valid. A device may also clear it below a minimum speed, where GNSS heading is meaningless. |
| Horizontal and vertical accuracy, PDOP, fix type, satellites, GNSS epoch age | Whenever the receiver has produced a solution, fix or not |
| UTC timestamp, time accuracy | The receiver reports the date and time valid, and the time fully resolved (leap seconds known) |

**GNSS epoch age** ties the GNSS data to the device's clock. The device records its own time when each GNSS solution arrives, and the frame carries how long ago that was. So the epoch happened at *device time − epoch age*, at the moment given by the UTC timestamp. A client with both can map device time onto UTC exactly, and line up the IMU and vehicle data, which are stamped in device time, against each fix. The latency from the receiver's measurement to its output is small and fixed, and isn't included. Since a GNSS device sends each frame as its solution arrives, the epoch age is normally just the device's own processing delay, a few milliseconds.

### IMU

<!-- generated:imu -->
*Offset 56, 15 bytes.*

| Bit | Offset | Type | Scale | Field | Unit |
|---|---|---|---|---|---|
| — | 56 | u8 | — | **Valid mask** | bit *n* set: the field on bit *n* holds a real value |
| 0 | 57 | i16 | 1000 | Accel X | g (±32.767, 1 mg), filtered |
| 1 | 59 | i16 | 1000 | Accel Y | g, filtered |
| 2 | 61 | i16 | 1000 | Accel Z | g, filtered |
| 3 | 63 | i16 | 10 | Roll rate | °/s (±3276.7, 0.1), filtered; right side down positive |
| 4 | 65 | i16 | 10 | Pitch rate | °/s, filtered; nose down positive |
| 5 | 67 | i16 | 10 | Yaw rate | °/s, filtered; turning left positive |
| — | 69 | 2 bytes | — | *Spare* | for fields added later |
<!-- /generated -->

### Vehicle

Standard channels with fixed meanings, whatever the source: an OBD-II PID, a manufacturer identifier, or a value read off the bus. A vehicle profile maps its sources into these fields.

<!-- generated:vehicle -->
*Offset 71, 62 bytes.*

| Bit | Offset | Type | Scale | Field | Unit | Mode 01 PID |
|---|---|---|---|---|---|---|
| — | 71 | u32 | — | **Valid mask** | bit *n* set: the field on bit *n* holds a real value | — |
| 0 | 75 | i16 | 1 | Engine speed | rpm | `0x0C` |
| 1 | 77 | i16 | 10 | Throttle position | % | `0x11` |
| 2 | 79 | i16 | 10 | Accelerator pedal position | % | `0x49` |
| 3 | 81 | i16 | 10 | Vehicle speed | km/h | `0x0D` |
| 4 | 83 | i16 | 10 | Coolant temperature | °C | `0x05` |
| 5 | 85 | i16 | 10 | Intake air temperature | °C | `0x0F` |
| 6 | 87 | i16 | 10 | Ambient air temperature | °C | `0x46` |
| 7 | 89 | i16 | 10 | Oil temperature | °C | `0x5C` |
| 8 | 91 | i16 | 10 | Transmission temperature | °C | — |
| 9 | 93 | i16 | 10 | Charge air cooler temperature | °C | `0x77` |
| 10 | 95 | i16 | 10 | Oil pressure | kPa | — |
| 11 | 97 | i16 | 10 | Boost pressure | kPa above atmospheric; negative under vacuum | `0x0B` − `0x33` |
| 12 | 99 | u8 | 1 | Fuel level | % | `0x2F` |
| 13 | 100 | i16 | 1 | Brake pressure | kPa | — |
| 14 | 102 | u8 | 1 | Brake switch | 0 released, 1 pressed | — |
| 15 | 103 | u8 | 1 | Clutch switch | 0 released, 1 pressed | — |
| 16 | 104 | i16 | 10 | Steering wheel angle | °, left positive | — |
| 17 | 106 | i16 | 10 | Vehicle yaw rate | °/s, turning left positive; from the car's own sensor | — |
| 18 | 108 | i16 | 1000 | Vehicle lateral acceleration | g, left positive; from the car's own sensor | — |
| 19 | 110 | i16 | 1000 | Vehicle longitudinal acceleration | g, forward positive; from the car's own sensor | — |
| 20 | 112 | i16 | 10 | Wheel speed, front left | km/h | — |
| 21 | 114 | i16 | 10 | Wheel speed, front right | km/h | — |
| 22 | 116 | i16 | 10 | Wheel speed, rear left | km/h | — |
| 23 | 118 | i16 | 10 | Wheel speed, rear right | km/h | — |
| 24 | 120 | i16 | 1 | Gear | −1 reverse, 0 neutral, 1 … | — |
| 25 | 122 | i16 | *schema* | Aux 1 | defined by the device's schema | — |
| 26 | 124 | i16 | *schema* | Aux 2 | defined by the device's schema | — |
| 27 | 126 | i16 | *schema* | Aux 3 | defined by the device's schema | — |
| 28 | 128 | i16 | *schema* | Aux 4 | defined by the device's schema | — |
| — | 130 | 3 bytes | — | *Spare* | for fields added later | — |
<!-- /generated -->

**Mode 01 PID** names the OBD-II Service 01 PID that measures the same quantity, to pin down what a field means. It isn't where the value has to come from: a manufacturer identifier or a value read off the bus fills the same field. The units match; the resolution may not (PID `0x11` steps by about 0.4 %, the field by 0.1 %). Fields marked — have no Service 01 equivalent and come only from manufacturer data. Gear is one of them: PID `0xA4` is the transmission's actual gear *ratio*, not the gear number.

**Boost** is sent ready to use: as the vehicle reports it, or computed by the device from manifold and barometric pressure.

**The vehicle's own yaw rate and accelerations** come from the car's stability-control sensors, read off the bus. They're separate from the IMU block, which is the device's own sensor, so a device with both sends both. They follow the same axis and sign conventions as the IMU.

**Switches** are 0 or 1. Many cars report only whether the brake pedal is pressed, not the pressure, so the brake switch is separate from brake pressure. The clutch switch shows gear-change timing.

The aux fields carry whatever a vehicle profile reads that has no standard field: the schema gives each one's name, unit and scale.

**Aux or spare?** The block has both, and they do different jobs:

| | Aux fields | Spare bytes |
|---|---|---|
| Meaning | Set by each device, declared in its [schema](#schema) | A future standard field, the same on every device |
| Usable | Now, with no change to the spec | Only once the spec adds a field there |
| App setup | Per device, from its schema | The same for every device, like any standard field |

Aux lets a vehicle profile send something the spec doesn't cover without waiting for it. The spare bytes let the spec itself grow within v1. A quantity can start as an aux field on one profile and, if it proves broadly useful, become a standard field in a spare.

### Power

<!-- generated:power -->
*Offset 133, 7 bytes.*

| Bit | Offset | Type | Scale | Field | Unit |
|---|---|---|---|---|---|
| — | 133 | u8 | — | **Valid mask** | bit *n* set: the field on bit *n* holds a real value |
| 0 | 134 | u16 | 100 | Supply voltage | V: the vehicle supply, or the battery on battery devices |
| 1 | 136 | u8 | 1 | Battery charge | %, battery devices only |
| 2 | 137 | u8 | 1 | Charging | 0 or 1 |
| — | 138 | 2 bytes | — | *Spare* | for fields added later |
<!-- /generated -->

<!-- generated:summary -->
**Total: 140 bytes, 52 fields.**
<!-- /generated -->

### Which device fills what

| | Gnimu | Gnimu-CAN | All-in-one |
|---|---|---|---|
| Capabilities | 11 (GNSS, IMU, power) | 12 (vehicle, power) | 15 (all) |
| Header | ✓ | ✓ | ✓ |
| GNSS | ✓ | | ✓ |
| IMU | ✓ | | ✓ |
| Vehicle | | ✓ (as its vehicle profile allows) | ✓ |
| Power | battery | vehicle supply | either |

---

## Service and characteristics

**Every Gnimu device uses the same UUIDs.** The product is in the advertised name and the Device Information Service, and what it provides is in the frame's capabilities byte, so the UUIDs don't need to vary, and an app set up for one Gnimu device works with any of them.

| Item | UUID | Properties | Required |
|---|---|---|---|
| **Service** | `9074beb4-2f1a-4b5f-9818-fe2d2277ef05` | | Yes |
| **Frame, v1** | `0752d3c3-ceaf-462f-a944-bcc06c57284b` | Notify, Read | Yes |
| **Schema** | `1c9b3945-10eb-4fd0-a5a4-b9d80842380d` | Read | Yes |
| **Device info** | `6d0adfef-8218-488a-a5f9-1ba05f422c22` | Read | Yes |
| **Console** | `10c6ca42-2889-4c3e-aa00-25211918ec8f` | Write, Write without response, Notify | No |
| **Control** | `4a645ea2-aa0c-4854-9c5d-e8c60b38a3b1` | Write, Notify | No |

Every Gnimu device also provides the standard BLE **Device Information Service** (`0x180A`), described [below](#device-information-service).

The device advertises the service UUID. The advertised name is the device type plus its 10-digit device ID, such as `Gnimu-CAN 0301821570`, as Gnimu does today.

### One client at a time

A device accepts **one connection at a time**, and stops advertising while connected. The sequence number therefore describes what that one client has received. When the client disconnects, the device advertises again.

### Security

**Frame, Schema, Device info, Console and the Device Information Service are open.** Telemetry is read-only, and any app can subscribe without pairing, exactly as with RaceBox and RaceChrono devices. The Console accepts only commands that report, never ones that change anything.

**Control requires an encrypted, bonded connection.** It carries commands such as restart and System OFF, and a stranger's phone in the paddock shouldn't be able to send them. In practice:

- The phone's operating system only asks to pair when an app first touches a protected characteristic. Apps that only read the frame never touch Control, so they never see a pairing prompt.
- Gnimu devices have no screen or buttons, so pairing is BLE "Just Works": one tap on the phone's prompt, no PIN. After that the phone is bonded and reconnects silently.
- Just Works on its own would let any phone pair. So a device accepts **new** bonds only during a short [bonding window](#bonding) after it powers up, or when asked. A phone already bonded can use Control at any time; a new one has to pair while the device's owner is plainly in control of it.

### Schema

The layout is fixed, so the schema only has to say what varies by device: which fields it fills, its frame rate, and what the aux fields mean. It's compact UTF-8 JSON, at most 512 bytes (one BLE long read):

```json
{"v":1,"d":"Gnimu-CAN","r":20,
 "fill":{"vehicle":33554435,"power":1},
 "aux":{"aux_1":{"k":"Ethanol content","u":"%","s":10}}}
```

| Key | Meaning |
|---|---|
| `v` | Spec version |
| `d` | Product name |
| `r` | Frame rate, Hz: the GNSS navigation rate on a device that fills the GNSS block, the fixed frame rate otherwise |
| `fill` | A **fill mask** per block the device fills, keyed by block name (`gnss`, `imu`, `vehicle`, `power`). Same bit layout as the block's valid mask, but it says which fields the device can provide at all, not which hold a value right now. Blocks the device doesn't fill are left out. |
| `aux` | Aux field definitions, keyed by field (`aux_1` to `aux_4`): name `k`, unit `u`, scale `s` |

A client compares the two masks field by field: fill bit and valid bit set, show the value; fill bit set but valid bit clear, the device has this field but not right now; fill bit clear, the device never provides it. In the example, Gnimu-CAN fills engine speed, throttle position and Aux 1 (vehicle bits 0, 1 and 25, so 0x2000003) and the supply voltage (power bit 0). An aux field the schema defines has its fill bit set too; the definition says what it means, the fill bit says the device provides it.

Fill masks describe the device as it's currently set up, not just its build: a device may clear bits for fields it has found unavailable, such as PIDs a car doesn't support.

A device's console can print the same information as an app-setup table: the service and frame UUIDs, the packet length, and the offset, type and scale of each field it fills.

### Device info

What the device is and how it's set up: the build it runs and its current settings. The [Schema](#schema) is for software reading the frame; Device info is for people and diagnostics, and for tools that show or, later, change a device's settings. It's the same information the device's `V` console command prints.

Compact UTF-8 JSON, at most 512 bytes (one BLE long read). Three keys are common to every device, plus optional `console` and `control`; everything under `cfg` is device-specific:

```json
{"v":1,
 "build":{"rev":"7f7efe5f4d6a","utc":"2026-10-30T17:27:43Z","target":"esp32c6"},
 "cfg":{"vehicle":"obd2","can":"auto 500/250","emit_hz":20,"run_v":13.2}}
```

| Key | Meaning |
|---|---|
| `v` | Device info format version, `1` |
| `build` | The firmware build: git revision `rev`, build time `utc`, and the `target` board |
| `cfg` | The device's settings, as a flat object of names to strings, numbers or booleans. Free-form per device type; documented by each device. |
| `console` | Optional: the [Console](#console) commands this device accepts over BLE, as an array of strings, such as `["D","E","V","P","n"]`. Absent when the device has no Console. |
| `control` | Optional: the [Control](#control) commands this device accepts, as an array of strings, such as `["R","O","C","B","U"]`. Absent when the device has no Control. |

Rules:

- **Values are current, not build-time.** Today every setting is fixed at boot, so the values never change while the device runs. If settings become changeable through [Control](#control) later, Device info shows the value in effect, and a client re-reads it after making a change.
- **Clients ignore keys they don't recognise,** so a device can add settings without breaking anything.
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

A device that also emulates another protocol (Gnimu's RaceBox mode) may have to fill these with that protocol's expected values while it's in that mode. A device can only have one Device Information Service, so it always describes the mode the device is in.

### Console

The device's text console over BLE, for a person or a diagnostics view: the same reports its USB console prints, readable with just a phone. Generic BLE tools (nRF Connect, LightBlue) can use it as they are.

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
| `E`, `E n` | `"E"` | The event log, or the last *n* events |
| `V` | `"V"` | Version and settings |
| `P` | `"P"` | Protocol setup for an app |
| a number *n* | `"n"` | [Live status](#live-status) |

Other commands are device-specific, and documented by that device. The text of a reply is for people: its content and layout may change between firmware versions.

#### Live status

A number *n* is first answered with an acknowledgement (`> 60` for `60`). Up to *n* status lines then follow, about one a second, each a separate reply: `> n` (the letter), the line, and `0x04`. A line that falls due while another reply is being sent is skipped, and still counts toward *n*. `0` stops the lines, and so does disconnecting. Its acknowledgement, `> 0`, confirms they have stopped.

### Control

Commands that change the device: restart, System OFF, clearing counters, and managing bonds. It works like the [Console](#console), but only over an encrypted, bonded connection (see [Security](#security)), and its replies are short and fixed, for software to act on.

- **Bonded only.** Writing to Control, or turning on its notifications, requires an encrypted connection with a bonded client. An unbonded client gets the ATT error *Insufficient Authentication*, which makes the phone's operating system offer to pair. Pairing succeeds only while the device's [bonding window](#bonding) is open.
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
| `B` | Open the [bonding window](#bonding), so another phone can pair | `ok` |
| `U` | Forget every bond, including this client's | `confirm`; repeated, `ok`, then the device disconnects |

Other commands are device-specific and documented by that device, such as Gnimu's `T` (re-trim the IMU) and `G` (reset the GNSS receiver). Changing settings, such as the frame rate, isn't defined yet.

**A command that ends the connection replies first.** For `R`, `O` and a confirmed `U`, the device sends the whole reply, then waits at least 250 ms before acting, so the client receives it. The client should then expect the disconnect, not treat it as a fault.

#### Confirming

A command that erases something (`U`, and device-specific ones such as Gnimu's `G`) takes two writes. The first gets `confirm` and does nothing else. The same command again within 10 seconds goes ahead and gets `ok`. Any other command in between, or running out the 10 seconds, cancels it, and the next write of that command starts over. A client asks its user before sending the second.

#### Bonding

The bonding window is when a device accepts a **new** bond. It opens for 2 minutes when the device powers up, and again when asked: by `B` over Control from a client that's already bonded, or from the device's USB console. Outside it, the device rejects pairing requests. A client that's already bonded can use Control at any time.

How many bonds a device keeps is its own business, as long as it keeps at least four. When it has no room left, it refuses new bonds until bonds are cleared, by `U` or from the USB console, rather than silently replacing one.

### Other transports

To be defined if a device ever sends frames over something other than BLE, such as serial or HTTP. The frame has no checksum of its own, on purpose: BLE checks every packet at the link layer, so two bytes for an additional packet checksum would cost every app setup a longer packet length for no gained value. The plan for future non-BLE transports is an envelope around the frame instead:

- **Record:** the frame followed by its CRC-32 (IEEE, as in zlib), 4 bytes little-endian.
- **Serial:** each record [COBS-encoded](https://en.wikipedia.org/wiki/Consistent_Overhead_Byte_Stuffing) and followed by a `0x00` delimiter, so a receiver finds the next record after any lost or corrupted byte.
- **File:** records back to back, or the serial form.
- **HTTP or WebSocket:** records as they are; TCP and TLS already check the transfer, and the CRC covers the frame end to end.

---

## Versioning

Once v1 is released:

- **Adding a field in a block's spare bytes stays v1.** It takes the block's next bit, nothing else moves, and the frame length doesn't change, so existing app setups keep working.
- **Any other change is a new version** with a new frame characteristic UUID: moving, resizing, re-scaling or removing a field, or changing the frame length.

The service UUID never changes. The version number is in the header and the schema.

## Setting up AutoX Data Logger

Enter the service UUID and the v1 frame UUID from the table above, set the packet length to **140**, and add up to four fields from the tables above, with the type, offset and scale as listed. The same settings work on every Gnimu device; fields a device doesn't fill read 0.
