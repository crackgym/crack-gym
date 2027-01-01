import Capacitor
import UIKit
import WidgetKit

/// 홈 화면 위젯에 열쇠를 넘김. 앱 화면(app.jsx의 useWidgets)이 부름. 위젯 쪽은 CrackWidgets 폴더
@objc(CrackWidgetsPlugin)
class CrackWidgetsPlugin: CAPPlugin, CAPBridgedPlugin {
    let identifier = "CrackWidgetsPlugin"
    let jsName = "CrackWidgets"
    let pluginMethods: [CAPPluginMethod] = [CAPPluginMethod(name: "update", returnType: CAPPluginReturnPromise), CAPPluginMethod(name: "clear", returnType: CAPPluginReturnPromise)]
    private let box = UserDefaults(suiteName: "group.com.crackgym.app")

    @objc func update(_ call: CAPPluginCall) {
        guard let url = call.getString("url"), let key = call.getString("key"), let token = call.getString("token") else { call.reject("bad args"); return }
        if (box?.dictionary(forKey: "config") as? [String: String])?["token"] != token { box?.removeObject(forKey: "feed") } // 다른 계정의 내용이 남지 않게
        box?.set(["url": url, "key": key, "token": token, "theme": call.getString("theme") ?? "dark", "week": call.getString("week") ?? "name"], forKey: "config")
        WidgetCenter.shared.reloadAllTimelines(); call.resolve()
    }
    @objc func clear(_ call: CAPPluginCall) {
        box?.removeObject(forKey: "config"); box?.removeObject(forKey: "feed")
        WidgetCenter.shared.reloadAllTimelines(); call.resolve()
    }
}
class MainViewController: CAPBridgeViewController {
    override open func capacitorDidLoad() { bridge?.registerPluginInstance(CrackWidgetsPlugin()) }
}
