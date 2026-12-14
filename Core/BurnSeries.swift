import Foundation

// Day indices line up across cycles, while each point retains its own UTC date for labels.
public struct BurnSeries: Sendable {
  public struct Day: Sendable {
    public let day: Date
    public let copilot: Double
    public let portkey: Double
    public var total: Double { copilot + portkey }

    public init(day: Date, copilot: Double, portkey: Double) {
      self.day = day
      self.copilot = copilot
      self.portkey = portkey
    }
  }

  public let daily: [Day]
  public let cumulative: [Day]
  public let previous: [DailyCredits]
  public let previousCumulative: [DailyCredits]
  public let dates: [Date]
  public let budgetPath: [Double]
  public let comparison: CycleComparison?

  public init(
    daily: [Day], previous: [DailyCredits], resetDate: Date, budget: Double?, days: RunwayDays
  ) {
    self.daily = daily
    self.previous = previous
    comparison = CycleComparison.compare(current: daily.map { DailyCredits(day: $0.day, credits: $0.total) }, previous: previous)
    var copilot = 0.0
    var portkey = 0.0
    cumulative = daily.map {
      copilot += $0.copilot
      portkey += $0.portkey
      return Day(day: $0.day, copilot: copilot, portkey: portkey)
    }
    var total = 0.0
    previousCumulative = previous.map {
      total += $0.credits
      return DailyCredits(day: $0.day, credits: total)
    }
    let start = Runway.cycleStart(resetDate: resetDate)
    dates = (0..<Runway.cycleDayCount(resetDate: resetDate)).map { start.addingTimeInterval(Double($0) * Runway.secondsPerDay) }
    // Allocate the budget by counted time. A local weekend can span parts of two UTC dates.
    let duration = days.dayCount(from: start, to: resetDate)
    if let budget, budget > 0, duration > 0 {
      var elapsed = 0.0
      budgetPath = dates.map { date in
        elapsed += days.dayCount(from: date, to: date.addingTimeInterval(Runway.secondsPerDay))
        return budget * (elapsed / duration)
      }
    } else {
      budgetPath = []
    }
  }
}
