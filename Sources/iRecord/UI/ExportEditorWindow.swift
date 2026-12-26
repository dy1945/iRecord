import AppKit
import AVKit
import AVFoundation
import ControlProtocol
import CoreMedia

/// Kap-style post-recording editor: preview the clip, trim it, choose the output
/// size / scale / FPS / format / destination, then Convert. Output parameters are
/// chosen *here*, after recording — not before.
@MainActor
final class ExportEditorWindowController: NSWindowController {
    private let sourceURL: URL
    private let defaultDirectory: URL
    private let captureFPS: Int
    private var onExported: ((URL) -> Void)?

    private let player: AVPlayer
    private let playerView = AVPlayerView()

    private var nativeSize = CGSize(width: 1280, height: 720)
    private var nativeFPS = 30
    /// Set once the user picks a size or frame rate, so switching format keeps it.
    private var sizeEdited = false
    private var fpsEdited = false
    private var trimStart: CMTime?
    private var trimEnd: CMTime?
    private var didExportOrSave = false
    private var isConverting = false
    private var closeConfirmationVisible = false

    // Controls
    private let widthField = NSTextField()
    private let heightField = NSTextField()
    private let scalePopup = NSPopUpButton()
    private let fpsField = NSTextField()
    private let formatPopup = NSPopUpButton()
    private let destinationPopup = NSPopUpButton()
    private let convertButton = NSButton()
    private let saveOriginalButton = NSButton()
    private let lockButton = NSButton()
    private let muteButton = NSButton()
    private let statusLabel = NSTextField(labelWithString: "")
    // Rotating circular progress shown over the preview during conversion.
    private let circularProgress = CircularProgressView()

    // Format table: title → (container, codec)
    private let formats: [(title: String, format: OutputFormat, codec: VideoCodec)] = [
        ("MP4 (H264)", .mp4, .h264),
        ("MP4 (HEVC)", .mp4, .hevc),
        ("MOV (HEVC)", .mov, .hevc),
        ("GIF", .gif, .h264)
    ]

    init(sourceURL: URL, defaultDirectory: URL, captureFPS: Int, onExported: ((URL) -> Void)?) {
        self.sourceURL = sourceURL
        self.defaultDirectory = defaultDirectory
        self.captureFPS = captureFPS
        self.onExported = onExported
        self.player = AVPlayer(url: sourceURL)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 620),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false)
        window.title = sourceURL.deletingPathExtension().lastPathComponent
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 680, height: 420)
        window.center()
        super.init(window: window)
        window.delegate = self
        buildUI()
        Task { await loadAssetInfo() }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not implemented") }

    func present() {
        showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        player.play()
    }

    // MARK: - UI

    private func buildUI() {
        guard let content = window?.contentView else { return }

        // No AirPlay this phase: disabling external playback removes the AirPlay
        // routing button from the inline transport controls.
        player.allowsExternalPlayback = false

        playerView.player = player
        playerView.controlsStyle = .inline
        playerView.showsFullScreenToggleButton = false
        playerView.videoGravity = .resizeAspect
        playerView.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(playerView)

        // Rotating progress ring, centered over the preview, hidden until convert.
        circularProgress.translatesAutoresizingMaskIntoConstraints = false
        circularProgress.isHidden = true
        content.addSubview(circularProgress)

        let bar = NSVisualEffectView()
        bar.material = .titlebar
        bar.blendingMode = .withinWindow
        bar.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(bar)

        // Top row: mute + trim + size + scale + fps. Bottom row: format + destination.
        let trimButton = NSButton(title: L10n.tr(" Trim", " 剪辑"), target: self, action: #selector(beginTrim))
        trimButton.bezelStyle = .rounded
        trimButton.image = NSImage(systemSymbolName: "scissors", accessibilityDescription: "Trim")
        trimButton.imagePosition = .imageLeading

        // Mute toggle: applies to the preview and to the exported video.
        muteButton.bezelStyle = .rounded
        muteButton.setButtonType(.toggle)
        muteButton.imagePosition = .imageOnly
        muteButton.target = self
        muteButton.action = #selector(toggleMute)
        updateMuteButton()

        configureNumberField(widthField, width: 58)
        configureNumberField(heightField, width: 58)
        configureNumberField(fpsField, width: 42)
        for field in [widthField, heightField, fpsField] { field.delegate = self }

        lockButton.bezelStyle = .rounded
        lockButton.setButtonType(.toggle)
        lockButton.imagePosition = .imageOnly
        lockButton.state = .on
        lockButton.target = self
        lockButton.action = #selector(toggleLock)
        updateLockButton()

        scalePopup.addItems(withTitles: ["100%", "75%", "50%", "25%"])
        scalePopup.target = self
        scalePopup.action = #selector(scaleChanged)

        formatPopup.addItems(withTitles: formats.map { $0.title })
        // Preselect the container the user picked in Settings → 保存.
        if let idx = formats.firstIndex(where: { $0.format == RecordingController.shared.outputFormat }) {
            formatPopup.selectItem(at: idx)
        }
        formatPopup.target = self
        formatPopup.action = #selector(formatChanged)

        destinationPopup.addItems(withTitles: [L10n.tr("Save to Recording Folder", "保存到录制目录"), L10n.tr("Copy to Clipboard", "复制到剪贴板")])
        destinationPopup.toolTip = defaultDirectory.path

        let leftStack = NSStackView(views: [
            muteButton,
            trimButton,
            NSTextField(labelWithString: L10n.tr("Size", "尺寸")),
            widthField,
            NSTextField(labelWithString: "×"),
            heightField,
            lockButton,
            scalePopup,
            NSTextField(labelWithString: "FPS"),
            fpsField
        ])
        leftStack.orientation = .horizontal
        leftStack.spacing = 6
        leftStack.alignment = .centerY
        leftStack.translatesAutoresizingMaskIntoConstraints = false

        convertButton.title = L10n.tr("Convert", "转换")
        convertButton.bezelStyle = .rounded
        convertButton.keyEquivalent = "\r"
        convertButton.target = self
        convertButton.action = #selector(convert)

        saveOriginalButton.title = L10n.tr("Save Original", "保存原片")
        saveOriginalButton.bezelStyle = .rounded
        saveOriginalButton.target = self
        saveOriginalButton.action = #selector(saveOriginal)
        saveOriginalButton.toolTip = L10n.tr("Saves the recording as it is, without converting. Trim, sound and size settings don't apply.",
                                             "直接保存录制的原始视频，不重新转换；剪辑、静音和尺寸设置不生效。")

        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.textColor = .secondaryLabelColor

        let rightStack = NSStackView(views: [
            statusLabel,
            formatPopup,
            destinationPopup,
            saveOriginalButton,
            convertButton
        ])
        rightStack.orientation = .horizontal
        rightStack.spacing = 8
        rightStack.alignment = .centerY
        rightStack.translatesAutoresizingMaskIntoConstraints = false

        bar.addSubview(leftStack)
        bar.addSubview(rightStack)

        NSLayoutConstraint.activate([
            playerView.topAnchor.constraint(equalTo: content.topAnchor),
            playerView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            playerView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            playerView.bottomAnchor.constraint(equalTo: bar.topAnchor),

            bar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            bar.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            bar.heightAnchor.constraint(equalToConstant: 84),

            leftStack.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 14),
            leftStack.centerYAnchor.constraint(equalTo: bar.topAnchor, constant: 24),

            rightStack.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -14),
            rightStack.centerYAnchor.constraint(equalTo: bar.bottomAnchor, constant: -24),

            circularProgress.centerXAnchor.constraint(equalTo: playerView.centerXAnchor),
            circularProgress.centerYAnchor.constraint(equalTo: playerView.centerYAnchor),
            circularProgress.widthAnchor.constraint(equalToConstant: 88),
            circularProgress.heightAnchor.constraint(equalToConstant: 88)
        ])
    }

    private func configureNumberField(_ field: NSTextField, width: CGFloat) {
        field.alignment = .center
        field.translatesAutoresizingMaskIntoConstraints = false
        field.widthAnchor.constraint(equalToConstant: width).isActive = true
        let fmt = NumberFormatter()
        fmt.numberStyle = .none
        fmt.minimum = 1
        field.formatter = fmt
    }

    // MARK: - Asset info

    private func loadAssetInfo() async {
        let asset = AVURLAsset(url: sourceURL)
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let natural = try? await track.load(.naturalSize),
              let transform = try? await track.load(.preferredTransform) else { return }
        let oriented = natural.applying(transform)
        let size = CGSize(width: abs(oriented.width), height: abs(oriented.height))
        let nominalFPS = (try? await track.load(.nominalFrameRate)) ?? Float(captureFPS)
        let hasAudio = ((try? await asset.loadTracks(withMediaType: .audio)) ?? []).isEmpty == false

        await MainActor.run {
            self.nativeSize = size
            self.nativeFPS = Int(nominalFPS.rounded()) > 0 ? Int(nominalFPS.rounded()) : self.captureFPS
            self.muteButton.isEnabled = hasAudio
            self.applyFormatDefaults()
        }
    }

    // MARK: - Actions

    private var isGIF: Bool { formats[formatPopup.indexOfSelectedItem].format == .gif }

    /// Fills in size and frame rate for the chosen format, except where the
    /// user has already picked their own.
    private func applyFormatDefaults() {
        let defaults = RecordingExportPolicy.editorDefaults(isGIF: isGIF, sourceSize: nativeSize, sourceFPS: nativeFPS)
        if !sizeEdited {
            widthField.integerValue = Int(defaults.size.width)
            heightField.integerValue = Int(defaults.size.height)
            // Nothing selected = a size that isn't one of the percentages.
            scalePopup.selectItem(at: defaults.size.width == nativeSize.width ? 0 : -1)
        }
        if !fpsEdited { fpsField.integerValue = defaults.fps }
        // GIFs are always written in the recording's own proportions.
        if isGIF, lockButton.state == .off {
            lockButton.state = .on
            toggleLock()
        }
        lockButton.isEnabled = !isGIF
    }

    @objc private func toggleLock() {
        updateLockButton()
        if lockButton.state == .on { matchHeightToWidth() }
    }

    private func updateLockButton() {
        let locked = lockButton.state == .on
        lockButton.image = NSImage(systemSymbolName: locked ? "lock.fill" : "lock.open",
                                   accessibilityDescription: locked ? "Proportions locked" : "Proportions unlocked")
        lockButton.toolTip = locked ? L10n.tr("Proportions locked — click to set width and height separately", "已锁定比例——点击后可分别设置宽高")
                                    : L10n.tr("Proportions unlocked — click to lock", "未锁定比例——点击锁定")
    }

    private func matchHeightToWidth() {
        heightField.integerValue = RecordingExportPolicy.lockedSide(
            for: widthField.integerValue, sourceSide: nativeSize.width, sourceOther: nativeSize.height)
    }

    @objc private func scaleChanged() {
        sizeEdited = true
        let pct: CGFloat
        switch scalePopup.indexOfSelectedItem {
        case 1: pct = 0.75
        case 2: pct = 0.5
        case 3: pct = 0.25
        default: pct = 1.0
        }
        widthField.integerValue = Int((nativeSize.width * pct).rounded())
        heightField.integerValue = Int((nativeSize.height * pct).rounded())
    }

    @objc private func formatChanged() {
        applyFormatDefaults()
    }

    @objc private func toggleMute() {
        player.isMuted = (muteButton.state == .on)
        updateMuteButton()
    }

    private func updateMuteButton() {
        let muted = player.isMuted
        muteButton.state = muted ? .on : .off
        let symbol = muted ? "speaker.slash.fill" : "speaker.wave.2.fill"
        muteButton.image = NSImage(systemSymbolName: symbol,
                                   accessibilityDescription: muted ? "Unmute" : "Mute")
        muteButton.toolTip = muted ? L10n.tr("Sound off — click to enable", "已静音——点击开启声音") : L10n.tr("Sound on — click to mute", "声音开启——点击静音")
    }

    @objc private func beginTrim() {
        guard playerView.canBeginTrimming else {
            NSSound.beep()
            return
        }
        playerView.beginTrimming { [weak self] result in
            guard let self, result == .okButton, let item = self.player.currentItem else { return }
            // The native trimmer records the front/back axis in these item
            // properties; this range becomes the final generated video length.
            let start = item.reversePlaybackEndTime
            let end = item.forwardPlaybackEndTime
            self.trimStart = CMTIME_IS_NUMERIC(start) ? start : nil
            self.trimEnd = CMTIME_IS_NUMERIC(end) ? end : nil
            self.updateTrimStatus()
        }
    }

    /// Reflect the selected front/back trim window as the resulting clip length.
    private func updateTrimStatus() {
        guard let s = trimStart, let e = trimEnd, e > s else {
            statusLabel.stringValue = ""
            return
        }
        let seconds = CMTimeGetSeconds(CMTimeSubtract(e, s))
        guard seconds.isFinite, seconds > 0 else { statusLabel.stringValue = ""; return }
        statusLabel.stringValue = String(format: L10n.tr("Length %.1fs", "时长 %.1f 秒"), seconds)
    }

    @objc private func convert() {
        let width = max(2, widthField.integerValue)
        let height = max(2, heightField.integerValue)
        let fps = max(1, fpsField.integerValue)
        let entry = formats[formatPopup.indexOfSelectedItem]
        let saveToFile = destinationPopup.indexOfSelectedItem == 0

        var range: CMTimeRange?
        if let s = trimStart, let e = trimEnd, e > s {
            range = CMTimeRange(start: s, duration: CMTimeSubtract(e, s))
        }

        let options = ExportOptions(
            timeRange: range,
            renderSize: CGSize(width: width, height: height),
            fps: fps,
            format: entry.format,
            codec: entry.codec,
            includesAudio: !player.isMuted)

        setBusy(true, message: L10n.tr("Converting…", "转换中…"))
        // GIF has no fractional progress; spin without a percentage there.
        circularProgress.setIndeterminate(entry.format == .gif)
        player.pause()

        Task {
            do {
                let temp = try await ExportEngine.export(source: sourceURL, options: options) { fraction in
                    Task { @MainActor in self.circularProgress.progress = fraction }
                }
                await MainActor.run {
                    self.setBusy(false, message: "")
                    if saveToFile {
                        self.saveToFile(temp, ext: entry.format.fileExtension)
                    } else {
                        self.copyToClipboard(temp)
                    }
                }
            } catch {
                await MainActor.run {
                    self.setBusy(false, message: "")
                    self.showError(error)
                }
            }
        }
    }

    /// Hands over the recording itself: instant and without quality loss.
    @objc private func saveOriginal() {
        player.pause()
        saveToFile(sourceURL, ext: sourceURL.pathExtension)
    }

    private func setBusy(_ busy: Bool, message: String) {
        isConverting = busy
        window?.standardWindowButton(.closeButton)?.isEnabled = !busy
        convertButton.isEnabled = !busy
        saveOriginalButton.isEnabled = !busy
        formatPopup.isEnabled = !busy
        destinationPopup.isEnabled = !busy
        statusLabel.stringValue = message
        if busy {
            circularProgress.progress = 0
            circularProgress.isHidden = false
            circularProgress.startSpinning()
        } else {
            circularProgress.stopSpinning()
            circularProgress.isHidden = true
        }
    }

    // MARK: - Destinations

    private func saveToFile(_ temp: URL, ext: String) {
        do {
            let dest = try RecordingExportDestination.save(temp, in: defaultDirectory,
                                                           baseName: RecordingController.recordingBaseName(),
                                                           extension: ext)
            didExportOrSave = true
            onExported?(dest)
            NSWorkspace.shared.activateFileViewerSelecting([dest])
            close()
        } catch {
            showError(error)
        }
    }

    private func copyToClipboard(_ temp: URL) {
        // Keep a stable copy so the pasteboard URL stays valid after this window closes.
        let stable = defaultDirectory.appendingPathComponent(temp.lastPathComponent)
        try? FileManager.default.removeItem(at: stable)
        let finalURL = (try? FileManager.default.copyItem(at: temp, to: stable)) != nil ? stable : temp

        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects([finalURL as NSURL])
        if let data = try? Data(contentsOf: finalURL) {
            // Also offer the raw data (helps apps that paste image/video bytes).
            let type = NSPasteboard.PasteboardType(rawValue: finalURL.pathExtension == "gif" ? "com.compuserve.gif" : "public.movie")
            pb.setData(data, forType: type)
        }
        didExportOrSave = true
        statusLabel.stringValue = L10n.tr("Copied to clipboard", "已复制到剪贴板")
        onExported?(finalURL)
        // Brief confirmation, then close.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            self?.close()
        }
    }

    private func showError(_ error: Error) {
        let alert = NSAlert(error: error)
        if let window { alert.beginSheetModal(for: window) } else { alert.runModal() }
    }
}

/// Use the configured recording directory without replacing an older export.
enum RecordingExportDestination {
    static func save(_ source: URL, in directory: URL, baseName: String,
                     extension fileExtension: String) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        for index in 0..<10_000 {
            let name = index == 0 ? baseName : "\(baseName)-\(index)"
            let destination = directory.appendingPathComponent(name).appendingPathExtension(fileExtension)
            if fm.fileExists(atPath: destination.path) { continue }
            do {
                try fm.copyItem(at: source, to: destination)
                try? fm.removeItem(at: source)
                return destination
            } catch let error as NSError where error.domain == NSCocoaErrorDomain &&
                error.code == CocoaError.fileWriteFileExists.rawValue {
                continue
            }
        }
        throw CocoaError(.fileWriteFileExists)
    }
}

// MARK: - NSTextFieldDelegate

extension ExportEditorWindowController: NSTextFieldDelegate {
    func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? NSTextField else { return }
        if field === fpsField { fpsEdited = true; return }
        sizeEdited = true
        scalePopup.selectItem(at: -1)
        // The field's own value updates only when editing ends.
        guard lockButton.state == .on,
              let text = (notification.userInfo?["NSFieldEditor"] as? NSText)?.string,
              let side = Int(text), side > 0 else { return }
        if field === widthField {
            heightField.integerValue = RecordingExportPolicy.lockedSide(
                for: side, sourceSide: nativeSize.width, sourceOther: nativeSize.height)
        } else {
            widthField.integerValue = RecordingExportPolicy.lockedSide(
                for: side, sourceSide: nativeSize.height, sourceOther: nativeSize.width)
        }
    }
}

// MARK: - NSWindowDelegate

extension ExportEditorWindowController: NSWindowDelegate {
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard !isConverting else { return false }
        guard !didExportOrSave else { return true }
        guard !closeConfirmationVisible else { return false }
        closeConfirmationVisible = true
        let wasPlaying = player.rate > 0
        player.pause()
        let sheet = PreviewCloseSheet()
        sender.beginSheet(sheet) { [weak self, weak sender] response in
            guard let self else { return }
            self.closeConfirmationVisible = false
            if response == .alertSecondButtonReturn {
                sender?.close()
            } else if wasPlaying {
                self.player.play()
            }
        }
        return false
    }

    func windowWillClose(_ notification: Notification) {
        player.pause()
        // Exported or deliberately discarded: either way the original is done.
        // Left behind, it would come back as an unsaved recording.
        try? FileManager.default.removeItem(at: sourceURL)
        EditorPresenter.shared.didClose(self)
    }
}

/// Compact confirmation without NSAlert's reserved application-icon area.
@MainActor
private final class PreviewCloseSheet: NSWindow {
    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 440, height: 142),
                   styleMask: [.titled], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        let title = NSTextField(labelWithString: L10n.tr("Close video preview?", "关闭视频预览？"))
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        let message = NSTextField(wrappingLabelWithString: L10n.tr(
            "This recording has not been exported. Closing will discard it and your edits.",
            "当前录屏尚未导出，关闭后将丢弃录屏及本次编辑。"))
        message.font = .systemFont(ofSize: 13)
        message.textColor = .secondaryLabelColor
        message.preferredMaxLayoutWidth = 400
        let keep = NSButton(title: L10n.tr("Continue Editing", "继续编辑"), target: self, action: #selector(keepEditing))
        keep.bezelStyle = .rounded
        keep.keyEquivalent = "\r"
        let discard = NSButton(title: L10n.tr("Discard and Close", "放弃并关闭"), target: self, action: #selector(discardRecording))
        discard.bezelStyle = .rounded
        let buttons = NSStackView(views: [discard, keep])
        buttons.orientation = .horizontal
        buttons.spacing = 12
        guard let content = contentView else { return }
        for view in [title, message, buttons] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            title.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            title.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
            message.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 10),
            message.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            message.trailingAnchor.constraint(equalTo: title.trailingAnchor),
            buttons.topAnchor.constraint(greaterThanOrEqualTo: message.bottomAnchor, constant: 18),
            buttons.trailingAnchor.constraint(equalTo: title.trailingAnchor),
            buttons.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -18)
        ])
        defaultButtonCell = keep.cell as? NSButtonCell
    }

    @objc private func keepEditing() { sheetParent?.endSheet(self, returnCode: .alertFirstButtonReturn) }
    @objc private func discardRecording() { sheetParent?.endSheet(self, returnCode: .alertSecondButtonReturn) }
    override func cancelOperation(_ sender: Any?) { keepEditing() }
}

/// Retains editor windows for their lifetime (NSWindowController would otherwise
/// be deallocated immediately).
@MainActor
final class EditorPresenter {
    static let shared = EditorPresenter()
    private var controllers: [ExportEditorWindowController] = []

    func present(sourceURL: URL, defaultDirectory: URL, captureFPS: Int, onExported: ((URL) -> Void)?) {
        let controller = ExportEditorWindowController(
            sourceURL: sourceURL,
            defaultDirectory: defaultDirectory,
            captureFPS: captureFPS,
            onExported: onExported)
        controllers.append(controller)
        controller.present()
    }

    func didClose(_ controller: ExportEditorWindowController) {
        controllers.removeAll { $0 === controller }
    }
}

// MARK: - Circular progress

/// A rotating progress ring used while a clip is being generated. A faint full
/// track sits under a continuously spinning arc; when a determinate fraction is
/// available it also draws a filled progress arc plus a centered percentage.
@MainActor
final class CircularProgressView: NSView {
    private let backdrop = CAShapeLayer()
    private let track = CAShapeLayer()
    private let spinner = CAShapeLayer()   // rotating indeterminate arc
    private let fill = CAShapeLayer()      // determinate progress arc
    private let percentLabel = NSTextField(labelWithString: "")
    private var indeterminate = true
    private let lineWidth: CGFloat = 6

    /// 0...1 fraction. Setting it switches the view to determinate display.
    var progress: Double = 0 {
        didSet {
            let p = max(0, min(1, progress))
            fill.strokeEnd = CGFloat(p)
            fill.isHidden = indeterminate
            percentLabel.isHidden = indeterminate
            percentLabel.stringValue = "\(Int((p * 100).rounded()))%"
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        guard let host = layer else { return }

        backdrop.fillColor = NSColor.black.withAlphaComponent(0.55).cgColor
        backdrop.strokeColor = nil
        host.addSublayer(backdrop)

        for shape in [track, fill, spinner] {
            shape.fillColor = NSColor.clear.cgColor
            shape.lineWidth = lineWidth
            shape.lineCap = .round
            host.addSublayer(shape)
        }
        track.strokeColor = NSColor.white.withAlphaComponent(0.2).cgColor
        fill.strokeColor = NSColor.controlAccentColor.cgColor
        fill.strokeStart = 0
        fill.strokeEnd = 0
        fill.isHidden = true
        spinner.strokeColor = NSColor.white.cgColor
        spinner.strokeStart = 0
        spinner.strokeEnd = 0.25   // quarter-circle that rotates

        percentLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        percentLabel.textColor = .white
        percentLabel.alignment = .center
        percentLabel.isHidden = true
        percentLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(percentLabel)
        NSLayoutConstraint.activate([
            percentLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            percentLabel.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not implemented") }

    override func layout() {
        super.layout()
        let b = bounds
        backdrop.frame = b
        backdrop.path = CGPath(roundedRect: b, cornerWidth: 16, cornerHeight: 16, transform: nil)

        let inset = lineWidth + 8
        let ring = b.insetBy(dx: inset, dy: inset)
        let radius = min(ring.width, ring.height) / 2
        let center = CGPoint(x: b.midX, y: b.midY)
        let circle = CGMutablePath()
        circle.addArc(center: center, radius: radius,
                      startAngle: -.pi / 2, endAngle: 1.5 * .pi, clockwise: false)

        for shape in [track, fill, spinner] {
            shape.frame = b
            shape.path = circle
            // Rotate around the view center.
            shape.anchorPoint = CGPoint(x: 0.5, y: 0.5)
            shape.position = center
            shape.bounds = b
        }
    }

    func setIndeterminate(_ value: Bool) {
        indeterminate = value
        fill.isHidden = value
        percentLabel.isHidden = value
    }

    func startSpinning() {
        let rotation = CABasicAnimation(keyPath: "transform.rotation.z")
        rotation.fromValue = 0
        rotation.toValue = -2 * Double.pi   // clockwise on screen
        rotation.duration = 1.0
        rotation.repeatCount = .infinity
        rotation.isRemovedOnCompletion = false
        spinner.add(rotation, forKey: "spin")
    }

    func stopSpinning() {
        spinner.removeAnimation(forKey: "spin")
    }
}
