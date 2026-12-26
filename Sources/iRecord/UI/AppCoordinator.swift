import AppKit
import CoreGraphics
import UserNotifications

/// Glue between the menu-bar UI, permissions, the area picker, and the recorder.
@MainActor
final class AppCoordinator: NSObject {
    static let shared = AppCoordinator()

    private let controller = RecordingController.shared

    private override init() {
        super.init()
        controller.onFinished = { [weak self] url, interruption in
            self?.handleFinished(url, interruption: interruption)
        }
        controller.onFailed = { [weak self] error in
            guard !AutomationController.shared.isCapturing else { return }
            self?.presentAlert(title: L10n.tr("Recording Failed", "录制失败"),
                               message: error.localizedDescription)
        }
    }

    /// Verify screen-recording permission, prompting / deep-linking as needed.
    func ensureScreenPermission(_ completion: @escaping (Bool) -> Void) {
        if PermissionsManager.hasScreenRecordingPermission() {
            completion(true)
            return
        }
        // Triggers the system prompt on first run.
        PermissionsManager.requestScreenRecordingPermission()
        Task {
            let ok = await PermissionsManager.verifyScreenRecordingPermission()
            if !ok {
                self.presentPermissionAlert()
            }
            completion(ok)
        }
    }

    private func presentPermissionAlert() {
        let alert = NSAlert()
        alert.messageText = L10n.tr("Screen Recording Permission Needed", "需要屏幕录制权限")
        alert.informativeText = L10n.tr(
            "iRecord needs Screen Recording access to capture your screen. Enable it in System Settings, then try again.",
            "iRecord 需要屏幕录制权限才能采集画面。请在系统设置中开启后重试。")
        alert.addButton(withTitle: L10n.tr("Open System Settings", "打开系统设置"))
        alert.addButton(withTitle: L10n.tr("Cancel", "取消"))
        if alert.runModal() == .alertFirstButtonReturn {
            PermissionsManager.openScreenRecordingSettings()
        }
    }

    /// Shows an alert once the current main-queue work is done. A modal alert
    /// opened from inside a main-actor task would hold up every other one,
    /// including recording state and CLI replies.
    func presentAlert(title: String, message: String, action: String? = nil,
                              onAction: (@MainActor () -> Void)? = nil) {
        RunLoop.main.perform {
            MainActor.assumeIsolated {
                NSApp.activate(ignoringOtherApps: true)
                let alert = NSAlert()
                alert.messageText = title
                alert.informativeText = message
                if let action { alert.addButton(withTitle: action) }
                alert.addButton(withTitle: L10n.tr("OK", "好"))
                if alert.runModal() == .alertFirstButtonReturn, action != nil { onAction?() }
            }
        }
    }

    // MARK: Microphone

    /// Microphone switch in the panel and Settings: turns on only when the
    /// microphone can really be recorded, and says why when it can't.
    func setMicrophoneEnabled(_ on: Bool) {
        guard on else { controller.captureMicrophone = false; return }
        guard PermissionsManager.supportsMicrophoneCapture else {
            presentAlert(title: L10n.tr("Microphone Needs macOS 15", "录制麦克风需要 macOS 15"),
                         message: L10n.tr("System audio can still be recorded on this version of macOS.",
                                          "当前系统版本仍可录制系统声音。"))
            return
        }
        controller.captureMicrophone = true
        Task { _ = await ensureMicrophoneReady() }
    }

    /// Asks for microphone access when it's switched on. Without access the
    /// switch goes back off, so a recording never silently lacks the voice.
    private func ensureMicrophoneReady() async -> Bool {
        guard controller.captureMicrophone else { return true }
        if await PermissionsManager.requestMicrophonePermission() { return true }
        controller.captureMicrophone = false
        presentAlert(title: L10n.tr("Microphone Permission Needed", "需要麦克风权限"),
                     message: L10n.tr("Microphone recording has been turned off. Allow iRecord in System Settings, then turn it on again.",
                                      "已关闭麦克风录制。请在系统设置中允许 iRecord 使用麦克风，然后重新打开。"),
                     action: L10n.tr("Open System Settings", "打开系统设置")) {
            PermissionsManager.openMicrophoneSettings()
        }
        return false
    }

    private func beginRecording(target: CaptureTarget) {
        Task {
            guard await ensureMicrophoneReady() else { return }
            controller.startRecording(target: target)
        }
    }

    // MARK: Unsaved recordings

    /// Moves recordings left over from a crash or an early quit into the
    /// recording folder and tells the user.
    func recoverUnsavedRecordings() {
        guard AutomationController.shared.isPrimaryInstance else { return }
        let leftovers = RecordingRecovery.leftovers()
        guard !leftovers.isEmpty else { return }
        Task {
            let files = await RecordingRecovery.recover(leftovers, into: controller.outputDirectory)
            guard !files.isEmpty else { return }
            presentAlert(title: L10n.tr("Unsaved Recordings Recovered", "已恢复未保存的录屏"),
                         message: L10n.tr("\(files.count) recording(s) that had not been exported were saved to \(controller.outputDirectory.lastPathComponent).",
                                          "上次有 \(files.count) 段录屏未导出，已保存到「\(controller.outputDirectory.lastPathComponent)」。"),
                         action: L10n.tr("Reveal in Finder", "在访达中显示")) {
                NSWorkspace.shared.activateFileViewerSelecting(files)
            }
        }
    }

    // MARK: Flows

    func startAreaSelection() {
        ensureScreenPermission { [weak self] granted in
            guard granted, let self else { return }
            AreaSelectionController.shared.begin(onConfirm: { globalRect, displayID in
                let sourceRect = ScreenInfo.sourceRect(forGlobalRect: globalRect, displayID: displayID)
                self.beginRecording(target: .area(displayID: displayID, rect: sourceRect))
            }, onCancel: {}, onWindowMode: { [weak self] in
                self?.presentWindowPickerMenu()
            })
        }
    }

    /// The area picker's window button uses the same searchable window picker
    /// as the menu-bar panel and the window-recording shortcut.
    func presentWindowPickerMenu() {
        AppDelegate.shared?.showWindowPicker()
    }

    func startDisplayRecording(_ displayID: CGDirectDisplayID) {
        ensureScreenPermission { [weak self] granted in
            guard granted else { return }
            self?.beginRecording(target: .display(displayID: displayID))
        }
    }

    /// Records the only display, or asks which one when there are several.
    func chooseDisplayRecording() {
        let displays = ScreenInfo.displays()
        guard displays.count > 1 else {
            startDisplayRecording(displays.first?.id ?? CGMainDisplayID())
            return
        }
        let menu = NSMenu()
        for display in displays {
            let title = "\(display.name) — \(Int(display.frame.width)) × \(Int(display.frame.height))"
            let item = NSMenuItem(title: title, action: #selector(displayChosen(_:)), keyEquivalent: "")
            item.target = self
            item.tag = Int(display.id)
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    @objc private func displayChosen(_ item: NSMenuItem) {
        startDisplayRecording(CGDirectDisplayID(item.tag))
    }

    func startWindowRecording(_ windowID: CGWindowID) {
        ensureScreenPermission { [weak self] granted in
            guard granted else { return }
            self?.beginRecording(target: .window(windowID: windowID))
        }
    }

    /// Fetches the capturable window list (after confirming screen permission).
    func fetchWindows() async -> [WindowInfo] {
        let granted: Bool = await withCheckedContinuation { cont in
            ensureScreenPermission { cont.resume(returning: $0) }
        }
        guard granted else { return [] }
        return await ScreenInfo.windows()
    }

    /// Presents a folder picker for the save directory.
    func chooseOutputDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = L10n.tr("Choose", "选择")
        panel.message = L10n.tr("Choose where iRecord saves recordings", "选择 iRecord 保存录制的位置")
        panel.directoryURL = controller.outputDirectory
        if panel.runModal() == .OK, let url = panel.url {
            controller.outputDirectory = url
        }
    }

    func chooseScreenshotDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = L10n.tr("Choose", "选择")
        panel.message = L10n.tr("Choose where iRecord saves screenshots", "选择 iRecord 保存截图的位置")
        panel.directoryURL = controller.screenshotDirectory
        if panel.runModal() == .OK, let url = panel.url {
            controller.screenshotDirectory = url
        }
    }

    /// Install the bundled tool for this user; no administrator privileges.
    func installCommandLineTool(uninstall: Bool = false) {
        let executable = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/irecord")
        Task {
            let result: (Bool, String) = await Task.detached {
                let process = Process()
                process.executableURL = executable
                process.arguments = [uninstall ? "uninstall" : "install"]
                let pipe = Pipe(); process.standardOutput = pipe; process.standardError = pipe
                do {
                    try process.run()
                    let data = pipe.fileHandleForReading.readDataToEndOfFile()
                    process.waitUntilExit()
                    return (process.terminationStatus == 0, String(data: data, encoding: .utf8) ?? "")
                } catch { return (false, error.localizedDescription) }
            }.value
            let alert = NSAlert()
            controller.uiRefresh.toggle()
            alert.messageText = result.0 ? (uninstall ? "命令行工具已卸载" : "命令行工具已安装") : "命令行工具操作失败"
            alert.informativeText = uninstall && result.0 ? "App 和已有录屏保持不变。" : result.0
                ? "打开新的终端即可使用 irecord。\n\n快速检查：irecord status --json\n卸载命令：irecord uninstall\n\n安装在 ~/.local/bin，无需管理员权限。"
                : result.1
            alert.runModal()
        }
    }

    // MARK: Finished

    private func handleFinished(_ url: URL, interruption: Error?) {
        if AutomationController.shared.acceptFinished(url) { return }
        // Open the Kap-style editor where the user picks output params and exports.
        EditorPresenter.shared.present(
            sourceURL: url,
            defaultDirectory: controller.outputDirectory,
            captureFPS: controller.captureFPS,
            onExported: { [weak self] finalURL in
                self?.controller.noteExported(finalURL)
                self?.postNotification(url: finalURL)
            })
        if let interruption {
            presentAlert(title: L10n.tr("Recording Was Interrupted", "录制被中断"),
                         message: L10n.tr("Everything recorded until then has been kept and is open in the editor.",
                                          "中断之前的内容已保留，并已在编辑器中打开。")
                            + "\n\n" + interruption.localizedDescription)
        }
    }

    private func postNotification(url: URL) {
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = L10n.tr("Recording Saved", "录制已保存")
            content.body = url.lastPathComponent
            let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
            center.add(request)
        }
    }
}
