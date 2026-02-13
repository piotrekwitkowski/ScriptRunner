import Cocoa

struct RunningScript {
    let command: String
    let process: Process
    let pipe: Pipe
    var output: String = ""
}

struct DetachedScript {
    let pid: Int32
    let command: String
}

struct TrackedProcess: Codable {
    let pid: Int32
    let startTime: String
    let command: String
}

class OutputWindowController {
    private var window: NSWindow?
    private var textView: NSTextView?
    private var currentColor: NSColor = .white
    private var isBold: Bool = false

    private static let defaultColor: NSColor = .white

    private static let ansiColors: [Int: NSColor] = [
        30: NSColor(red: 0.0, green: 0.0, blue: 0.0, alpha: 1.0),       // black
        31: NSColor(red: 0.8, green: 0.2, blue: 0.2, alpha: 1.0),       // red
        32: NSColor(red: 0.2, green: 0.8, blue: 0.2, alpha: 1.0),       // green
        33: NSColor(red: 0.8, green: 0.8, blue: 0.2, alpha: 1.0),       // yellow
        34: NSColor(red: 0.3, green: 0.5, blue: 0.9, alpha: 1.0),       // blue
        35: NSColor(red: 0.8, green: 0.3, blue: 0.8, alpha: 1.0),       // magenta
        36: NSColor(red: 0.3, green: 0.8, blue: 0.8, alpha: 1.0),       // cyan
        37: NSColor(red: 0.8, green: 0.8, blue: 0.8, alpha: 1.0),       // white
        90: NSColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 1.0),       // bright black
        91: NSColor(red: 1.0, green: 0.3, blue: 0.3, alpha: 1.0),       // bright red
        92: NSColor(red: 0.3, green: 1.0, blue: 0.3, alpha: 1.0),       // bright green
        93: NSColor(red: 1.0, green: 1.0, blue: 0.3, alpha: 1.0),       // bright yellow
        94: NSColor(red: 0.5, green: 0.6, blue: 1.0, alpha: 1.0),       // bright blue
        95: NSColor(red: 1.0, green: 0.5, blue: 1.0, alpha: 1.0),       // bright magenta
        96: NSColor(red: 0.5, green: 1.0, blue: 1.0, alpha: 1.0),       // bright cyan
        97: NSColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0),       // bright white
    ]

    private static let ansiPattern = try! NSRegularExpression(pattern: "\u{1B}\\[[0-9;]*m")

    init(command: String) {
        let textView = NSTextView(frame: .zero)
        textView.isEditable = false
        textView.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        textView.backgroundColor = NSColor(white: 0.1, alpha: 1.0)
        textView.textColor = .white
        textView.autoresizingMask = [.width, .height]
        self.textView = textView

        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 700, height: 400))
        scrollView.documentView = textView
        scrollView.hasVerticalScroller = true
        scrollView.autoresizingMask = [.width, .height]

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 700, height: 400),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Output: \(command)"
        window.contentView = scrollView
        window.center()
        window.isReleasedWhenClosed = false
        self.window = window
    }

    func show() {
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func append(_ text: String) {
        guard let textView = textView else { return }

        let scanner = text as NSString
        let fullRange = NSRange(location: 0, length: scanner.length)
        var lastEnd = 0

        let matches = Self.ansiPattern.matches(in: text, range: fullRange)

        for match in matches {
            let matchRange = match.range
            if matchRange.location > lastEnd {
                let chunk = scanner.substring(with: NSRange(location: lastEnd, length: matchRange.location - lastEnd))
                appendStyled(chunk, to: textView)
            }

            let code = scanner.substring(with: matchRange)
            applyAnsiCode(code)
            lastEnd = matchRange.location + matchRange.length
        }

        if lastEnd < scanner.length {
            let remaining = scanner.substring(from: lastEnd)
            appendStyled(remaining, to: textView)
        }

        textView.scrollToEndOfDocument(nil)
    }

    private func appendStyled(_ text: String, to textView: NSTextView) {
        let weight: NSFont.Weight = isBold ? .bold : .regular
        textView.textStorage?.append(NSAttributedString(
            string: text,
            attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 12, weight: weight),
                .foregroundColor: currentColor
            ]
        ))
    }

    private func applyAnsiCode(_ code: String) {
        let inner = code.dropFirst(2).dropLast()
        let params = inner.split(separator: ";").compactMap { Int($0) }

        if params.isEmpty || params == [0] {
            currentColor = Self.defaultColor
            isBold = false
            return
        }

        for param in params {
            switch param {
            case 0:
                currentColor = Self.defaultColor
                isBold = false
            case 1:
                isBold = true
            case 22:
                isBold = false
            case 30...37, 90...97:
                if let color = Self.ansiColors[param] {
                    currentColor = color
                }
            case 39:
                currentColor = Self.defaultColor
            default:
                break
            }
        }
    }
}

class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var scripts: [UUID: RunningScript] = [:]
    private var outputWindows: [UUID: OutputWindowController] = [:]
    private var detachedScripts: [UUID: DetachedScript] = [:]
    private var sigTermSource: DispatchSourceSignal?

    private let defaults = UserDefaults(suiteName: "com.ScriptRunner.settings")!
    private let recentKey = "RecentCommands"
    private let trackedKey = "TrackedProcesses"
    private let maxRecents = 10

    private var recentCommands: [String] {
        get { defaults.stringArray(forKey: recentKey) ?? [] }
        set { defaults.set(newValue, forKey: recentKey) }
    }

    private func saveRecentCommand(_ command: String) {
        var recents = recentCommands
        recents.removeAll { $0 == command }
        recents.insert(command, at: 0)
        if recents.count > maxRecents {
            recents = Array(recents.prefix(maxRecents))
        }
        recentCommands = recents
    }

    private var trackedProcesses: [TrackedProcess] {
        get {
            guard let data = defaults.data(forKey: trackedKey),
                  let list = try? JSONDecoder().decode([TrackedProcess].self, from: data) else { return [] }
            return list
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) {
                defaults.set(data, forKey: trackedKey)
            }
        }
    }

    private func trackProcess(pid: Int32, command: String) {
        guard let startTime = getProcessStartTime(pid: pid) else { return }
        var tracked = trackedProcesses
        tracked.append(TrackedProcess(pid: pid, startTime: startTime, command: command))
        trackedProcesses = tracked
    }

    private func untrackProcess(pid: Int32) {
        var tracked = trackedProcesses
        tracked.removeAll { $0.pid == pid }
        trackedProcesses = tracked
    }

    private func getProcessStartTime(pid: Int32) -> String? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/ps")
        proc.arguments = ["-p", "\(pid)", "-o", "lstart="]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = Pipe()
        do {
            try proc.run()
            proc.waitUntilExit()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            return nil
        }
    }

    private func isProcessAlive(pid: Int32, expectedStartTime: String) -> Bool {
        guard let actualStartTime = getProcessStartTime(pid: pid) else { return false }
        return actualStartTime == expectedStartTime
    }

    private func recoverDetachedProcesses() {
        var surviving: [TrackedProcess] = []
        for tracked in trackedProcesses {
            if isProcessAlive(pid: tracked.pid, expectedStartTime: tracked.startTime) {
                let id = UUID()
                detachedScripts[id] = DetachedScript(pid: tracked.pid, command: tracked.command)
                surviving.append(tracked)
            }
        }
        trackedProcesses = surviving
    }

    private func killDetachedProcess(pid: Int32) {
        kill(pid, SIGTERM)
        untrackProcess(pid: pid)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "terminal", accessibilityDescription: "ScriptRunner")
        }

        setupSigTermHandler()
        recoverDetachedProcesses()
        rebuildMenu()
        setupMainMenu()
    }

    private func setupSigTermHandler() {
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler { [weak self] in
            guard let self = self else { exit(1) }
            for (_, script) in self.scripts where script.process.isRunning {
                script.process.terminate()
                self.untrackProcess(pid: script.process.processIdentifier)
            }
            self.trackedProcesses = []
            exit(0)
        }
        source.resume()
        sigTermSource = source
    }

    private func setupMainMenu() {
        let mainMenu = NSMenu()
        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)
        NSApp.mainMenu = mainMenu
    }

    private func rebuildMenu() {
        let menu = NSMenu()

        let startItem = NSMenuItem(title: "Start Script", action: #selector(startScript), keyEquivalent: "s")
        startItem.target = self
        menu.addItem(startItem)

        if !scripts.isEmpty {
            menu.addItem(NSMenuItem.separator())

            for (id, script) in scripts.sorted(by: { $0.value.command < $1.value.command }) {
                let label = script.process.isRunning ? "● \(script.command)" : "○ \(script.command) (exited)"
                let submenu = NSMenu()

                let outputItem = NSMenuItem(title: "Show Output", action: #selector(showOutput(_:)), keyEquivalent: "")
                outputItem.target = self
                outputItem.representedObject = id
                submenu.addItem(outputItem)

                if script.process.isRunning {
                    let stopItem = NSMenuItem(title: "Stop", action: #selector(stopScript(_:)), keyEquivalent: "")
                    stopItem.target = self
                    stopItem.representedObject = id
                    submenu.addItem(stopItem)
                } else {
                    let restartItem = NSMenuItem(title: "Restart", action: #selector(restartScript(_:)), keyEquivalent: "")
                    restartItem.target = self
                    restartItem.representedObject = id
                    submenu.addItem(restartItem)

                    let removeItem = NSMenuItem(title: "Remove", action: #selector(removeScript(_:)), keyEquivalent: "")
                    removeItem.target = self
                    removeItem.representedObject = id
                    submenu.addItem(removeItem)
                }

                let parentItem = NSMenuItem(title: label, action: nil, keyEquivalent: "")
                parentItem.submenu = submenu
                menu.addItem(parentItem)
            }
        }

        if !detachedScripts.isEmpty {
            menu.addItem(NSMenuItem.separator())

            for (id, detached) in detachedScripts.sorted(by: { $0.value.command < $1.value.command }) {
                let label = "⚠ \(detached.command) (detached)"
                let submenu = NSMenu()

                let stopItem = NSMenuItem(title: "Stop", action: #selector(stopDetached(_:)), keyEquivalent: "")
                stopItem.target = self
                stopItem.representedObject = id
                submenu.addItem(stopItem)

                let restartItem = NSMenuItem(title: "Restart", action: #selector(restartDetached(_:)), keyEquivalent: "")
                restartItem.target = self
                restartItem.representedObject = id
                submenu.addItem(restartItem)

                let removeItem = NSMenuItem(title: "Remove", action: #selector(removeDetached(_:)), keyEquivalent: "")
                removeItem.target = self
                removeItem.representedObject = id
                submenu.addItem(removeItem)

                let parentItem = NSMenuItem(title: label, action: nil, keyEquivalent: "")
                parentItem.submenu = submenu
                menu.addItem(parentItem)
            }
        }

        menu.addItem(NSMenuItem.separator())

        let recents = recentCommands
        if !recents.isEmpty {
            let recentsItem = NSMenuItem(title: "Recent Scripts", action: nil, keyEquivalent: "")
            let recentsSubmenu = NSMenu()

            for command in recents {
                let item = NSMenuItem(title: command, action: #selector(runRecentScript(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = command
                recentsSubmenu.addItem(item)
            }

            recentsSubmenu.addItem(NSMenuItem.separator())

            let clearItem = NSMenuItem(title: "Clear Recents", action: #selector(clearRecents), keyEquivalent: "")
            clearItem.target = self
            recentsSubmenu.addItem(clearItem)

            recentsItem.submenu = recentsSubmenu
            menu.addItem(recentsItem)
            menu.addItem(NSMenuItem.separator())
        }

        menu.addItem(NSMenuItem.separator())

        let compileTime = Self.compileTimeString()
        let buildItem = NSMenuItem(title: "Built: \(compileTime)", action: nil, keyEquivalent: "")
        buildItem.isEnabled = false
        menu.addItem(buildItem)

        let quitItem = NSMenuItem(title: "Quit", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
    }

    @objc private func startScript() {
        let alert = NSAlert()
        alert.messageText = "Run Script"
        alert.informativeText = "Enter the full command to run (e.g. python3 ~/dir/main.py):"
        alert.alertStyle = .informational
        alert.addButton(withTitle: "Run")
        alert.addButton(withTitle: "Cancel")

        let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 400, height: 24))
        input.placeholderString = "python3 ~/scripts/main.py"
        alert.accessoryView = input
        alert.window.initialFirstResponder = input

        let response = alert.runModal()
        guard response == .alertFirstButtonReturn else { return }

        let command = input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.isEmpty else { return }

        runCommand(command)
    }

    private func runCommand(_ command: String) {
        saveRecentCommand(command)
        let id = UUID()
        let pipe = Pipe()

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-l", "-c", command]
        process.environment = ProcessInfo.processInfo.environment
        process.standardOutput = pipe
        process.standardError = pipe

        scripts[id] = RunningScript(command: command, process: process, pipe: pipe)
        outputWindows[id] = OutputWindowController(command: command)

        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
            DispatchQueue.main.async {
                self?.scripts[id]?.output.append(text)
                self?.outputWindows[id]?.append(text)
            }
        }

        do {
            try process.run()
            trackProcess(pid: process.processIdentifier, command: command)
            rebuildMenu()

            DispatchQueue.global().async { [weak self] in
                process.waitUntilExit()
                DispatchQueue.main.async {
                    pipe.fileHandleForReading.readabilityHandler = nil
                    self?.untrackProcess(pid: process.processIdentifier)
                    self?.rebuildMenu()
                }
            }
        } catch {
            scripts.removeValue(forKey: id)
            outputWindows.removeValue(forKey: id)
            let errAlert = NSAlert()
            errAlert.messageText = "ScriptRunner Error"
            errAlert.informativeText = error.localizedDescription
            errAlert.runModal()
        }
    }

    @objc private func showOutput(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        outputWindows[id]?.show()
    }

    @objc private func stopScript(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID,
              let script = scripts[id], script.process.isRunning else { return }
        let pid = script.process.processIdentifier
        script.process.terminate()
        untrackProcess(pid: pid)
        rebuildMenu()
    }

    @objc private func removeScript(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        if let script = scripts[id] {
            untrackProcess(pid: script.process.processIdentifier)
        }
        scripts.removeValue(forKey: id)
        outputWindows.removeValue(forKey: id)
        rebuildMenu()
    }

    @objc private func restartScript(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID,
              let script = scripts[id] else { return }
        let command = script.command
        scripts.removeValue(forKey: id)
        outputWindows.removeValue(forKey: id)
        runCommand(command)
    }

    @objc private func runRecentScript(_ sender: NSMenuItem) {
        guard let command = sender.representedObject as? String else { return }
        runCommand(command)
    }

    @objc private func clearRecents() {
        recentCommands = []
        rebuildMenu()
    }

    @objc private func stopDetached(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID,
              let detached = detachedScripts[id] else { return }
        killDetachedProcess(pid: detached.pid)
        detachedScripts.removeValue(forKey: id)
        rebuildMenu()
    }

    @objc private func restartDetached(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID,
              let detached = detachedScripts[id] else { return }
        let command = detached.command
        killDetachedProcess(pid: detached.pid)
        detachedScripts.removeValue(forKey: id)
        runCommand(command)
    }

    @objc private func removeDetached(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID,
              let detached = detachedScripts[id] else { return }
        untrackProcess(pid: detached.pid)
        detachedScripts.removeValue(forKey: id)
        rebuildMenu()
    }

    @objc private func quitApp() {
        for (_, script) in scripts where script.process.isRunning {
            script.process.terminate()
        }
        NSApp.terminate(nil)
    }

    private static func compileTimeString() -> String {
        let executableURL = Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: executableURL.path),
              let modDate = attrs[.modificationDate] as? Date else {
            return "unknown"
        }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.string(from: modDate)
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
