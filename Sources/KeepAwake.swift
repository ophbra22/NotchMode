import AppKit
import Foundation
import IOKit.ps
import IOKit.pwr_mgt

/// "המק נשאר ער": blocks sleep, including with the lid closed and on battery
/// (pmset disablesleep), and turns itself off at low battery or when the app quits.
@MainActor
final class KeepAwake: ObservableObject {
    @Published private(set) var isOn = false
    @Published var message: String?
    /// When on, the first click only "arms" turning off; a second click within 3 s turns it off.
    @Published private(set) var offArmed = false
    private var armTimer: Timer?

    static let lowBattery = 10
    private var assertion: IOPMAssertionID = 0
    private var systemAssertion: IOPMAssertionID = 0
    private var hasAssertion = false
    private var batteryTimer: Timer?
    private var lowStrikes = 0
    private var screensAsleep = false

    init() {
        let disabled = Self.sleepDisabled()
        Self.log("launch: SleepDisabled=\(disabled) \(Self.batteryText())")
        if disabled {
            isOn = true
            takeAssertion()
            startWatch()
        }
        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                Self.log("SYSTEM WILL SLEEP — keepAwake=\(self?.isOn ?? false) SleepDisabled=\(Self.sleepDisabled()) \(Self.batteryText())")
            }
        }
        nc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                Self.log("system did wake — keepAwake=\(self?.isOn ?? false) SleepDisabled=\(Self.sleepDisabled()) \(Self.batteryText())")
                self?.verify()
            }
        }
        nc.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.screensAsleep = true
                Self.log("displays off (lid closed or display sleep) keepAwake=\(self?.isOn ?? false) SleepDisabled=\(Self.sleepDisabled()) \(Self.batteryText())")
            }
        }
        nc.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.screensAsleep = false
                Self.log("displays on keepAwake=\(self?.isOn ?? false) SleepDisabled=\(Self.sleepDisabled())")
            }
        }
    }

    func toggle() {
        if screensAsleep {
            Self.log("ignored click on cup while displays are off")
            return
        }
        Self.log("click on cup (was \(isOn ? "on" : "off"), armed=\(offArmed))")
        guard isOn else { turnOn(); return }
        if offArmed {
            disarm()
            turnOff(reason: nil, why: "double click")
        } else {
            offArmed = true
            armTimer?.invalidate()
            let t = Timer(timeInterval: 3, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.disarm() }
            }
            RunLoop.main.add(t, forMode: .common)
            armTimer = t
        }
    }

    private func disarm() {
        armTimer?.invalidate()
        armTimer = nil
        if offArmed { offArmed = false }
    }

    func turnOn() {
        message = nil
        if !Self.pmset(1) {
            guard Self.installSudoRule() else {
                message = "צריך לאשר את הסיסמה כדי שהמק יישאר ער גם עם מכסה סגור"
                return
            }
            guard Self.pmset(1) else {
                message = "ההפעלה נכשלה — נסה שוב"
                return
            }
        }
        takeAssertion()
        isOn = true
        startWatch()
        Self.log("ON  \(Self.batteryText())")
    }

    func turnOff(reason: String?, why: String) {
        Self.log("OFF why=\(why) \(Self.batteryText())")
        _ = Self.pmset(0)
        releaseAssertion()
        isOn = false
        batteryTimer?.invalidate()
        batteryTimer = nil
        message = reason
    }

    func shutdown() {
        if isOn { turnOff(reason: nil, why: "app quit") }
    }

    // MARK: internals

    private func takeAssertion() {
        guard !hasAssertion else { return }
        let r = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                                            IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                            "NotchMode keep awake" as CFString,
                                            &assertion)
        // Also blocks system sleep while on power (same as `caffeinate -s`).
        _ = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventSystemSleep as CFString,
                                        IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                        "NotchMode keep awake (system)" as CFString,
                                        &systemAssertion)
        hasAssertion = (r == kIOReturnSuccess)
    }

    private func releaseAssertion() {
        if hasAssertion {
            IOPMAssertionRelease(assertion)
            IOPMAssertionRelease(systemAssertion)
        }
        hasAssertion = false
    }

    /// Something (macOS, another app, a reboot) can switch `disablesleep` back off. Put it back.
    private func verify() {
        guard isOn else { return }
        if !Self.sleepDisabled() {
            Self.log("SleepDisabled was reset to 0 by something else — re-applying")
            if !Self.pmset(1) { Self.log("re-apply FAILED") }
        }
        takeAssertion()
    }

    private func startWatch() {
        batteryTimer?.invalidate()
        let t = Timer(timeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.checkBattery()
                self?.verify()
            }
        }
        RunLoop.main.add(t, forMode: .common)
        batteryTimer = t
        checkBattery()
    }

    private func checkBattery() {
        guard isOn, let b = Self.battery() else { return }
        let (pct, onBattery) = b
        // Readings can glitch while the lid closes; only trust two sane low readings in a row.
        if onBattery && pct >= 1 && pct <= Self.lowBattery {
            lowStrikes += 1
            Self.log("low battery reading \(pct)% (strike \(lowStrikes))")
            if lowStrikes >= 2 {
                lowStrikes = 0
                turnOff(reason: "הסוללה ירדה ל-\(pct)% — המק חזר לישון כרגיל", why: "low battery \(pct)%")
            }
        } else {
            lowStrikes = 0
        }
    }

    static let logURL = URL(fileURLWithPath: NSHomeDirectory() + "/Library/Logs/NotchMode.log")

    static func log(_ msg: String) {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let line = "\(f.string(from: Date()))  \(msg)\n"
        if let h = try? FileHandle(forWritingTo: logURL) {
            h.seekToEndOfFile()
            h.write(Data(line.utf8))
            try? h.close()
        } else {
            try? Data(line.utf8).write(to: logURL)
        }
    }

    static func batteryText() -> String {
        guard let b = battery() else { return "battery=?" }
        let (pct, onBattery) = b
        return "battery=\(pct)% \(onBattery ? "on-battery" : "on-power")"
    }

    static func pmset(_ v: Int) -> Bool {
        Shell.run("/usr/bin/sudo", ["-n", "/usr/bin/pmset", "-a", "disablesleep", "\(v)"]).0 == 0
    }

    static func sleepDisabled() -> Bool {
        let out = Shell.run("/usr/bin/pmset", ["-g"]).1
        return out.range(of: #"SleepDisabled\s+1"#, options: .regularExpression) != nil
    }

    /// One-time admin prompt: allows only `pmset -a disablesleep 0/1` without a password.
    static func installSudoRule() -> Bool {
        let user = NSUserName()
        let rule = "\(user) ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 0, /usr/bin/pmset -a disablesleep 1"
        let sh = "f=$(/usr/bin/mktemp) && /bin/echo '\(rule)' > \"$f\" && /usr/sbin/visudo -cf \"$f\" && /usr/sbin/chown root:wheel \"$f\" && /bin/chmod 0440 \"$f\" && /bin/mv \"$f\" /etc/sudoers.d/notchmode"
        let esc = sh.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let src = "do shell script \"\(esc)\" with prompt \"NotchMode צריך אישור חד-פעמי כדי להשאיר את המק ער גם כשהמכסה סגור.\" with administrator privileges"
        var err: NSDictionary?
        NSApp.activate(ignoringOtherApps: true)
        _ = NSAppleScript(source: src)?.executeAndReturnError(&err)
        return err == nil
    }

    static func battery() -> (Int, Bool)? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for ps in list {
            guard let d = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any],
                  let cap = d[kIOPSCurrentCapacityKey] as? Int,
                  let mx = d[kIOPSMaxCapacityKey] as? Int, mx > 0 else { continue }
            let onBattery = (d[kIOPSPowerSourceStateKey] as? String) == kIOPSBatteryPowerValue
            let pct = cap * 100 / mx
            guard (0...100).contains(pct) else { continue }
            return (pct, onBattery)
        }
        return nil
    }
}
