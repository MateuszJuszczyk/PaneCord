# Contributing to PaneCord

Thanks for helping. PaneCord is an early-stage project, so small, focused changes with tests are the easiest to review and merge.

**Pull requests are preferred over issues.** If you can fix it, skip the issue and open a PR. For larger changes, open a draft PR early so we can agree on the approach.

## Before you start

- Read [the architecture guide](docs/architecture.md) and the [development guide](docs/development.md).
- Larger changes are new protocol features and changes to the UniFFI API or session handling. Start those as a draft PR.
- Set up the toolchain as described in [`docs/development.md`](docs/development.md).

## Checks to run

Run what CI runs, from the repository root:

```sh
(cd core && cargo fmt --check)
(cd core && cargo clippy --all-targets --all-features -- -D warnings)
(cd core && cargo test --all-features)
./scripts/build-core.sh
./scripts/swiftw build --package-path app/PaneCordCore
./scripts/swiftw test --package-path app/PaneCordCore
./scripts/swiftw build --package-path app
./scripts/swiftw test --package-path app
```

- Rust is formatted with `rustfmt` (edition 2024). Clippy warnings fail CI. `unsafe` code is forbidden by workspace lints.
- Re-run `build-core.sh` after changing anything `pc-ffi` exposes. Do not commit the generated bindings, headers or `libpc_ffi.a`.
- If you touch networking, also run the opt-in network checks (`PANECORD_NETWORK_TESTS=1`, see `docs/development.md`). They need no account.
- For UI changes, build the app with `./scripts/bundle-app.sh debug` and check it in both light and dark appearance.

## Tests

- Fix bugs with a **regression test that fails without the fix**. Prefer tests at the level where the bug lives: Rust unit tests with fake transports or scripted gateway frames, or Swift tests with `MockDiscordClient` / fake transports.
- Tests must be deterministic and must not need a Discord account, a token or the network (except the existing opt-in checks, which stay credential-free).
- Test what matters: ordering, cancellation, error mapping, race conditions. A test that only restates the implementation adds little.

## Secrets and private data

- **Never commit or post tokens**, passwords, cookies, Keychain contents or `.env` files, not even "expired" ones.
- **Do not add raw gateway or HTTP captures from a real account** to the repository, issues or PRs. They contain tokens, private messages and other people's data. If a fixture is needed, write a minimal synthetic payload by hand with made-up IDs and names.
- Keep logs free of tokens and full payloads; the core is written that way on purpose.
- Screenshots must not show private conversations, other users' names or avatars without their consent, or account identifiers.

## Pull requests

- Describe **what changed and how you verified it**, accurately. Say which checks you ran and which you did not. Do not claim a feature works on a live account unless you actually tested it there.
- Keep the docs in sync: update the relevant feature guide and `docs/architecture.md` when behaviour, scope or the bridge API changes, and mark placeholders as placeholders.
- Do not describe visible-but-unimplemented UI as a working feature.
- One topic per PR. Unrelated refactors make review harder.

## Account safety

Third-party clients violate Discord's Terms of Service. Changes must not add automation, mass fetching of members or history, self-bot behaviour, or anything that sends traffic a normal user would not generate. Respect the rate limiter; do not add code paths that bypass it.

## License

PaneCord is licensed under [GPL-3.0](LICENSE). By contributing, you agree that your contribution is licensed under the same terms. Do not copy code from projects with incompatible licenses. Code from GPL-3.0 projects such as Abaddon or discordo may be adapted with attribution; Swiftcord code must not be used.
