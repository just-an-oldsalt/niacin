import Testing
import Foundation
import IOKit.pwr_mgt
@testable import niacin

// Power assertions currently held by this process, as raw IOKit type strings
// (e.g. "PreventUserIdleSystemSleep").
//
// This deliberately uses IOPMCopyAssertionsByProcess rather than shelling out
// to `pmset -g assertions`: since v2.1 the app — and therefore the test host
// that loads it — runs inside the App Sandbox, which forbids spawning
// /usr/bin/pmset. The subprocess silently produced no output, which made the
// positive assertions here fail and, worse, made the negative ones pass
// vacuously.
@MainActor
func heldAssertionTypes() -> [String] {
    var byProcess: Unmanaged<CFDictionary>?
    guard IOPMCopyAssertionsByProcess(&byProcess) == kIOReturnSuccess,
          let dict = byProcess?.takeRetainedValue() as? [NSNumber: [[String: Any]]]
    else { return [] }

    let pid = NSNumber(value: ProcessInfo.processInfo.processIdentifier)
    return (dict[pid] ?? []).compactMap { $0[kIOPMAssertionTypeKey as String] as? String }
}

// MARK: - ActivationDuration

struct ActivationDurationTests {
    @Test func indefinite() {
        let d = ActivationDuration.indefinite
        #expect(d.seconds == nil)
        #expect(d.timeInterval == nil)
        #expect(d.displayTitle == "Indefinitely")
        #expect(d.id == -1)
    }

    @Test func minutesFactory() {
        #expect(ActivationDuration.minutes(1).seconds == 60)
        #expect(ActivationDuration.minutes(15).seconds == 900)
        #expect(ActivationDuration.minutes(0).seconds == 0)
    }

    @Test func hoursFactory() {
        #expect(ActivationDuration.hours(1).seconds == 3600)
        #expect(ActivationDuration.hours(2).seconds == 7200)
        #expect(ActivationDuration.hours(4).seconds == 14400)
    }

    @Test func displayTitleSingularVsPlural() {
        #expect(ActivationDuration.minutes(1).displayTitle == "1 minute")
        #expect(ActivationDuration.minutes(5).displayTitle == "5 minutes")
        #expect(ActivationDuration.hours(1).displayTitle == "1 hour")
        #expect(ActivationDuration.hours(2).displayTitle == "2 hours")
    }

    @Test func displayTitleMixed() {
        // 1h 30m, 2h 15m, etc. — verify the "Xh Ym" branch
        let ninety = ActivationDuration(seconds: 90 * 60)
        #expect(ninety.displayTitle == "1h 30m")

        let twoHoursFifteen = ActivationDuration(seconds: 2 * 3600 + 15 * 60)
        #expect(twoHoursFifteen.displayTitle == "2h 15m")
    }

    @Test func timeIntervalRoundTrip() {
        #expect(ActivationDuration.minutes(15).timeInterval == 900)
        #expect(ActivationDuration.hours(2).timeInterval == 7200)
        #expect(ActivationDuration.indefinite.timeInterval == nil)
    }

    @Test func identifiableDistinctness() {
        // Two finite durations with different seconds must have distinct ids,
        // and indefinite (nil) must not collide with a real duration.
        let a = ActivationDuration.minutes(5)
        let b = ActivationDuration.minutes(10)
        let inf = ActivationDuration.indefinite
        #expect(a.id != b.id)
        #expect(a.id != inf.id)
        #expect(b.id != inf.id)
    }
}

// MARK: - ManagedPreferences resolution

@MainActor
struct ManagedPreferencesTests {
    private static func makeTempDir() -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("niacin-tests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func write(_ contents: [String: Any], to url: URL) {
        (contents as NSDictionary).write(to: url, atomically: true)
    }

    private static func cleanup(_ dir: URL) {
        try? FileManager.default.removeItem(at: dir)
    }

    private static func withPaths(_ paths: [String], _ body: () -> Void) {
        let original = ManagedPreferences.pathsProvider
        defer { ManagedPreferences.pathsProvider = original }
        ManagedPreferences.pathsProvider = { paths }
        body()
    }

    @Test func readsBoolFromSystemWidePlist() {
        let dir = Self.makeTempDir()
        defer { Self.cleanup(dir) }
        let plist = dir.appendingPathComponent("system.plist")
        Self.write(["enabled": false, "allowIndefinite": true], to: plist)

        Self.withPaths([plist.path]) {
            #expect(ManagedPreferences.isEnabled == false)
            #expect(ManagedPreferences.allowIndefinite == true)
        }
    }

    @Test func defaultsApplyWhenKeyAbsent() {
        let dir = Self.makeTempDir()
        defer { Self.cleanup(dir) }
        let plist = dir.appendingPathComponent("empty.plist")
        Self.write([:], to: plist)

        Self.withPaths([plist.path]) {
            #expect(ManagedPreferences.isEnabled == true)
            #expect(ManagedPreferences.allowIndefinite == true)
            #expect(ManagedPreferences.allowUserToDisable == true)
            #expect(ManagedPreferences.disableQuit == false)
            #expect(ManagedPreferences.activateOnLaunch == nil)
            #expect(ManagedPreferences.maxDurationSeconds == nil)
            #expect(ManagedPreferences.allowedDurations == nil)
        }
    }

    @Test func perUserPlistTakesPrecedenceOverSystemWide() {
        let dir = Self.makeTempDir()
        defer { Self.cleanup(dir) }
        let user = dir.appendingPathComponent("user.plist")
        let system = dir.appendingPathComponent("system.plist")
        Self.write(["enabled": false], to: user)
        Self.write(["enabled": true], to: system)

        Self.withPaths([user.path, system.path]) {
            #expect(ManagedPreferences.isEnabled == false)
        }
    }

    @Test func systemWideUsedWhenPerUserMissing() {
        let dir = Self.makeTempDir()
        defer { Self.cleanup(dir) }
        let user = dir.appendingPathComponent("user.plist") // not created
        let system = dir.appendingPathComponent("system.plist")
        Self.write(["enabled": false], to: system)

        Self.withPaths([user.path, system.path]) {
            #expect(ManagedPreferences.isEnabled == false)
        }
    }

    @Test func intDecoding() {
        let dir = Self.makeTempDir()
        defer { Self.cleanup(dir) }
        let plist = dir.appendingPathComponent("p.plist")
        Self.write(["maxDurationSeconds": 14400], to: plist)

        Self.withPaths([plist.path]) {
            #expect(ManagedPreferences.maxDurationSeconds == 14400)
        }
    }

    @Test func boolEncodedAsNumberStillDecodes() {
        // Some MDMs encode booleans as integer 0/1 — the NSNumber.boolValue
        // path must still produce the correct answer.
        let dir = Self.makeTempDir()
        defer { Self.cleanup(dir) }
        let plist = dir.appendingPathComponent("p.plist")
        Self.write(["enabled": NSNumber(value: 0), "allowIndefinite": NSNumber(value: 1)], to: plist)

        Self.withPaths([plist.path]) {
            #expect(ManagedPreferences.isEnabled == false)
            #expect(ManagedPreferences.allowIndefinite == true)
        }
    }

    @Test func allowedDurationsArrayDecodes() {
        let dir = Self.makeTempDir()
        defer { Self.cleanup(dir) }
        let plist = dir.appendingPathComponent("p.plist")
        Self.write(["allowedDurations": [900, 1800, 3600]], to: plist)

        Self.withPaths([plist.path]) {
            #expect(ManagedPreferences.allowedDurations == [900, 1800, 3600])
        }
    }

    @Test func allowedDurationsEmptyArrayReturnsNil() {
        // An empty array is treated as "no override" rather than "no
        // durations allowed" — otherwise an MDM that ships an empty list
        // would lock the user out entirely.
        let dir = Self.makeTempDir()
        defer { Self.cleanup(dir) }
        let plist = dir.appendingPathComponent("p.plist")
        Self.write(["allowedDurations": [Int]()], to: plist)

        Self.withPaths([plist.path]) {
            #expect(ManagedPreferences.allowedDurations == nil)
        }
    }

    @Test func malformedPlistFallsBackToDefaults() {
        // Non-plist contents — NSDictionary(contentsOfFile:) returns nil and
        // managedValue should keep walking instead of crashing.
        let dir = Self.makeTempDir()
        defer { Self.cleanup(dir) }
        let plist = dir.appendingPathComponent("broken.plist")
        try? "not a plist".write(to: plist, atomically: true, encoding: .utf8)

        Self.withPaths([plist.path]) {
            #expect(ManagedPreferences.isEnabled == true)
            #expect(ManagedPreferences.maxDurationSeconds == nil)
        }
    }

    @Test func launchAtLoginIsNilUnlessManaged() {
        let dir = Self.makeTempDir()
        defer { Self.cleanup(dir) }
        let plist = dir.appendingPathComponent("p.plist")

        // Unset → nil, meaning user-controlled (and defaulted on at runtime).
        Self.write([:], to: plist)
        Self.withPaths([plist.path]) {
            #expect(ManagedPreferences.launchAtLogin == nil)
        }

        // Explicit false → IT forces the login item off fleet-wide.
        Self.write(["launchAtLogin": false], to: plist)
        Self.withPaths([plist.path]) {
            #expect(ManagedPreferences.launchAtLogin == false)
        }

        // Explicit true → IT forces it on and the toggle locks.
        Self.write(["launchAtLogin": true], to: plist)
        Self.withPaths([plist.path]) {
            #expect(ManagedPreferences.launchAtLogin == true)
        }
    }

    @Test func launchActivationSecondsIsNilUnlessManaged() {
        let dir = Self.makeTempDir()
        defer { Self.cleanup(dir) }
        let plist = dir.appendingPathComponent("p.plist")

        Self.write([:], to: plist)
        Self.withPaths([plist.path]) {
            #expect(ManagedPreferences.launchActivationSeconds == nil)
        }

        Self.write(["launchActivationSeconds": 1800], to: plist)
        Self.withPaths([plist.path]) {
            #expect(ManagedPreferences.launchActivationSeconds == 1800)
        }

        // 0 is the documented spelling of "indefinite".
        Self.write(["launchActivationSeconds": 0], to: plist)
        Self.withPaths([plist.path]) {
            #expect(ManagedPreferences.launchActivationSeconds == 0)
        }
    }

    @Test func isManagedReportsWhetherKeyIsInPlist() {
        let dir = Self.makeTempDir()
        defer { Self.cleanup(dir) }
        let plist = dir.appendingPathComponent("p.plist")
        Self.write(["enabled": true], to: plist)

        Self.withPaths([plist.path]) {
            #expect(ManagedPreferences.isManaged(key: "enabled") == true)
            #expect(ManagedPreferences.isManaged(key: "allowDisplaySleep") == false)
        }
    }
}

// MARK: - SleepPreventer (IOKit-backed engine)

@MainActor
@Suite(.serialized)
struct SleepPreventerTests {
    private static func assertionTypesForThisProcess() -> [String] {
        heldAssertionTypes()
    }

    @Test func indefiniteFullAwakeHoldsBothAssertions() {
        let preventer = SleepPreventer()
        preventer.activate(duration: nil, allowDisplaySleep: false)
        defer { preventer.deactivate() }

        #expect(preventer.isActive)
        #expect(preventer.activeUntil == nil)
        #expect(preventer.isAllowingDisplaySleep == false)

        let held = Self.assertionTypesForThisProcess()
        #expect(held.contains("PreventUserIdleSystemSleep"))
        #expect(held.contains("PreventUserIdleDisplaySleep"))
    }

    @Test func allowDisplaySleepHoldsSystemAssertionOnly() {
        let preventer = SleepPreventer()
        preventer.activate(duration: nil, allowDisplaySleep: true)
        defer { preventer.deactivate() }

        #expect(preventer.isActive)
        #expect(preventer.isAllowingDisplaySleep == true)

        let held = Self.assertionTypesForThisProcess()
        #expect(held.contains("PreventUserIdleSystemSleep"))
        // Display assertion explicitly NOT held in this mode.
        #expect(!held.contains("PreventUserIdleDisplaySleep"))
    }

    @Test func deactivateReleasesAssertions() {
        let preventer = SleepPreventer()
        preventer.activate(duration: nil, allowDisplaySleep: false)
        preventer.deactivate()

        #expect(preventer.isActive == false)
        #expect(preventer.activeUntil == nil)
        #expect(preventer.isAllowingDisplaySleep == false)

        let held = Self.assertionTypesForThisProcess()
        // Both Niacin assertions should be gone after deactivate.
        #expect(!held.contains("PreventUserIdleSystemSleep"))
        #expect(!held.contains("PreventUserIdleDisplaySleep"))
    }

    @Test func timedActivationSetsActiveUntilWithinTolerance() {
        let preventer = SleepPreventer()
        let before = Date()
        preventer.activate(duration: 60, allowDisplaySleep: false)
        defer { preventer.deactivate() }

        #expect(preventer.activeUntil != nil)
        if let until = preventer.activeUntil {
            let delta = until.timeIntervalSince(before)
            #expect(delta >= 59 && delta <= 61)
        }
    }

    @Test func reactivateReplacesPriorAssertions() {
        // Calling activate twice should release the old assertions before
        // creating new ones — no leaks across reactivation.
        let preventer = SleepPreventer()
        preventer.activate(duration: nil, allowDisplaySleep: false)
        preventer.activate(duration: nil, allowDisplaySleep: true)
        defer { preventer.deactivate() }

        #expect(preventer.isAllowingDisplaySleep == true)

        let held = Self.assertionTypesForThisProcess()
        // Should be exactly one PreventUserIdleSystemSleep entry held by us,
        // not two stacked ones from leaked activation.
        let systemCount = held.filter { $0 == "PreventUserIdleSystemSleep" }.count
        #expect(systemCount == 1)
    }
}

// MARK: - AppState.availableDurations filtering

@MainActor
struct AvailableDurationsTests {
    private static func withPolicy(_ policy: [String: Any], _ body: () -> Void) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("niacin-tests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let plist = dir.appendingPathComponent("p.plist")
        (policy as NSDictionary).write(to: plist, atomically: true)

        let original = ManagedPreferences.pathsProvider
        defer { ManagedPreferences.pathsProvider = original }
        ManagedPreferences.pathsProvider = { [plist.path] }

        body()
    }

    // availableDurations only depends on ManagedPreferences statics, so the
    // shared AppState's session state doesn't affect these assertions.

    @Test func defaultListWhenNoPolicy() {
        Self.withPolicy([:]) {
            let durations = AppState.shared.availableDurations
            // indefinite + 5/10/15/30 min + 1h + 2h
            #expect(durations.count == 7)
            #expect(durations.first?.seconds == nil)            // indefinite leads
            #expect(durations.contains { $0.seconds == 300 })   // 5 min
            #expect(durations.contains { $0.seconds == 7200 })  // 2 hr
        }
    }

    @Test func allowedDurationsOverridesDefault() {
        Self.withPolicy(["allowedDurations": [900, 1800], "allowIndefinite": false]) {
            let durations = AppState.shared.availableDurations
            #expect(durations.count == 2)
            #expect(durations.map(\.seconds) == [900, 1800])
        }
    }

    @Test func maxDurationFiltersLongerOptions() {
        Self.withPolicy(["maxDurationSeconds": 1800]) {
            let durations = AppState.shared.availableDurations
            for d in durations {
                if let s = d.seconds {
                    #expect(s <= 1800)
                }
            }
            #expect(durations.contains { $0.seconds == nil })   // indefinite kept (allowIndefinite default true)
            #expect(durations.contains { $0.seconds == 1800 })
            #expect(!durations.contains { $0.seconds == 3600 })
        }
    }

    @Test func disallowIndefiniteRemovesIt() {
        Self.withPolicy(["allowIndefinite": false]) {
            let durations = AppState.shared.availableDurations
            #expect(!durations.contains { $0.seconds == nil })
            #expect(durations.allSatisfy { $0.seconds != nil })
        }
    }

    @Test func maxDurationAlsoBlocksIndefiniteWhenIndefiniteDisallowed() {
        Self.withPolicy(["maxDurationSeconds": 1800, "allowIndefinite": false]) {
            let durations = AppState.shared.availableDurations
            #expect(!durations.contains { $0.seconds == nil })
            #expect(durations.allSatisfy { ($0.seconds ?? Int.max) <= 1800 })
        }
    }

    @Test func allowedDurationsCombinedWithMaxDuration() {
        // Policy declares a fixed list, but maxDurationSeconds still trims
        // longer items — defence in depth when the two keys disagree.
        Self.withPolicy([
            "allowedDurations": [900, 3600, 14400],
            "maxDurationSeconds": 3600,
        ]) {
            let durations = AppState.shared.availableDurations
            #expect(durations.map(\.seconds) == [900, 3600])
        }
    }

    @Test func tinyMaxLeavesEmptyListIfIndefiniteDisallowed() {
        // maxDurationSeconds smaller than the smallest preset and indefinite
        // forbidden → no options. The UI surfaces "No durations available".
        Self.withPolicy([
            "maxDurationSeconds": 60,
            "allowIndefinite": false,
        ]) {
            let durations = AppState.shared.availableDurations
            #expect(durations.isEmpty)
        }
    }
}

// MARK: - AppState integration with the sleep-prevention engine
//
// SleepPreventerTests above proves the engine works. These prove the app's
// glue around it works — activate goes through the right gates, deactivate
// respects policy, and reloadPolicy auto-deactivates only when the new
// policy is genuinely incompatible. Serialized because they share the
// AppState.shared singleton and mutate kernel power assertions.

@MainActor
@Suite(.serialized)
struct AppStateIntegrationTests {
    private static func withPolicy(_ policy: [String: Any], _ body: () -> Void) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("niacin-tests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let plist = dir.appendingPathComponent("p.plist")
        (policy as NSDictionary).write(to: plist, atomically: true)

        let original = ManagedPreferences.pathsProvider
        defer { ManagedPreferences.pathsProvider = original }
        ManagedPreferences.pathsProvider = { [plist.path] }

        body()
    }

    private static func holdsNiacinSystemAssertion() -> Bool {
        heldAssertionTypes().contains("PreventUserIdleSystemSleep")
    }

    // Belt-and-braces: every test in this suite leaves AppState clean for
    // the next test, even on failure.
    private static func reset() {
        AppState.shared.preventer.deactivate()
    }

    @Test func activateThroughAppStateHoldsAssertion() {
        defer { Self.reset() }
        Self.withPolicy([:]) {
            let app = AppState.shared
            app.activate(duration: .minutes(5))

            #expect(app.preventer.isActive)
            #expect(Self.holdsNiacinSystemAssertion())
        }
    }

    @Test func launchActivationDurationFallsBackWhenPolicyForbidsThePick() {
        defer { Self.reset() }

        // Unmanaged and unset → first available duration (indefinite).
        Self.withPolicy([:]) {
            #expect(AppState.shared.launchActivationDuration == .indefinite)
        }

        // Managed value that policy still permits is honoured.
        Self.withPolicy(["launchActivationSeconds": 1800]) {
            #expect(AppState.shared.launchActivationDuration == .minutes(30))
        }

        // Managed value exceeding maxDurationSeconds degrades to a permitted
        // option rather than silently overrunning the cap.
        Self.withPolicy([
            "launchActivationSeconds": 7200,
            "maxDurationSeconds": 900,
            "allowIndefinite": false,
        ]) {
            let resolved = AppState.shared.launchActivationDuration
            #expect(resolved != nil)
            if let secs = resolved?.seconds {
                #expect(secs <= 900)
            } else {
                Issue.record("expected a finite duration when allowIndefinite is false")
            }
        }
    }

    // The Settings picker tags its options with `availableDurations`, so the
    // resolved value must always be one of them — otherwise SwiftUI has no
    // matching tag and renders a blank selection.
    @Test func launchActivationDurationIsAlwaysOneOfTheOfferedOptions() {
        defer { Self.reset() }

        let policies: [[String: Any]] = [
            [:],
            ["launchActivationSeconds": 0, "allowIndefinite": false],
            ["launchActivationSeconds": 7200, "maxDurationSeconds": 900],
            ["launchActivationSeconds": 1800, "allowedDurations": [300, 600]],
        ]

        for policy in policies {
            Self.withPolicy(policy) {
                let app = AppState.shared
                guard let resolved = app.launchActivationDuration else {
                    #expect(app.availableDurations.isEmpty)
                    return
                }
                #expect(app.availableDurations.contains(resolved))
            }
        }
    }

    @Test func userDeactivateIsBlockedWhenPolicyForbidsIt() {
        defer { Self.reset() }
        Self.withPolicy(["allowUserToDisable": false]) {
            let app = AppState.shared
            app.activate(duration: .minutes(5))
            #expect(app.preventer.isActive)

            app.deactivate()
            #expect(app.preventer.isActive,
                    "deactivate must be a no-op when allowUserToDisable=false")
        }
    }

    @Test func activateBlockedWhenPolicyDisablesApp() {
        defer { Self.reset() }
        Self.withPolicy(["enabled": false]) {
            let app = AppState.shared
            app.activate(duration: .minutes(5))
            #expect(app.preventer.isActive == false,
                    "activate must be a no-op when enabled=false")
        }
    }

    @Test func reloadPolicyDeactivatesWhenAppBecomesDisabled() {
        defer { Self.reset() }
        let app = AppState.shared

        Self.withPolicy([:]) {
            app.activate(duration: .minutes(5))
            #expect(app.preventer.isActive)
        }

        Self.withPolicy(["enabled": false]) {
            app.reloadPolicy()
            #expect(app.preventer.isActive == false,
                    "reloadPolicy must deactivate when policy flips isEnabled=false")
        }
    }

    @Test func reloadPolicyLeavesCompatibleSessionRunning() {
        defer { Self.reset() }
        let app = AppState.shared

        Self.withPolicy([:]) {
            app.activate(duration: .minutes(5))
            #expect(app.preventer.isActive)
        }

        // Push a policy that doesn't conflict with the running 5-minute session.
        Self.withPolicy(["maxDurationSeconds": 3600]) {
            app.reloadPolicy()
            #expect(app.preventer.isActive,
                    "compatible policy changes must not interrupt a running session")
        }
    }

    @Test func reloadPolicyDeactivatesWhenSessionExceedsNewMax() {
        defer { Self.reset() }
        let app = AppState.shared

        Self.withPolicy([:]) {
            // Hour-long session.
            app.activate(duration: .hours(1))
            #expect(app.preventer.isActive)
        }

        // New policy: 1-minute max. The current session exceeds that.
        Self.withPolicy(["maxDurationSeconds": 60]) {
            app.reloadPolicy()
            #expect(app.preventer.isActive == false,
                    "reloadPolicy must deactivate when session exceeds new maxDurationSeconds")
        }
    }
}
