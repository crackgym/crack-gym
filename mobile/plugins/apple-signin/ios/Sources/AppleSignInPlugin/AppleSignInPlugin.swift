import AuthenticationServices
import Capacitor
import CryptoKit
import UIKit

/// 아이폰 기본 애플 로그인 창. nonce는 여기서 만들어 해시만 애플에 보내고, 원래 값은 서버(Supabase)가 확인하도록 돌려줌.
@objc(AppleSignInPlugin)
public class AppleSignInPlugin: CAPPlugin, CAPBridgedPlugin {
    public let identifier = "AppleSignInPlugin"
    public let jsName = "AppleSignIn"
    public let pluginMethods: [CAPPluginMethod] = [
        CAPPluginMethod(name: "authorize", returnType: CAPPluginReturnPromise)
    ]
    private var pending: CAPPluginCall?
    private var nonce = ""
    private var controller: ASAuthorizationController?

    @objc func authorize(_ call: CAPPluginCall) {
        DispatchQueue.main.async {
            if self.pending != nil { call.reject("이미 애플 로그인 창이 열려 있어요", "busy"); return }
            self.pending = call
            self.nonce = UUID().uuidString + UUID().uuidString
            let request = ASAuthorizationAppleIDProvider().createRequest()
            request.requestedScopes = [.fullName, .email]
            request.nonce = SHA256.hash(data: Data(self.nonce.utf8)).map { String(format: "%02x", $0) }.joined()
            let controller = ASAuthorizationController(authorizationRequests: [request])
            controller.delegate = self
            controller.presentationContextProvider = self
            self.controller = controller
            controller.performRequests()
        }
    }

    private func finish(_ body: (CAPPluginCall) -> Void) {
        if let call = pending { body(call) }
        pending = nil
        controller = nil
    }
}

extension AppleSignInPlugin: ASAuthorizationControllerDelegate {
    public func authorizationController(controller: ASAuthorizationController, didCompleteWithAuthorization authorization: ASAuthorization) {
        guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
              let tokenData = credential.identityToken, let token = String(data: tokenData, encoding: .utf8) else {
            finish { $0.reject("애플에서 로그인 정보를 받지 못했어요", "failed") }
            return
        }
        // 이름은 처음 로그인할 때 한 번만 옴. 한국어 이름은 성+이름을 붙여 씀
        var name = ""
        if let full = credential.fullName {
            name = PersonNameComponentsFormatter.localizedString(from: full, style: .default)
        }
        let code = credential.authorizationCode.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        finish { $0.resolve(["identityToken": token, "authorizationCode": code, "nonce": nonce, "name": name]) }
    }

    public func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: Error) {
        let canceled = (error as? ASAuthorizationError)?.code == .canceled
        finish { $0.reject(error.localizedDescription, canceled ? "canceled" : "failed") }
    }
}

extension AppleSignInPlugin: ASAuthorizationControllerPresentationContextProviding {
    public func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
        return bridge?.viewController?.view.window ?? ASPresentationAnchor()
    }
}
