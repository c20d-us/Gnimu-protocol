// Gnimu protocol - one telemetry frame for the Gnimu family
// Copyright 2026 Chris Halstead
// SPDX-License-Identifier: Apache-2.0

// Checks the Swift reference decoder against the same test vectors as the Python
// and C++ references, then covers what the vectors don't: rejection, tolerance
// of reserved state values, and the layout's own consistency.
// Built and run by tests/run.sh, or with `swift test`.

import Testing
@testable import GnimuFrame

private typealias V1 = GnimuFrameV1

private func bytes(fromHex hex: String) -> [UInt8] {
    var out: [UInt8] = []
    var index = hex.startIndex
    while index < hex.endIndex {
        let next = hex.index(index, offsetBy: 2)
        out.append(UInt8(hex[index..<next], radix: 16)!)
        index = next
    }
    return out
}

/// A frame of zeros: every field reads 0.
private func blankFrame() -> [UInt8] {
    [UInt8](repeating: 0, count: V1.frameBytes)
}

private func put(_ frame: inout [UInt8], _ field: V1.Field, raw: UInt64) {
    let info = V1.fields[field.rawValue]
    for i in 0..<info.type.width {
        frame[info.offset + i] = UInt8((raw >> UInt64(8 * i)) & 0xFF)
    }
}

// MARK: - The shared vectors

struct VectorTests {
    @Test(arguments: gnimuFrameV1TestVectors)
    func decodesTheVectorExactly(_ vector: GnimuFrameV1TestVector) throws {
        let frame = try V1.Frame(bytes(fromHex: vector.hex))

        #expect(frame.deviceTimeMs == vector.deviceTimeMs)
        #expect(frame.sequence == vector.sequence)
        #expect(frame.stateRaw == vector.state)

        var decoded: [String: Double] = [:]
        for field in V1.Field.allCases {
            decoded[V1.fields[field.rawValue].key] = frame.value(field)
        }
        #expect(decoded == vector.values)
    }

    @Test func thereAreSixVectors() {
        #expect(gnimuFrameV1TestVectors.count == 6)
    }
}

// MARK: - Rejection

struct RejectionTests {
    @Test(arguments: [0, 1, 20, V1.frameBytes - 1, V1.frameBytes + 1, 140, 182])
    func wrongLengthIsRejected(length: Int) {
        #expect(throws: V1.DecodeError.wrongLength(length)) {
            try V1.Frame([UInt8](repeating: 0, count: length))
        }
    }

    @Test func aCollectionOtherThanAnArrayWorks() throws {
        let slice = ([0xFF] + blankFrame() + [0xFF])[1...V1.frameBytes]
        #expect(try V1.Frame(slice).sequence == 0)
    }
}

// MARK: - Tolerance

struct ToleranceTests {
    @Test func reservedStateValuesReadAsUnknownButAreKept() throws {
        for (raw, expected) in [(0, V1.DeviceState.unknown), (1, .starting), (2, .running),
                                (3, .waiting), (4, .fault), (5, .unknown), (255, .unknown)] {
            var frame = blankFrame()
            frame[V1.stateOffset] = UInt8(raw)
            let decoded = try V1.Frame(frame)
            #expect(decoded.state == expected, "state \(raw)")
            #expect(decoded.stateRaw == UInt8(raw))
        }
    }
}

// MARK: - Reading values

struct ValueTests {
    @Test func aBlankFrameReadsZeroEverywhere() throws {
        let decoded = try V1.Frame(blankFrame())
        #expect(V1.Field.allCases.allSatisfy { decoded.value($0) == 0 })
    }

    @Test func latitudeIsReadFromItsUnalignedOffset() throws {
        var frame = blankFrame()
        let info = V1.fields[V1.Field.latitude.rawValue]
        #expect(info.offset % 8 != 0)                       // not 8-byte aligned, as the spec warns
        put(&frame, .latitude, raw: (-33.8688).bitPattern)
        #expect(try V1.Frame(frame).value(.latitude) == -33.8688)
    }

    @Test func signedFieldsReadNegative() throws {
        var frame = blankFrame()
        put(&frame, .gear, raw: UInt64(UInt16(bitPattern: -1)))
        put(&frame, .boost, raw: UInt64(UInt16(bitPattern: -123)))      // 12.3 kPa under vacuum, scale 10
        put(&frame, .altitudeMsl, raw: UInt64(UInt32(bitPattern: -4500)))  // -4.5 m, scale 1000
        let decoded = try V1.Frame(frame)
        #expect(decoded.value(.gear) == -1)
        #expect(decoded.value(.boost) == -12.3)
        #expect(decoded.value(.altitudeMsl) == -4.5)
    }

    @Test func unsignedFieldsReadTheirFullRange() throws {
        var frame = blankFrame()
        put(&frame, .supplyVoltage, raw: 0xFFFF)            // scale 100
        put(&frame, .satellites, raw: 0xFF)
        let decoded = try V1.Frame(frame)
        #expect(decoded.value(.supplyVoltage) == 655.35)
        #expect(decoded.value(.satellites) == 255)
    }

    @Test func deviceTimeIsSignedAndLittleEndian() throws {
        var frame = blankFrame()
        frame[0] = 0xFF; frame[1] = 0xFF; frame[2] = 0xFF; frame[3] = 0x7F
        #expect(try V1.Frame(frame).deviceTimeMs == Int32.max)
        frame[3] = 0x80
        #expect(try V1.Frame(frame).deviceTimeMs == Int32.min + 0x00FF_FFFF)
    }
}

// MARK: - The layout

struct LayoutTests {
    @Test func tablesAgreeWithTheirCounts() {
        #expect(V1.Field.allCases.count == V1.fieldCount)
        #expect(V1.fields.count == V1.fieldCount)
        #expect(V1.Block.allCases.count == V1.blocks.count)
        for (i, field) in V1.Field.allCases.enumerated() { #expect(field.rawValue == i) }
    }

    @Test func everyByteOfTheFrameIsUsedOnce() {
        var uses = [Int](repeating: 0, count: V1.frameBytes)
        func mark(_ offset: Int, _ count: Int) { for i in offset..<offset + count { uses[i] += 1 } }

        mark(V1.deviceTimeMsOffset, 4)
        mark(V1.sequenceOffset, 1)
        mark(V1.stateOffset, 1)
        for info in V1.fields { mark(info.offset, info.type.width) }
        #expect(uses.allSatisfy { $0 == 1 })
    }

    @Test func eachBlockIsItsFieldsBackToBackWithBitsInOrder() {
        var end = V1.blocks[0].offset
        for block in V1.Block.allCases {
            let info = V1.blocks[block.rawValue]
            #expect(info.offset == end, "\(block)")
            let inBlock = V1.fields.filter { $0.block == block }
            #expect(inBlock.map(\.bit) == Array(0..<inBlock.count), "\(block)")
            #expect(inBlock.count <= 32, "\(block): a fill mask holds 32 fields")
            var offset = info.offset
            for f in inBlock {
                #expect(f.offset == offset, "\(f.key)")
                offset += f.type.width
            }
            #expect(offset == info.offset + info.bytes, "\(block)")
            end = offset
        }
        #expect(end == V1.frameBytes)
    }
}
