import Darwin
import Foundation
import IOKit

struct TemperatureReading: Sendable {
    let celsius: Double
    let label: String
}

final class TemperatureSampler: Sendable {
    func sample() -> TemperatureReading? {
        // The Te05 mapping is used only for this M4 Pro model. SMC keys
        // and the AppleSMC protocol are not public, stable interfaces.
        var model = [UInt8](repeating: 0, count: 128)
        var modelSize = model.count
        guard sysctlbyname("hw.model", &model, &modelSize, nil, 0) == 0,
              modelSize > 1, modelSize <= model.count, model[modelSize - 1] == 0,
              String(decoding: model.prefix(modelSize - 1), as: UTF8.self) == "Mac16,8" else { return nil }

        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != IO_OBJECT_NULL else { return nil }
        var connection: io_connect_t = 0
        let opened = IOServiceOpen(service, mach_task_self_, 0, &connection)
        IOObjectRelease(service)
        guard opened == KERN_SUCCESS else { return nil }
        defer { IOServiceClose(connection) }

        guard let info = Self.request(connection: connection, command: 9),
              Self.isTemperatureInfo(info),
              let response = Self.request(connection: connection, command: 5, size: 4),
              let celsius = Self.celsius(from: response) else { return nil }
        return TemperatureReading(celsius: celsius, label: "CPU efficiency core (SMC Te05)")
    }

    private static func request(connection: io_connect_t, command: UInt8, size: UInt8 = 0) -> [UInt8]? {
        // AppleSMC's 80-byte request uses host-endian FourCC and size fields.
        // Commands 9 and 5 request key metadata and read its value respectively.
        var input = [UInt8](repeating: 0, count: 80)
        input.replaceSubrange(0..<4, with: [0x35, 0x30, 0x65, 0x54]) // Te05
        input[28] = size
        input[42] = command
        var output = [UInt8](repeating: 0, count: 80)
        var outputSize = output.count
        let result = input.withUnsafeBytes { source in
            output.withUnsafeMutableBytes { destination in
                IOConnectCallStructMethod(
                    connection, 2, source.baseAddress, source.count,
                    destination.baseAddress, &outputSize
                )
            }
        }
        guard result == KERN_SUCCESS, outputSize == output.count else { return nil }
        return output
    }

    static func isTemperatureInfo(_ info: [UInt8]) -> Bool {
        guard info.count == 80, info[40] == 0, info[41] == 0 else { return false }
        // Only accept a four-byte SMC "flt " value, represented in host order.
        return Array(info[28..<32]) == [4, 0, 0, 0] &&
            Array(info[32..<36]) == [0x20, 0x74, 0x6c, 0x66]
    }

    static func celsius(from response: [UInt8]) -> Double? {
        guard response.count == 80, response[40] == 0, response[41] == 0 else { return nil }
        let bits = response[48..<52].enumerated().reduce(UInt32(0)) {
            $0 | (UInt32($1.element) << (8 * $1.offset))
        }
        let value = Double(Float(bitPattern: bits))
        // Conservatively reject sentinel values and implausible operating temperatures.
        guard value.isFinite, (15...120).contains(value) else { return nil }
        return value
    }
}
