import AppKit
import AuthenticationServices
import CryptoKit

@MainActor
final class GoogleMailSignIn: NSObject, ASWebAuthenticationPresentationContextProviding {
    static var clientID: String {
        Bundle.main.object(forInfoDictionaryKey: "GoogleOAuthClientID") as? String ?? ""
    }

    private var session: ASWebAuthenticationSession?
    private let window: NSWindow

    init(window: NSWindow) { self.window = window }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor { window }
    func cancel() { session?.cancel() }

    func authorize(address: String) async throws -> (MailIdentity, String) {
        let client = Self.clientID
        let scheme = client.split(separator: ".").reversed().joined(separator: ".")
        let redirect = scheme + ":/oauthredirect"
        let verifier = UUID().uuidString + UUID().uuidString
        let state = UUID().uuidString
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        var url = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        url.queryItems = ["client_id": client, "redirect_uri": redirect, "response_type": "code",
                          "scope": "email https://mail.google.com/", "state": state, "login_hint": address,
                          "access_type": "offline", "prompt": "consent", "code_challenge": challenge,
                          "code_challenge_method": "S256"].map(URLQueryItem.init)
        let callback: URL = try await withCheckedThrowingContinuation { continuation in
            let auth = ASWebAuthenticationSession(url: url.url!, callbackURLScheme: scheme) { url, error in
                if let url { continuation.resume(returning: url) }
                else { continuation.resume(throwing: error ?? CancellationError()) }
            }
            session = auth
            auth.presentationContextProvider = self
            if !auth.start() { continuation.resume(throwing: LinkMailError.message("Couldn’t open Google sign-in.")) }
        }
        session = nil
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard callback.path == "/oauthredirect", items.first(where: { $0.name == "state" })?.value == state,
              let code = items.first(where: { $0.name == "code" })?.value else {
            throw LinkMailError.message("Google sign-in was cancelled or access was declined.")
        }
        let tokens = try await Self.exchange(["client_id": client, "code_verifier": verifier, "code": code,
                                              "redirect_uri": redirect, "grant_type": "authorization_code"])
        guard let refresh = tokens.refresh_token else { throw LinkMailError.message("Sign in again to allow offline mailbox access.") }
        var profile = URLRequest(url: URL(string: "https://www.googleapis.com/oauth2/v2/userinfo")!)
        profile.setValue("Bearer " + tokens.access_token, forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: profile)
        struct Profile: Decodable { let email: String; let verified_email: Bool }
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let user = try? JSONDecoder().decode(Profile.self, from: data), user.verified_email else {
            throw LinkMailError.message("Google could not verify the mailbox address.")
        }
        let id = UUID().uuidString
        return (MailIdentity(id: id, name: user.email, address: user.email, provider: .gmail,
                             credentialKey: id, oauthClientID: client), refresh)
    }

    static func accessToken(client: String, refresh: String) async throws -> String {
        try await exchange(["client_id": client, "refresh_token": refresh, "grant_type": "refresh_token"]).access_token
    }

    private struct Tokens: Decodable { let access_token: String; let refresh_token: String? }
    private static func exchange(_ fields: [String: String]) async throws -> Tokens {
        var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var components = URLComponents()
        components.queryItems = fields.map(URLQueryItem.init)
        request.httpBody = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B").data(using: .utf8)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw LinkMailError.message("Google could not authorize mailbox access. Reconnect this account.")
        }
        return try JSONDecoder().decode(Tokens.self, from: data)
    }
}
