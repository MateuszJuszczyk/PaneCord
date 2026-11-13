# Theme and emoji runtime check

Date: 2026-11-13

## Result: blocked by native window access

The requested interactive checks could not be performed. The CUA native app selector returned `Computer Use server error -10005: cgWindowNotFound` twice for the isolated mock bundle. CUA's application inventory did show `PaneCord Theme Mock` as running with bundle ID `app.panecord.ThemeRuntimeMock`. No UI state or screenshot was obtained, so light/dark contrast, spacing, clipping, Appearance (System/Light/Dark), accent choices, Glass/Opaque, reset, and the native emoji tools menu remain unverified. OS accessibility toggles were not changed or tested.

## Isolation and setup

- Repository HEAD: `70b2e36`.
- Existing debug executable: `app/.build/out/Products/Debug/PaneCord`, dated 2026-11-13 06:10:43; copied into `/tmp/panecord-theme-runtime/PaneCordThemeMock.app` based on the existing bundle. No build was run.
- Bundle identifier `app.panecord.ThemeRuntimeMock`, display name `PaneCord Theme Mock`, ad-hoc signed. Process identity was verified before CUA selection: `/private/tmp/panecord-theme-runtime/PaneCordThemeMock.app/Contents/MacOS/PaneCord -PaneCordMock YES` (PID 45085). Only this process was stopped afterward.
- Source inspection indicates mock launch uses `MockDiscordClient` with appearance persistence disabled and avoids Keychain and network. No live account or real PaneCord window was selected. No global OS settings were changed.
- The default neutral glass appearance was not changed in source. Runtime behavior remains unverified.

## Follow-up

Restore native window access to the isolated bundle and repeat the requested interaction and visual checks in both appearances. Verify the emoji tools menu in the mock composer; do not infer availability from source alone.

## Root follow-up

Root retried the same isolated bundle with explicit `PANECORD_MOCK=1` in its temporary LaunchServices environment and a fresh ad-hoc signature. CUA again returned `cgWindowNotFound` before any window state or screenshot. This confirms the access blocker persists; it does not verify the appearance. Only the isolated mock process was eligible for cleanup. Production source and real account windows were untouched.
