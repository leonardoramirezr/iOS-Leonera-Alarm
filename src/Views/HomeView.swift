import SwiftUI
import UIKit

struct HomeView: View {
    @EnvironmentObject private var controller: AlarmController
    @EnvironmentObject private var player: AlarmAudioPlayer

    var body: some View {
        NavigationStack {
            Form {
                if controller.authorization != .authorized {
                    permissionSection
                } else if controller.usesAlarmKit, controller.nudgeAuthorization != .authorized {
                    nudgePermissionSection
                }
                alarmSection
                upcomingSection
                testSection
                volumeSection
                if let expiration = ProvisioningInfo.expirationDate {
                    signingSection(expiration)
                }
                statsSection
                if !controller.state.history.isEmpty {
                    historySection
                }
                howItWorksSection
                buildSection
            }
            .navigationTitle("Extreme Alarm")
            .alert("Extreme Alarm", isPresented: noticeIsPresented) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(controller.notice ?? "")
            }
        }
        .tint(.orange)
    }

    // MARK: Sections

    private var permissionSection: some View {
        Section {
            if controller.authorization == .denied {
                Label("Extreme Alarm no tiene permiso para programar alarmas.", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Button("Abrir Ajustes") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
            } else {
                if controller.usesAlarmKit {
                    Text("Extreme Alarm necesita permiso para crear alarmas que suenen aunque el iPhone esté en silencio o en modo Concentración.")
                } else {
                    Text("En esta versión de iOS las alarmas son notificaciones: Extreme Alarm necesita permiso para enviarlas con sonido.")
                }
                Button("Permitir alarmas") {
                    Task { _ = await controller.ensureAuthorized() }
                }
            }
        }
    }

    /// With AlarmKit the alarms don't need notifications, but what comes right after
    /// stopping one without the challenge does (see `WakeNudges`).
    private var nudgePermissionSection: some View {
        Section {
            Label("Si detienes la alarma sin hacer el reto, Extreme Alarm te manda al instante notificaciones urgentes con sonido hasta que vuelva a sonar. Para eso necesita permiso de notificaciones.",
                  systemImage: "bell.badge.fill")
            if controller.nudgeAuthorization == .denied {
                Text("Actívalas en Ajustes > Extreme Alarm > Notificaciones, con «Notificaciones urgentes» activado.")
                    .foregroundStyle(.secondary)
                Button("Abrir Ajustes") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
            } else {
                Button("Permitir notificaciones") {
                    controller.requestNudgeAuthorization()
                }
            }
        }
    }

    private var alarmSection: some View {
        let settings = controller.state.settings
        let isEditable = !controller.isSettingsLocked && !controller.isAlarmRinging
        return Section {
            Toggle(isOn: enabledBinding) {
                Label("Alarma activada", systemImage: "alarm.fill")
            }
            .disabled(!isEditable)
            WeekdayPicker(selection: weekdaysBinding)
                .disabled(!isEditable)
            Toggle("Misma hora todos los días", isOn: sameTimeBinding)
                .disabled(!isEditable)
            if settings.sameTimeEveryDay {
                DatePicker("Hora", selection: timeBinding(for: nil), displayedComponents: .hourAndMinute)
                    .disabled(!isEditable)
            } else {
                ForEach(WeekdayPicker.orderedDays.filter { settings.weekdays.contains($0) }, id: \.self) { day in
                    DatePicker(WeekdayPicker.names[day - 1].capitalized, selection: timeBinding(for: day), displayedComponents: .hourAndMinute)
                        .disabled(!isEditable)
                }
            }
            Toggle(isOn: nextAlarmBinding) {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Cambiar siguiente alarma", systemImage: "calendar.badge.clock")
                    Text(nextAlarmDescription)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .disabled(!isEditable || !settings.isEnabled)
            if let override = controller.dayOverride {
                DatePicker("Hora del \(override.formatted(.dateTime.weekday(.wide).day()))",
                           selection: dayOverrideTimeBinding, displayedComponents: .hourAndMinute)
                    .disabled(!isEditable)
            }
            DifficultyPicker(selection: difficultyBinding)
                .disabled(!isEditable)
            Toggle(isOn: countsOperationsBinding) {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Reto por número de operaciones", systemImage: "list.number")
                    Text(settings.challengeMode == .operations
                         ? "El reto termina al resolver las operaciones que elijas; ya no se usa la duración."
                         : "Actívalo para elegir cuántas operaciones resolver en vez de cuánto tiempo.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .disabled(!isEditable)
            if settings.challengeMode == .operations {
                OperationCountPicker(selection: operationCountBinding)
                    .disabled(!isEditable)
            } else {
                DurationPicker(selection: durationBinding)
                    .disabled(!isEditable)
            }
            Toggle(isOn: locksSettingsBinding) {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Bloquear cambios", systemImage: "lock.fill")
                    Text(settings.locksSettings
                         ? "Unos minutos después de activar la alarma se bloquea: cambiarla o apagarla requiere el reto mental."
                         : "La alarma nunca se bloquea: puedes cambiarla o apagarla cuando quieras sin hacer el reto.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .disabled(!isEditable)
            if controller.isAlarmRinging {
                Label("La alarma está sonando: no se puede cambiar hasta que completes el reto.", systemImage: "alarm.waves.left.and.right.fill")
                    .foregroundStyle(.orange)
            } else if controller.isSettingsLocked {
                Button {
                    controller.requestUnlock()
                } label: {
                    Label("Desbloquear con el reto de \(ChallengeGoal.settingsUnlock.text)", systemImage: "lock.fill")
                }
            } else if settings.isEnabled, settings.locksSettings, let until = controller.state.settingsUnlockedUntil, until > controller.now {
                Label("Desbloqueada hasta las \(until.formatted(date: .omitted, time: .shortened))", systemImage: "lock.open.fill")
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Alarma")
        } footer: {
            if settings.locksSettings {
                Text(settings.isEnabled
                     ? "Mientras esté activada, para cambiarla o apagarla tienes que completar el reto mental."
                     : "Al activarla tendrás 5 minutos para ajustarla; después queda bloqueada y cambiarla o apagarla requiere el reto mental.")
            }
        }
    }

    private var upcomingSection: some View {
        Section {
            if let next = controller.nextOccurrence {
                LabeledContent("Suena") {
                    Text(next.formatted(.dateTime.weekday(.wide).hour().minute()))
                }
                LabeledContent("Falta") {
                    Text(next, style: .relative)
                }
                if let sound = controller.soundInfo(for: next) {
                    LabeledContent("Sonido de ese día", value: sound.title)
                    previewButton(for: sound)
                }
                if controller.earlyDismissibleOccurrence != nil {
                    Button {
                        controller.requestEarlyDismissal()
                    } label: {
                        Label("Desactivarla con el reto de \(controller.state.settings.challengeGoal.text)", systemImage: "moon.zzz.fill")
                    }
                }
            } else {
                Text("No hay ninguna alarma programada.")
                    .foregroundStyle(.secondary)
            }
            if let dismissed = controller.dismissedOccurrence {
                LabeledContent("Desactivada") {
                    Text(dismissed.formatted(.dateTime.weekday(.wide).hour().minute()))
                }
            }
        } header: {
            Text("Próxima alarma")
        } footer: {
            Text("Desde 3 horas antes puedes desactivarla resolviendo el mismo reto que harías al sonar; solo se desactiva esa vez. Hay \(controller.sounds.sounds.count) sonidos y cada día suena uno distinto; no se repite ninguno hasta haberlos usado todos.")
        }
    }

    private var testSection: some View {
        Section {
            Button {
                controller.scheduleTest()
            } label: {
                Label("Probar: sonará en 1 minuto", systemImage: "bell.badge.fill")
            }
            .disabled(controller.authorization == .denied)
            if let test = controller.state.test, test.occurrence > controller.now {
                LabeledContent("Prueba programada") {
                    Text(test.occurrence, style: .relative)
                }
            }
        } footer: {
            Text("La prueba funciona igual que la alarma real: no se puede posponer y vuelve a sonar hasta que completes el reto.")
        }
    }

    /// AlarmKit plays at the volume iOS gives alarms and no app can raise it, so this
    /// only explains which settings keep it loud.
    private var volumeSection: some View {
        let isIOS27 = ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27
        return Section {
            VStack(alignment: .leading, spacing: 10) {
                if !controller.usesAlarmKit {
                    Label("En iOS 18 la alarma es una notificación: con el iPhone en silencio solo vibra. Déjalo con sonido por la noche y, si usas una Concentración (como Dormir), permite en ella las notificaciones urgentes de Extreme Alarm.",
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
                Text("Con el iPhone bloqueado la alarma suena al volumen de tono y alertas de iOS, y ninguna app puede subirlo. Si «Cambiar con botones» está activado, bajar el volumen con los botones también lo baja y la alarma puede sonar muy quedito o solo vibrar.")
                Text("En Ajustes › Sonidos y vibración:")
                Text("• Desactiva «Cambiar con botones».")
                Text("• Sube al máximo el volumen de tono y alertas.")
                if isIOS27 {
                    Text("• Si en «Alarmas y temporizadores» les diste su propio volumen, súbelo también al máximo.")
                }
            }
            .font(.callout)
            .padding(.vertical, 4)
        } header: {
            Text("Volumen de la alarma")
        } footer: {
            Text("Compruébalo con «Probar» y el iPhone bloqueado. Dentro de la app, si durante el reto te quedas 15 s sin acertar (25 s con 3 dígitos), la alarma vuelve a sonar a todo volumen en la bocina del iPhone aunque lo hayas bajado (con audífonos, al volumen que tengas). Si la detienes sin hacer el reto o sales del reto, la app sigue sonando en segundo plano, aunque el iPhone esté en silencio, hasta que la abras.")
        }
    }

    private func signingSection(_ expiration: Date) -> some View {
        Section {
            LabeledContent("Vence") {
                Text(expiration.formatted(date: .abbreviated, time: .shortened))
            }
            if expiration < controller.now.addingTimeInterval(2 * 24 * 3600) {
                Label("Refresca o reinstala la app antes de que venza: si vence no abrirá y no podrás completar el reto.",
                      systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
        } header: {
            Text("Firma de la app")
        } footer: {
            Text("Con una cuenta gratuita de Apple la firma dura 7 días.")
        }
    }

    private var statsSection: some View {
        let week = WakeStatistics.samples(from: controller.state.history, period: .week, now: controller.now, calendar: .current)
        let average = WakeStatistics.summary(of: week, .offTime)?.average
        return Section {
            NavigationLink {
                StatsView()
            } label: {
                LabeledContent {
                    if let average {
                        Text(Clock.text(average))
                    }
                } label: {
                    Label("Estadísticas", systemImage: "chart.xyaxis.line")
                }
            }
        } footer: {
            if average != nil {
                Text("Hora promedio a la que apagaste la alarma en los últimos 7 días.")
            }
        }
    }

    private var historySection: some View {
        Section("Últimos despertares") {
            ForEach(controller.state.history.prefix(7)) { record in
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(record.occurrence.formatted(.dateTime.weekday(.wide).day().month().hour().minute()))\(record.isTest ? " · prueba" : "")")
                    Text("Apagada \(minutesLate(record)) después · \(record.solved) aciertos, \(record.mistakes) errores")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if let sound = record.sound {
                        Label(sound, systemImage: "music.note")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private var howItWorksSection: some View {
        Section {
            DisclosureGroup("Cómo funciona") {
                VStack(alignment: .leading, spacing: 10) {
                    Text("• Cada día suena un sonido distinto para que no te acostumbres.")
                    Text("• No existe posponer. Si la detienes desde la pantalla bloqueada o con los botones, vuelve a sonar cada minuto y luego más espaciado durante una hora.")
                    Text("• Y no te deja ese minuto en paz: a los 2 segundos llega una notificación urgente con sonido (y otra cada 20 segundos), y la app sigue sonando por su cuenta, aunque el iPhone esté en silencio, hasta que la abras.")
                    Text("• Para apagarla de verdad abre Extreme Alarm (botón «Resolver reto») y haz el reto de cálculo mental. El tiempo solo avanza mientras respondes bien y cada error resta 5 segundos.")
                    Text("• Eliges la dificultad del reto (operaciones con números de 1, 2 o 3 dígitos) y cuánto dura: de 15 segundos a 10 minutos.")
                    Text("• Con «Reto por número de operaciones» eliges cuántas resolver (de 3 a 20, con − y + o tocando el número para escribirlo) en lugar de la duración; cada error o salto resta una. Igual que por tiempo, empiezan sencillas y las más difíciles quedan al final.")
                    Text("• Con «Cambiar siguiente alarma» eliges otra hora solo para la próxima alarma; ese día suena solo a esa hora y los demás días siguen igual.")
                    Text("• Desde 3 horas antes de que suene puedes desactivar esa alarma haciendo el mismo reto desde la app. Solo se salta esa vez; las siguientes suenan como siempre.")
                    Text("• Si durante el reto te quedas 15 s sin acertar (25 s con 3 dígitos), la alarma vuelve a sonar dentro de la app hasta tu siguiente respuesta correcta, a todo volumen en la bocina del iPhone aunque lo hayas bajado.")
                    Text("• Si sales de la app durante el reto, empieza de nuevo y la alarma sigue sonando desde la app hasta que vuelvas; si la cierras, la alarma vuelve a sonar en poco más de un minuto.")
                    if controller.usesAlarmKit {
                        Text("• Las alarmas viven en iOS (AlarmKit): suenan aunque cierres la app, reinicies el iPhone o esté en silencio o en Concentración.")
                    } else {
                        Text("• Las alarmas viven en iOS como notificaciones urgentes: suenan aunque cierres la app o reinicies el iPhone, pero no con el iPhone en silencio. Si deslizas la notificación para quitarla, vuelve a sonar.")
                    }
                }
                .font(.callout)
                .padding(.vertical, 4)
            }
        }
    }

    private var buildSection: some View {
        Section {
            LabeledContent("Build", value: BuildInfo.name)
        } footer: {
            Text("Extreme Alarm by Leonera Labs")
        }
    }

    // MARK: Helpers

    private func previewButton(for sound: SoundInfo) -> some View {
        let playing = player.playingFile == sound.file
        return Button {
            if playing {
                player.stop()
            } else {
                player.play(sound.file)
            }
        } label: {
            Label(playing ? "Detener" : "Escuchar", systemImage: playing ? "stop.circle.fill" : "play.circle.fill")
        }
    }

    private func minutesLate(_ record: WakeRecord) -> String {
        let minutes = max(0, Int(record.completedAt.timeIntervalSince(record.occurrence) / 60))
        return minutes == 1 ? "1 minuto" : "\(minutes) minutos"
    }

    private var nextAlarmDescription: String {
        if let override = controller.dayOverride {
            return "El \(override.formatted(.dateTime.weekday(.wide).day())) suena solo a esta hora; los demás días siguen igual."
        }
        guard let next = controller.nextOccurrence else {
            return "Cambia la hora solo de la próxima alarma."
        }
        let day = next.formatted(.dateTime.weekday(.wide).day())
        let time = next.formatted(date: .omitted, time: .shortened)
        return "La próxima suena el \(day) a las \(time). Cambia la hora solo esa vez."
    }

    private var noticeIsPresented: Binding<Bool> {
        Binding(
            get: { controller.notice != nil },
            set: { if !$0 { controller.notice = nil } })
    }

    private var enabledBinding: Binding<Bool> {
        Binding(
            get: { controller.state.settings.isEnabled },
            set: { controller.setEnabled($0) })
    }

    private var locksSettingsBinding: Binding<Bool> {
        Binding(
            get: { controller.state.settings.locksSettings },
            set: { controller.setLocksSettings($0) })
    }

    private var nextAlarmBinding: Binding<Bool> {
        Binding(
            get: { controller.dayOverride != nil },
            set: { controller.setNextAlarmOverride($0) })
    }

    private var dayOverrideTimeBinding: Binding<Date> {
        Binding(
            get: { controller.dayOverride ?? Date() },
            set: { date in
                let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
                controller.setDayOverrideTime(AlarmTime(hour: parts.hour ?? 7, minute: parts.minute ?? 0))
            })
    }

    private var sameTimeBinding: Binding<Bool> {
        Binding(
            get: { controller.state.settings.sameTimeEveryDay },
            set: { same in controller.updateSettings { $0.sameTimeEveryDay = same } })
    }

    /// The time of one weekday, or the time shared by every day when `weekday` is nil.
    private func timeBinding(for weekday: Int?) -> Binding<Date> {
        Binding(
            get: {
                let settings = controller.state.settings
                let time = weekday.map { settings.time(on: $0) } ?? settings.defaultTime
                return Calendar.current.date(bySettingHour: time.hour, minute: time.minute, second: 0, of: Date()) ?? Date()
            },
            set: { date in
                let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
                let time = AlarmTime(hour: parts.hour ?? 7, minute: parts.minute ?? 0)
                controller.updateSettings { settings in
                    if let weekday {
                        settings.dayTimes[weekday] = time
                    } else {
                        settings.hour = time.hour
                        settings.minute = time.minute
                    }
                }
            })
    }

    private var weekdaysBinding: Binding<Set<Int>> {
        Binding(
            get: { controller.state.settings.weekdays },
            set: { days in controller.updateSettings { $0.weekdays = days } })
    }

    private var difficultyBinding: Binding<ChallengeDifficulty> {
        Binding(
            get: { controller.state.settings.difficulty },
            set: { controller.setDifficulty($0) })
    }

    private var durationBinding: Binding<ChallengeDuration> {
        Binding(
            get: { controller.state.settings.challengeDuration },
            set: { controller.setChallengeDuration($0) })
    }

    private var countsOperationsBinding: Binding<Bool> {
        Binding(
            get: { controller.state.settings.challengeMode == .operations },
            set: { controller.setChallengeMode($0 ? .operations : .time) })
    }

    private var operationCountBinding: Binding<ChallengeOperationCount> {
        Binding(
            get: { controller.state.settings.operationCount },
            set: { controller.setOperationCount($0) })
    }
}

/// Minus and plus buttons around the number; tapping the number opens the numeric
/// keypad to type it. A typed number is clamped to the allowed range when editing ends.
struct OperationCountPicker: View {
    @Binding var selection: ChallengeOperationCount
    @Environment(\.isEnabled) private var isEnabled
    @State private var draft = ""
    @FocusState private var isTyping: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Label("Operaciones a resolver", systemImage: "number")
                    .foregroundStyle(isEnabled ? Color.primary : Color.secondary)
                Spacer(minLength: 0)
                stepButton("minus.circle.fill", label: "Una menos", enabled: selection.canDecrement) {
                    $0.decremented
                }
                TextField("", text: $draft)
                    .keyboardType(.numberPad)
                    .focused($isTyping)
                    .multilineTextAlignment(.center)
                    .font(.title3.monospacedDigit().weight(.semibold))
                    .frame(width: 44)
                    .padding(.vertical, 4)
                    .background(Color.secondary.opacity(isTyping ? 0.2 : 0.1), in: RoundedRectangle(cornerRadius: 8))
                    .accessibilityLabel("Operaciones a resolver")
                    .onChange(of: draft) { _, text in
                        let digits = String(text.filter(\.isNumber).prefix(2))
                        if digits != text { draft = digits }
                    }
                    .onSubmit { commit() }
                stepButton("plus.circle.fill", label: "Una más", enabled: selection.canIncrement) {
                    $0.incremented
                }
            }
            Text("De \(ChallengeOperationCount.range.lowerBound) a \(ChallengeOperationCount.range.upperBound) respuestas correctas para completar el reto; cada error o salto resta una.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
        .onAppear { showSelection() }
        .onChange(of: selection) { _, _ in
            if !isTyping { showSelection() }
        }
        .onChange(of: isTyping) { _, typing in
            if !typing { commit() }
        }
        .toolbar {
            if isTyping {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Listo") { isTyping = false }
                }
            }
        }
    }

    private func stepButton(_ symbol: String, label: String, enabled: Bool,
                            step: @escaping (ChallengeOperationCount) -> ChallengeOperationCount) -> some View {
        Button {
            // A number being typed is the one to step from.
            let base = isTyping ? (Int(draft).map { ChallengeOperationCount($0) } ?? selection) : selection
            selection = step(base)
            showSelection()
            isTyping = false
        } label: {
            Image(systemName: symbol)
                .font(.title2)
        }
        // Borderless so each button of the row takes its own taps inside a Form.
        .buttonStyle(.borderless)
        .disabled(!enabled)
        .accessibilityLabel(label)
    }

    /// An empty field keeps the current number; any other is clamped to the range.
    private func commit() {
        if let value = Int(draft) {
            selection = ChallengeOperationCount(value)
        }
        // The controller may ignore the change (an alarm ringing), so show what it kept.
        showSelection()
    }

    private func showSelection() {
        draft = "\(selection.rawValue)"
    }
}

struct DurationPicker: View {
    @Binding var selection: ChallengeDuration
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        // Twelve options don't fit in a segmented control, so a menu.
        VStack(alignment: .leading, spacing: 8) {
            Picker(selection: $selection) {
                ForEach(ChallengeDuration.allCases) { duration in
                    Text(duration.title).tag(duration)
                }
            } label: {
                Label("Duración del reto", systemImage: "timer")
                    .foregroundStyle(isEnabled ? Color.primary : Color.secondary)
            }
            .pickerStyle(.menu)
            Text("Tiempo respondiendo bien: el reloj solo corre mientras aciertas.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
    }
}

struct DifficultyPicker: View {
    @Binding var selection: ChallengeDifficulty
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Dificultad del reto", systemImage: "brain.head.profile")
                .foregroundStyle(isEnabled ? Color.primary : Color.secondary)
            Picker("Dificultad del reto", selection: $selection) {
                ForEach(ChallengeDifficulty.allCases) { difficulty in
                    Text(difficulty.title).tag(difficulty)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            Text("Operaciones como \(selection.example)")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
    }
}

struct WeekdayPicker: View {
    @Binding var selection: Set<Int>
    @Environment(\.isEnabled) private var isEnabled

    private static let letters = ["D", "L", "M", "M", "J", "V", "S"]
    static let names = ["domingo", "lunes", "martes", "miércoles", "jueves", "viernes", "sábado"]

    /// Calendar weekdays from Monday to Sunday.
    static let orderedDays = [2, 3, 4, 5, 6, 7, 1]

    var body: some View {
        HStack(spacing: 6) {
            ForEach(Self.orderedDays, id: \.self) { day in
                let isOn = selection.contains(day)
                Button {
                    var days = selection
                    if isOn {
                        if days.count > 1 { days.remove(day) }
                    } else {
                        days.insert(day)
                    }
                    selection = days
                } label: {
                    Text(Self.letters[day - 1])
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 36)
                        .background(Circle().fill(isOn ? Color.orange : Color.secondary.opacity(0.15)))
                        .foregroundStyle(isOn ? Color.white : Color.primary)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(Self.names[day - 1])
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
        .opacity(isEnabled ? 1 : 0.5)
        .padding(.vertical, 4)
    }
}
