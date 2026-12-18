import Foundation

enum VehicleNavigationPolicy {
    static func permits(_ frame: VehicleBLEFrame, pairing: Bool, authenticated: Bool, wantsNavigation: Bool) -> Bool {
        guard frame.src == 0x3e else { return false }
        switch (frame.dst, frame.command, frame.index) {
        case (0x04, 0x5b, 0):
            return !authenticated && frame.payload.isEmpty
        case (0x04, 0x5c, 0):
            return pairing && !authenticated && frame.payload.count == 32
        case (0x04, 0x5d, 0):
            return !authenticated && (1...64).contains(frame.payload.count)
        case (0x23, 0x71, 0):
            return authenticated && (wantsNavigation
                ? (frame.payload == Data([1]) || frame.payload == Data([2]) || frame.payload == Data([3]))
                : frame.payload == Data([0]))
        case (0x23, 0x71, 0x30):
            return authenticated && wantsNavigation && frame.payload == Data([1])
        case (0x23, 0x71, 0xff):
            return authenticated && !wantsNavigation && frame.payload.isEmpty
        case (0x01, 0x01, 0x25), (0x01, 0x01, 0x26), (0x01, 0x01, 0xB5), (0x01, 0x01, 0xB9), (0x01, 0x01, 0xBD):
            // Read-only telemetry registers on board `dis` (rLeftMileage, rSpeed, rBattery, rSingleMileage, rPower).
            return authenticated && frame.payload == Data([2])
        case (0x01, 0x01, 0xB2), (0x01, 0x01, 0xAA), (0x01, 0x01, 0x37),
             (0x01, 0x01, 0x84), (0x01, 0x01, 0x7C), (0x01, 0x01, 0x7D), (0x01, 0x01, 0xA9),
             (0x09, 0x01, 0x52), (0x09, 0x01, 0x54), (0x23, 0x01, 0x0A):
            // Read-only vehicle status/switch bitmask registers for handlebar button & passing-light monitor.
            return authenticated && frame.payload == Data([2])
        case (0x23, 0x01, 0x02):
            // Read-only TFT hardware part number (`rTftPN`, 16 bytes requested).
            return authenticated && frame.payload == Data([0x10])
        case (0x23, 0x01, 0x01):
            // Read-only TFT firmware version (`rTftV`, 2 bytes requested).
            return authenticated && frame.payload == Data([0x02])
        case (0x23, 0x01, 0xE3):
            // Read-only TFT Wi-Fi hotspot SSID (`rSSID`, 16 bytes requested).
            return authenticated && frame.payload == Data([0x10])
        case (0x23, 0x01, 0xF3):
            // Read-only TFT Wi-Fi OTA TCP server port (`rWifiPORT`, 4 bytes requested, default 16868).
            return authenticated && frame.payload == Data([0x04])
        case (0x01, 0x03, 0x7D):
            // Opt-in `setFunBool` (writeNR, 2-byte LE uint16) to revert `dis 0x7D` bit after screen switch.
            return authenticated && frame.payload.count == 2
        default:
            return false
        }
    }

    static func isNavigationStartAcknowledgement(_ frame: VehicleBLEFrame) -> Bool {
        frame.src == 0x23 && frame.dst == 0x3e && frame.command == 0x71 && frame.index == 0
            && (frame.payload.isEmpty || frame.payload == Data([0]) || frame.payload == Data([1]))
    }
}
