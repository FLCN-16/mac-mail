import Foundation
import MailCore
import Testing

/// R3 pure logic: one-time-code detection (NCH-01), receipt header
/// assembly/parsing (RCP-01/02), MDN assembly/parsing (RCP-03), and the
/// notch presentation policy (NCH-07/08).
@Suite("R3 — Receipts, codes, and notch policy")
struct R3ReceiptsAndCodesTests {

    // MARK: One-time code detection (NCH-01)

    @Test("OTP detection finds keyword-adjacent digit runs")
    func otpDetection() {
        #expect(OneTimeCodeDetector.extractCode(in: "Your verification code is 482913. It expires soon.") == "482913")
        #expect(OneTimeCodeDetector.extractCode(in: "Your OTP: 0042") == "0042")
        #expect(OneTimeCodeDetector.extractCode(in: "Passcode: 123 456") == "123 456")
        #expect(OneTimeCodeDetector.extractCode(in: "Use code 98765432 to sign in.") == "98765432")
    }

    @Test("OTP detection ignores numbers without a keyword and long digit runs")
    func otpNegativeCases() {
        #expect(OneTimeCodeDetector.extractCode(in: "Your order total is $1,234.56") == nil)
        #expect(OneTimeCodeDetector.extractCode(in: "Call us at 555 123 4567") == nil)
        #expect(OneTimeCodeDetector.extractCode(in: "Invoice 20240001 is attached") == nil)
        #expect(OneTimeCodeDetector.extractCode(in: "The year 1999 was great") == nil)
        #expect(OneTimeCodeDetector.extractCode(in: "Tracking code 1234567890123 is long") == nil)
    }

    // MARK: Receipt headers (RCP-01, RCP-02)

    @Test("Receipt header assembly uses the standard header name")
    func receiptHeaderAssembly() {
        let headers = ReadReceiptHeaders.headers(replyAddress: "me@example.com")
        #expect(headers["Disposition-Notification-To"] == "me@example.com")
        #expect(headers.count == 1)
    }

    @Test("Receipt request parsing accepts case, mailto, and angle forms")
    func receiptRequestParsing() {
        let headers = [
            HeaderField(name: "Disposition-Notification-To", value: "<sender@partner.com>"),
            HeaderField(name: "disposition-notification-to", value: "mailto:other@partner.com"),
            HeaderField(name: "Disposition-Notification-To", value: "not-an-address"),
            HeaderField(name: "X-Other", value: "<sender@partner.com>"),
        ]
        #expect(ReadReceiptHeaders.requestedReplyAddress(in: headers) == "sender@partner.com")
        #expect(ReadReceiptHeaders.requestedReplyAddress(in: [headers[1]]) == "other@partner.com")
        #expect(ReadReceiptHeaders.requestedReplyAddress(in: [headers[2]]) == nil)
        #expect(ReadReceiptHeaders.requestedReplyAddress(in: [headers[3]]) == nil)
        #expect(ReadReceiptHeaders.requestedReplyAddress(in: []) == nil)
    }

    // MARK: MDN assembly and parsing (RCP-03)

    @Test("MDN assembly produces a parseable multipart report")
    func mdnRoundTrip() {
        let data = MDN.reportMessage(
            from: "me@example.com",
            to: "sender@partner.com",
            originalSubject: "Quarterly numbers",
            originalMessageID: "<orig-1@partner.com>",
            disposition: .displayed,
            finalRecipient: "me@example.com",
            messageID: "<mdn-1@example.com>"
        )
        let body = String(data: data, encoding: .utf8)!
        #expect(body.contains("Subject: Read: Quarterly numbers"))
        #expect(body.contains("report-type=disposition-notification"))
        #expect(body.contains("Content-Type: message/disposition-notification"))
        let report = MDN.parseReport(body)
        #expect(report?.originalMessageID == "<orig-1@partner.com>")
        #expect(report?.disposition == .displayed)
        #expect(report?.finalRecipient == "me@example.com")
    }

    @Test("MDN parsing reads a bare report body and rejects reports without a disposition")
    func mdnParseBareBody() {
        let bare = """
        Reporting-UA: OtherMail
        Final-Recipient: rfc822; them@example.net
        Original-Message-ID: <abc@def.org>
        Disposition: manual-action/MDN-sent-automatically; displayed
        """
        let report = MDN.parseReport(bare)
        #expect(report?.originalMessageID == "<abc@def.org>")
        #expect(report?.disposition == .displayed)
        #expect(report?.finalRecipient == "them@example.net")

        #expect(MDN.parseReport("Reporting-UA: OtherMail\nFinal-Recipient: rfc822; x@y.z") == nil)
    }

    // MARK: Notch policy (NCH-07, NCH-08)

    @Test("Notch policy honors the settings toggle and Focus suppression")
    func notchPolicy() {
        #expect(NotchPolicy.shouldPresent(notchEnabled: true, focusSuppresses: nil) == true)
        #expect(NotchPolicy.shouldPresent(notchEnabled: true, focusSuppresses: false) == true)
        #expect(NotchPolicy.shouldPresent(notchEnabled: true, focusSuppresses: true) == false)
        #expect(NotchPolicy.shouldPresent(notchEnabled: false, focusSuppresses: nil) == false)
        #expect(NotchPolicy.shouldPresent(notchEnabled: false, focusSuppresses: false) == false)
    }
}
