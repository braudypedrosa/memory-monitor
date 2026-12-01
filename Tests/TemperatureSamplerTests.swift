import Foundation

enum TemperatureSamplerTests {
    private static func response(_ value: Float) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 80)
        for index in 0..<4 {
            bytes[48 + index] = UInt8(truncatingIfNeeded: value.bitPattern >> (index * 8))
        }
        return bytes
    }

    static func testMetadataValidation() {
        var info = [UInt8](repeating: 0, count: 80)
        info[28] = 4
        info.replaceSubrange(32..<36, with: [0x20, 0x74, 0x6c, 0x66])
        precondition(TemperatureSampler.isTemperatureInfo(info))
        precondition(!TemperatureSampler.isTemperatureInfo(Array(info.dropLast())))
        var changed = info
        changed[28] = 2
        precondition(!TemperatureSampler.isTemperatureInfo(changed))
        changed = info
        changed[32] = 0
        precondition(!TemperatureSampler.isTemperatureInfo(changed))
        changed = info
        changed[40] = 1
        precondition(!TemperatureSampler.isTemperatureInfo(changed))
        changed = info
        changed[41] = 1
        precondition(!TemperatureSampler.isTemperatureInfo(changed))
    }

    static func testTemperatureValidation() {
        precondition(TemperatureSampler.celsius(from: response(72.25)) == 72.25)
        precondition(TemperatureSampler.celsius(from: response(15)) == 15)
        precondition(TemperatureSampler.celsius(from: response(120)) == 120)
        for value: Float in [0, 14.9, 120.1, -.infinity, .infinity, .nan] {
            precondition(TemperatureSampler.celsius(from: response(value)) == nil)
        }
        precondition(TemperatureSampler.celsius(from: Array(response(72.25).dropLast())) == nil)
        var failed = response(72.25)
        failed[40] = 1
        precondition(TemperatureSampler.celsius(from: failed) == nil)
        failed = response(72.25)
        failed[41] = 1
        precondition(TemperatureSampler.celsius(from: failed) == nil)
    }

    static func testLiveSample() {
        guard let reading = TemperatureSampler().sample() else {
            print("Live sample unavailable on this system or in this process")
            return
        }
        precondition(reading.label == "CPU efficiency core (SMC Te05)")
        precondition(reading.celsius.isFinite && (15...120).contains(reading.celsius))
        print("Live sample: \(reading.label), \(reading.celsius) °C")
    }

    static func runAll() {
        testMetadataValidation()
        print("PASS: SMC metadata validation")
        testTemperatureValidation()
        print("PASS: temperature decoding and bounds")
        testLiveSample()
        print("PASS: live sample availability handling")
    }
}
