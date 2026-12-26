import Observation
import StadeKit

@MainActor
@Observable
final class DialLog {
    private(set) var attempts = [String: [String: DialAttempt]]()

    func record(_ attempt: DialAttempt, for contactID: String) { attempts[contactID, default: [:]][attempt.address] = attempt }

    func settle(_ address: String, for contactID: String) {
        guard let last = attempts[contactID]?[address] else { return }
        switch last.status {
        case .trying: record(DialAttempt(address: address, status: .unreachable, number: last.number), for: contactID)
        case .verifying: record(DialAttempt(address: address, status: .refused, number: last.number), for: contactID)
        case .connected, .unreachable, .refused: break
        }
    }

    func clear() { attempts = [:] }
    func clear(_ contactID: String) { attempts[contactID] = nil }
}
