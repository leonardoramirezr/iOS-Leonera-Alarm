import Foundation

struct MathProblem: Equatable {
    let prompt: String
    let answer: Int
}

/// How many digits the numbers in the challenge have. Answers can be longer
/// (6 × 9 = 54 is a one-digit operation).
enum ChallengeDifficulty: Int, Codable, CaseIterable, Identifiable {
    case oneDigit = 1
    case twoDigits = 2
    case threeDigits = 3

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .oneDigit: return "1 dígito"
        case .twoDigits: return "2 dígitos"
        case .threeDigits: return "3 dígitos"
        }
    }

    var example: String {
        switch self {
        case .oneDigit: return "7 + 8, 6 × 9, 8 × 7 − 4 × 6"
        case .twoDigits: return "47 + 38, 6 × 23, 7 × 13 − 25"
        case .threeDigits: return "347 + 285, 6 × 135, 7 × 124 − 358"
        }
    }
}

/// How much time the challenge has to accumulate (it only runs while answering well).
/// The raw value is in seconds.
enum ChallengeDuration: Int, Codable, CaseIterable, Identifiable {
    case fifteenSeconds = 15
    case thirtySeconds = 30
    case oneMinute = 60
    case twoMinutes = 120
    case threeMinutes = 180
    case fourMinutes = 240
    case fiveMinutes = 300
    case sixMinutes = 360
    case sevenMinutes = 420
    case eightMinutes = 480
    case nineMinutes = 540
    case tenMinutes = 600

    var id: Int { rawValue }

    /// Unlocking the settings (days, time, difficulty, duration, number of operations)
    /// always takes one minute, whatever the alarm's challenge is.
    static let settingsUnlock = ChallengeDuration.oneMinute

    var seconds: TimeInterval { TimeInterval(rawValue) }

    /// Short label for the picker.
    var title: String { rawValue < 60 ? "\(rawValue) s" : "\(rawValue / 60) min" }

    /// For sentences: "15 segundos", "1 minuto", "2 minutos".
    var text: String {
        if rawValue < 60 { return "\(rawValue) segundos" }
        return rawValue == 60 ? "1 minuto" : "\(rawValue / 60) minutos"
    }
}

/// How many operations the challenge has to count when it is completed by solving
/// operations instead of by time: any whole number in `range`. It is saved as that
/// number; values outside the range (saved by an older or newer version) are clamped.
struct ChallengeOperationCount: Codable, Hashable {
    static let range = 3...20

    static let three = ChallengeOperationCount(3)
    static let ten = ChallengeOperationCount(10)
    static let twenty = ChallengeOperationCount(20)

    let rawValue: Int

    /// Clamps `value` to `range`.
    init(_ value: Int) {
        rawValue = min(max(value, Self.range.lowerBound), Self.range.upperBound)
    }

    init(from decoder: Decoder) throws {
        self.init(try decoder.singleValueContainer().decode(Int.self))
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    /// One more or one less, within `range`.
    var incremented: ChallengeOperationCount { ChallengeOperationCount(rawValue + 1) }
    var decremented: ChallengeOperationCount { ChallengeOperationCount(rawValue - 1) }
    var canIncrement: Bool { rawValue < Self.range.upperBound }
    var canDecrement: Bool { rawValue > Self.range.lowerBound }

    /// For sentences: "10 operaciones".
    var text: String { "\(rawValue) operaciones" }
}

/// What completes the alarm's challenge: time answering correctly or a number of
/// operations. The other setting is kept, but not used, until it is chosen again.
enum ChallengeMode: String, Codable, CaseIterable {
    case time
    case operations
}

/// What one challenge needs to be completed.
enum ChallengeGoal: Equatable {
    /// Time answering correctly: the clock only runs while answering well.
    case time(ChallengeDuration)
    /// Correct answers. Time does not count.
    case operations(ChallengeOperationCount)

    /// Unlocking the settings always takes one minute, whatever the alarm's challenge is.
    static let settingsUnlock = ChallengeGoal.time(.settingsUnlock)

    /// How much progress completes it: seconds or operations.
    var target: Double {
        switch self {
        case .time(let duration): return duration.seconds
        case .operations(let count): return Double(count.rawValue)
        }
    }

    /// For sentences: "1 minuto", "10 operaciones".
    var text: String {
        switch self {
        case .time(let duration): return duration.text
        case .operations(let count): return count.text
        }
    }
}

enum ProblemFactory {
    /// Levels 0…4. Higher levels mix more operations; the difficulty sets how many
    /// digits the numbers have. Every answer is a non-negative integer so a plain
    /// numeric keypad is enough.
    static func make<R: RandomNumberGenerator>(level: Int, difficulty: ChallengeDifficulty, using rng: inout R) -> MathProblem {
        let level = max(0, min(4, level))
        switch difficulty {
        case .oneDigit: return oneDigit(level: level, using: &rng)
        case .twoDigits: return twoDigits(level: level, using: &rng)
        case .threeDigits: return threeDigits(level: level, using: &rng)
        }
    }

    private static func oneDigit<R: RandomNumberGenerator>(level: Int, using rng: inout R) -> MathProblem {
        switch level {
        case 0:
            let a = Int.random(in: 2...9, using: &rng)
            let b = Int.random(in: 2...9, using: &rng)
            return MathProblem(prompt: "\(a) + \(b) = ?", answer: a + b)
        case 1:
            let a = Int.random(in: 3...9, using: &rng)
            let b = Int.random(in: 3...9, using: &rng)
            return MathProblem(prompt: "\(a) × \(b) = ?", answer: a * b)
        case 2:
            let a = Int.random(in: 2...9, using: &rng)
            let b = Int.random(in: 2...9, using: &rng)
            let c = Int.random(in: 2...9, using: &rng)
            return MathProblem(prompt: "\(a) + \(b) + \(c) = ?", answer: a + b + c)
        case 3:
            // a × b is at least 9, so subtracting c never goes below zero.
            let a = Int.random(in: 3...9, using: &rng)
            let b = Int.random(in: 3...9, using: &rng)
            let c = Int.random(in: 2...9, using: &rng)
            if Bool.random(using: &rng) {
                return MathProblem(prompt: "\(a) × \(b) + \(c) = ?", answer: a * b + c)
            }
            return MathProblem(prompt: "\(a) × \(b) − \(c) = ?", answer: a * b - c)
        default:
            var a = Int.random(in: 2...9, using: &rng)
            var b = Int.random(in: 2...9, using: &rng)
            var c = Int.random(in: 2...9, using: &rng)
            var d = Int.random(in: 2...9, using: &rng)
            if Bool.random(using: &rng) {
                return MathProblem(prompt: "\(a) × \(b) + \(c) × \(d) = ?", answer: a * b + c * d)
            }
            if a * b < c * d {
                swap(&a, &c)
                swap(&b, &d)
            }
            return MathProblem(prompt: "\(a) × \(b) − \(c) × \(d) = ?", answer: a * b - c * d)
        }
    }

    private static func twoDigits<R: RandomNumberGenerator>(level: Int, using rng: inout R) -> MathProblem {
        switch level {
        case 0:
            let a = Int.random(in: 13...68, using: &rng)
            let b = Int.random(in: 14...49, using: &rng)
            return MathProblem(prompt: "\(a) + \(b) = ?", answer: a + b)
        case 1:
            let a = Int.random(in: 42...99, using: &rng)
            let b = Int.random(in: 13...(a - 11), using: &rng)
            return MathProblem(prompt: "\(a) − \(b) = ?", answer: a - b)
        case 2:
            let a = Int.random(in: 3...9, using: &rng)
            let b = Int.random(in: 12...29, using: &rng)
            return MathProblem(prompt: "\(a) × \(b) = ?", answer: a * b)
        case 3:
            if Bool.random(using: &rng) {
                let a = Int.random(in: 12...59, using: &rng)
                let b = Int.random(in: 12...49, using: &rng)
                let c = Int.random(in: 6...39, using: &rng)
                return MathProblem(prompt: "\(a) + \(b) + \(c) = ?", answer: a + b + c)
            }
            let start = Int.random(in: 2...40, using: &rng)
            let step = Int.random(in: 3...14, using: &rng)
            let terms = (0..<4).map { String(start + $0 * step) }
            return MathProblem(prompt: terms.joined(separator: ", ") + ", ?", answer: start + 4 * step)
        default:
            let a = Int.random(in: 3...9, using: &rng)
            let b = Int.random(in: 6...14, using: &rng)
            let c = Int.random(in: 10...min(99, a * b - 1), using: &rng)
            return MathProblem(prompt: "\(a) × \(b) − \(c) = ?", answer: a * b - c)
        }
    }

    private static func threeDigits<R: RandomNumberGenerator>(level: Int, using rng: inout R) -> MathProblem {
        switch level {
        case 0:
            let a = Int.random(in: 125...689, using: &rng)
            let b = Int.random(in: 114...499, using: &rng)
            return MathProblem(prompt: "\(a) + \(b) = ?", answer: a + b)
        case 1:
            let a = Int.random(in: 420...999, using: &rng)
            let b = Int.random(in: 113...(a - 110), using: &rng)
            return MathProblem(prompt: "\(a) − \(b) = ?", answer: a - b)
        case 2:
            let a = Int.random(in: 3...9, using: &rng)
            let b = Int.random(in: 112...249, using: &rng)
            return MathProblem(prompt: "\(a) × \(b) = ?", answer: a * b)
        case 3:
            if Bool.random(using: &rng) {
                let a = Int.random(in: 112...499, using: &rng)
                let b = Int.random(in: 112...399, using: &rng)
                let c = Int.random(in: 106...299, using: &rng)
                return MathProblem(prompt: "\(a) + \(b) + \(c) = ?", answer: a + b + c)
            }
            let start = Int.random(in: 102...420, using: &rng)
            let step = Int.random(in: 13...75, using: &rng)
            let terms = (0..<4).map { String(start + $0 * step) }
            return MathProblem(prompt: terms.joined(separator: ", ") + ", ?", answer: start + 4 * step)
        default:
            let a = Int.random(in: 3...9, using: &rng)
            let b = Int.random(in: 102...199, using: &rng)
            let c = Int.random(in: 100...min(999, a * b - 1), using: &rng)
            return MathProblem(prompt: "\(a) × \(b) − \(c) = ?", answer: a * b - c)
        }
    }
}

struct ChallengeRules: Equatable {
    var difficulty: ChallengeDifficulty
    var goal: ChallengeGoal
    /// After each correct answer the clock of a time challenge keeps running this long,
    /// then pauses. In every challenge, the alarm comes back inside the app once this
    /// much time passes without a correct answer (see `ChallengeState.shouldRingAgain`).
    var graceSeconds: TimeInterval
    /// What a mistake and a skipped operation cost, in the goal's unit: seconds of a
    /// time challenge or operations of an operations challenge.
    var wrongPenalty: Double
    var skipPenalty: Double

    init(difficulty: ChallengeDifficulty = .twoDigits, goal: ChallengeGoal = .time(.oneMinute)) {
        self.difficulty = difficulty
        self.goal = goal
        // Three-digit operations take longer to work out.
        graceSeconds = difficulty == .threeDigits ? 25 : 15
        switch goal {
        case .time:
            wrongPenalty = 5
            skipPenalty = 5
        case .operations:
            wrongPenalty = 1
            skipPenalty = 1
        }
    }

    /// The progress that completes the challenge: seconds or operations.
    var target: Double { goal.target }

    var countsOperations: Bool {
        if case .operations = goal { return true }
        return false
    }
}

/// Fifteen seconds to ten minutes of mental arithmetic, or three to a hundred
/// operations. A time challenge's clock only advances while the person keeps answering
/// correctly, and an operations challenge only counts correct answers, so neither can
/// be completed by waiting. Operations get harder as the challenge advances, whatever
/// its length: the simple ones come first and the hardest ones at the end.
struct ChallengeState {
    enum Outcome: Equatable {
        case correct, wrong, invalid, finished
    }

    let rules: ChallengeRules
    /// Seconds accumulated or operations counted, depending on `rules.goal`.
    private(set) var progress: Double = 0
    private(set) var problem: MathProblem
    private(set) var solved = 0
    private(set) var mistakes = 0
    private(set) var skipped = 0
    private(set) var startedAt: Date
    private(set) var lastCorrectAt: Date?
    private var lastTick: Date
    private var rng: SeededRandom

    init(rules: ChallengeRules = ChallengeRules(), now: Date, seed: UInt64) {
        var generator = SeededRandom(seed: seed)
        self.rules = rules
        startedAt = now
        lastTick = now
        problem = ProblemFactory.make(level: 0, difficulty: rules.difficulty, using: &generator)
        rng = generator
    }

    var isComplete: Bool { progress >= rules.target }
    /// Seconds or operations still missing.
    var remaining: Double { max(0, rules.target - progress) }
    var fraction: Double { min(1, progress / rules.target) }

    /// The last correct answer was less than `rules.graceSeconds` ago: the clock of a
    /// time challenge is running.
    func isRunning(at now: Date) -> Bool {
        guard !isComplete, let lastCorrectAt else { return false }
        return now.timeIntervalSince(lastCorrectAt) < rules.graceSeconds
    }

    /// Seconds since the last correct answer, or since the start.
    func idleTime(at now: Date) -> TimeInterval {
        now.timeIntervalSince(lastCorrectAt ?? startedAt)
    }

    /// No correct answer for `rules.graceSeconds`, whatever the goal: during a wake-up
    /// challenge the alarm rings again inside the app until the next correct answer.
    func shouldRingAgain(at now: Date) -> Bool {
        !isComplete && idleTime(at: now) >= rules.graceSeconds
    }

    /// Advances the clock of a time challenge. Time never counts toward an operations
    /// challenge.
    mutating func tick(now: Date) {
        defer { lastTick = max(lastTick, now) }
        guard !rules.countsOperations, !isComplete, let lastCorrectAt else { return }
        let end = min(now, lastCorrectAt.addingTimeInterval(rules.graceSeconds))
        if end > lastTick {
            progress = min(rules.target, progress + end.timeIntervalSince(lastTick))
        }
    }

    mutating func submit(_ text: String, now: Date) -> Outcome {
        tick(now: now)
        guard !isComplete else { return .finished }
        guard let value = Int(text) else { return .invalid }
        if value == problem.answer {
            solved += 1
            lastCorrectAt = now
            if rules.countsOperations {
                progress = min(rules.target, progress + 1)
            }
            if !isComplete {
                nextProblem()
            }
            return .correct
        }
        mistakes += 1
        progress = max(0, progress - rules.wrongPenalty)
        return .wrong
    }

    mutating func skip(now: Date) {
        tick(now: now)
        guard !isComplete else { return }
        skipped += 1
        progress = max(0, progress - rules.skipPenalty)
        nextProblem()
    }

    mutating func restart(now: Date) {
        progress = 0
        lastCorrectAt = nil
        startedAt = now
        lastTick = now
        nextProblem()
    }

    private mutating func nextProblem() {
        let level = max(0, Int(fraction * 5) - Int.random(in: 0...1, using: &rng))
        var candidate = ProblemFactory.make(level: level, difficulty: rules.difficulty, using: &rng)
        if candidate.prompt == problem.prompt {
            candidate = ProblemFactory.make(level: level, difficulty: rules.difficulty, using: &rng)
        }
        problem = candidate
    }
}
