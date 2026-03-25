import Foundation
import IOKit

/// Bluetooth device monitor that uses IORegistry instead of IOBluetooth framework.
/// IOBluetooth's pairedDevices() triggers TCC Bluetooth permission checks which
/// cause SIGABRT crashes when the app is launched from non-Bluetooth-entitled
/// parent processes (e.g., terminal, Claude Code). IORegistry access doesn't
/// trigger TCC and provides the same device information.
class BluetoothMonitor {

    func read() -> [BluetoothDeviceInfo] {
        var devices: [BluetoothDeviceInfo] = []

        // Method 1: Apple HID devices (keyboards, trackpads, mice)
        readHIDDevices(into: &devices)

        // Method 2: IOBluetooth registry entries (all paired BT devices)
        readBluetoothRegistryDevices(into: &devices)

        // Deduplicate by name
        var seen = Set<String>()
        devices = devices.filter { seen.insert($0.name).inserted }

        return devices.sorted { lhs, rhs in
            if lhs.isConnected != rhs.isConnected { return lhs.isConnected }
            return lhs.name < rhs.name
        }
    }

    // MARK: - IORegistry HID Devices

    private func readHIDDevices(into devices: inout [BluetoothDeviceInfo]) {
        var iterator: io_iterator_t = 0
        let matching = IOServiceMatching("AppleDeviceManagementHIDEventService")

        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else {
            return
        }
        defer { IOObjectRelease(iterator) }

        var service = IOIteratorNext(iterator)
        while service != 0 {
            defer {
                IOObjectRelease(service)
                service = IOIteratorNext(iterator)
            }

            var props: Unmanaged<CFMutableDictionary>?
            guard IORegistryEntryCreateCFProperties(service, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS,
                  let dict = props?.takeRetainedValue() as? [String: Any] else {
                continue
            }

            guard let name = dict["Product"] as? String, !name.isEmpty else { continue }

            // Check if it's a Bluetooth device (has BluetoothDevice or Transport = Bluetooth)
            let transport = dict["Transport"] as? String ?? ""
            let isBluetooth = transport.lowercased().contains("bluetooth") ||
                              dict["BluetoothDevice"] != nil ||
                              dict["DeviceAddress"] != nil

            guard isBluetooth else { continue }

            let battery = dict["BatteryPercent"] as? Int
            let connected = true  // HID devices in this service are always connected
            let category = classifyDevice(name: name)

            devices.append(BluetoothDeviceInfo(
                name: name,
                address: dict["DeviceAddress"] as? String ?? "unknown",
                category: category,
                isConnected: connected,
                batteryLevel: battery,
                rssi: nil
            ))
        }
    }

    // MARK: - IOBluetooth Registry Devices

    private func readBluetoothRegistryDevices(into devices: inout [BluetoothDeviceInfo]) {
        var iterator: io_iterator_t = 0

        // Query the IOBluetooth registry tree directly — no TCC check needed
        let matching = IOServiceMatching("IOBluetoothDevice")
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else {
            return
        }
        defer { IOObjectRelease(iterator) }

        var service = IOIteratorNext(iterator)
        while service != 0 {
            defer {
                IOObjectRelease(service)
                service = IOIteratorNext(iterator)
            }

            var props: Unmanaged<CFMutableDictionary>?
            guard IORegistryEntryCreateCFProperties(service, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS,
                  let dict = props?.takeRetainedValue() as? [String: Any] else {
                continue
            }

            guard let name = dict["Name"] as? String, !name.isEmpty else { continue }

            // Check connection state
            let connected: Bool
            if let connState = dict["ConnectionState"] as? Int {
                connected = connState > 0
            } else if let paired = dict["Paired"] as? Bool {
                connected = paired
            } else {
                connected = false
            }

            let address = dict["Address"] as? String
                ?? dict["BD_ADDR"] as? String
                ?? "unknown"

            let category = classifyDevice(name: name)

            // Try to get battery from HID
            let battery = readBatteryForDevice(name: name)

            // Skip if we already have this device from HID
            let existingNames = devices.map { $0.name }
            guard !existingNames.contains(name) else { continue }

            devices.append(BluetoothDeviceInfo(
                name: name,
                address: address,
                category: category,
                isConnected: connected,
                batteryLevel: battery,
                rssi: nil
            ))
        }
    }

    // MARK: - Battery from IORegistry

    private func readBatteryForDevice(name: String) -> Int? {
        var iterator: io_iterator_t = 0
        let matching = IOServiceMatching("AppleDeviceManagementHIDEventService")
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else {
            return nil
        }
        defer { IOObjectRelease(iterator) }

        var service = IOIteratorNext(iterator)
        while service != 0 {
            defer {
                IOObjectRelease(service)
                service = IOIteratorNext(iterator)
            }

            var props: Unmanaged<CFMutableDictionary>?
            guard IORegistryEntryCreateCFProperties(service, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS,
                  let dict = props?.takeRetainedValue() as? [String: Any] else {
                continue
            }

            if let product = dict["Product"] as? String, product == name,
               let battery = dict["BatteryPercent"] as? Int {
                return battery
            }
        }
        return nil
    }

    // MARK: - Device Classification

    private func classifyDevice(name: String) -> BluetoothDeviceCategory {
        let lowName = name.lowercased()

        if lowName.contains("airpods") || lowName.contains("headphone") || lowName.contains("beats")
            || lowName.contains("earphone") || lowName.contains("buds") {
            return .headphones
        }
        if lowName.contains("trackpad") || lowName.contains("touch") {
            return .trackpad
        }
        if lowName.contains("keyboard") {
            return .keyboard
        }
        if lowName.contains("mouse") || lowName.contains("magic mouse") {
            return .mouse
        }
        if lowName.contains("controller") || lowName.contains("gamepad")
            || lowName.contains("xbox") || lowName.contains("dualsense") {
            return .gamepad
        }

        return .other
    }
}
