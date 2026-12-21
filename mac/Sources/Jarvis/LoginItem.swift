import Foundation
import ServiceManagement

/// Managed only by the Open at login switch in Settings.
enum LoginItem {
    static var isOn: Bool { SMAppService.mainApp.status == .enabled }

    static func set(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            NSLog("Jarvis login item: \(error.localizedDescription)")
        }
    }
}
