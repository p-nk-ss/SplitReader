import Foundation
import MirrolitCore
import MirrolitCoreTestSupport
@testable import Mirrolit

/// A Gregorian calendar in UTC: the Words tests' injected calendar.
let utcCalendar: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    return calendar
}()
