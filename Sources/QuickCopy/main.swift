import AppKit
import ApplicationServices
import QuickCopyCore

private extension CopyMode {
    var menuTitle: String {
        switch self {
        case .safe:
            return "モード: Option + 右ダブルクリック"
        case .normal:
            return "モード: 右ダブルクリック"
        }
    }
}

@MainActor
private final class QuickCopyController: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let defaults = UserDefaults.standard
    private var eventMonitor: Any?
    private var armTimer: Timer?
    private var confirmTimer: Timer?
    private var feedbackTimer: Timer?
    private var copiedToastWindow: NSPanel?
    private var tracker = CopyTracker()

    private let copyArmDuration: TimeInterval = 2
    private let copyConfirmDuration: TimeInterval = 2

    private var isEnabled: Bool {
        get {
            if defaults.object(forKey: "isEnabled") == nil {
                return true
            }
            return defaults.bool(forKey: "isEnabled")
        }
        set {
            defaults.set(newValue, forKey: "isEnabled")
            if !newValue {
                armTimer?.invalidate()
                tracker.reset()
            }
            updateStatusIcon()
        }
    }

    private var copyMode: CopyMode {
        get {
            CopyMode(rawValue: defaults.string(forKey: "copyMode") ?? "") ?? .normal
        }
        set {
            defaults.set(newValue.rawValue, forKey: "copyMode")
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        statusItem.length = NSStatusItem.squareLength
        updateStatusIcon()
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        installEventMonitor()
        if !hasAccessibilityPermission(prompt: true) {
            showPermissionDialog()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let eventMonitor {
            NSEvent.removeMonitor(eventMonitor)
        }
        armTimer?.invalidate()
        confirmTimer?.invalidate()
        feedbackTimer?.invalidate()
        copiedToastWindow?.close()
    }

    private func installEventMonitor() {
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .rightMouseDown]
        eventMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            self?.handle(event)
        }
    }

    private func handle(_ event: NSEvent) {
        guard isEnabled else {
            return
        }

        let previousState = tracker.state
        switch event.type {
        case .leftMouseDown:
            tracker.leftMouseDown(at: NSEvent.mouseLocation)
        case .leftMouseDragged:
            tracker.leftMouseDragged(to: NSEvent.mouseLocation)
        case .leftMouseUp:
            handleMouseUp()
        case .rightMouseDown:
            handleRightMouseDown(event)
        default:
            break
        }

        if tracker.state != previousState {
            updateStatusIcon()
        }
    }

    private func handleMouseUp() {
        guard tracker.state == .dragging else {
            tracker.leftMouseUp()
            return
        }
        guard hasAccessibilityPermission(prompt: false) else {
            tracker.reset()
            return
        }

        tracker.leftMouseUp()
        armTimer?.invalidate()
        armTimer = Timer.scheduledTimer(withTimeInterval: copyArmDuration, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.tracker.armExpired()
                self?.updateStatusIcon()
            }
        }
    }

    private func handleRightMouseDown(_ event: NSEvent) {
        let shouldCopy = tracker.rightMouseDown(
            clickCount: event.clickCount,
            optionPressed: event.modifierFlags.contains(.option),
            mode: copyMode
        )
        guard shouldCopy else {
            return
        }

        armTimer?.invalidate()
        let changeCount = NSPasteboard.general.changeCount
        sendCommandC()
        waitForCopy(since: changeCount)
    }

    /// 選択が無いと Command + C を送ってもコピーされないため、クリップボードの更新を待ってから完了を表示する。
    private func waitForCopy(since changeCount: Int) {
        let deadline = Date(timeIntervalSinceNow: copyConfirmDuration)
        confirmTimer?.invalidate()
        confirmTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.checkCopy(since: changeCount, deadline: deadline)
            }
        }
    }

    private func checkCopy(since changeCount: Int, deadline: Date) {
        if NSPasteboard.general.changeCount != changeCount {
            tracker.copyConfirmed()
            showCopiedFeedback()
        } else if Date() >= deadline {
            tracker.copyTimedOut()
        } else {
            return
        }
        confirmTimer?.invalidate()
        updateStatusIcon()
    }

    private func sendCommandC() {
        let source = CGEventSource(stateID: .combinedSessionState)
        let cKey: CGKeyCode = 8
        let keyDown = CGEvent(keyboardEventSource: source, virtualKey: cKey, keyDown: true)
        let keyUp = CGEvent(keyboardEventSource: source, virtualKey: cKey, keyDown: false)
        keyDown?.flags = .maskCommand
        keyUp?.flags = .maskCommand
        keyDown?.post(tap: .cghidEventTap)
        keyUp?.post(tap: .cghidEventTap)
    }

    private func showCopiedFeedback() {
        showCopiedToast()
        feedbackTimer?.invalidate()
        feedbackTimer = Timer.scheduledTimer(withTimeInterval: 0.9, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.hideCopiedToast()
                self?.tracker.feedbackEnded()
                self?.updateStatusIcon()
            }
        }
    }

    private func showCopiedToast() {
        hideCopiedToast()

        let toastSize = NSSize(width: 106, height: 34)
        var origin = NSEvent.mouseLocation
        origin.x -= toastSize.width + 18
        origin.y += 14

        if let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) {
            let visibleFrame = screen.visibleFrame
            if origin.x < visibleFrame.minX + 8 {
                origin.x = NSEvent.mouseLocation.x + 18
            }
            if origin.y > visibleFrame.maxY - toastSize.height - 8 {
                origin.y = NSEvent.mouseLocation.y - toastSize.height - 14
            }
            origin.x = min(max(origin.x, visibleFrame.minX + 8), visibleFrame.maxX - toastSize.width - 8)
            origin.y = min(max(origin.y, visibleFrame.minY + 8), visibleFrame.maxY - toastSize.height - 8)
        }

        let panel = NSPanel(
            contentRect: NSRect(origin: origin, size: toastSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.ignoresMouseEvents = true

        let label = NSTextField(labelWithString: "Copied")
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        label.textColor = .white
        label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false

        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: "コピーしました")
        icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
        icon.contentTintColor = .white
        icon.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView(views: [icon, label])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false

        let container = NSView()
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor(calibratedRed: 0.10, green: 0.31, blue: 0.62, alpha: 0.96).cgColor
        container.layer?.borderColor = NSColor(calibratedWhite: 1, alpha: 0.22).cgColor
        container.layer?.borderWidth = 1
        container.layer?.cornerRadius = 9
        container.layer?.masksToBounds = true
        container.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(stack)

        panel.contentView = container
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 15),
            icon.heightAnchor.constraint(equalToConstant: 15)
        ])

        panel.alphaValue = 0
        panel.orderFrontRegardless()
        copiedToastWindow = panel

        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            panel.animator().alphaValue = 1
        }
    }

    private func hideCopiedToast() {
        guard let panel = copiedToastWindow else {
            return
        }

        copiedToastWindow = nil
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            panel.animator().alphaValue = 0
        } completionHandler: {
            MainActor.assumeIsolated {
                panel.close()
            }
        }
    }

    private func updateStatusIcon() {
        guard let button = statusItem.button else {
            return
        }

        button.title = ""
        button.imagePosition = .imageOnly

        if !isEnabled {
            button.contentTintColor = .disabledControlTextColor
            setStatusSymbol(name: "doc.on.doc", accessibilityDescription: "QuickCopy オフ")
            return
        }

        button.contentTintColor = nil
        switch tracker.state {
        case .armed:
            setStatusSymbol(name: "bolt.circle.fill", accessibilityDescription: "コピー待機中")
        case .copied:
            setStatusSymbol(name: "checkmark.circle.fill", accessibilityDescription: "コピーしました")
        default:
            setStatusSymbol(name: "doc.on.doc", accessibilityDescription: "QuickCopy オン")
        }
    }

    private func setStatusSymbol(name: String, accessibilityDescription: String) {
        guard let button = statusItem.button else {
            return
        }

        let image = NSImage(systemSymbolName: name, accessibilityDescription: accessibilityDescription)
        image?.isTemplate = true
        button.image = image
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        let toggleItem = NSMenuItem(
            title: isEnabled ? "QuickCopy: オン" : "QuickCopy: オフ",
            action: #selector(toggleEnabled),
            keyEquivalent: ""
        )
        toggleItem.target = self
        toggleItem.state = isEnabled ? .on : .off
        menu.addItem(toggleItem)

        let modeItem = NSMenuItem(title: copyMode.menuTitle, action: nil, keyEquivalent: "")
        let modeMenu = NSMenu()
        let safeItem = NSMenuItem(
            title: "安全モード: ドラッグ + Option + 右ダブルクリック",
            action: #selector(setSafeMode),
            keyEquivalent: ""
        )
        safeItem.target = self
        safeItem.state = copyMode == .safe ? .on : .off
        modeMenu.addItem(safeItem)

        let normalItem = NSMenuItem(
            title: "通常モード: ドラッグ + 右ダブルクリック",
            action: #selector(setNormalMode),
            keyEquivalent: ""
        )
        normalItem.target = self
        normalItem.state = copyMode == .normal ? .on : .off
        modeMenu.addItem(normalItem)
        menu.setSubmenu(modeMenu, for: modeItem)
        menu.addItem(modeItem)

        let permissionTitle = hasAccessibilityPermission(prompt: false) ? "権限: OK" : "権限: 必要"
        let permissionItem = NSMenuItem(
            title: permissionTitle,
            action: #selector(checkPermission),
            keyEquivalent: ""
        )
        permissionItem.target = self
        menu.addItem(permissionItem)

        let settingsItem = NSMenuItem(
            title: "システム設定を開く",
            action: #selector(openAccessibilitySettings),
            keyEquivalent: ""
        )
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: "QuickCopyを終了",
            action: #selector(quit),
            keyEquivalent: "q"
        )
        quitItem.target = self
        menu.addItem(quitItem)
    }

    private func hasAccessibilityPermission(prompt: Bool) -> Bool {
        let options = ["AXTrustedCheckOptionPrompt": prompt] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    private func showPermissionDialog() {
        let alert = NSAlert()
        alert.messageText = "QuickCopyにアクセシビリティ権限が必要です"
        alert.informativeText = "QuickCopyがマウス操作を検知し、コピー操作を送信するにはアクセシビリティ権限が必要です。\n\nシステム設定 > プライバシーとセキュリティ > アクセシビリティ でQuickCopyを許可してください。"
        alert.addButton(withTitle: "システム設定を開く")
        alert.addButton(withTitle: "再チェック")
        alert.addButton(withTitle: "あとで")

        // 常駐アプリは自動では前面にならず、ダイアログがほかのウィンドウに隠れる。
        NSApp.activate(ignoringOtherApps: true)
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            openAccessibilitySettings()
        case .alertSecondButtonReturn:
            if !hasAccessibilityPermission(prompt: false) {
                showPermissionDialog()
            }
        default:
            break
        }
    }

    @objc private func toggleEnabled() {
        isEnabled.toggle()
    }

    @objc private func setSafeMode() {
        copyMode = .safe
    }

    @objc private func setNormalMode() {
        copyMode = .normal
    }

    @objc private func checkPermission() {
        if !hasAccessibilityPermission(prompt: true) {
            showPermissionDialog()
        }
    }

    @objc private func openAccessibilitySettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}

@main
private enum QuickCopyMain {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        let delegate = QuickCopyController()
        app.delegate = delegate
        // app.delegate は弱参照のため、最適化で先に解放されないようにする。
        withExtendedLifetime(delegate) {
            app.run()
        }
    }
}
