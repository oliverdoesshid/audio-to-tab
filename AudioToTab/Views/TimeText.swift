import Foundation

/// Clock labels for the transport and the recorder.
///
/// `Duration` already formats this, so there is no padding arithmetic to keep in
/// two places — and no chance of the timer and the transport disagreeing.
enum TimeText {
    static func clock(_ seconds: Double) -> String {
        Duration.seconds(max(0, seconds)).formatted(.time(pattern: .minuteSecond))
    }
}
