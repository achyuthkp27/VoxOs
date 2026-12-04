import Foundation
import Testing

@testable import VoxOS

/// Who a message goes to and when WhatsApp's Send is pressed. A wrong number or a wrong press
/// sends a real message to the wrong person, so the rules are checked here without Contacts,
/// WhatsApp or the network.
@Suite
struct AgentContactsWhatsAppTests {
    private func contact(_ name: String, phones: [String] = [], emails: [String] = []) -> AgentContacts.Contact {
        AgentContacts.Contact(name: name, phones: phones, emails: emails)
    }

    // MARK: Numbers

    @Test func callingCodesComeFromTheRegion() {
        #expect(AgentContacts.callingCode(forRegion: "IN") == "91")
        #expect(AgentContacts.callingCode(forRegion: "us") == "1")
        #expect(AgentContacts.callingCode(forRegion: "GB") == "44")
        #expect(AgentContacts.callingCode(forRegion: "ZZ") == nil)
    }

    @Test func numbersBecomeInternationalDigits() {
        #expect(AgentContacts.internationalDigits("+91 98765 43210", region: "US") == "919876543210")
        #expect(AgentContacts.internationalDigits("0049 30 1234567", region: "IN") == "49301234567")
        #expect(AgentContacts.internationalDigits("098765 43210", region: "IN") == "919876543210")
        #expect(AgentContacts.internationalDigits("98765 43210", region: "IN") == "919876543210")
        #expect(AgentContacts.internationalDigits("(415) 555-0100", region: "US") == "14155550100")
        // Already written with the code but without "+".
        #expect(AgentContacts.internationalDigits("919876543210", region: "IN") == "919876543210")
        // A local number that merely starts with the code's digits keeps getting the code.
        #expect(AgentContacts.internationalDigits("9123456789", region: "IN") == "919123456789")
        #expect(AgentContacts.internationalDigits("98765 43210", region: nil) == nil)
        #expect(AgentContacts.internationalDigits("123", region: "IN") == nil)
    }

    @Test func namesAreToldFromAddresses() {
        #expect(!AgentContacts.isAddress("Pandu"))
        #expect(!AgentContacts.isAddress("Room 101"))
        #expect(AgentContacts.isAddress("+91 98765 43210"))
        #expect(AgentContacts.isAddress("(415) 555-0100"))
        #expect(AgentContacts.isAddress("pandu@example.com"))
    }

    // MARK: Matching

    @Test func exactNamesRankFirst() {
        let ranked = AgentContacts.ranked(
            [contact("Pandurang Rao"), contact("Sri Pandu"), contact("Pandu")], for: "pandu")
        #expect(ranked.map(\.name) == ["Pandu", "Sri Pandu", "Pandurang Rao"])
    }

    @Test func oneExactMatchResolvesAmongPrefixMatches() {
        let result = AgentContacts.resolve(
            [contact("Pandu", phones: ["+91 98765 43210"]), contact("Pandurang", phones: ["+91 90000 00000"])],
            query: "Pandu", channel: .whatsApp, region: "IN")
        #expect(result == .resolved("919876543210", name: "Pandu"))
    }

    @Test func twoPeopleWithTheNameAreAmbiguous() {
        let result = AgentContacts.resolve(
            [contact("Pandu A", phones: ["+911111111111"]), contact("Pandu B", phones: ["+912222222222"])],
            query: "Pandu", channel: .whatsApp, region: "IN")
        guard case .ambiguous(let options) = result else {
            Issue.record("expected a choice, got \(result)")
            return
        }
        #expect(options.count == 2)
    }

    @Test func onePersonWithTwoNumbersIsAmbiguous() {
        let result = AgentContacts.resolve(
            [contact("Pandu", phones: ["+91 98765 43210", "080 2222 3333"])],
            query: "Pandu", channel: .whatsApp, region: "IN")
        #expect(result == .ambiguous(["Pandu: +919876543210", "Pandu: +918022223333"]))
    }

    @Test func theSameNumberWrittenTwiceIsOneNumber() {
        let result = AgentContacts.resolve(
            [contact("Pandu", phones: ["+91 98765 43210", "098765 43210"])],
            query: "Pandu", channel: .whatsApp, region: "IN")
        #expect(result == .resolved("919876543210", name: "Pandu"))
    }

    @Test func missingDetailsAreReported() {
        #expect(
            AgentContacts.resolve([contact("Pandu", emails: ["p@x.com"])], query: "Pandu", channel: .whatsApp)
                == .missingDetail(name: "Pandu"))
        #expect(
            AgentContacts.resolve([contact("Pandu", emails: ["p@x.com"])], query: "Pandu", channel: .iMessage)
                == .resolved("p@x.com", name: "Pandu"))
        #expect(AgentContacts.resolve([], query: "Pandu", channel: .iMessage) == .notFound)
    }

    @Test func iMessageGetsANumberWithPlus() {
        #expect(
            AgentContacts.resolve(
                [contact("Pandu", phones: ["98765 43210"])], query: "Pandu", channel: .iMessage, region: "IN")
                == .resolved("+919876543210", name: "Pandu"))
    }

    @Test func unresolvedRecipientsTellTheModelWhatToAsk() {
        let ambiguous = AgentContacts.unresolvedMessage(.ambiguous(["A", "B"]), to: "Pandu", channel: .whatsApp)
        #expect(ambiguous?.contains("Ask the user which one") == true)
        #expect(
            AgentContacts.unresolvedMessage(.notFound, to: "Pandu", channel: .whatsApp)?.contains("country code")
                == true)
        #expect(AgentContacts.unresolvedMessage(.resolved("1", name: nil), to: "x", channel: .whatsApp) == nil)
    }

    // MARK: WhatsApp

    @Test func linksCarryTheNumberAndEncodedText() throws {
        let url = try #require(AgentWhatsApp.appURL(phone: "919876543210", text: "hi & bye?"))
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        #expect(url.scheme == "whatsapp")
        #expect(items?.first { $0.name == "phone" }?.value == "919876543210")
        #expect(items?.first { $0.name == "text" }?.value == "hi & bye?")
        let noPhone = try #require(AgentWhatsApp.appURL(phone: "", text: "hi"))
        #expect(URLComponents(url: noPhone, resolvingAgainstBaseURL: false)?.queryItems?.map(\.name) == ["text"])
    }

    /// Return is pressed only when the box holds this message, never an empty or other one.
    @Test func sendWaitsForTheExactMessageInTheBox() {
        #expect(AgentWhatsApp.composerHolds(" hi\n", text: "hi"))
        #expect(AgentWhatsApp.composerHolds("see  you\nat 5", text: "see you at 5"))
        #expect(!AgentWhatsApp.composerHolds("", text: "hi"))
        #expect(!AgentWhatsApp.composerHolds(nil, text: "hi"))
        #expect(!AgentWhatsApp.composerHolds("hi there", text: "hi"))
        #expect(!AgentWhatsApp.composerHolds("", text: "  "))
    }
}
