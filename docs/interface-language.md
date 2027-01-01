# Interface language

The language PaneCord's own interface is drawn in. This is **not** the account's Discord
locale: that one is a server preference, travels through `PATCH /users/@me/settings` as
`locale` and `preferred_locale`, and decides what language Discord writes its own messages
in. The two are independent, so a user on a Polish system can run the interface in English
without changing what Discord sends them.

## How a string is resolved

`LocalizedString` loads the catalog by path rather than through `NSLocalizedString`, because
the bundle's preferred localization is not the same thing as the language this type
resolved. The order is:

1. The stored override, when it names a language the app ships.
2. The stored override, when it is the `system` sentinel: `Locale.preferredLanguages`, first
   match wins.
3. The English source catalog.

With nothing stored the app starts in English rather than following the system, so the first
release and the open repository read in one language on every machine. Following the system
is still available, but it is an explicit choice the picker records as `system` instead of
the absence of a choice.

A language with no `.lproj` directory falls back to the source catalog rather than to
whichever directory the bundle happens to list first.

The override is read from `UserDefaults` on every resolve rather than held in a static, so a
service that builds an error message off the main actor cannot race the picker, and no test
can leak a switch into another test running beside it. The parsed table is cached per
language behind a lock, so a resolve costs a dictionary lookup.

## Switching

`LocalizationStore` is the only writer. It holds the chosen code, persists it under
`PaneCord.language`, and drops a stored code the app no longer ships rather than leaving it
to resolve to the source catalog silently. An unsupported code passed to `setLanguage` is
ignored, so the picker cannot leave the app on a missing catalog. Passing `nil` stores the
`system` sentinel rather than clearing the key, which is what keeps "follow the system"
distinguishable from "never chose".

Every string is resolved while a body is evaluated, so a switch has to rebuild the tree
rather than wait for the next redraw. Every window carries `.interfaceLanguage(_:)`, which
forces that rebuild and puts the matching locale into the environment for date pickers.

What outlives the rebuild is told about the switch by `setLanguage`: the cached dates and
spoken texts, the names of the built-in plugins and the buttons of a notification. Parsed
messages and measured rows have the language in their cache key, and the title of the
settings window follows the store. A text must not be kept in a `static let`.

## Dates, numbers and sizes

`LocalizedString.locale` is the interface language with the region, the first weekday and the
12- or 24-hour clock of the system. `Date.formatted()` and the formatters of Foundation use
the language of the system instead, so the app goes through `localized(date:time:)`,
`localizedRelative()`, `localized` and `localizedFileSize` in `LocalizedFormat.swift`.

## Menus and panels of macOS

File, Edit, Window, the open panel and the standard buttons are translated by macOS, for the
languages `scripts/bundle-app.sh` lists in `CFBundleLocalizations`. macOS picks one when the
app starts, from `AppleLanguages` in the app's own defaults. `nameSystemMenus` stores the
interface language there before the first menu is built, so a switch reaches these menus at
the next start; the pane says so.

With nothing chosen the interface is English, and English is stored too; otherwise a Polish
Mac would show Polish menus around English texts. This replaces a language chosen for PaneCord
in System Settings. While the interface follows the system the key is left alone, so there such
a choice counts.

The sign-in and the gateway do not use this language. Requests that macOS itself completes do,
through `Accept-Language`: media downloads and the page of a captcha, which then appears in the
language of the interface. A GIF search asks for results in it.

`LanguagePane` is a tab in the settings window. The language names are endonyms — English,
Polski, Deutsch — and are deliberately not in the catalog, because a language is named in
itself and translating the names would make the picker unreadable to the person who needs
it.

## Tests

`LocalizationStoreTests` covers a fresh install starting in English, a choice being stored
and read back across a relaunch, following the system being an explicit choice, an
unsupported code being ignored rather than stored, a stored code the app no longer ships
falling back to English, the stored value resolving to the language it stands for, every
shipped language having a catalog and a distinct name, one key resolving differently in all
three catalogs, an unknown key coming back as itself, and a language with no catalog falling
back to the source.

`InterfaceLocaleTests` covers the locale of dates, what a switch stores for macOS, and that a
row measured in one language is measured again in another.

The suites use a scratch `UserDefaults` domain per test, so they never touch the domain the
app runs on.

## Not verified

- The pane was never seen on screen: screen capture is unavailable in this environment, so
  the picker, the note and the tab are unconfirmed.
- The rebuild is a full view-tree replacement. It is correct but not measured; a language
  switch is rare enough that the cost was not worth a finer-grained invalidation.
- Only the three catalogs the app ships are offered. A language Discord supports but
  PaneCord has not translated is not listed, and choosing it would show English.
- Every `Text(...)`, `Button`, `Label`, `TextField`, `.help`, `accessibilityLabel`,
  `ContentUnavailableView` and `ProgressView` title in the app now resolves through the
  catalog. Raw English survives only in strings built outside a view body, mostly the
  validation messages on the models.
- The default is English, not the system language. A Polish or German system sees English
  until the picker is used, which is deliberate for the first release but is a choice a
  later release may revisit.
