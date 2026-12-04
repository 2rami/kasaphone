import Cocoa
import FlutterMacOS

@main
class AppDelegate: FlutterAppDelegate {
  // 창을 닫아도 앱은 남는다 — 전화가 걸려 오거나 통화 중일 수 있다. 독 아이콘을 누르면 창을 다시 연다
  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return false
  }

  override func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    if !flag {
      mainFlutterWindow?.makeKeyAndOrderFront(self)
    }
    return true
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }
}
