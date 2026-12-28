#if os(iOS)
import AgentCore
import AgentPlanner
import Contacts
import Foundation

struct Person: Hashable, Sendable {
    let name: String
    let phones: [String]
    let emails: [String]

    var json: JSONValue {
        ["name": .string(name), "phones": .array(phones.map(JSONValue.string)), "emails": .array(emails.map(JSONValue.string))]
    }
}

enum Contactbook {
    static func search(_ query: String) throws -> [Person] {
        let keys: [any CNKeyDescriptor] = [
            CNContactFormatter.descriptorForRequiredKeys(for: .fullName), CNContactPhoneNumbersKey as CNKeyDescriptor,
            CNContactEmailAddressesKey as CNKeyDescriptor,
        ]
        let store = CNContactStore()
        return try store.unifiedContacts(matching: CNContact.predicateForContacts(matchingName: query), keysToFetch: keys).prefix(20).map { contact in
            Person(
                name: CNContactFormatter.string(from: contact, style: .fullName) ?? query, phones: contact.phoneNumbers.map(\.value.stringValue),
                emails: contact.emailAddresses.map { $0.value as String })
        }
    }

    enum Channel { case phone, email }

    /// One clear address, or an error that says why there is none. The agent never picks between people.
    static func address(for recipient: String, _ channel: Channel) throws -> (name: String, address: String) {
        if channel == .email, recipient.contains("@") { return (recipient, recipient) }
        let digits = TextNormalizer.normalize(recipient).filter { $0.isNumber || $0 == "+" }
        if channel == .phone, digits.count >= 5, digits.count >= recipient.filter({ !$0.isWhitespace }).count - 4 { return (recipient, digits) }
        let people = try search(recipient).filter { !(channel == .phone ? $0.phones : $0.emails).isEmpty }
        let exact = people.filter { TextNormalizer.normalize($0.name) == TextNormalizer.normalize(recipient) }
        let matches = exact.isEmpty ? people : exact
        guard let person = matches.first else { throw AgentFailure(.notFound, "No contact called \(recipient) has \(channel == .phone ? "a phone number" : "an email address")") }
        guard matches.count == 1 else {
            throw AgentFailure(.invalidInput, "Several contacts match \(recipient): \(matches.prefix(4).map(\.name).joined(separator: ", "))")
        }
        guard let address = (channel == .phone ? person.phones : person.emails).first else { throw AgentFailure(.notFound, "No address for \(recipient)") }
        return (person.name, address)
    }
}

enum PeopleTools {
    static func make(presenter: any ActionPresenting) -> [any AgentTool] {
        let person = ObjectSchema([
            SchemaField("name", .string, "Name"), SchemaField("phones", .array(.string), "Numbers"), SchemaField("emails", .array(.string), "Addresses"),
        ])
        let sheetOutput = ObjectSchema([SchemaField("recipient", .string, "Who"), SchemaField("status", .choice(["sent", "saved"]), "What iOS reported")])

        let search = NativeTool(
            ToolDescriptor(
                id: ToolID.contactsSearch, summary: "Finds people in Contacts by name.", category: .contacts,
                input: ObjectSchema([SchemaField("query", .string, "Name")]),
                output: ObjectSchema([SchemaField("people", .array(.object(person)), "Matches"), SchemaField("count", .integer(nil), "Number of matches")]),
                permissions: [.contacts], risk: .readOnly, verification: .readBack)
        ) { input, _ in
            let people = try Contactbook.search(input.required("query"))
            return ToolOutput(
                ["people": .array(people.map(\.json)), "count": .int(people.count)],
                evidence: [Evidence(kind: .systemRecord, summary: "Contacts: \(people.count)")])
        }

        @Sendable func sheet(_ result: SheetResult, _ name: String) throws -> ToolOutput {
            switch result {
            case .sent: return ToolOutput(["recipient": .string(name), "status": "sent"], evidence: [Evidence(kind: .userConfirmation, summary: name)])
            case .saved: return ToolOutput(["recipient": .string(name), "status": "saved"], evidence: [Evidence(kind: .userConfirmation, summary: name)])
            case .cancelled: throw AgentFailure(.approvalDenied, "You closed the sheet without sending")
            case .failed: throw AgentFailure(.unknown, "iOS could not send it")
            case .unavailable: throw AgentFailure(.unsupported, "This phone is not set up to send this")
            }
        }
        let composeInput = ObjectSchema([
            SchemaField("recipient", .string, "Name, number or address"), SchemaField("body", .string, "Text"),
        ])

        let message = NativeTool(
            ToolDescriptor(
                id: ToolID.messageCompose, summary: "Prepares a text message in the iOS message sheet.", category: .communication, input: composeInput,
                output: sheetOutput, permissions: [.contacts], risk: .externalCommunication, timeout: 600, cancellation: .userControlled,
                verification: .systemReport, isConfirmedBySystem: true, limitation: "limit.message")
        ) { input, _ in
            let target = try Contactbook.address(for: input.required("recipient"), .phone)
            return try sheet(await presenter.composeMessage(to: [target.address], body: input.required("body")), target.name)
        }

        let mail = NativeTool(
            ToolDescriptor(
                id: ToolID.mailCompose, summary: "Prepares an email in the iOS mail sheet.", category: .communication,
                input: ObjectSchema(composeInput.fields + [SchemaField("subject", .string, "Subject", required: false)]), output: sheetOutput,
                permissions: [.contacts], risk: .externalCommunication, timeout: 900, cancellation: .userControlled, verification: .systemReport,
                isConfirmedBySystem: true, limitation: "limit.mail")
        ) { input, _ in
            let target = try Contactbook.address(for: input.required("recipient"), .email)
            return try sheet(
                await presenter.composeMail(to: [target.address], subject: input["subject"]?.stringValue ?? "", body: input.required("body")), target.name)
        }

        let call = NativeTool(
            ToolDescriptor(
                id: ToolID.phoneCall, summary: "Opens the call prompt for a person or number.", category: .communication,
                input: ObjectSchema([SchemaField("recipient", .string, "Name or number")]),
                output: ObjectSchema([SchemaField("recipient", .string, "Who"), SchemaField("number", .string, "Number")]), permissions: [.contacts],
                risk: .externalCommunication, cancellation: .userControlled, verification: .notVerifiable, isConfirmedBySystem: true,
                limitation: "limit.call")
        ) { input, _ in
            let target = try Contactbook.address(for: input.required("recipient"), .phone)
            let digits = target.address.filter { $0.isNumber || $0 == "+" }
            guard let url = URL(string: "tel:\(digits)"), await presenter.open(url) else { throw AgentFailure(.unsupported, "This device cannot make calls") }
            // iOS does not tell an app whether the call was placed, so there is no evidence to give.
            return ToolOutput(["recipient": .string(target.name), "number": .string(digits)])
        }

        return [search, message, mail, call]
    }
}
#endif
