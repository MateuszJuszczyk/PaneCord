# Build identity

`scripts/bundle-app.sh [debug|release] [output-dir]` embeds the full Git HEAD revision, a Boolean modified flag, and the selected build configuration in the app's Info.plist before signing. About shows the version, the first 12 revision characters, the configuration, and “modified” when applicable. The complete revision is available in `PaneCordGitRevision` in the bundle plist.

The modified flag reflects Git's tracked changes and non-ignored untracked files before and after the build steps. A HEAD change during the build also marks the result modified and keeps the starting revision. Ignored files are excluded, so generated build output does not by itself mark a build modified. A modified flag identifies a changed tree but does not encode its contents; two modified builds at the same revision can differ. Git errors stop the script rather than recording a clean build. SwiftPM or other non-bundled runs without valid metadata display an unknown revision.
