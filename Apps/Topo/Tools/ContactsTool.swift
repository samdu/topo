import Contacts
import Foundation
import TopoCore
import TopoTools

struct ContactRecord: Sendable, Equatable {
    var id: String
    var name: String
    var organization: String?
    var phones: [String] = []
    var emails: [String] = []
    var birthday: String?
    var addresses: [String] = []
    var nickname: String?
    var jobTitle: String?
    var department: String?
    var urls: [String] = []
    /// The dates beside the birthday (an anniversary), each with its label.
    var dates: [String] = []
    /// The people the card names as related, each with its label: `sister Ada Example`.
    var relations: [String] = []
    /// The service and the username, as the card has them: `Mastodon | helen`.
    var profiles: [String] = []
}

/// A group of the person's contacts, with the account it is in.
struct ContactGroup: Sendable, Equatable {
    var id: String
    var name: String
    var account: String?
}

/// The person's contacts, read only: `CNContactStore` on the phone, a fake in the suites.
protocol ContactDirectory: Sendable {
    func search(_ query: String) async throws -> [ContactRecord]
    func contact(id: String) async throws -> ContactRecord?
    func groups() async throws -> [ContactGroup]
    /// The people in the group with that id, or nil when there is no such group.
    func members(group id: String) async throws -> [ContactRecord]?
}

/// `topo contacts`: look people up. Nothing is written.
struct ContactsTool: Tool {
    let directory: any ContactDirectory
    let authorizer: any Authorizer
    let broker: PermissionBroker

    /// At most this many found are shown.
    static let shown = 20
    /// At most this many of a group's people are listed.
    static let listed = 200

    let name = "contacts"
    let summary = "look people up in the person's contacts (read only)"
    let usage = """
    topo contacts search QUERY          by name, phone number or email address; one a line, id first
    topo contacts show ID               everything Topo can read of one: phones, emails, birthday, addresses,
                                        nickname, job, links, other dates, related people, profiles
    topo contacts groups                the groups the person keeps, id first, with the account
    topo contacts group ID              who is in one, id first
    """

    enum Call: Equatable {
        case search(String)
        case show(id: String)
        case groups
        case group(id: String)
    }

    func run(_ arguments: [String]) async -> ToolReply {
        await PhoneTool.run(authorizer, broker: broker, usage: usage, parse: { try parse(arguments) }) { call in
            switch call {
            case let .search(query):
                let found = try await directory.search(query)
                var lines = found.prefix(Self.shown).map {
                    PhoneTool.line([$0.id, $0.name, $0.organization, $0.phones.first, $0.emails.first])
                }
                if found.count > Self.shown { lines.append("and \(found.count - Self.shown) more; search more narrowly") }
                return .ok(PhoneTool.lines(lines, none: "nobody found for \(query)"))
            case let .show(id):
                guard let record = try await directory.contact(id: id) else {
                    throw ToolFailure("no contact with the id \(id)")
                }
                var lines = ["name: \(record.name)"]
                if let nickname = record.nickname { lines.append("nickname: \(nickname)") }
                if let organization = record.organization { lines.append("organization: \(organization)") }
                if let department = record.department { lines.append("department: \(department)") }
                if let jobTitle = record.jobTitle { lines.append("job: \(jobTitle)") }
                lines += record.phones.map { "phone: \($0)" }
                lines += record.emails.map { "email: \($0)" }
                if let birthday = record.birthday { lines.append("birthday: \(birthday)") }
                lines += record.dates.map { "date: \($0)" }
                lines += record.addresses.map { "address: \($0)" }
                lines += record.urls.map { "link: \($0)" }
                lines += record.relations.map { "related: \($0)" }
                lines += record.profiles.map { "profile: \($0)" }
                lines = lines.map(PhoneTool.flat)
                return .ok(lines.joined(separator: "\n") + "\n")
            case .groups:
                let lines = try await directory.groups().map { PhoneTool.line([$0.id, $0.name, $0.account]) }
                return .ok(PhoneTool.lines(lines, none: "the person keeps no groups"))
            case let .group(id):
                guard let members = try await directory.members(group: id) else {
                    throw ToolFailure("no group with the id \(id)")
                }
                var lines = members.prefix(Self.listed).map { PhoneTool.line([$0.id, $0.name, $0.organization]) }
                if members.count > Self.listed { lines.append("and \(members.count - Self.listed) more") }
                return .ok(PhoneTool.lines(lines, none: "nobody is in that group"))
            }
        }
    }

    /// The call the arguments make, or why they make none: nothing here needs the permission.
    func parse(_ arguments: [String]) throws -> Call {
        let parsed = try Arguments(arguments)
        switch (parsed.words.first, parsed.words.count) {
        case ("search", 2) where !parsed.words[1].trimmingCharacters(in: .whitespaces).isEmpty:
            return .search(parsed.words[1])
        case ("show", 2):
            return .show(id: parsed.words[1])
        case ("groups", 1):
            return .groups
        case ("group", 2):
            return .group(id: parsed.words[1])
        default:
            throw Misuse("contacts takes search QUERY, show ID, groups or group ID")
        }
    }
}

struct ContactsAuthorizer: Authorizer {
    let name = "Contacts"

    func access() async -> Access {
        switch CNContactStore.authorizationStatus(for: .contacts) {
        case .notDetermined: .undetermined
        case .denied: .denied
        case .restricted: .restricted
        // Full access, or iOS 18's limited access to the contacts the person chose.
        default: .granted
        }
    }

    func request() async -> Bool {
        (try? await CNContactStore().requestAccess(for: .contacts)) ?? false
    }
}

/// `CNContactStore`'s fetches are synchronous, so the store is reachable only through `Confined`,
/// on a queue of its own. No note is read: the note key needs an entitlement.
final class ContactStoreDirectory: ContactDirectory, Sendable {
    private let confined = Confined(CNContactStore(), label: "zone.hexagon.topo.contacts")

    private static var keys: [CNKeyDescriptor] { [
        CNContactFormatter.descriptorForRequiredKeys(for: .fullName),
        CNContactOrganizationNameKey as CNKeyDescriptor, CNContactPhoneNumbersKey as CNKeyDescriptor,
        CNContactEmailAddressesKey as CNKeyDescriptor, CNContactBirthdayKey as CNKeyDescriptor,
        CNContactPostalAddressesKey as CNKeyDescriptor, CNContactNicknameKey as CNKeyDescriptor,
        CNContactJobTitleKey as CNKeyDescriptor, CNContactDepartmentNameKey as CNKeyDescriptor,
        CNContactUrlAddressesKey as CNKeyDescriptor, CNContactDatesKey as CNKeyDescriptor,
        CNContactRelationsKey as CNKeyDescriptor, CNContactSocialProfilesKey as CNKeyDescriptor,
    ] }

    /// What a group's listing reads of each person: the name and the organisation, no more.
    private static var listingKeys: [CNKeyDescriptor] { [
        CNContactFormatter.descriptorForRequiredKeys(for: .fullName), CNContactOrganizationNameKey as CNKeyDescriptor,
    ] }

    /// What a search query is read as, and so which of Contacts' matchers it goes to.
    enum Match: Equatable {
        case email, phone, name
    }

    /// An email address has an `@`; a phone number is mostly digits, at least four of them, with
    /// its spaces, `+`, dashes and brackets as written; anything else is a name.
    static func match(for query: String) -> Match {
        let digits = query.filter(\.isNumber)
        if query.contains("@") { return .email }
        if digits.count >= 4, digits.count * 2 >= query.filter({ !$0.isWhitespace }).count { return .phone }
        return .name
    }

    static func predicate(for query: String) -> NSPredicate {
        switch match(for: query) {
        case .email: CNContact.predicateForContacts(matchingEmailAddress: query)
        case .phone: CNContact.predicateForContacts(matching: CNPhoneNumber(stringValue: query))
        case .name: CNContact.predicateForContacts(matchingName: query)
        }
    }

    func search(_ query: String) async throws -> [ContactRecord] {
        try await confined.run { store, _ in
            try store.unifiedContacts(matching: Self.predicate(for: query), keysToFetch: Self.keys).map(Self.record)
        }
    }

    func contact(id: String) async throws -> ContactRecord? {
        try await confined.run { store, _ in
            let found = try store.unifiedContacts(matching: CNContact.predicateForContacts(withIdentifiers: [id]),
                                                  keysToFetch: Self.keys)
            return found.first.map(Self.record)
        }
    }

    func groups() async throws -> [ContactGroup] {
        try await confined.run { store, _ in
            try store.groups(matching: nil).map { group in
                // A group is in one container, the account it syncs with; one whose container
                // cannot be read is listed without it.
                let container = try? store.containers(matching: CNContainer.predicateForContainerOfGroup(withIdentifier: group.identifier)).first
                return ContactGroup(id: group.identifier, name: group.name, account: Self.filled(container?.name))
            }
        }
    }

    func members(group id: String) async throws -> [ContactRecord]? {
        try await confined.run { store, _ in
            guard try !store.groups(matching: CNGroup.predicateForGroups(withIdentifiers: [id])).isEmpty else { return nil }
            return try store.unifiedContacts(matching: CNContact.predicateForContactsInGroup(withIdentifier: id),
                                             keysToFetch: Self.listingKeys).map(Self.listed)
        }
    }

    /// The date a card holds, as `topo contacts show` writes it: a year where the card has one.
    static func day(_ date: DateComponents) -> String? {
        guard let month = date.month, let day = date.day else { return nil }
        return date.year.map { String(format: "%04d-%02d-%02d", $0, month, day) } ?? String(format: "--%02d-%02d", month, day)
    }

    private static func filled(_ text: String?) -> String? {
        guard let text, !text.isEmpty else { return nil }
        return text
    }

    private static func name(of contact: CNContact) -> String {
        let name = CNContactFormatter.string(from: contact, style: .fullName) ?? ""
        return name.isEmpty ? contact.organizationName : name
    }

    /// A person as a group's listing reads them, from `listingKeys` alone.
    static func listed(_ contact: CNContact) -> ContactRecord {
        ContactRecord(id: contact.identifier, name: name(of: contact), organization: filled(contact.organizationName))
    }

    static func record(_ contact: CNContact) -> ContactRecord {
        let postal = CNPostalAddressFormatter()
        return ContactRecord(
            id: contact.identifier, name: name(of: contact),
            organization: filled(contact.organizationName),
            phones: contact.phoneNumbers.map { labelled($0.label, $0.value.stringValue) },
            emails: contact.emailAddresses.map { labelled($0.label, $0.value as String) },
            birthday: contact.birthday.flatMap(day),
            addresses: contact.postalAddresses.map { labelled($0.label, postal.string(from: $0.value).replacingOccurrences(of: "\n", with: ", ")) },
            nickname: filled(contact.nickname), jobTitle: filled(contact.jobTitle), department: filled(contact.departmentName),
            urls: contact.urlAddresses.map { labelled($0.label, $0.value as String) },
            dates: contact.dates.compactMap { dated in day(dated.value as DateComponents).map { labelled(dated.label, $0) } },
            relations: contact.contactRelations.map { labelled($0.label, $0.value.name) },
            profiles: contact.socialProfiles.map { PhoneTool.line([$0.value.service, $0.value.username]) })
    }

    private static func labelled(_ label: String?, _ value: String) -> String {
        guard let label else { return value }
        return "\(CNLabeledValue<NSString>.localizedString(forLabel: label)) \(value)"
    }
}
