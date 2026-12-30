import Foundation
import IOKit

// Keep the identity captured at publish time: terminated registry entries
// can no longer answer property queries. Drain iterators to arm notifications.
final class DeviceWatch {
    private struct Device {
        let name: String
        enum Kind { case disk, thunderbolt, usb, bluetooth }
        let kind: Kind
        var needsSample: Bool { kind == .disk || kind == .thunderbolt }
        func event(adding: Bool, eject: Bool = false) -> DiaryEvent {
            switch kind {
            case .usb: return DiaryEvent(adding ? "USB 设备已连接" : "USB 设备断开", name)
            case .bluetooth: return DiaryEvent(adding ? "蓝牙设备已连接" : "蓝牙设备断开", name)
            case .disk, .thunderbolt:
                if adding { return DiaryEvent(kind == .disk ? "硬盘已连接" : "雷雳设备已连接", name) }
                let suffix = eject ? " · 此前有卷卸载请求" : " · 未观察到近期卸载请求"
                return DiaryEvent(kind == .disk ? "硬盘连接中断" : "雷雳设备断开", name + suffix, warning: !eject)
            }
        }
    }
    private var port: IONotificationPortRef?
    private var iterators = [io_iterator_t: Bool]()
    private var live = [UInt64: Device]()
    private var accepting = false
    private var ejectRequested = Date.distantPast
    var onChange: ((DiaryEvent, Bool) -> Void)?
    var detected: Bool { port != nil && accepting }

    func start() {
        stop()
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        self.port = port
        IONotificationPortSetDispatchQueue(port, .main)
        for name in ["IOThunderboltSwitch", "IOBlockStorageDevice", "IOUSBHostDevice", "IOBluetoothDevice"] {
            for adding in [true, false] {
                var iter: io_iterator_t = 0
                let status = IOServiceAddMatchingNotification(
                    port, adding ? kIOFirstMatchNotification : kIOTerminatedNotification,
                    IOServiceMatching(name),
                    { pointer, iterator in
                        guard let pointer else { return }
                        Unmanaged<DeviceWatch>.fromOpaque(pointer).takeUnretainedValue().drain(iterator)
                    }, Unmanaged.passUnretained(self).toOpaque(), &iter)
                guard status == KERN_SUCCESS else {
                    if name == "IOUSBHostDevice" || name == "IOBluetoothDevice" { break }
                    stop()
                    return
                }
                iterators[iter] = adding
                drain(iter)
            }
        }
        accepting = true
    }
    func markUnmount() { ejectRequested = Date() }
    private func description(_ service: io_service_t) -> Device? {
        if IOObjectConformsTo(service, "IOUSBHostDevice") != 0 {
            let product = Registry.get(service, "USB Product Name") as? String
            return Device(name: product ?? "USB", kind: .usb)
        }
        if IOObjectConformsTo(service, "IOBluetoothDevice") != 0 {
            // Only a device class, never the Bluetooth address or registry path.
            let value = (Registry.get(service, "ClassOfDevice") as? NSNumber)?.intValue ?? 0
            let names = [1: "电脑", 2: "手机", 4: "音频设备", 5: "外设", 6: "成像设备", 7: "可穿戴设备"]
            return Device(name: names[(value >> 8) & 31] ?? "蓝牙", kind: .bluetooth)
        }
        if IOObjectConformsTo(service, "IOThunderboltSwitch") != 0 {
            guard let route = Registry.get(service, "Route String") as? NSNumber, route.intValue != 0 else {
                return nil
            }
            let name = [
                Registry.get(service, "Device Vendor Name") as? String,
                Registry.get(service, "Device Model Name") as? String,
            ].compactMap { $0 }.joined(separator: " ")
            return Device(name: name.isEmpty ? "Thunderbolt" : name, kind: .thunderbolt)
        }
        guard let proto = Registry.get(service, "Protocol Characteristics") as? [String: Any],
            let link = proto["Physical Interconnect"] as? String, !link.contains("Virtual"),
            let info = Registry.get(service, "Device Characteristics") as? [String: Any]
        else { return nil }
        return Device(name: info["Product Name"] as? String ?? link, kind: .disk)
    }
    private func drain(_ iterator: io_iterator_t) {
        guard let adding = iterators[iterator] else { return }
        while true {
            let entry = IOIteratorNext(iterator)
            if entry == 0 { break }
            defer { IOObjectRelease(entry) }
            var id: UInt64 = 0
            guard IORegistryEntryGetRegistryEntryID(entry, &id) == KERN_SUCCESS else { continue }
            if adding, let device = description(entry) {
                live[id] = device
                if accepting { onChange?(device.event(adding: true), device.needsSample) }
            } else if !adding, let device = live.removeValue(forKey: id), accepting {
                let mightBeEject = Date().timeIntervalSince(ejectRequested) < 12
                onChange?(device.event(adding: false, eject: mightBeEject), device.needsSample)
            }
        }
    }
    func stop() {
        accepting = false
        if let port { IONotificationPortDestroy(port) }
        port = nil
        for iterator in iterators.keys { IOObjectRelease(iterator) }
        iterators.removeAll()
        live.removeAll()
    }
    deinit { stop() }
}
