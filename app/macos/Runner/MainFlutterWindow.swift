import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  private var platformBridge: LoopPlatformBridge?
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)
    platformBridge = LoopPlatformBridge(messenger: flutterViewController.engine.binaryMessenger)
    title = "LoopChat"
    minSize = NSSize(width: 360, height: 480)

    super.awakeFromNib()
  }
}
