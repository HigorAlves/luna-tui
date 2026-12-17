import Foundation
import LunaMachine
import Testing
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

@MainActor
@Suite struct MachineCredentialsTests {
    private static func credential(_ kind: MachineCredential.Kind = .slack, identity: String = "null", last4: String? = "9f2a",
                                   set: Bool = true, source: String = "store", problem: String = "null", host: String = "slack.com") throws -> MachineCredential {
        let json = #"{"id":"c1","kind":"\#(kind.rawValue)","set":\#(set),"last4":\#(last4.map { "\"\($0)\"" } ?? "null"),"source":"\#(source)","host":"\#(host)","identity":\#(identity),"scopes":null,"updatedAt":null,"problem":\#(problem)}"#
        return try JSONDecoder().decode(MachineCredential.self, from: Data(json.utf8))
    }
    private nonisolated static let acme = #"{"teamId":"T1","teamName":"Acme","userId":"U1","userName":"higor"}"#

    @Test func aRowSaysWhoItIsItsLastFourAndWhereItComesFrom() throws {
        let slack = try Self.credential(identity: Self.acme)
        #expect(MachineCredentialWords.title(slack) == "Acme")
        #expect(MachineCredentialWords.detail(slack) == "As higor · •••• 9f2a · kept by the Harness · slack.com")
        let github = try Self.credential(.github, identity: #"{"id":42,"login":"higor"}"#, last4: nil, source: "env", host: "github.com")
        #expect(MachineCredentialWords.title(github) == "higor")
        #expect(MachineCredentialWords.detail(github) == "•••• · from its environment · github.com", "the name isn't said twice")
        let jira = try Self.credential(.jira, identity: #"{"site":"acme.atlassian.net","accountId":"5b","displayName":"Higor"}"#, host: "acme.atlassian.net")
        #expect(MachineCredentialWords.title(jira) == "acme.atlassian.net")
        #expect(MachineCredentialWords.detail(jira) == "As Higor · •••• 9f2a · kept by the Harness")
        #expect(MachineCredentialWords.title(try Self.credential()) == "Not tested yet")
    }

    @Test func itsPillSaysWhatTheMachineFound() throws {
        func pill(_ c: MachineCredential) -> String { MachineCredentialWords.pill(c).text }
        #expect(pill(try Self.credential(identity: Self.acme)) == "Works")
        #expect(MachineCredentialWords.pill(try Self.credential(identity: Self.acme), answer: .failed("no")).text == "Test failed", "never Works beside why it doesn't")
        #expect(MachineCredentialWords.pill(try Self.credential(identity: Self.acme, problem: #"{"code":"expired","message":"x"}"#), answer: .failed("no")).text == "Expired")
        #expect(pill(try Self.credential()) == "Not tested", "an identity nobody asked for is no pass")
        #expect(pill(try Self.credential(set: false)) == "No secret")
        #expect(pill(try Self.credential(identity: Self.acme, problem: #"{"code":"unauthorized","message":"x"}"#)) == "Refused")
        #expect(pill(try Self.credential(problem: #"{"code":"identity_taken","message":"x"}"#)) == "Already added")
        #expect(pill(try Self.credential(problem: #"{"code":"from_the_future","message":"x"}"#)) == "Doesn't work")
    }

    @Test func aMachineOnAnotherHostIsNamed() throws {
        #expect(MachineCredentialWords.place(.success(.default)) == "the Harness on this Mac")
        #expect(MachineCredentialWords.place(.success(try MachineEndpoint("https://host.example"))) == "the Harness at host.example")
    }

    @Test func everyKindsFieldsMakeItsSecret() throws {
        for kind in [MachineCredential.Kind.github, .jira, .slack] {
            let fields = MachineCredentialWords.fields(kind)
            let needed = Dictionary(uniqueKeysWithValues: fields.filter { !$0.isOptional }.map { ($0.id, "x") })
            #expect(MachineCredentialSecret.typed(kind, needed)?.kind == kind)
            for field in fields where !field.isOptional { #expect(MachineCredentialSecret.typed(kind, needed.filter { $0.key != field.id }) == nil, "\(kind) \(field.id)") }
            #expect(fields.filter(\.isSecret).map(\.id).allSatisfy { $0.lowercased().contains("token") })
        }
    }

    /// The shared desks are Settings' own; nothing of the test host's reaches a machine.
    @Test(.tags(.serial)) func theTestHostsDesksReachNothing() async {
        await MachineCredentials.slack.load()
        #expect(MachineCredentials.slack.credentials.isEmpty && MachineCredentials.slack.problem != nil)
        MachineCredentials.slack.forget()
    }
}
