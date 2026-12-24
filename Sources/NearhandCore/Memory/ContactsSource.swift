import Contacts
import Foundation

/// Optional read-only Apple Contacts bridge. Only reads when the user enables it and grants access.
public final class ContactsSource: @unchecked Sendable {
    private let contactStore = CNContactStore()

    public init() {}

    public static var isAuthorized: Bool {
        CNContactStore.authorizationStatus(for: .contacts) == .authorized
    }

    public func requestAccess() async -> Bool {
        if Self.isAuthorized { return true }
        return (try? await contactStore.requestAccess(for: .contacts)) ?? false
    }

    @discardableResult
    public func sync(into store: SQLiteStore) throws -> Int {
        guard Self.isAuthorized else { return 0 }
        try store.deleteBySource(.contacts)

        let keys: [CNKeyDescriptor] = [
            CNContactGivenNameKey as CNKeyDescriptor,
            CNContactFamilyNameKey as CNKeyDescriptor,
            CNContactEmailAddressesKey as CNKeyDescriptor,
            CNContactPhoneNumbersKey as CNKeyDescriptor,
            CNContactPostalAddressesKey as CNKeyDescriptor,
            CNContactIdentifierKey as CNKeyDescriptor,
        ]

        var imported = 0
        let request = CNContactFetchRequest(keysToFetch: keys)
        try contactStore.enumerateContacts(with: request) { contact, stop in
            let fullName = [contact.givenName, contact.familyName]
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            let labelBase = fullName.isEmpty ? "Contact" : fullName

            for (idx, mail) in contact.emailAddresses.enumerated() {
                let value = String(mail.value)
                guard !value.isEmpty else { continue }
                let item = MemoryItem(
                    id: "contact-\(contact.identifier)-email-\(idx)",
                    kind: .contact,
                    title: "\(labelBase) · Email",
                    value: value,
                    subtitle: "Contacts",
                    source: .contacts,
                    sourceLabel: "Apple Contacts",
                    tags: ["contact", "email", labelBase.lowercased()]
                )
                try? store.upsert(item, searchableBody: "\(labelBase) email \(value)")
                imported += 1
            }

            for (idx, phone) in contact.phoneNumbers.enumerated() {
                let value = phone.value.stringValue
                guard !value.isEmpty else { continue }
                let item = MemoryItem(
                    id: "contact-\(contact.identifier)-phone-\(idx)",
                    kind: .contact,
                    title: "\(labelBase) · Phone",
                    value: value,
                    subtitle: "Contacts",
                    source: .contacts,
                    sourceLabel: "Apple Contacts",
                    tags: ["contact", "phone", "mobile", labelBase.lowercased()]
                )
                try? store.upsert(item, searchableBody: "\(labelBase) phone \(value)")
                imported += 1
            }

            for (idx, addr) in contact.postalAddresses.enumerated() {
                let formatted = CNPostalAddressFormatter.string(from: addr.value, style: .mailingAddress)
                    .replacingOccurrences(of: "\n", with: ", ")
                guard !formatted.isEmpty else { continue }
                let item = MemoryItem(
                    id: "contact-\(contact.identifier)-addr-\(idx)",
                    kind: .personalFact,
                    title: "\(labelBase) · Address",
                    value: formatted,
                    subtitle: "Contacts",
                    source: .contacts,
                    sourceLabel: "Apple Contacts",
                    tags: ["contact", "address", "mailing", labelBase.lowercased()]
                )
                try? store.upsert(item, searchableBody: "\(labelBase) address \(formatted)")
                imported += 1
            }

            if imported >= 200 {
                stop.pointee = true
            }
        }
        return imported
    }
}
