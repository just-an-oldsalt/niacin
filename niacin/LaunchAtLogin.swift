import Foundation
import ServiceManagement
import OSLog

private let log = Logger(subsystem: "com.oldsalt.niacin", category: "launch-at-login")

// Registers Niacin as a login item via SMAppService (macOS 13+), which is the
// only mechanism that works from inside the App Sandbox and is accepted for
// Mac App Store distribution. No helper bundle, no SMLoginItemSetEnabled.
//
// The source of truth is always SMAppService's own status — never a mirrored
// UserDefaults flag. The user can enable or disable the login item from
// System Settings › General › Login Items while Niacin isn't running, so any
// cached copy goes stale immediately.
//
// UserDefaults stores exactly one thing: a sentinel recording that the
// one-time default-on registration has been attempted. Without it, a user who
// deliberately turns launch-at-login off would be silently re-enrolled on the
// next launch.
enum LaunchAtLogin {
    // Set once, the first time `reconcile()` runs on an unmanaged install.
    private static let didApplyDefaultKey = "didApplyDefaultLoginItemRegistration"

    static var status: SMAppService.Status { SMAppService.mainApp.status }

    static var isEnabled: Bool { status == .enabled }

    // The login item is registered but macOS is waiting on the user to approve
    // it in System Settings. Registration succeeded — there is nothing to
    // retry, the user just has to say yes.
    static var requiresApproval: Bool { status == .requiresApproval }

    // Returns false if the registration change failed, so callers can leave
    // the UI reflecting reality rather than the requested state.
    @discardableResult
    static func setEnabled(_ enabled: Bool) -> Bool {
        do {
            if enabled {
                // register() on an already-registered app throws on some
                // macOS versions; treat the desired state as already met.
                guard status != .enabled else { return true }
                try SMAppService.mainApp.register()
            } else {
                guard status == .enabled || status == .requiresApproval else { return true }
                try SMAppService.mainApp.unregister()
            }
            log.info("launch-at-login set to \(enabled, privacy: .public) (status now \(String(describing: status), privacy: .public))")
            return true
        } catch {
            log.error("launch-at-login \(enabled ? "register" : "unregister", privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    static func openSystemSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    // Brings the real login-item state in line with policy. Called on launch
    // and again on every policy reload, so an MDM change to `launchAtLogin`
    // takes effect without the user relaunching — matching how every other
    // managed key behaves.
    //
    // Precedence: MDM > one-time default-on > whatever the user chose.
    static func reconcile() {
        if let managed = ManagedPreferences.launchAtLogin {
            if isEnabled != managed {
                log.info("enforcing managed launchAtLogin=\(managed, privacy: .public)")
                setEnabled(managed)
            }
            return
        }

        guard !UserDefaults.standard.bool(forKey: didApplyDefaultKey) else { return }

#if DEBUG
        // Never auto-register a debug build. SMAppService registers whatever
        // bundle calls it, so a build run from Xcode — or worse, the test host,
        // which boots the app and therefore reaches this code — would install a
        // login item pointing into DerivedData. That path gets wiped, leaving a
        // broken entry in System Settings › General › Login Items.
        //
        // Explicitly toggling the switch in Settings still works in a debug
        // build, so the mechanism stays testable; only the silent default is
        // suppressed. Release builds are unaffected.
        log.info("skipping default launch-at-login registration (DEBUG build)")
#else
        // Mark the default as applied whether or not registration succeeds —
        // this is a one-shot default, not a retry loop. The user can always
        // turn it on from Settings.
        UserDefaults.standard.set(true, forKey: didApplyDefaultKey)
        log.info("applying default launch-at-login registration (first run)")
        setEnabled(true)
#endif
    }
}
