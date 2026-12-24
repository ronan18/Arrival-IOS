//
//  TripHabits.swift
//  ArrivalCore
//

import Foundation

/// A trip someone is likely to take, and when.
public struct TripForecast: Equatable, Sendable {
    public let from: String
    public let to: String
    /// Around when they usually look it up, which is about when they leave.
    public let time: Date
    /// From 0 to 1.
    public let chance: Double
    /// Whether this is only a guess, because they usually go there and don't look up the way back.
    public var isReturn = false
    
    /// While it is about time for this trip, widgets recommend it.
    public var starts: Date {
        return self.time - 90 * 60
    }
    /// A way back that is only guessed could well be later.
    public var ends: Date {
        return self.time + (self.isReturn ? 120 : 45) * 60
    }
}

/// How the forecast for a day compares to the trips that were looked up on it. Only counts, nothing about which trips.
public struct TripReview: Equatable, Sendable {
    /// Its midnight.
    public let day: Date
    /// Trips that were looked up: what widgets recommended first right then, or also had, or didn't have.
    public var first = 0
    public var listed = 0
    public var missed = 0
    /// Why they were missed: they were made around this time before, but not enough to be sure, or lately.
    public var missedUnsure = 0
    /// Only at other times of the day.
    public var missedTime = 0
    /// Only on weekdays, and this was a weekend, or the other way around.
    public var missedDay = 0
    /// Not recommended either, but nobody could know: it was the first time.
    public var new = 0
    /// Trips that were recommended, and whether they were looked up around then.
    public var used = 0
    public var unused = 0
    public var guessesUsed = 0
    public var guessesUnused = 0
    /// Ways back that were looked up at another time than was guessed. These are unused too.
    public var guessesEarly = 0
    public var guessesLate = 0
    /// Whether what this phone tuned did better than the usual settings would have. Nil if it uses those.
    public var tuned: Tuned? = nil
    public enum Tuned: Sendable {
        case better, same, worse
    }
    
    /// How good the recommendations were. One that wasn't looked up counts little, since looking at the widget can be enough.
    var score: Double {
        return Double(self.first) + 0.5 * Double(self.listed) - 0.1 * Double(self.unused)
    }
}

/// Learns when someone takes which trip, from the destinations they chose before.
///
/// `ChoiceClassifier` answers where someone goes if they are going somewhere. This also has to know whether they are going
/// at all, so that nothing is recommended on a day off. So it estimates how often each trip is made around each time of
/// day, on days like that one: every choice counts for the times close to it (a kernel density estimate), and recent
/// weeks count more. It works from the first few choices on, and says little until there is a habit.
struct TripHabits {
    /// Goes up when forecasts are made differently, or the usual settings change, to compare how good each one is.
    static let version = 1
    
    /// What is best depends on how someone travels, so every phone tunes these for itself.
    struct Settings: Codable, Equatable {
        /// How far apart two times can be and still be the same habit, in minutes.
        var spread = 45.0
        /// After this many days, something counts half as much. Short enough that a week of a new routine is noticed.
        var halfLife = 10.0
        /// How likely a trip has to be to recommend it.
        var least = 0.25
        
        /// The same with one thing changed.
        fileprivate var variations: [Settings] {
            func with(_ change: (inout Settings) -> Void) -> Settings {
                var settings = self
                change(&settings)
                return settings
            }
            let all = [30, 45, 75].map({ spread in with({ $0.spread = spread }) }) + [5, 10, 20, 40].map({ days in with({ $0.halfLife = days }) }) + [0.15, 0.25, 0.4].map({ least in with({ $0.least = least }) })
            return all.filter({ $0 != self })
        }
    }
    
    /// Choices of the same trip closer together than this are for one trip, in minutes.
    private static let sameTrip = 120
    /// How far apart times to recommend the same trip are, in minutes.
    private static let apart = 150
    /// How much another weekday says about this one. Little enough that something done once a week is noticed too.
    private static let otherWeekday = 0.3
    private static let longest = 180
    /// Days without any trip to start from, so that one choice isn't a habit yet.
    private static let doubt = 1.0
    /// Trips later in the day than this can be the way home themselves, so there is no guessing a way back from those.
    private static let latestOutward = 15 * 60
    /// Weekday trips before this are taken to be for a day of work or school.
    private static let latestCommute = 11 * 60
    /// How sure a way back is, compared to the way there.
    private static let returnChance = 0.7
    
    private struct Trip: Hashable {
        let from: String
        let to: String
    }
    private struct Choice {
        let day: Date
        /// Since midnight on the day of service, so more than 24 hours for trips after midnight.
        let minute: Int
    }
    
    var settings: Settings
    private var trips: [Trip: [Choice]] = [:]
    /// When someone chose a direction at a station, so when they were about to leave from it.
    private var departures: [String: [Choice]] = [:]
    
    init(_ events: [SuggestionService.Event], directions: [SuggestionService.Event] = [], settings: Settings = Settings()) {
        self.settings = settings
        for event in directions {
            let (day, minute) = Self.parts(of: event.date)
            self.departures[event.from, default: []].append(Choice(day: day, minute: minute))
        }
        for event in events.sorted(by: { $0.date < $1.date }) where event.from != event.choice {
            let trip = Trip(from: event.from, to: event.choice)
            let (day, minute) = Self.parts(of: event.date)
            if let last = self.trips[trip]?.last, last.day == day, minute - last.minute < Self.sameTrip {
                continue
            }
            self.trips[trip, default: []].append(Choice(day: day, minute: minute))
        }
    }
    
    /// The trips to expect, soonest first.
    /// - Parameter days: how many days to look ahead, with today as the first one.
    func forecast(from now: Date, days: Int) -> [TripForecast] {
        let today = Self.parts(of: now).day
        let choices = self.trips.values.joined().filter({ $0.day <= today })
        guard let first = choices.map(\.day).min() else {
            return []
        }
        // Today only says something once there was a trip
        let end = choices.contains(where: { $0.day == today }) ? 0 : 1
        let start = min(Self.days(from: first, to: today), Self.longest)
        let past = start < end ? [] : (end...start).map({ Self.day(today, plus: -$0) })
        
        var forecasts: [TripForecast] = []
        for day in (0..<days).map({ Self.day(today, plus: $0) }) {
            var expected: [(forecast: TripForecast, minute: Int)] = []
            let total = past.reduce(Self.doubt, { $0 + self.weight(of: $1, for: day, today: today) })
            for (trip, choices) in self.trips {
                let weighted = choices.map({ (minute: $0.minute, weight: self.weight(of: $0.day, for: day, today: today)) }).filter({ $0.weight > 0 })
                guard !weighted.isEmpty else {
                    continue
                }
                let chances = stride(from: 3 * 60, to: 27 * 60, by: 15).map({minute -> (minute: Int, chance: Double) in
                    let made = weighted.reduce(0, { $0 + $1.weight * exp(-pow(Double($1.minute - minute) / self.settings.spread, 2) / 2) })
                    return (minute, min(made / total, 1))
                }).filter({ $0.chance >= self.settings.least }).sorted(by: { ($0.chance, $1.minute) > ($1.chance, $0.minute) })
                var peaks: [Int] = []
                for (minute, chance) in chances where !peaks.contains(where: { abs($0 - minute) < Self.apart }) {
                    peaks.append(minute)
                    let near = weighted.filter({ abs($0.minute - minute) <= Self.apart / 2 })
                    // Between two times that are both further away, there is nothing to average
                    let usual = near.isEmpty ? Double(minute) : near.reduce(0, { $0 + Double($1.minute) * $1.weight }) / near.reduce(0, { $0 + $1.weight })
                    let time = Int((usual / 5).rounded()) * 5
                    expected.append((TripForecast(from: trip.from, to: trip.to, time: Self.date(day, minute: time), chance: chance), time))
                }
            }
            forecasts += expected.map(\.forecast) + self.returns(after: expected, on: day, today: today)
        }
        return forecasts.sorted(by: { ($0.time, $1.chance, $0.from + $0.to) < ($1.time, $0.chance, $1.from + $1.to) })
    }
    
    /// The ways back to where the day starts, for trips that nothing is known to follow.
    private func returns(after expected: [(forecast: TripForecast, minute: Int)], on day: Date, today: Date) -> [TripForecast] {
        guard let home = expected.min(by: { $0.minute < $1.minute })?.forecast.from else {
            return []
        }
        var returns: [String: TripForecast] = [:]
        for (there, minute) in expected.sorted(by: { $0.minute < $1.minute }) {
            let station = there.to, chance = there.chance * Self.returnChance
            guard station != home, chance >= self.settings.least, !expected.contains(where: { $0.forecast.from == station && $0.minute > minute }) else {
                continue
            }
            // When they looked it up before, even if that isn't a habit yet, or else when they were at the station
            let known = [self.trips[Trip(from: station, to: home)], self.departures[station]].lazy.compactMap({choices in
                self.usual(choices ?? [], after: minute + 60, for: day, today: today)
            }).first
            guard known != nil || minute < Self.latestOutward else {
                continue
            }
            let isCommute = minute < Self.latestCommute && !Self.isWeekend(Self.calendar.component(.weekday, from: day))
            let time = known ?? minute + (isCommute ? 9 : 4) * 60
            // The last time they go there counts
            returns[station] = TripForecast(from: station, to: home, time: Self.date(day, minute: time), chance: chance, isReturn: true)
        }
        return Array(returns.values)
    }
    private func usual(_ choices: [Choice], after minute: Int, for day: Date, today: Date) -> Int? {
        let weighted = choices.filter({ $0.minute >= minute }).map({ (minute: $0.minute, weight: self.weight(of: $0.day, for: day, today: today)) }).filter({ $0.weight > 0 })
        guard !weighted.isEmpty else {
            return nil
        }
        let mean = weighted.reduce(0, { $0 + Double($1.minute) * $1.weight }) / weighted.reduce(0, { $0 + $1.weight })
        return Int((mean / 5).rounded()) * 5
    }
    
    // MARK: Looking back
    
    /// A day that is over: what was known before it, and what happened.
    private struct PastDay {
        let day: Date
        let habits: TripHabits
        let made: [(trip: Trip, time: Date)]
        
        func review(_ settings: Settings) -> TripReview {
            var habits = self.habits
            habits.settings = settings
            return habits.review(self.day, made: self.made)
        }
    }
    private static func past(_ events: [SuggestionService.Event], directions: [SuggestionService.Event], after last: Date?, now: Date, atMost days: Int) -> [PastDay] {
        let today = Self.parts(of: now).day
        let dated = events.map({ (day: Self.parts(of: $0.date).day, event: $0) }), datedDirections = directions.map({ (day: Self.parts(of: $0.date).day, event: $0) })
        guard let first = dated.map(\.day).min() else {
            return []
        }
        return (1...days).reversed().map({ Self.day(today, plus: -$0) }).filter({ $0 > first && $0 > (last ?? .distantPast) }).map({day in
            let habits = TripHabits(dated.filter({ $0.day < day }).map(\.event), directions: datedDirections.filter({ $0.day < day }).map(\.event))
            let made = TripHabits(dated.filter({ $0.day == day }).map(\.event)).trips.flatMap({trip, choices in
                choices.map({ (trip: trip, time: Self.date(day, minute: $0.minute)) })
            })
            return PastDay(day: day, habits: habits, made: made)
        })
    }
    /// Forecasts days that are over, from only what was known before each, and compares that to what happened.
    /// - Parameter last: the last day that was reviewed already.
    static func reviews(_ events: [SuggestionService.Event], directions: [SuggestionService.Event], settings: Settings = Settings(), after last: Date?, now: Date, atMost days: Int) -> [TripReview] {
        return Self.past(events, directions: directions, after: last, now: now, atMost: days).map({day in
            var review = day.review(settings)
            if (settings != Settings()) {
                let usual = day.review(Settings()).score
                review.tuned = review.score > usual ? .better : review.score < usual ? .worse : .same
            }
            return review
        })
    }
    /// Finds the settings that would have been best over the last weeks.
    ///
    /// With this few trips, something is always a little better by chance. So this changes one thing at a time, and only
    /// when that is clearly better, and not just because of a few days.
    /// - Returns: `current`, unless something else is better.
    static func tuned(_ events: [SuggestionService.Event], directions: [SuggestionService.Event], current: Settings, now: Date) -> Settings {
        let days = Self.past(events, directions: directions, after: nil, now: now, atMost: Self.tuningDays)
        func scores(_ settings: Settings) -> [Double] {
            return days.map({ $0.review(settings).score })
        }
        let usual = days.map({ $0.review(Settings()) })
        guard usual.reduce(0, { $0 + $1.first + $1.listed + $1.missed }) >= Self.leastTrips else {
            return Settings()
        }
        // Go back when there is no reason left to be different
        var best = current, bestScores = scores(current)
        if (bestScores.reduce(0, +) <= usual.reduce(0, { $0 + $1.score })) {
            (best, bestScores) = (Settings(), usual.map(\.score))
        }
        for _ in 0..<2 {
            let better = best.variations.map({ (settings: $0, scores: scores($0)) }).filter({ Self.isBetter($0.scores, than: bestScores) })
            guard let found = better.max(by: { $0.scores.reduce(0, +) < $1.scores.reduce(0, +) }) else {
                break
            }
            (best, bestScores) = found
        }
        return best
    }
    private static let tuningDays = 42
    private static let leastTrips = 8
    /// About as many more trips recommended, in all of that time. With 2, simulated riders without real habits got worse
    /// more often, and with 4, ones whose habits change got much less out of it.
    private static let leastGain = 3.0
    private static func isBetter(_ scores: [Double], than others: [Double]) -> Bool {
        let gains = zip(scores, others).map({ $0 - $1 })
        // In the earlier and the later half of the time
        let half = gains.count / 2
        return gains.reduce(0, +) >= Self.leastGain && gains.prefix(half).reduce(0, +) > 0 && gains.dropFirst(half).reduce(0, +) > 0
    }
    
    private func review(_ day: Date, made: [(trip: Trip, time: Date)]) -> TripReview {
        let forecasts = self.forecast(from: Self.date(day, minute: 12 * 60), days: 1)
        func matches(_ forecast: TripForecast, _ trip: Trip, _ time: Date) -> Bool {
            return forecast.from == trip.from && forecast.to == trip.to && forecast.starts <= time && time <= forecast.ends
        }
        var review = TripReview(day: day)
        for (trip, time) in made {
            let shown = forecasts.filter({ $0.starts <= time && time <= $0.ends }).max(by: { ($0.chance, $1.time) < ($1.chance, $0.time) })
            if let shown = shown, matches(shown, trip, time) {
                review.first += 1
            } else if (forecasts.contains(where: { matches($0, trip, time) })) {
                review.listed += 1
            } else if let choices = self.trips[trip] {
                review.missed += 1
                let isWeekend = Self.isWeekend(Self.calendar.component(.weekday, from: day)), minute = Self.parts(of: time).minute
                let similar = choices.filter({ Self.isWeekend(Self.calendar.component(.weekday, from: $0.day)) == isWeekend })
                if (similar.isEmpty) {
                    review.missedDay += 1
                } else if (similar.contains(where: { abs($0.minute - minute) <= 90 })) {
                    review.missedUnsure += 1
                } else {
                    review.missedTime += 1
                }
            } else {
                review.new += 1
            }
        }
        for forecast in forecasts {
            let isUsed = made.contains(where: { matches(forecast, $0.trip, $0.time) })
            switch (forecast.isReturn, isUsed) {
            case (false, true):
                review.used += 1
            case (false, false):
                review.unused += 1
            case (true, true):
                review.guessesUsed += 1
            case (true, false):
                review.guessesUnused += 1
                if let other = made.first(where: { $0.trip.from == forecast.from && $0.trip.to == forecast.to }) {
                    review.guessesEarly += other.time < forecast.starts ? 1 : 0
                    review.guessesLate += other.time > forecast.ends ? 1 : 0
                }
            }
        }
        return review
    }
    
    /// How much a day says about another one. Weekdays say nothing about weekends.
    private func weight(of past: Date, for day: Date, today: Date) -> Double {
        let age = Self.days(from: past, to: today)
        let weekday = Self.calendar.component(.weekday, from: past), other = Self.calendar.component(.weekday, from: day)
        guard age >= 0, age <= Self.longest, Self.isWeekend(weekday) == Self.isWeekend(other) else {
            return 0
        }
        return pow(0.5, Double(age) / self.settings.halfLife) * (weekday == other ? 1 : Self.otherWeekday)
    }
    private static func isWeekend(_ weekday: Int) -> Bool {
        return weekday == 1 || weekday == 7
    }
    
    // MARK: Days of service, which are from 3am to 3am
    
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return calendar
    }()
    private static func parts(of date: Date) -> (day: Date, minute: Int) {
        let time = Self.calendar.dateComponents([.hour, .minute], from: date)
        let isLate = time.hour! < 3
        let midnight = Self.calendar.startOfDay(for: date)
        return (isLate ? Self.day(midnight, plus: -1) : midnight, time.hour! * 60 + time.minute! + (isLate ? 24 * 60 : 0))
    }
    private static func day(_ day: Date, plus days: Int) -> Date {
        return Self.calendar.date(byAdding: .day, value: days, to: day)!
    }
    private static func days(from: Date, to: Date) -> Int {
        return Self.calendar.dateComponents([.day], from: from, to: to).day!
    }
    /// Goes by what the clock says, so it is right on days that aren't 24 hours long.
    private static func date(_ day: Date, minute: Int) -> Date {
        let day = Self.day(day, plus: minute / (24 * 60))
        return Self.calendar.date(bySettingHour: minute / 60 % 24, minute: minute % 60, second: 0, of: day) ?? day
    }
}
