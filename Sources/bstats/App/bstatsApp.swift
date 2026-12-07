import SwiftUI
import ServiceManagement
import Combine

@main
struct BStatsApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        Settings {
            EmptyView()
        }
    }
}

class AppDelegate: NSObject, NSApplicationDelegate {
    var statusBarController: StatusBarController?
    let systemMonitor = SystemMonitor()
    let gpuMonitor = GPUMonitor()
    let mlxMonitor = MLXMonitor()
    let thermalMonitor = ThermalMonitor()
    let networkMonitor = NetworkMonitor()
    let batteryMonitor = BatteryMonitor()
    let bluetoothMonitor = BluetoothMonitor()
    let settingsManager = SettingsManager()
    let weatherService = WeatherService()
    private var settingsWindow: NSWindow?
    private var monitorAggregator: MonitorAggregator?
    private var cancellables = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Hide dock icon — menu bar only
        NSApp.setActivationPolicy(.accessory)

        // Register URL scheme handler for bstats://activate?session_id=xxx
        NSAppleEventManager.shared().setEventHandler(
            self,
            andSelector: #selector(handleURLEvent(_:withReply:)),
            forEventClass: AEEventClass(kInternetEventClass),
            andEventID: AEEventID(kAEGetURL)
        )

        let monitorAggregator = MonitorAggregator(
            system: systemMonitor,
            gpu: gpuMonitor,
            mlx: mlxMonitor,
            thermal: thermalMonitor,
            network: networkMonitor,
            battery: batteryMonitor,
            bluetooth: bluetoothMonitor
        )

        statusBarController = StatusBarController(
            aggregator: monitorAggregator,
            settings: settingsManager,
            weather: weatherService
        )

        self.monitorAggregator = monitorAggregator

        // Start RGB cycling timer if theme is set to RGB
        settingsManager.updateRGBTimer()
        monitorAggregator.startPolling(interval: settingsManager.updateInterval)
        weatherService.startMonitoring(settings: settingsManager)

        // Start fan controller (uses thermal monitor for temperature-based curves)
        FanController.shared.start(thermalMonitor: thermalMonitor)

        // Restart polling when update interval changes
        UserDefaults.standard.publisher(for: \.updateInterval)
            .dropFirst()
            .removeDuplicates()
            .sink { [weak monitorAggregator] interval in
                monitorAggregator?.startPolling(interval: interval)
            }
            .store(in: &cancellables)

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(openSettings),
            name: .openSettings,
            object: nil
        )
    }

    @objc func handleURLEvent(_ event: NSAppleEventDescriptor, withReply reply: NSAppleEventDescriptor) {
        let urlString = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.stringValue ?? "(nil)"
        NSLog("[bstats] URL event received: %@", urlString)

        guard let url = URL(string: urlString),
              url.scheme == "bstats" else {
            NSLog("[bstats] Not a bstats:// URL, ignoring")
            return
        }

        // bstats://open | close | toggle — show/hide the popover (bindable to a
        // keyboard shortcut via Shortcuts.app "Open URL")
        switch url.host {
        case "open":
            // Optional ?tab=<name>, e.g. bstats://open?tab=power
            if let tab = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "tab" })?.value {
                NotificationCenter.default.post(name: .selectPopoverTab, object: tab)
            }
            statusBarController?.showPopover(); return
        case "close":  statusBarController?.closePopover(); return
        case "toggle": statusBarController?.togglePopover(nil); return
        default: break
        }

        guard url.host == "activate",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let sessionId = components.queryItems?.first(where: { $0.name == "session_id" })?.value else {
            NSLog("[bstats] Missing activate host or session_id")
            return
        }

        NSLog("[bstats] Activating with session: %@", sessionId)
        LicenseManager.shared.activate(sessionId: sessionId)
    }

    @objc func openSettings() {
        // Close the popover so it doesn't interfere with the settings window
        statusBarController?.closePopover()

        if let window = settingsWindow, window.isVisible {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        // Every environment object a settings subview reads must be injected here —
        // CitySearchField reads WeatherService, and a missing one is a hard crash.
        let settingsView = SettingsView()
            .environmentObject(settingsManager)
            .environmentObject(weatherService)

        let hostingController = NSHostingController(rootView: settingsView)
        let window = NSWindow(contentViewController: hostingController)
        window.title = "bstats Settings"
        window.styleMask = [.titled, .closable]
        window.setContentSize(NSSize(width: 620, height: 580))
        window.center()
        window.isReleasedWhenClosed = false
        self.settingsWindow = window

        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

extension Notification.Name {
    static let openSettings = Notification.Name("openSettings")
    static let selectPopoverTab = Notification.Name("selectPopoverTab")
}

extension UserDefaults {
    @objc var updateInterval: TimeInterval {
        double(forKey: "updateInterval")
    }
}
