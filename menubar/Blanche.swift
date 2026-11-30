import AppKit
import UserNotifications

@main
enum BlancheMain {
    static func main() {
        let statusApp = StatusApp()
        if CommandLine.arguments.contains("--dump") {
            FileHandle.standardOutput.write(Data(Snapshot.collect().menuText.utf8))
            exit(0)
        }
        let app = NSApplication.shared
        let showingAbout = CommandLine.arguments.contains("--about")
        app.setActivationPolicy(showingAbout ? .regular : .accessory)
        app.delegate = statusApp
        if showingAbout {
            DispatchQueue.main.async { statusApp.showAbout() }
        }
        app.run()
    }
}

final class StatusApp: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private static let monochromeKey = "monochromeMenuBarIcon"
    private var monochrome = UserDefaults.standard.bool(forKey: StatusApp.monochromeKey)
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private var timer: Timer?
    private var snapshot = Snapshot.empty
    private var refreshing = false
    private var busy = false
    private var alarm = KillSwitchAlarm()
    private var unreadDrop = false
    private var dropMessage: String?
    private var aboutWindow: NSWindow?
    private static var notifier: Process?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.getNotificationSettings { settings in
            guard settings.authorizationStatus == .notDetermined else { return }
            DispatchQueue.main.async {
                NSApp.activate(ignoringOtherApps: true)
                center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
            }
        }
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        item.button?.imagePosition = .imageLeading
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            self?.refresh()
        }
    }

    func menuWillOpen(_ menu: NSMenu) {
        rebuild(menu)
        if unreadDrop {
            unreadDrop = false
            applyIcon()
        }
        refresh()
    }

    func menuDidClose(_ menu: NSMenu) {
        dropMessage = nil
    }

    private func refresh() {
        guard !refreshing else { return }
        refreshing = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let snapshot = Snapshot.collect()
            DispatchQueue.main.async {
                guard let self else { return }
                self.snapshot = snapshot
                self.considerAlarm(snapshot)
                self.applyIcon()
                if let menu = self.item.menu, menu.highlightedItem != nil || menu.items.isEmpty {
                    self.rebuild(menu)
                }
                self.refreshing = false
            }
        }
    }

    private func applyIcon() {
        let armed = snapshot.filterRunning
        let image = badge(
            connected: snapshot.connected,
            leaking: !snapshot.bypassPeers.isEmpty,
            bordered: armed,
            country: snapshot.barCountry,
            alert: unreadDrop
        )
        item.length = image.size.width
        item.button?.image = image
        item.button?.imagePosition = .imageOnly
        item.button?.imageScaling = .scaleNone
        item.button?.title = ""
        item.button?.attributedTitle = NSAttributedString()
        item.button?.setAccessibilityLabel("Blanche")
        if let dropMessage {
            item.button?.toolTip = dropMessage + "\n" + snapshot.menuText
        } else {
            item.button?.toolTip = snapshot.menuText
        }
    }

    private func rebuild(_ menu: NSMenu) {
        menu.removeAllItems()
        if let dropMessage {
            let note = NSMenuItem(title: dropMessage, action: #selector(ignore), keyEquivalent: "")
            note.target = self
            note.attributedTitle = NSAttributedString(
                string: dropMessage,
                attributes: [
                    .foregroundColor: NSColor.systemRed,
                    .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
                ]
            )
            menu.addItem(note)
            menu.addItem(.separator())
        }
        let toggle = NSMenuItem(
            title: busy ? "Kill switch…" : "Kill switch",
            action: #selector(toggleFilter),
            keyEquivalent: ""
        )
        toggle.target = self
        toggle.state = snapshot.filterRunning ? .on : .off
        toggle.isEnabled = !busy
        menu.addItem(toggle)
        let setVPN = NSMenuItem(title: "Set VPN", action: #selector(runSetVPN), keyEquivalent: "")
        setVPN.target = self
        menu.addItem(setVPN)
        menu.addItem(.separator())
        for row in snapshot.rows {
            if row == "-" {
                menu.addItem(.separator())
                continue
            }
            let entry = NSMenuItem(title: row, action: #selector(ignore), keyEquivalent: "")
            entry.target = self
            menu.addItem(entry)
        }
        menu.addItem(.separator())
        let copy = NSMenuItem(title: "Скопировать IP сервера", action: #selector(copyServer), keyEquivalent: "c")
        copy.target = self
        copy.isEnabled = snapshot.primaryServer != nil
        menu.addItem(copy)
        let update = NSMenuItem(title: "Обновить", action: #selector(updateNow), keyEquivalent: "r")
        update.target = self
        menu.addItem(update)
        let appearance = NSMenuItem(title: "Монохромный значок", action: #selector(toggleMonochrome), keyEquivalent: "")
        appearance.target = self
        appearance.state = monochrome ? .on : .off
        menu.addItem(appearance)
        let about = NSMenuItem(title: "О приложении", action: #selector(showAbout), keyEquivalent: "")
        about.target = self
        menu.addItem(about)
        let quit = NSMenuItem(title: "Завершить", action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
    }

    @objc private func ignore() {}

    @objc private func toggleMonochrome(_ sender: NSMenuItem) {
        monochrome.toggle()
        UserDefaults.standard.set(monochrome, forKey: Self.monochromeKey)
        sender.state = monochrome ? .on : .off
        applyIcon()
        aboutWindow?.contentView = aboutContent()
    }

    @objc func showAbout() {
        NSApp.activate(ignoringOtherApps: true)
        if aboutWindow == nil {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 480, height: 560),
                styleMask: [.titled, .closable],
                backing: .buffered,
                defer: false
            )
            window.title = "Blanche"
            window.isReleasedWhenClosed = false
            window.contentView = aboutContent()
            window.setContentSize(NSSize(width: 500, height: 640))
            window.center()
            aboutWindow = window
        }
        aboutWindow?.makeKeyAndOrderFront(nil)
    }

    private func aboutContent() -> NSView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false

        stack.addArrangedSubview(aboutHeading("Blanche"))
        stack.addArrangedSubview(aboutText("Значок в строке меню следит за BlancVPN и kill switch."))
        stack.addArrangedSubview(aboutHeading("Значки в строке меню"))
        stack.addArrangedSubview(aboutRow(
            badge(connected: true, leaking: false, bordered: false, country: "Великобритания", alert: false),
            "\(monochrome ? "Сплошной" : "Зелёный") щит — VPN подключён, соединений мимо туннеля нет. Справа указана страна выхода. Щит без рамки означает, что kill switch выключен."
        ))
        stack.addArrangedSubview(aboutRow(
            badge(connected: true, leaking: false, bordered: true, country: "Великобритания", alert: false),
            "Рамка вокруг значка — kill switch включён."
        ))
        stack.addArrangedSubview(aboutRow(
            badge(connected: true, leaking: true, bordered: true, country: "Великобритания", alert: false),
            monochrome
                ? "Щит с восклицательным знаком — у BlancVPN есть соединения мимо туннеля."
                : "Оранжевый щит — у BlancVPN есть соединения мимо туннеля."
        ))
        stack.addArrangedSubview(aboutRow(
            badge(connected: false, leaking: false, bordered: true, country: "", alert: false),
            "Перечёркнутый щит — VPN отключён. Страна в этот момент не показывается."
        ))
        stack.addArrangedSubview(aboutRow(
            badge(connected: true, leaking: false, bordered: true, country: "Великобритания", alert: true),
            "Точка на щите — VPN отключался и kill switch закрывал интернет. Точка остаётся, пока вы не откроете меню, даже если баннер спрятал режим «Не беспокоить»."
        ))

        stack.addArrangedSubview(aboutHeading("Строки меню"))
        stack.addArrangedSubview(aboutText(
            "Галочка у Kill switch означает, что фильтр сейчас включён. Set VPN запускает вашу команду включения VPN. «Сервер» — адрес входа в туннель. «Страна» — страна выхода. «Мимо туннеля» — прямые соединения самого Blanc; одно такое соединение не открывает весь интернет. «Разрешено» — адреса, которые kill switch пропускает, обычно только сервер туннеля. Строка об обрыве вверху меню — то же событие, что и точка."
        ))

        let container = NSView()
        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: container.topAnchor),
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor),
        ])
        return container
    }

    private func aboutHeading(_ title: String) -> NSTextField {
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 15, weight: .semibold)
        return label
    }

    private func aboutText(_ text: String) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: 13)
        label.preferredMaxLayoutWidth = 440
        return label
    }

    private func aboutRow(_ image: NSImage, _ text: String) -> NSView {
        let icon = NSImageView(image: image)
        icon.imageScaling = .scaleNone
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.setContentHuggingPriority(.required, for: .horizontal)
        icon.setContentCompressionResistancePriority(.required, for: .horizontal)
        icon.widthAnchor.constraint(equalToConstant: image.size.width).isActive = true
        icon.heightAnchor.constraint(equalToConstant: max(image.size.height, 22)).isActive = true

        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: 13)
        label.preferredMaxLayoutWidth = 300
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let row = NSStackView(views: [icon, label])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 12
        return row
    }

    @objc private func runSetVPN() {
        let app = (NSHomeDirectory() as NSString).appendingPathComponent("Applications/Set VPN.app")
        if FileManager.default.fileExists(atPath: app) {
            NSWorkspace.shared.open(URL(fileURLWithPath: app))
            return
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
        process.arguments = ["run", "Set VPN"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
    }

    private func considerAlarm(_ snapshot: Snapshot) {
        let step = alarm.next(connected: snapshot.connected, filterRunning: snapshot.filterRunning, now: Date())
        alarm = step.state
        if step.notify {
            unreadDrop = true
            dropMessage = "VPN отключался. Kill switch закрыл интернет."
            Self.notifyVPNDropped()
        }
    }

    private static func notifyVPNDropped() {
        let content = UNMutableNotificationContent()
        content.title = "VPN отключился"
        content.body = "Kill switch закрыл интернет."
        content.sound = .default
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            let allowed = settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional
            if allowed {
                center.add(request)
                return
            }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = [
                "-e",
                "display notification \"Kill switch закрыл интернет.\" with title \"VPN отключился\" sound name \"Sosumi\"",
            ]
            notifier = process
            try? process.run()
        }
    }

    @objc private func toggleFilter() {
        guard !busy else { return }
        busy = true
        let turningOn = !snapshot.filterRunning
        if let menu = item.menu { rebuild(menu) }
        NSApp.activate(ignoringOtherApps: true)
        let script = controlScriptPath
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Self.runPrivileged(script: script, action: turningOn ? "on" : "off")
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                if let message = result {
                    self.present(message)
                }
                self.refresh()
                if let menu = self.item.menu { self.rebuild(menu) }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    self.refresh()
                }
            }
        }
    }

    private var controlScriptPath: String {
        (NSHomeDirectory() as NSString).appendingPathComponent(
            "blanche/control.sh"
        )
    }

    private func present(_ message: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Kill switch"
        alert.informativeText = message
        alert.runModal()
    }

    private static func runPrivileged(script: String, action: String) -> String? {
        let source = """
        do shell script "/bin/bash " & quoted form of "\(script)" & " \(action)" with administrator privileges
        """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", source]
        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        do {
            try process.run()
        } catch {
            return error.localizedDescription
        }
        process.waitUntilExit()
        let err = String(data: errors.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        if process.terminationStatus == 0 { return nil }
        if err.contains("User canceled") || err.contains("-128") { return nil }
        let text = err.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? "Не удалось переключить kill switch." : text
    }

    @objc private func copyServer() {
        guard let ip = snapshot.primaryServer else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(ip, forType: .string)
    }

    @objc private func updateNow() {
        refresh()
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }

    private func badge(connected: Bool, leaking: Bool, bordered: Bool, country: String, alert: Bool) -> NSImage {
        let monochrome = self.monochrome
        let statusColor: NSColor = connected ? (leaking ? .systemOrange : .systemGreen) : .systemRed
        let color: NSColor = monochrome ? .black : statusColor
        let connectedSymbol = monochrome && leaking ? "exclamationmark.shield" : "shield.fill"
        let symbolName = connected ? connectedSymbol : "shield.slash.fill"
        let config = NSImage.SymbolConfiguration(pointSize: bordered ? 11 : 13, weight: .medium)
            .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
        let symbol = NSImage(systemSymbolName: symbolName, accessibilityDescription: "VPN")?
            .withSymbolConfiguration(config)
        let caption = country.isEmpty ? nil : NSAttributedString(
            string: country,
            attributes: [
                .font: NSFont.systemFont(ofSize: 12, weight: .medium),
                .foregroundColor: color,
            ]
        )
        let symbolWidth = symbol?.size.width ?? 14
        let textWidth = caption?.size().width ?? 0
        let gap: CGFloat = caption == nil ? 0 : 4
        let padX: CGFloat = bordered ? 8 : 1
        let width = ceil(padX * 2 + symbolWidth + gap + textWidth)
        let image = NSImage(size: NSSize(width: max(width, 16), height: 18), flipped: false) { rect in
            if bordered {
                let box = rect.insetBy(dx: 0.5, dy: 1.5)
                let path = NSBezierPath(roundedRect: box, xRadius: 5, yRadius: 5)
                (monochrome ? NSColor.black : .systemGreen).setStroke()
                path.lineWidth = 1
                path.stroke()
            }
            var x = padX
            if let symbol {
                let origin = NSPoint(x: x, y: (rect.height - symbol.size.height) / 2)
                symbol.draw(at: origin, from: .zero, operation: .sourceOver, fraction: 1)
                x += symbol.size.width + gap
            }
            if let caption {
                // Optically center the visible letters within the frame.
                let origin = NSPoint(x: x, y: (rect.height - caption.size().height) / 2 + 1)
                caption.draw(at: origin)
            }
            if alert {
                let diameter: CGFloat = 7
                let badge = NSRect(
                    x: padX + symbolWidth - diameter * 0.45,
                    y: rect.height - diameter - 1.5,
                    width: diameter,
                    height: diameter
                )
                let halo = NSBezierPath(ovalIn: badge.insetBy(dx: -1.3, dy: -1.3))
                if monochrome {
                    NSGraphicsContext.saveGraphicsState()
                    halo.addClip()
                    halo.bounds.fill(using: .clear)
                    NSGraphicsContext.restoreGraphicsState()
                } else {
                    NSColor.white.setFill()
                    halo.fill()
                }
                (monochrome ? NSColor.black : .systemRed).setFill()
                NSBezierPath(ovalIn: badge).fill()
            }
            return true
        }
        image.isTemplate = monochrome
        return image
    }
}

extension StatusApp: UNUserNotificationCenterDelegate {
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }
}

struct Snapshot {
    var connected = false
    var route = ""
    var tunnelInterface = ""
    var tunnelAddress = ""
    var dns: [String] = []
    var peers: [Peer] = []
    var filterInstalled = false
    var filterRunning = false
    var filterAllows: [String] = []
    var countryName = ""
    var countryCode = ""

    static let empty = Snapshot()

    typealias Peer = StatusLogic.Peer

    var tunnelPeers: [Peer] {
        StatusLogic.tunnelPeers(peers)
    }

    var bypassPeers: [Peer] {
        StatusLogic.bypassPeers(peers)
    }

    var primaryServer: String? {
        tunnelPeers.max { $0.count < $1.count }?.ip ?? peers.max { $0.count < $1.count }?.ip
    }

    var barCountry: String {
        StatusLogic.barCountry(connected: connected, name: countryName)
    }

    var rows: [String] {
        var lines: [String] = []
        lines.append(connected ? "BlancVPN: подключён" : "BlancVPN: отключён")
        if !route.isEmpty { lines.append("Маршрут: \(route)") }
        if !tunnelInterface.isEmpty || !tunnelAddress.isEmpty {
            lines.append("Туннель: \(tunnelInterface) \(tunnelAddress)".trimmingCharacters(in: .whitespaces))
        }
        if !dns.isEmpty { lines.append("DNS: \(dns.joined(separator: ", "))") }
        lines.append("-")
        if let server = tunnelPeers.max(by: { $0.count < $1.count }) {
            lines.append("Сервер: \(server.ip)")
            if !countryName.isEmpty { lines.append("Страна: \(countryName)") }
            lines.append("Соединений: \(server.count)")
        } else if let server = primaryServer {
            lines.append("Сервер не подтверждён: \(server)")
        } else {
            lines.append("Сервер: не виден")
        }
        if bypassPeers.isEmpty {
            lines.append("Мимо туннеля: нет")
        } else {
            lines.append("Мимо туннеля:")
            for peer in bypassPeers.sorted(by: { $0.count > $1.count }) {
                lines.append("    \(peer.ip)  ·  \(peer.count)")
            }
        }
        let dialing = peers.filter(\.starting)
        if !dialing.isEmpty {
            lines.append("Новое подключение: \(dialing.map(\.ip).joined(separator: ", "))")
        }
        lines.append("-")
        if !filterInstalled {
            lines.append("Kill switch: не установлен")
        } else if filterRunning {
            let allow = filterAllows.isEmpty ? "правила ещё пустые" : filterAllows.joined(separator: ", ")
            lines.append("Kill switch: работает")
            lines.append("Разрешено: \(allow)")
        } else {
            lines.append("Kill switch: установлен, не запущен")
        }
        return lines
    }

    var menuText: String {
        rows.filter { $0 != "-" }.joined(separator: "\n")
    }

    static func collect() -> Snapshot {
        var snapshot = Snapshot()
        let status = shell("/usr/sbin/scutil", "--nc", "status", "BlancVPN")
        snapshot.connected = StatusLogic.isConnected(status)
        snapshot.tunnelInterface = StatusLogic.value(after: "InterfaceName :", in: status)
        snapshot.tunnelAddress = StatusLogic.firstAddress(in: status)
        snapshot.dns = StatusLogic.dnsServers(in: status)

        let route = shell("/sbin/route", "-n", "get", "default")
        snapshot.route = StatusLogic.routeInterface(route)

        if let pid = shell("/usr/bin/pgrep", "-f", "VPNNetworkExtension.app")
            .split(separator: "\n")
            .first
            .map(String.init)
        {
            snapshot.peers = peers(pid: pid)
        }
        if snapshot.connected {
            if let known = CountryDirectory.shown() {
                snapshot.countryName = known.name
                snapshot.countryCode = known.code
            }
            CountryDirectory.refreshIfStale()
        }

        snapshot.filterInstalled = FileManager.default.fileExists(
            atPath: "/Library/LaunchDaemons/dev.blanc.killswitch.plist"
        )
        let running = shell("/usr/bin/pgrep", "-f", "blanc-killswitch.py")
        snapshot.filterRunning = !running.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        snapshot.filterAllows = allowedIPs(at: "/etc/pf.anchors/blanc-killswitch")
        if snapshot.filterAllows.isEmpty {
            snapshot.filterAllows = allowedIPs(at: "/var/db/blanc-killswitch/servers")
        }
        return snapshot
    }

    private static func peers(pid: String) -> [Peer] {
        StatusLogic.peers(fromLsof: shell("/usr/sbin/lsof", "-nP", "-a", "-p", pid, "-iTCP"))
    }

    private static func allowedIPs(at path: String) -> [String] {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return [] }
        return StatusLogic.allowedIPs(in: text, serversFile: path.hasSuffix("/servers"))
    }

    private static func shell(_ arguments: String...) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: arguments[0])
        process.arguments = Array(arguments.dropFirst())
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return ""
        }
        let deadline = Date().addingTimeInterval(arguments[0].hasSuffix("lsof") ? 2 : 3)
        while process.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        if process.isRunning {
            process.terminate()
            Thread.sleep(forTimeInterval: 0.2)
            if process.isRunning {
                kill(process.processIdentifier, SIGKILL)
            }
        }
        process.waitUntilExit()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        return String(data: data, encoding: .utf8) ?? ""
    }
}

enum CountryDirectory {
    struct Place {
        var name: String
        var code: String
    }

    private static let lock = NSLock()
    private static var shownPlace: Place? = load()
    private static var fetchedAt = Date.distantPast
    private static var pending = false

    private static func storeURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("blanc-killswitch", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base.appendingPathComponent("exit-country.json")
    }

    static func shown() -> Place? {
        lock.lock()
        defer { lock.unlock() }
        return shownPlace
    }

    static func refreshIfStale() {
        lock.lock()
        let fresh = shownPlace != nil && Date().timeIntervalSince(fetchedAt) < 45
        if pending || fresh {
            lock.unlock()
            return
        }
        pending = true
        lock.unlock()
        DispatchQueue.global(qos: .utility).async {
            let place = fetchExit()
            lock.lock()
            pending = false
            if let place {
                shownPlace = place
                fetchedAt = Date()
                saveLocked(place)
            }
            lock.unlock()
        }
    }

    private static func fetchExit() -> Place? {
        guard let url = URL(string: "https://ipwho.is/?lang=ru") else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 4)
        request.setValue("Blanche", forHTTPHeaderField: "User-Agent")
        let semaphore = DispatchSemaphore(value: 0)
        var body: Data?
        URLSession.shared.dataTask(with: request) { data, _, _ in
            body = data
            semaphore.signal()
        }.resume()
        if semaphore.wait(timeout: .now() + 5) == .timedOut { return nil }
        guard let body, let place = StatusLogic.place(fromJSON: body) else { return nil }
        return Place(name: place.name, code: place.code)
    }

    private static func load() -> Place? {
        guard let data = try? Data(contentsOf: storeURL()),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: String],
              let name = json["name"], let code = json["code"], !name.isEmpty else { return nil }
        return Place(name: name, code: code)
    }

    private static func saveLocked(_ place: Place) {
        let json = ["name": place.name, "code": place.code]
        guard let data = try? JSONSerialization.data(withJSONObject: json) else { return }
        try? data.write(to: storeURL(), options: .atomic)
    }
}
