import Foundation

enum AirPodsAgentError: Error, CustomStringConvertible {
    case usage(String)
    case invalidState(String)
    case runtime(String)

    var description: String {
        switch self {
        case .usage(let text), .invalidState(let text), .runtime(let text):
            return text
        }
    }
}
