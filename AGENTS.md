# PaneCord agent notes

- CI is local. Before every push run `./scripts/ci-local.sh` and put its result (pass/fail
  and total time) in the PR description. Don't wait for GitHub checks: the workflow only
  runs on manual dispatch, because macOS runner minutes are billed 10x.
- Tests must not need a physical mouse or keyboard: never synthesize a mouse-down on an
  AppKit text field or table (its tracking loop waits for a button-up that never comes on
  CI and hangs every main-actor test).
- Rerunning tests with nothing changed since the last successful `scripts/swiftw test` build
  (flaky-test loops, another `--filter`, reading more output): add `--skip-build`. It takes
  seconds instead of a minute or more. After any change to source, tests, resources, packages
  or the checked-out commit, run once without it, or you test the old code.
