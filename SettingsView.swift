import SwiftUI

struct SettingsView: View {
    @Environment(AppStore.self) private var store
    @State private var editing: Shortcut?
    /// Zählt hoch, damit der VRR-Status beim Öffnen neu gelesen wird.
    @State private var refresh = 0

    var body: some View {
        @Bindable var store = store
        NavigationStack {
            Form {
                Section("Darstellung") {
                    Picker("Darstellung", selection: $store.data.appearance) {
                        ForEach(Appearance.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                }
                Section("Meine Orte") {
                    ForEach(Shortcut.allCases) { shortcut in
                        Button { editing = shortcut } label: {
                            HStack {
                                Label(shortcut == .home ? "Zuhause" : "Arbeit", systemImage: shortcut.symbol)
                                Spacer()
                                Text(store.place(for: shortcut)?.name ?? "Festlegen")
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .swipeActions {
                            if store.place(for: shortcut) != nil {
                                Button("Löschen", role: .destructive) { store.set(nil, for: shortcut) }
                            }
                        }
                    }
                }
                Section {
                    Toggle("Nur Nahverkehr", isOn: $store.data.localOnly)
                    Picker("Tempo beim Umsteigen", selection: $store.data.pace) {
                        ForEach(WalkPace.allCases) { Text($0.title).tag($0) }
                    }
                } header: {
                    Text("Suche")
                } footer: {
                    Text("Ohne ICE, IC, Nachtzug und Fernbus, passend zum Deutschlandticket. „Gemütlich“ plant langsamer und mit drei Minuten mehr je Umstieg.")
                }
                Section {
                    Toggle("Jetzt losgehen", isOn: $store.data.leaveAlert)
                    Stepper("Puffer: \(store.data.leaveBuffer) min", value: $store.data.leaveBuffer, in: 0...15)
                    Toggle("Ausstiegsalarm", isOn: $store.data.alightAlert)
                    Stepper("Vorlauf: \(store.data.alightLead) min", value: $store.data.alightLead, in: 1...5)
                    Toggle("Gefährdete Anschlüsse", isOn: $store.data.transferAlert)
                } header: {
                    Text("Hinweise auf Reisen")
                } footer: {
                    Text("Die Hinweise kommen, solange Aabsin eine Reise begleitet. Beende die App unterwegs nicht über den App-Umschalter, sonst stoppen die Live-Daten.")
                }
                Section {
                    status("Letzte Abfrage", VRRLive.statusKey)
                    status("Letzte Abfahrtstafel", VRRLive.matchKey)
                } header: {
                    Text("Live-Daten vom VRR")
                } footer: {
                    Text("Ergänzt Verspätungen, die im deutschlandweiten Fahrplandienst fehlen. Öffne Abfahrten, um den Stand zu erneuern.")
                }
                Section {
                    TextField("Zugangsschlüssel (optional)", text: $store.data.liftKey)
                        .autocorrectionDisabled()
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Letzte Abfrage")
                        Text(store.liftStatus).font(.caption).foregroundStyle(.secondary)
                    }
                } header: {
                    Text("Aufzüge und Rolltreppen")
                } footer: {
                    Text("Erscheint bei Haltestellen im VRR, die ihren Zustand melden. Verlangt der VRR einen Schlüssel, bekommst du ihn unter openvrr@vrr.de.")
                }
                Section("Daten") {
                    Link("Fahrplandaten: Transitous", destination: URL(string: "https://transitous.org/sources/")!)
                    Link("Fahrplanauskünfte vom VRR, ohne Gewähr", destination: URL(string: "https://www.vrr.de")!)
                    Link("© OpenStreetMap-Mitwirkende",
                         destination: URL(string: "https://www.openstreetmap.org/copyright")!)
                }
            }
            .navigationTitle("Einstellungen")
            .onAppear { refresh += 1 }
            .onChange(of: store.data.liftKey) { _, _ in Task { await LiftService.shared.reset() } }
            .onChange(of: store.data.appearance) { _, _ in store.applyAppearance() }
            .sheet(item: $editing) { shortcut in
                PlacePicker(title: shortcut.setupTitle, allowCurrent: false) { endpoint in
                    if case .place(let place) = endpoint { store.set(place, for: shortcut) }
                }
            }
        }
    }

    private func status(_ title: String, _ key: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            Text(refresh >= 0 ? UserDefaults.standard.string(forKey: key) ?? "noch keine" : "")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
