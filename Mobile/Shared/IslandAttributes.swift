import ActivityKit
import Foundation

struct IslandAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        let working: Int
        let waiting: Int
        let since: Date?
    }
}
