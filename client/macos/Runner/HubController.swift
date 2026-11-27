import AppKit
import FlutterMacOS
import SwiftUI

struct HubFile: Identifiable, Equatable {
  let id: String
  let name: String
  let size: Int64
  let device: String
  let expiry: Date

  init?(_ data: [String: Any]) {
    guard let id = data["id"] as? String,
          let name = data["name"] as? String,
          let size = data["size"] as? NSNumber,
          let device = data["device"] as? String,
          let expires = data["expires"] as? Double else { return nil }
    self.id = id
    self.name = name
    self.size = size.int64Value
    self.device = device
    self.expiry = Date(timeIntervalSince1970: expires)
  }
}

struct HubSnapshot: Equatable {
  var ready = false
  var signedIn = false
  var online = false
  var transferring = false
  var transferLabel = ""
  var progress: Double?
  var status = ""
  var clipText: String?
  var clipDevice: String?
  var files: [HubFile] = []

  init() {}

  init(_ data: [String: Any]) {
    ready = data["ready"] as? Bool ?? false
    signedIn = data["signedIn"] as? Bool ?? false
    online = data["online"] as? Bool ?? false
    transferring = data["transferring"] as? Bool ?? false
    transferLabel = data["transferLabel"] as? String ?? ""
    progress = data["progress"] as? Double
    status = data["status"] as? String ?? ""
    clipText = data["clipText"] as? String
    clipDevice = data["clipDevice"] as? String
    files = (data["files"] as? [[String: Any]] ?? []).compactMap(HubFile.init)
  }
}

private struct HubError: LocalizedError {
  let errorDescription: String?
  init(_ message: String) { errorDescription = message }
}

@MainActor
final class HubController: NSObject, ObservableObject {
  @Published private(set) var snapshot = HubSnapshot()
  @Published private(set) var busy = false
  @Published private(set) var dropping = false
  @Published private(set) var notice = ""
  @Published private(set) var noticeIsError = false

  private let channel: FlutterMethodChannel
  private let openMainWindow: () -> Void
  private var statusItem: NSStatusItem?
  private var hoverSince: TimeInterval?
  private var awaySince: TimeInterval?
  private var pinned = false
  private var rearm = false
  private var choosing = false
  private lazy var panel: HubPanel = {
    let window = HubPanel(
      contentRect: NSRect(x: 0, y: 0, width: 432, height: 454),
      styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel],
      backing: .buffered,
      defer: true
    )
    window.title = "FileRelay HuB"
    window.titleVisibility = .hidden
    window.titlebarAppearsTransparent = true
    window.isMovable = false
    window.isOpaque = false
    window.backgroundColor = .clear
    window.hasShadow = true
    window.isFloatingPanel = true
    window.hidesOnDeactivate = false
    window.becomesKeyOnlyIfNeeded = false
    window.isExcludedFromWindowsMenu = true
    window.level = .statusBar
    window.animationBehavior = .none
    window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    window.contentView = HubHostingView(rootView: HubView(hub: self))
    window.hub = self
    window.registerForDraggedTypes([.fileURL, .png, .tiff, .string])
    return window
  }()

  var canTransfer: Bool { snapshot.signedIn && !busy && !snapshot.transferring }

  init(messenger: FlutterBinaryMessenger, openMainWindow: @escaping () -> Void) {
    self.openMainWindow = openMainWindow
    channel = FlutterMethodChannel(name: "file_relay/desktop_hub", binaryMessenger: messenger)
    super.init()
    channel.setMethodCallHandler { [weak self] call, respond in
      if call.method == "show" {
        if let screen = NSApp.mainWindow?.screen ?? NSScreen.main { self?.showPinned(on: screen) }
        respond(nil)
        return
      }
      guard call.method == "snapshot", let data = call.arguments as? [String: Any] else {
        respond(FlutterMethodNotImplemented)
        return
      }
      self?.receive(HubSnapshot(data))
      respond(nil)
    }
  }

  func start() {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    item.button?.image = NSImage(
      systemSymbolName: "tray.and.arrow.up", accessibilityDescription: "FileRelay"
    )
    item.button?.toolTip = "FileRelay"

    let menu = NSMenu()
    let openHub = menu.addItem(withTitle: "打开 HuB", action: #selector(showFromMenu), keyEquivalent: "")
    openHub.target = self
    let openApp = menu.addItem(withTitle: "打开 FileRelay", action: #selector(showMain), keyEquivalent: "")
    openApp.target = self
    menu.addItem(.separator())
    let quit = menu.addItem(withTitle: "退出 FileRelay", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    quit.target = NSApp
    item.menu = menu
    statusItem = item

    // Poll the pointer across apps, including during drags. No event tap or
    // invisible window at the screen edge is needed.
    let timer = Timer(timeInterval: 1.0 / 30, target: self, selector: #selector(trackPointer), userInfo: nil, repeats: true)
    RunLoop.main.add(timer, forMode: .common)
  }

  private func receive(_ next: HubSnapshot) {
    if snapshot.signedIn && !next.signedIn {
      notice = ""
      noticeIsError = false
    }
    if snapshot != next { snapshot = next }
  }

  @objc private func trackPointer() {
    let point = NSEvent.mouseLocation
    let screen = NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) }
    let now = ProcessInfo.processInfo.systemUptime
    let atEdge = screen.map { screen in
      let distance = screen.frame.maxY - point.y
      let inset = screen.safeAreaInsets.top
      let atTop = distance <= 4
      let belowNotch = inset > 0 && abs(distance - inset) <= 3
      return abs(point.x - screen.frame.midX) <= 64 && (atTop || belowNotch)
    } ?? false

    if panel.isVisible {
      let frame = panel.frame
      let inPanelOrApproach = point.x >= frame.minX - 6 && point.x <= frame.maxX + 6
        && point.y >= frame.minY - 6 && point.y <= frame.maxY + 72
      if pinned || choosing || inPanelOrApproach {
        awaySince = nil
      } else {
        awaySince = awaySince ?? now
        if now - (awaySince ?? now) >= 0.4 { dismiss() }
      }
      return
    }

    guard atEdge, let screen else {
      hoverSince = nil
      rearm = false
      return
    }
    guard !rearm else { return }
    hoverSince = hoverSince ?? now
    if NSEvent.pressedMouseButtons != 0 || now - (hoverSince ?? now) >= 0.16 {
      show(on: screen)
    }
  }

  private func show(on screen: NSScreen) {
    let size = panel.frame.size
    let top = min(screen.visibleFrame.maxY, screen.frame.maxY - screen.safeAreaInsets.top)
    panel.setFrameOrigin(NSPoint(x: screen.frame.midX - size.width / 2, y: top - 4 - size.height))
    panel.orderFrontRegardless()
    channel.invokeMethod("refresh", arguments: nil)
  }

  @objc private func showFromMenu() {
    guard let screen = statusItem?.button?.window?.screen ?? NSScreen.main else { return }
    showPinned(on: screen)
  }

  func showPinned(on screen: NSScreen) {
    pinned = true
    show(on: screen)
    panel.makeKey()
  }

  @objc func showMain() {
    dismiss()
    openMainWindow()
  }

  func dismiss() {
    panel.orderOut(nil)
    hoverSince = nil
    awaySince = nil
    pinned = false
    rearm = true
    setDropping(false)
  }

  func setDropping(_ value: Bool) {
    if dropping != value { dropping = value }
  }

  func receive(_ pasteboard: NSPasteboard) -> Bool {
    guard canTransfer else { return false }
    let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
    if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL],
       !urls.isEmpty {
      upload(urls)
      return true
    }
    if let png = pasteboard.data(forType: .png)
      ?? pasteboard.data(forType: .tiff).flatMap({ NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) }) {
      run { [self] in
        let folder = try makeStagingFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let filename = "图片-\(Int(Date().timeIntervalSince1970 * 1000)).png"
        let url = folder.appendingPathComponent(filename)
        try png.write(to: url)
        return try await uploadFiles([url])
      }
      return true
    }
    if let text = pasteboard.string(forType: .string), !text.isEmpty {
      run { [self] in
        _ = try await call("sendText", text)
        return "文本已同步"
      }
      return true
    }
    return false
  }

  func paste() {
    guard canTransfer else { return }
    if !receive(.general) {
      showNotice("剪贴板没有可传输的文件、图片或文本", isError: true)
    }
  }

  func chooseFiles() {
    guard canTransfer else { return }
    let dialog = NSOpenPanel()
    dialog.canChooseDirectories = false
    dialog.allowsMultipleSelection = true
    run { [self] in
      guard await select(using: dialog) else { return "" }
      return try await uploadFiles(dialog.urls)
    }
  }

  private func upload(_ urls: [URL]) {
    let scoped = urls.filter { $0.startAccessingSecurityScopedResource() }
    run { [self] in
      defer { scoped.forEach { $0.stopAccessingSecurityScopedResource() } }
      return try await uploadFiles(urls)
    }
  }

  private func uploadFiles(_ urls: [URL]) async throws -> String {
    let result = try await call("uploadFiles", urls.map(\.path)) as? [String: Any]
    guard let count = result?["uploaded"] as? Int,
          let failures = result?["failures"] as? [String] else {
      throw HubError("未收到上传结果，请刷新列表确认")
    }
    if let first = failures.first {
      let extra = failures.count > 1 ? "（另有 \(failures.count - 1) 项失败）" : ""
      throw HubError("已上传 \(count) / \(urls.count) 项。\(first)\(extra)")
    }
    return "已上传 \(count) 项"
  }

  func copyText() {
    run { [self] in
      _ = try await call("copyText")
      return "已复制文本"
    }
  }

  func save(_ file: HubFile) {
    run { [self] in
      let dialog = NSSavePanel()
      dialog.nameFieldStringValue = file.name
      guard await select(using: dialog), let destination = dialog.url else { return "" }
      guard !FileManager.default.fileExists(atPath: destination.path) else {
        throw HubError("文件已存在，请换一个名称")
      }
      let staging = try await download(file)
      defer { try? FileManager.default.removeItem(at: staging.deletingLastPathComponent()) }
      let scoped = destination.startAccessingSecurityScopedResource()
      defer { if scoped { destination.stopAccessingSecurityScopedResource() } }
      try await Task.detached(priority: .userInitiated) {
        try FileManager.default.moveItem(at: staging, to: destination)
      }.value
      return "已保存 \(file.name)"
    }
  }

  func copyImage(_ file: HubFile) {
    run { [self] in
      let staging = try await download(file)
      defer { try? FileManager.default.removeItem(at: staging.deletingLastPathComponent()) }
      guard let image = NSImage(contentsOf: staging), image.isValid else {
        throw HubError("无法读取此图片格式")
      }
      let clipboard = NSPasteboard.general
      clipboard.clearContents()
      guard clipboard.writeObjects([image]) else {
        throw HubError("无法写入系统剪贴板")
      }
      return "已复制图片"
    }
  }

  private func download(_ file: HubFile) async throws -> URL {
    guard let path = try await call("download", file.id) as? String else {
      throw HubError("未收到文件")
    }
    return URL(fileURLWithPath: path)
  }

  private func select(using dialog: NSSavePanel) async -> Bool {
    choosing = true
    defer { choosing = false }
    NSApp.activate(ignoringOtherApps: true)
    return await withCheckedContinuation { continuation in
      dialog.begin { response in continuation.resume(returning: response == .OK) }
    }
  }

  private func makeStagingFolder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    return folder
  }

  private func showNotice(_ message: String, isError: Bool) {
    notice = message
    noticeIsError = isError
  }

  private func run(_ operation: @escaping () async throws -> String) {
    guard canTransfer else { return }
    busy = true
    showNotice("", isError: false)
    Task {
      defer { busy = false }
      do {
        let message = try await operation()
        if snapshot.signedIn { showNotice(message, isError: false) }
      } catch {
        if snapshot.signedIn { showNotice(error.localizedDescription, isError: true) }
      }
    }
  }

  private func call(_ method: String, _ arguments: Any? = nil) async throws -> Any? {
    try await withCheckedThrowingContinuation { continuation in
      channel.invokeMethod(method, arguments: arguments) { response in
        if let failure = response as? FlutterError {
          continuation.resume(throwing: HubError(failure.message ?? "操作未完成"))
        } else if (response as AnyObject?) === FlutterMethodNotImplemented {
          continuation.resume(throwing: HubError("FileRelay 尚未就绪"))
        } else {
          continuation.resume(returning: response)
        }
      }
    }
  }
}

private final class HubHostingView: NSHostingView<HubView> {
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private final class HubPanel: NSPanel, NSDraggingDestination {
  weak var hub: HubController?
  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { false }

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    if event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command,
       event.charactersIgnoringModifiers?.lowercased() == "v" {
      hub?.paste()
      return true
    }
    return super.performKeyEquivalent(with: event)
  }

  override func keyDown(with event: NSEvent) {
    if event.keyCode == 53 {
      hub?.dismiss()
    } else {
      super.keyDown(with: event)
    }
  }

  func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
    draggingUpdated(sender)
  }

  func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
    let accepting = hub?.canTransfer == true && sender.draggingSourceOperationMask.contains(.copy)
    hub?.setDropping(accepting)
    return accepting ? .copy : []
  }

  func draggingExited(_ sender: NSDraggingInfo?) {
    hub?.setDropping(false)
  }

  func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
    hub?.canTransfer == true
  }

  func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    hub?.setDropping(false)
    return hub?.receive(sender.draggingPasteboard) == true
  }
}
