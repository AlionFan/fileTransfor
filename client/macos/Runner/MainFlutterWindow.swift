import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  private var hub: HubController?

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)
    self.contentMinSize = NSSize(width: 480, height: 390)

    RegisterGeneratedPlugins(registry: flutterViewController)
    hub = HubController(messenger: flutterViewController.engine.binaryMessenger) { [weak self] in
      NSApp.activate(ignoringOtherApps: true)
      self?.makeKeyAndOrderFront(nil)
    }
    DispatchQueue.main.async { [weak self] in self?.hub?.start() }

    super.awakeFromNib()
  }

  func showHub() {
    guard let screen = screen ?? NSScreen.main else { return }
    hub?.showPinned(on: screen)
  }
}
