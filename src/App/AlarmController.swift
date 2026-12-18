import Foundation
import SwiftUI
import UIKit

struct ChallengeRequest: Identifiable, Equatable {
    enum Purpose: Equatable {
        case wake(occurrence: Date, isTest: Bool)
        case unlockSettings
        /// Turns off an alarm that is about to ring by doing its challenge in advance.
        case dismissInAdvance(occurrence: Date)
    }

    let id = UUID()
    let purpose: Purpose
    let difficulty: ChallengeDifficulty
    let goal: ChallengeGoal

    /// Every challenge uses the difficulty already chosen. Waking up and turning the
    /// alarm off in advance take the chosen duration or number of operations;
    /// unlocking the settings always takes `ChallengeGoal.settingsUnlock`.
    init(purpose: Purpose, settings: AlarmSettings) {
        self.purpose = purpose
        difficulty = settings.difficulty
        goal = purpose == .unlockSettings ? .settingsUnlock : settings.challengeGoal
    }

    var rules: ChallengeRules {
        ChallengeRules(difficulty: difficulty, goal: goal)
    }
}

struct ChallengeSummary {
    var solved: Int
    var mistakes: Int
}

/// Owns every alarm the app creates, through AlarmKit on iOS 26 or later and local
/// notifications on iOS 18 to 25 (see `AlarmBackend`).
///
/// - One weekly-repeating alarm per selected weekday, each with the sound of its
///   next occurrence, so the alarm sounds different every day.
/// - A chain of one-shot "re-ring" alarms after each occurrence. iOS always lets the
///   alarm be stopped (AlarmKit's Stop control, the physical buttons, swiping the
///   notification away), so instead of fighting that, the alarm simply comes back
///   until the challenge is completed. The chain lives in the system, so closing or
///   killing the app does not stop it.
/// - When iOS tells the app the alarm was stopped without the challenge (or the
///   challenge is left), the alarm doesn't wait for its next re-ring: urgent
///   notifications come within seconds (`WakeNudges`) and the app keeps ringing on its
///   own in the background (`AlarmAudioPlayer.ringInBackground`) until it is opened.
@MainActor
final class AlarmController: ObservableObject {
    static let shared = AlarmController()

    @Published private(set) var state: VigiliaState
    @Published private(set) var authorization: AlarmAuthorization
    @Published private(set) var now = Date()
    /// The system reports one of the app's alarms going off right now.
    @Published private(set) var hasAlertingAlarm = false
    @Published var challenge: ChallengeRequest?
    @Published var notice: String?
    /// Whether iOS lets the app send the notifications that follow a stopped alarm. Only
    /// tracked with AlarmKit: on iOS 18 to 25 it is the alarms' own permission.
    @Published private(set) var nudgeAuthorization = AlarmAuthorization.authorized

    let sounds = SoundLibrary.shared
    /// AlarmKit (iOS 26 or later); otherwise the alarms are local notifications.
    let usesAlarmKit: Bool
    private let backend: any AlarmBackend
    private let nudges: WakeNudges
    private static let storageKey = "vigilia.state.v1"
    private var calendar: Calendar { Calendar.autoupdatingCurrent }
    private var operations: Task<Void, Never>?
    private var pendingReconcile: Task<Void, Never>?
    private var observing = false
    private var lastWatchdog = Date.distantPast
    private var isStateLoaded = false

    private init() {
        let backend: any AlarmBackend
        let usesAlarmKit: Bool
        if #available(iOS 26.0, *) {
            backend = AlarmKitBackend()
            usesAlarmKit = true
        } else {
            backend = NotificationAlarmBackend()
            usesAlarmKit = false
        }
        self.backend = backend
        self.usesAlarmKit = usesAlarmKit
        // On iOS 18 to 25 the notification backend is the notification center's delegate
        // and handles the nudges along with the alarms.
        nudges = WakeNudges(handlesResponses: usesAlarmKit)
        state = VigiliaState()
        authorization = backend.authorization
        loadState()
    }

    /// Where the permission is turned on in the Settings app.
    var permissionSettingsPath: String {
        usesAlarmKit ? "Ajustes > Extreme Alarm > Alarmas" : "Ajustes > Extreme Alarm > Notificaciones"
    }

    /// After a reboot iOS keeps app data encrypted until the first unlock, and an
    /// alarm button can launch the app before that. Unreadable data must never be
    /// mistaken for "no alarm configured", or the next save would wipe the alarms.
    private func loadState() {
        guard !isStateLoaded else { return }
        if let data = UserDefaults.standard.data(forKey: Self.storageKey),
           let saved = try? JSONDecoder().decode(VigiliaState.self, from: data) {
            state = saved
            isStateLoaded = true
        } else if UIApplication.shared.isProtectedDataAvailable {
            isStateLoaded = true
        }
    }

    // MARK: - Derived values for the UI

    var isSettingsLocked: Bool {
        state.settings.isEnabled && state.settings.locksSettings
            && (state.settingsUnlockedUntil ?? .distantPast) <= now
    }

    /// The one-time alarm that replaces the usual one of its day, until it rings.
    var dayOverride: Date? {
        guard let override = state.settings.dayOverride, override > now else { return nil }
        return override
    }

    /// An alarm is going off, or went off and its challenge is still pending.
    /// Settings changes are ignored meanwhile (see `applySettings`).
    var isAlarmRinging: Bool {
        hasAlertingAlarm || state.activeSession(at: now, calendar: calendar) != nil
    }

    var nextOccurrence: Date? {
        nextOccurrence(after: now)
    }

    /// The next alarm, while it can be turned off in advance (up to 3 hours before).
    var earlyDismissibleOccurrence: Date? {
        guard !hasAlertingAlarm else { return nil }
        return state.earlyDismissibleOccurrence(at: now, calendar: calendar)
    }

    /// An upcoming alarm that was already turned off in advance.
    var dismissedOccurrence: Date? {
        state.dismissedOccurrence(after: now, calendar: calendar)
    }

    func soundInfo(for date: Date) -> SoundInfo? {
        sounds.sound(for: date, timeZone: calendar.timeZone)
    }

    /// The sound that rang for that wake-up. A test rings with the sound it was
    /// scheduled with, not the one of its own day.
    private func soundTitle(forWake occurrence: Date, isTest: Bool) -> String? {
        if isTest, let test = state.test, test.occurrence.isSameInstant(as: occurrence), let file = test.sound {
            return sounds.sounds.first { $0.file == file }?.title ?? (file as NSString).deletingPathExtension
        }
        return soundInfo(for: occurrence)?.title
    }

    // MARK: - Lifecycle

    func sceneDidBecomeActive() {
        loadState()
        startObserving()
        // Back on screen: the challenge takes over from the ring in the background and
        // the notifications.
        AlarmAudioPlayer.shared.stopBackgroundRing()
        nudges.cancel()
        now = Date()
        authorization = backend.authorization
        refreshAlerting()
        presentChallengeIfNeeded()
        reconcileSoon(after: 0)
        refreshNudgeAuthorization()
    }

    /// With AlarmKit the notifications need a permission of their own. Installs from before
    /// it was needed are asked once, when the alarm is on and nothing is ringing.
    private func refreshNudgeAuthorization() {
        guard usesAlarmKit else { return }
        Task {
            var current = await self.nudges.authorization()
            if current == .notDetermined, self.authorization == .authorized, self.state.settings.isEnabled,
               self.challenge == nil, !self.isAlarmRinging {
                current = await self.nudges.requestAuthorizationIfNeeded()
            }
            self.nudgeAuthorization = current
        }
    }

    func requestNudgeAuthorization() {
        Task { self.nudgeAuthorization = await self.nudges.requestAuthorizationIfNeeded() }
    }

    /// Called every few seconds while the app is on screen.
    func heartbeat() {
        loadState()
        now = Date()
        refreshAlerting()
        presentChallengeIfNeeded()
    }

    private func startObserving() {
        guard !observing else { return }
        observing = true
        backend.startObserving(
            alarms: { alarms in
                self.now = Date()
                self.hasAlertingAlarm = alarms.contains { $0.isAlerting }
                if self.hasAlertingAlarm {
                    self.presentChallengeIfNeeded()
                }
            },
            authorization: { authorization in
                self.authorization = authorization
                if authorization == .authorized {
                    self.reconcileSoon(after: 0)
                }
            })
    }

    private func presentChallengeIfNeeded() {
        guard let session = state.activeSession(at: Date(), calendar: calendar) else { return }
        if case .wake(let occurrence, _)? = challenge?.purpose, occurrence.isSameInstant(as: session.occurrence) {
            return
        }
        challenge = ChallengeRequest(
            purpose: .wake(occurrence: session.occurrence, isTest: session.isTest),
            settings: state.settings)
    }

    // MARK: - Settings

    func setEnabled(_ enabled: Bool) {
        if enabled {
            Task {
                guard await self.ensureAuthorized() else {
                    self.notice = "Sin permiso para crear alarmas. Actívalo en \(self.permissionSettingsPath)."
                    return
                }
                guard !self.state.settings.isEnabled, self.applySettings({ $0.isEnabled = true }) else { return }
                // A few minutes to fine-tune the time and days before it locks.
                self.state.settingsUnlockedUntil = Date().addingTimeInterval(AlarmRules.settingsUnlockDuration)
                self.now = Date()
                self.save()
            }
        } else if !isSettingsLocked {
            applySettings { $0.isEnabled = false }
        }
    }

    func updateSettings(_ change: (inout AlarmSettings) -> Void) {
        guard !isSettingsLocked else { return }
        applySettings(change)
    }

    /// Turning the lock back on leaves the usual few minutes to keep adjusting.
    func setLocksSettings(_ locks: Bool) {
        now = Date()
        refreshAlerting()
        guard !isSettingsLocked, !isAlarmRinging, locks != state.settings.locksSettings else { return }
        state.settings.locksSettings = locks
        if locks, state.settings.isEnabled, (state.settingsUnlockedUntil ?? .distantPast) <= now {
            state.settingsUnlockedUntil = now.addingTimeInterval(AlarmRules.settingsUnlockDuration)
        }
        save()
    }

    /// Makes the next alarm a one-time alarm that starts at its usual time, so its
    /// time can be changed just for that day (false removes the change).
    func setNextAlarmOverride(_ on: Bool) {
        guard on else {
            updateSettings { $0.dayOverride = nil }
            return
        }
        guard dayOverride == nil, let next = nextOccurrence(after: Date()) else { return }
        updateSettings { $0.dayOverride = next }
    }

    /// Changes the time of the one-time alarm, keeping its day.
    func setDayOverrideTime(_ time: AlarmTime) {
        guard let current = dayOverride,
              let date = calendar.date(bySettingHour: time.hour, minute: time.minute, second: 0, of: current) else { return }
        updateSettings { $0.dayOverride = date }
    }

    func setDifficulty(_ difficulty: ChallengeDifficulty) {
        changeChallenge { $0.difficulty = difficulty }
    }

    func setChallengeDuration(_ duration: ChallengeDuration) {
        changeChallenge { $0.challengeDuration = duration }
    }

    /// Counting operations replaces the duration (and back), keeping both values.
    func setChallengeMode(_ mode: ChallengeMode) {
        changeChallenge { $0.challengeMode = mode }
    }

    func setOperationCount(_ count: ChallengeOperationCount) {
        changeChallenge { $0.operationCount = count }
    }

    /// Only the challenge changes, so the alarms in iOS stay as they are. Like
    /// any other setting it can't change while an alarm rings.
    private func changeChallenge(_ change: (inout AlarmSettings) -> Void) {
        now = Date()
        refreshAlerting()
        guard !isSettingsLocked, !isAlarmRinging else { return }
        var updated = state.settings
        change(&updated)
        guard updated != state.settings else { return }
        state.settings = updated
        save()
    }

    func requestUnlock() {
        challenge = ChallengeRequest(purpose: .unlockSettings, settings: state.settings)
    }

    /// The same challenge as in the morning, done before the alarm rings, so it doesn't.
    func requestEarlyDismissal() {
        now = Date()
        refreshAlerting()
        guard let occurrence = earlyDismissibleOccurrence else { return }
        challenge = ChallengeRequest(purpose: .dismissInAdvance(occurrence: occurrence), settings: state.settings)
    }

    /// Ignored while an alarm rings (see `VigiliaState.changeSettings`): only the
    /// challenge may silence it. Returns false when the change was ignored.
    @discardableResult
    private func applySettings(_ change: (inout AlarmSettings) -> Void) -> Bool {
        // Publishing `now` also puts the pickers back on the stored values when ignored.
        now = Date()
        refreshAlerting()
        guard state.changeSettings(at: now, isAlerting: hasAlertingAlarm, calendar: calendar, change) else { return false }
        save()
        reconcileSoon(after: 0.8)
        return true
    }

    private func refreshAlerting() {
        if let alarms = try? backend.alarms() {
            hasAlertingAlarm = alarms.contains { $0.isAlerting }
        }
    }

    func ensureAuthorized() async -> Bool {
        let current = await backend.updateAuthorization()
        let result: AlarmAuthorization
        switch current {
        case .authorized, .denied:
            result = current
        case .notDetermined:
            result = await backend.requestAuthorization()
        }
        authorization = result
        if usesAlarmKit, result == .authorized {
            // The notifications that follow a stopped alarm (see `WakeNudges`).
            nudgeAuthorization = await nudges.requestAuthorizationIfNeeded()
        }
        return result == .authorized
    }

    // MARK: - Test alarm

    func scheduleTest() {
        enqueue {
            guard await self.ensureAuthorized() else {
                self.notice = "Sin permiso para crear alarmas. Actívalo en \(self.permissionSettingsPath)."
                return
            }
            self.cancelTest()
            let occurrence = Date(timeIntervalSinceReferenceDate: Date().timeIntervalSinceReferenceDate.rounded(.up) + AlarmRules.testDelay)
            let sound = self.soundInfo(for: self.nextOccurrence ?? Date())?.file
            let id = UUID()
            do {
                try await self.scheduleAlarm(id: id, kind: .test, schedule: .fixed(occurrence), sound: sound)
                self.state.test = TestRecord(id: id, occurrence: occurrence, sound: sound)
                await self.scheduleRetries(
                    for: occurrence,
                    at: AlarmRules.testRetryMinutes.map { occurrence.addingTimeInterval(TimeInterval($0 * 60)) },
                    sound: sound)
                self.notice = "La prueba sonará en 1 minuto. Bloquea el iPhone para verla como una alarma de verdad."
            } catch {
                self.report(error)
            }
            self.save()
        }
    }

    private func cancelTest() {
        guard let test = state.test else { return }
        backend.cancel(id: test.id)
        cancelRetries { $0.occurrence.isSameInstant(as: test.occurrence) }
        state.test = nil
    }

    // MARK: - Challenge

    /// The alarm was stopped from the system UI (Stop slider, buttons, the
    /// notification swiped away). Unless the challenge is done, make sure it rings again
    /// within a minute and, unless the app is on screen (then the challenge already is),
    /// don't leave that minute quiet: urgent notifications start right away and the app
    /// keeps ringing on its own in the background until it is opened.
    func alarmStoppedFromSystemUI() async {
        await enqueue {
            self.loadState()
            let now = Date()
            guard self.isStateLoaded, let session = self.state.activeSession(at: now, calendar: self.calendar) else { return }
            let limit = session.isTest ? AlarmRules.testSessionWindow : AlarmRules.maxSessionLength
            guard now.timeIntervalSince(session.occurrence) < limit else { return }
            let sound = self.ringingSound(for: session)
            let ringsSoon = self.state.retries.contains {
                $0.occurrence.isSameInstant(as: session.occurrence)
                    && $0.fireDate > now.addingTimeInterval(15)
                    && $0.fireDate <= now.addingTimeInterval(90)
            }
            if !ringsSoon {
                await self.scheduleRetries(for: session.occurrence, at: [now.addingTimeInterval(60)], sound: sound)
            }
            guard UIApplication.shared.applicationState != .active else { return }
            self.startBackgroundRing(for: session)
            await self.nudges.schedule(sound: sound, isTest: session.isTest)
        }.value
    }

    /// The wake-up challenge was left for the Home Screen, another app or the lock screen:
    /// the same as stopping the alarm, so it keeps ringing until the person comes back.
    func challengeWasLeft(_ request: ChallengeRequest) {
        guard case .wake(let occurrence, let isTest) = request.purpose else { return }
        // Right away, while iOS still lets the app start playing (and the sound keeps the
        // app running for the rest).
        startBackgroundRing(for: ActiveSession(occurrence: occurrence, isTest: isTest))
        Task { await self.alarmStoppedFromSystemUI() }
    }

    /// The app rings on its own while it is in the background, until it is back on
    /// screen, the challenge is done or `AlarmRules.backgroundRingLimit` passes.
    private func startBackgroundRing(for session: ActiveSession) {
        guard UIApplication.shared.applicationState != .active, let sound = ringingSound(for: session) else { return }
        let occurrence = session.occurrence
        AlarmAudioPlayer.shared.ringInBackground(sound, for: AlarmRules.backgroundRingLimit) { [weak self] in
            guard let self else { return false }
            return UIApplication.shared.applicationState != .active
                && !self.state.isCompleted(occurrence)
                && self.state.activeSession(at: Date(), calendar: self.calendar) != nil
        }
    }

    /// The sound a session rings with: a test keeps the one it was scheduled with.
    private func ringingSound(for session: ActiveSession) -> String? {
        if session.isTest, let test = state.test, test.occurrence.isSameInstant(as: session.occurrence), let sound = test.sound {
            return sound
        }
        return soundInfo(for: session.occurrence)?.file
    }

    func openChallengeFromAlarm() {
        loadState()
        now = Date()
        presentChallengeIfNeeded()
    }

    func challengeDidStart(_ request: ChallengeRequest) {
        guard case .wake(let occurrence, _) = request.purpose else { return }
        lastWatchdog = Date()
        enqueue { await self.armWatchdog(for: occurrence) }
    }

    /// Called on every correct answer: keeps the next re-ring a little ahead, so it
    /// only fires if the person walks away from the challenge.
    func challengeMadeProgress(_ request: ChallengeRequest) {
        guard case .wake(let occurrence, _) = request.purpose else { return }
        let now = Date()
        let nextRing = state.retries
            .filter { $0.occurrence.isSameInstant(as: occurrence) && $0.fireDate > now }
            .map(\.fireDate)
            .min()
        let closeToRinging = nextRing.map { $0.timeIntervalSince(now) < 45 } ?? true
        if closeToRinging, now.timeIntervalSince(lastWatchdog) > 10 {
            lastWatchdog = now
            enqueue { await self.armWatchdog(for: occurrence) }
        } else {
            // Answering while an alarm rings (e.g. the challenge was opened early) silences it.
            enqueue { self.stopRingingAlarms() }
        }
    }

    func completeChallenge(_ request: ChallengeRequest, summary: ChallengeSummary) {
        let now = Date()
        switch request.purpose {
        case .unlockSettings:
            state.settingsUnlockedUntil = now.addingTimeInterval(AlarmRules.settingsUnlockDuration)
            self.now = now
            save()
        case .dismissInAdvance(let occurrence):
            // Only that occurrence: its weekday rings again next week. It never rang,
            // so it is not a wake-up for the statistics.
            state.markCompleted(occurrence)
            self.now = now
            save()
            enqueue {
                self.cancelRetries { $0.occurrence.isSameInstant(as: occurrence) }
                await self.reconcile()
            }
        case .wake(let occurrence, let isTest):
            state.markCompleted(occurrence)
            state.recordWake(
                WakeRecord(occurrence: occurrence, completedAt: now, solved: summary.solved, mistakes: summary.mistakes, isTest: isTest,
                           sound: soundTitle(forWake: occurrence, isTest: isTest)))
            save()
            nudges.cancel()
            enqueue {
                self.stopRingingAlarms()
                self.cancelRetries { $0.occurrence.isSameInstant(as: occurrence) }
                if isTest {
                    self.cancelTest()
                }
                await self.reconcile()
            }
        }
    }

    func dismissChallenge() {
        challenge = nil
    }

    private func armWatchdog(for occurrence: Date) async {
        let now = Date()
        stopRingingAlarms()
        // Push back whatever would ring in the next couple of minutes…
        let horizon = now.addingTimeInterval(AlarmRules.watchdogDelay + 75)
        cancelRetries { $0.occurrence.isSameInstant(as: occurrence) && $0.fireDate <= horizon }
        // …and make sure something rings soon if the person leaves the challenge.
        await scheduleRetries(
            for: occurrence,
            at: [now.addingTimeInterval(AlarmRules.watchdogDelay)],
            sound: soundInfo(for: occurrence)?.file)
    }

    private func stopRingingAlarms() {
        guard let alarms = try? backend.alarms() else { return }
        for alarm in alarms where alarm.isAlerting {
            backend.stop(id: alarm.id)
            state.retries.removeAll { $0.id == alarm.id }
        }
        save()
    }

    // MARK: - Reconciliation

    private func reconcileSoon(after delay: TimeInterval) {
        pendingReconcile?.cancel()
        pendingReconcile = Task {
            if delay > 0 {
                try? await Task.sleep(for: .seconds(delay))
            }
            guard !Task.isCancelled else { return }
            await self.enqueue { await self.reconcile() }.value
        }
    }

    /// Brings the alarms registered in iOS in line with the settings.
    private func reconcile() async {
        loadState()
        self.now = Date()
        await backend.refresh()
        authorization = backend.authorization
        guard isStateLoaded, authorization == .authorized else { return }

        var live: [UUID: SystemAlarm] = [:]
        do {
            for alarm in try backend.alarms() {
                live[alarm.id] = alarm
            }
        } catch {
            notice = "No se pudieron leer las alarmas: \(error.localizedDescription)"
            return
        }
        hasAlertingAlarm = live.values.contains { $0.isAlerting }

        let now = Date()
        let session = state.activeSession(at: now, calendar: calendar)
        let next = nextOccurrence(after: now)

        // iOS deletes one-shot alarms once they fire and are stopped.
        state.retries.removeAll { live[$0.id] == nil }
        if let test = state.test, session?.isTest != true, test.occurrence < now {
            cancelTest()
        }

        // Re-rings are only kept for the ringing session, the next alarm and a pending test.
        var wanted: [Date] = []
        if let session { wanted.append(session.occurrence) }
        if let next { wanted.append(next) }
        if let test = state.test { wanted.append(test.occurrence) }
        cancelRetries { retry in
            live[retry.id]?.isAlerting != true
                && (!wanted.contains { $0.isSameInstant(as: retry.occurrence) } || retry.fireDate < now.addingTimeInterval(-120))
        }

        await reconcileMainAlarms(live: live, now: now)
        await reconcileDayOverride(live: live, now: now)

        if let next, !state.retries.contains(where: { $0.occurrence.isSameInstant(as: next) }) {
            await scheduleRetries(
                for: next,
                at: AlarmRules.retryMinutes.map { next.addingTimeInterval(TimeInterval($0 * 60)) },
                sound: soundInfo(for: next)?.file)
        }

        // Anything else that belongs to the app but is not tracked is stale.
        var tracked = Set(state.mains.map(\.id) + state.retries.map(\.id))
        if let test = state.test { tracked.insert(test.id) }
        if let override = state.dayOverrideAlarm { tracked.insert(override.id) }
        for (id, alarm) in live where !tracked.contains(id) && !alarm.isAlerting {
            backend.cancel(id: id)
        }
        save()
    }

    private func reconcileMainAlarms(live: [UUID: SystemAlarm], now: Date) async {
        let plans = state.mainAlarmPlans(after: now, calendar: calendar)
        var kept: [MainAlarmRecord] = []
        var covered = Set<Int>()

        for record in state.mains {
            guard let alarm = live[record.id] else { continue }
            let plan = plans[record.weekday]
            let matches = plan?.time == AlarmTime(hour: record.hour, minute: record.minute)
                && !covered.contains(record.weekday)
            if alarm.isAlerting {
                // Never interrupt an alarm that is ringing; it is revisited next time.
                kept.append(record)
                if matches { covered.insert(record.weekday) }
                continue
            }
            if matches, let plan {
                let next = plan.fireDate
                // Swapping the alarm right before it fires could lose it, so keep it then.
                let firesSoon = next.timeIntervalSince(now) < 120
                let keep: Bool
                if record.isOneShot == true {
                    // Stands in for the weekly alarm after an occurrence turned off in
                    // advance; once that occurrence has passed, the weekly one returns.
                    keep = record.nextFire.isSameInstant(as: next) && (plan.isOneShot || firesSoon)
                } else {
                    // A weekly alarm would still ring on the occurrence turned off in advance.
                    keep = !plan.isOneShot && (soundInfo(for: next)?.file == record.sound || firesSoon)
                }
                if keep {
                    var updated = record
                    updated.nextFire = next
                    kept.append(updated)
                    covered.insert(record.weekday)
                    continue
                }
            }
            backend.cancel(id: record.id)
        }

        for plan in plans.values.sorted(by: { $0.weekday < $1.weekday }) where !covered.contains(plan.weekday) {
            let time = plan.time
            let sound = soundInfo(for: plan.fireDate)?.file
            let schedule: AlarmSchedule = plan.isOneShot ? .fixed(plan.fireDate) : .weekly(weekday: plan.weekday, time: time)
            let id = UUID()
            do {
                try await scheduleAlarm(id: id, kind: .main, schedule: schedule, sound: sound)
                kept.append(MainAlarmRecord(
                    id: id, weekday: plan.weekday, hour: time.hour, minute: time.minute, sound: sound,
                    nextFire: plan.fireDate, isOneShot: plan.isOneShot))
            } catch {
                report(error)
            }
        }
        state.mains = kept
    }

    /// A one-shot alarm for the change of one day, while it has yet to ring.
    private func reconcileDayOverride(live: [UUID: SystemAlarm], now: Date) async {
        let wanted = state.pendingDayOverride(after: now)
        if let record = state.dayOverrideAlarm, let alarm = live[record.id] {
            if alarm.isAlerting { return }
            if let wanted, record.occurrence.isSameInstant(as: wanted) { return }
            backend.cancel(id: record.id)
        }
        state.dayOverrideAlarm = nil
        guard let wanted else { return }
        let id = UUID()
        do {
            try await scheduleAlarm(id: id, kind: .main, schedule: .fixed(wanted), sound: soundInfo(for: wanted)?.file)
            state.dayOverrideAlarm = DayOverrideRecord(id: id, occurrence: wanted)
        } catch {
            report(error)
        }
    }

    // MARK: - Scheduling

    private func scheduleAlarm(id: UUID, kind: AlarmKind, schedule: AlarmSchedule, sound: String?) async throws {
        try await backend.schedule(id: id, kind: kind, schedule: schedule, sound: sound)
    }

    private func scheduleRetries(for occurrence: Date, at dates: [Date], sound: String?) async {
        let earliest = Date().addingTimeInterval(5)
        for date in dates where date > earliest {
            let id = UUID()
            do {
                try await scheduleAlarm(id: id, kind: .retry, schedule: .fixed(date), sound: sound)
                state.retries.append(RetryRecord(id: id, occurrence: occurrence, fireDate: date))
            } catch {
                report(error)
                break
            }
        }
        save()
    }

    private func cancelRetries(where shouldCancel: (RetryRecord) -> Bool) {
        let doomed = state.retries.filter(shouldCancel)
        guard !doomed.isEmpty else { return }
        for retry in doomed {
            backend.cancel(id: retry.id)
        }
        let ids = Set(doomed.map(\.id))
        state.retries.removeAll { ids.contains($0.id) }
    }

    // MARK: - Helpers

    /// Runs alarm operations one after another so they never interleave.
    @discardableResult
    private func enqueue(_ operation: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let previous = operations
        let task = Task {
            await previous?.value
            await operation()
        }
        operations = task
        return task
    }

    /// Skips occurrences turned off in advance.
    private func nextOccurrence(after date: Date) -> Date? {
        state.nextOccurrence(after: date, calendar: calendar)
    }

    private func save() {
        guard isStateLoaded else { return }
        if let data = try? JSONEncoder().encode(state) {
            UserDefaults.standard.set(data, forKey: Self.storageKey)
        }
    }

    private func report(_ error: Error) {
        if backend.isLimitReached(error) {
            notice = "iOS no permite programar más alarmas por ahora."
        } else {
            notice = "No se pudo programar la alarma: \(error.localizedDescription)"
        }
    }
}
