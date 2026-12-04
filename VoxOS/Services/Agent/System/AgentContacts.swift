import Contacts
import Foundation

/// The user's Contacts, read through the Contacts framework: who "Pandu" is, and the number or
/// address a message to them goes to. Read-only; nothing here writes a contact.
///
/// The matching and number rules are pure and tested; only `search` touches the store, and it
/// asks for access the first time it is used, never at launch.
enum AgentContacts {
    struct Contact: Equatable, Sendable {
        let name: String
        let phones: [String]
        let emails: [String]
    }

    enum SearchError: Error, Equatable {
        case denied
        case failed(String)

        var message: String {
            switch self {
            case .denied:
                return
                    "VoxOS cannot read Contacts. Allow it in System Settings → Privacy & Security → Contacts, then ask again."
            case .failed(let detail):
                return "Contacts lookup failed: \(detail)"
            }
        }
    }

    /// What a recipient the model named comes to.
    enum Resolution: Equatable {
        /// A number or address to use, and the contact's name when it came from Contacts.
        case resolved(String, name: String?)
        /// Several people, or one person with several numbers: the user has to pick.
        case ambiguous([String])
        case notFound
        /// The contact exists but has nothing of the kind asked for (no phone, say).
        case missingDetail(name: String)
        /// Contacts could not be read; the message says what the user can do.
        case unavailable(String)
    }

    enum Channel {
        /// WhatsApp: an international number, digits only.
        case whatsApp
        /// iMessage: a phone number in international form, or an email address.
        case iMessage
    }

    // MARK: - Store

    /// Contacts whose name matches `query`, best match first. Asks for access when it was
    /// never asked; a denial is reported, not retried.
    static func search(_ query: String) async -> Result<[Contact], SearchError> {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .success([]) }
        let store = CNContactStore()
        switch CNContactStore.authorizationStatus(for: .contacts) {
        case .denied, .restricted:
            return .failure(.denied)
        case .notDetermined:
            let granted = (try? await store.requestAccess(for: .contacts)) ?? false
            if !granted { return .failure(.denied) }
        default:
            break
        }
        return await Task.detached(priority: .userInitiated) {
            fetch(trimmed, in: store)
        }.value
    }

    private static func fetch(_ query: String, in store: CNContactStore) -> Result<[Contact], SearchError> {
        let keys: [CNKeyDescriptor] = [
            CNContactFormatter.descriptorForRequiredKeys(for: .fullName),
            CNContactNicknameKey as CNKeyDescriptor,
            CNContactOrganizationNameKey as CNKeyDescriptor,
            CNContactPhoneNumbersKey as CNKeyDescriptor,
            CNContactEmailAddressesKey as CNKeyDescriptor,
        ]
        do {
            let found = try store.unifiedContacts(
                matching: CNContact.predicateForContacts(matchingName: query), keysToFetch: keys)
            let contacts = found.map { contact -> Contact in
                let formatted = CNContactFormatter.string(from: contact, style: .fullName) ?? ""
                let name =
                    [formatted, contact.nickname, contact.organizationName]
                    .first { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? query
                return Contact(
                    name: name,
                    phones: contact.phoneNumbers.map { $0.value.stringValue },
                    emails: contact.emailAddresses.map { $0.value as String })
            }
            return .success(ranked(contacts, for: query))
        } catch {
            return .failure(.failed(error.localizedDescription))
        }
    }

    // MARK: - Matching

    /// Exact names first, then names that start with the query, then the rest, so "Pandu"
    /// picks Pandu over Pandurang when both exist.
    static func ranked(_ contacts: [Contact], for query: String) -> [Contact] {
        let q = query.lowercased().trimmingCharacters(in: .whitespaces)
        func rank(_ contact: Contact) -> Int {
            let name = contact.name.lowercased()
            if name == q { return 0 }
            if name.split(separator: " ").contains(where: { $0 == q }) { return 1 }
            if name.hasPrefix(q) { return 2 }
            return 3
        }
        return contacts.enumerated()
            .sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }
            .map(\.element)
    }

    /// Whether the model passed a number or address rather than a name.
    static func isAddress(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if trimmed.contains("@") { return true }
        let digits = trimmed.filter(\.isNumber)
        let allowed = CharacterSet(charactersIn: "+0123456789 ()-.")
        return digits.count >= 6 && trimmed.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    /// Picks the one number or address `contacts` gives for `channel`, or says why it cannot.
    /// Only an exact (or whole-word) name match counts as one person when several match.
    static func resolve(
        _ contacts: [Contact], query: String, channel: Channel, region: String? = Locale.current.region?.identifier
    ) -> Resolution {
        guard !contacts.isEmpty else { return .notFound }
        let q = query.lowercased().trimmingCharacters(in: .whitespaces)
        let exact = contacts.filter {
            $0.name.lowercased() == q || $0.name.lowercased().split(separator: " ").contains { $0 == q }
        }
        let candidates = exact.count == 1 ? exact : contacts
        guard candidates.count == 1, let contact = candidates.first else {
            return .ambiguous(candidates.prefix(6).map { describe($0) })
        }

        let numbers = deduplicated(contact.phones.compactMap { internationalDigits($0, region: region) })
        switch channel {
        case .whatsApp:
            if numbers.count == 1 { return .resolved(numbers[0], name: contact.name) }
            if numbers.isEmpty {
                return contact.phones.isEmpty
                    ? .missingDetail(name: contact.name)
                    : .ambiguous(contact.phones.map { "\(contact.name): \($0) (add the country code)" })
            }
            return .ambiguous(numbers.map { "\(contact.name): +\($0)" })
        case .iMessage:
            let addresses = numbers.map { "+\($0)" } + deduplicated(contact.emails)
            if addresses.count == 1 { return .resolved(addresses[0], name: contact.name) }
            if addresses.isEmpty { return .missingDetail(name: contact.name) }
            return .ambiguous(addresses.map { "\(contact.name): \($0)" })
        }
    }

    static func describe(_ contact: Contact) -> String {
        let details = contact.phones + contact.emails
        return details.isEmpty ? contact.name : "\(contact.name) (\(details.joined(separator: ", ")))"
    }

    private static func deduplicated(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values.filter { seen.insert($0.lowercased()).inserted }
    }

    // MARK: - Numbers

    /// A phone number as international digits with no "+", the form WhatsApp links take.
    /// A number written without a country code gets the one for `region` (the Mac's region),
    /// minus its trunk "0"; nil when the region's code is unknown.
    static func internationalDigits(_ raw: String, region: String?) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        var digits = trimmed.filter { $0.isASCII && $0.isNumber }
        guard digits.count >= 6 else { return nil }
        if trimmed.hasPrefix("+") { return digits }
        if digits.hasPrefix("00") { return String(digits.dropFirst(2)) }
        guard let region, let code = callingCode(forRegion: region) else { return nil }
        // Already carries the code (written without the "+") when the rest is a full number.
        if digits.hasPrefix(code), digits.count >= code.count + 10 { return digits }
        while digits.hasPrefix("0") { digits.removeFirst() }
        return digits.isEmpty ? nil : code + digits
    }

    /// The ITU country calling code for an ISO region ("IN" → "91"), or nil when not listed.
    static func callingCode(forRegion region: String) -> String? {
        callingCodes[region.uppercased()]
    }

    /// ISO 3166 region → ITU-T E.164 country calling code.
    private static let callingCodes: [String: String] = {
        let table = """
            AD376 AE971 AF93 AG1 AI1 AL355 AM374 AO244 AR54 AS1 AT43 AU61 AW297 AZ994 BA387 BB1 BD880 \
            BE32 BF226 BG359 BH973 BI257 BJ229 BM1 BN673 BO591 BR55 BS1 BT975 BW267 BY375 BZ501 CA1 \
            CD243 CF236 CG242 CH41 CI225 CK682 CL56 CM237 CN86 CO57 CR506 CU53 CV238 CY357 CZ420 DE49 \
            DJ253 DK45 DM1 DO1 DZ213 EC593 EE372 EG20 ER291 ES34 ET251 FI358 FJ679 FO298 FR33 GA241 \
            GB44 GD1 GE995 GH233 GI350 GL299 GM220 GN224 GQ240 GR30 GT502 GU1 GW245 GY592 HK852 HN504 \
            HR385 HT509 HU36 ID62 IE353 IL972 IN91 IQ964 IR98 IS354 IT39 JM1 JO962 JP81 KE254 KG996 \
            KH855 KM269 KN1 KR82 KW965 KY1 KZ7 LA856 LB961 LC1 LI423 LK94 LR231 LS266 LT370 LU352 \
            LV371 LY218 MA212 MC377 MD373 ME382 MG261 MK389 ML223 MM95 MN976 MO853 MR222 MT356 MU230 \
            MV960 MW265 MX52 MY60 MZ258 NA264 NE227 NG234 NI505 NL31 NO47 NP977 NZ64 OM968 PA507 PE51 \
            PG675 PH63 PK92 PL48 PR1 PS970 PT351 PY595 QA974 RO40 RS381 RU7 RW250 SA966 SB677 SC248 \
            SD249 SE46 SG65 SI386 SK421 SL232 SM378 SN221 SO252 SR597 SS211 SV503 SY963 SZ268 TC1 \
            TD235 TG228 TH66 TJ992 TM993 TN216 TO676 TR90 TT1 TW886 TZ255 UA380 UG256 US1 UY598 \
            UZ998 VC1 VE58 VG1 VI1 VN84 VU678 WS685 XK383 YE967 ZA27 ZM260 ZW263
            """
        var codes: [String: String] = [:]
        for entry in table.split(whereSeparator: \.isWhitespace) {
            codes[String(entry.prefix(2))] = String(entry.dropFirst(2))
        }
        return codes
    }()

    // MARK: - Tool

    /// contacts_find: names with their numbers and addresses, one person per line.
    static func findToolResult(name: String) async -> AgentResult {
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty else { return ["error": "name is required"] }
        switch await search(name) {
        case .success(let contacts):
            guard !contacts.isEmpty else { return ["result": "No contact found matching \(name)."] }
            let lines = contacts.prefix(10).map { contact -> String in
                ([contact.name] + contact.phones.map { "phone: \($0)" } + contact.emails.map { "email: \($0)" })
                    .joined(separator: " | ")
            }
            return ["result": lines.joined(separator: "\n")]
        case .failure(let error):
            return ["error": error.message]
        }
    }

    /// The number or address for a recipient the model named: passed through when it already
    /// is one, otherwise looked up in Contacts.
    static func resolveRecipient(_ to: String, channel: Channel) async -> Resolution {
        let trimmed = to.trimmingCharacters(in: .whitespacesAndNewlines)
        if isAddress(trimmed) {
            if trimmed.contains("@") {
                return channel == .iMessage ? .resolved(trimmed, name: nil) : .missingDetail(name: trimmed)
            }
            let region = Locale.current.region?.identifier
            // A long number with no "+" in a region whose code is not known is taken as written.
            let written = trimmed.filter { $0.isASCII && $0.isNumber }
            guard let digits = internationalDigits(trimmed, region: region) ?? (written.count >= 11 ? written : nil)
            else {
                return .ambiguous(["\(trimmed) (add the country code)"])
            }
            return .resolved(channel == .whatsApp ? digits : "+" + digits, name: nil)
        }
        switch await search(trimmed) {
        case .success(let contacts):
            return resolve(contacts, query: trimmed, channel: channel)
        case .failure(let error):
            return .unavailable(error.message)
        }
    }

    /// The tool error for a recipient that did not resolve to one number or address.
    static func unresolvedMessage(_ resolution: Resolution, to: String, channel: Channel) -> String? {
        switch resolution {
        case .resolved:
            return nil
        case .ambiguous(let options):
            return "More than one match for \(to): \(options.joined(separator: "; ")). Ask the user which one."
        case .missingDetail(let name):
            return channel == .whatsApp
                ? "\(name) has no phone number in Contacts. Ask the user for it, with the country code."
                : "\(name) has no phone number or email in Contacts. Ask the user for one."
        case .unavailable(let message):
            return message
        case .notFound:
            return "No contact named \(to) in Contacts. Ask the user for the number, with the country code."
        }
    }
}
