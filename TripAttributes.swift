import ActivityKit
import Foundation

struct TripAttributes: ActivityAttributes {
    typealias ContentState = TripSnapshot
    var destination: String
}
