import SwiftUI

/// The language the interface is drawn in. Separate from the account's Discord locale,
/// which is a server preference and lives in the My Account pane.
struct LanguagePane: View {
    @State private var store = LocalizationStore.shared

    var body: some View {
        Form {
            Section(LocalizedString.string("settings.language.section")) {
                Picker(LocalizedString.string("settings.language.picker"),
                       selection: Binding(get: { store.language },
                                          set: { store.setLanguage($0) })) {
                    Text(LocalizedString.string("settings.language.system"))
                        .tag(String?.none)
                    ForEach(LocalizationStore.supported, id: \.code) { language in
                        // Endonyms: a language is named in itself, never translated.
                        Text(language.name).tag(String?.some(language.code))
                    }
                }
                Text(LocalizedString.string("settings.language.note"))
                    .font(.caption).foregroundStyle(.secondary)
                Text(LocalizedString.string("settings.language.menusNote"))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}
