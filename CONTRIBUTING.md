# Contributing to Perspace

Thanks for helping out! Bug reports, translations, and pull requests are all welcome.

## Reporting bugs

Please include your macOS version, how many displays and desktops you use, and the steps to reproduce. If a workspace shows up on the wrong desktop, mention whether you recently added, removed, or reordered desktops in Mission Control.

## Development setup

```bash
git clone https://github.com/ridemountainpig/perspace.git
cd perspace
swift build
swift test
```

`swift run` starts the app from the terminal. To test against a throwaway settings folder instead of your real workspaces, set `SF_STATE_DIR`:

```bash
SF_STATE_DIR=/tmp/perspace-dev swift run
```

Debug builds include an end-to-end file-operation test. Point it at an empty scratch folder (and keep `SF_STATE_DIR` set so it doesn't touch your settings):

```bash
SF_STATE_DIR=/tmp/perspace-dev SF_SELFTEST=/tmp/perspace-selftest .build/debug/Perspace
```

To package the app, run `./scripts/make-app.sh` (output: `build/Perspace.app`).

## Localization

UI strings are written in English and wrapped in `L("…")`; that text is the key. Translations live in `Resources/Localization/<lang>.lproj/Localizable.strings` (`zh-Hant`, `zh-Hans`, `ja`). English is the development language, so `en.lproj` only holds keys that carry a context suffix: when the same English text needs different translations (for example "Open" as a button and "Open" as a status), write `L("Open [status]")` and map it back to `"Open"` in `en.lproj`.

When you add or change a UI string, add it to every `.lproj` and run:

```bash
python3 scripts/check-strings.py
```

It reports missing keys and placeholder mismatches. To add a new language, create a new `.lproj` folder, add it to `CFBundleLocalizations` in `Resources/Info.plist`, and to the language list in `Sources/Perspace/Localization.swift`.

## Pull requests

- Keep each PR focused on one change.
- Run `swift test` and `python3 scripts/check-strings.py` before opening it; CI runs both.
- Write code comments in English.
- Perspace only *reads* desktop information through private SkyLight APIs. Please don't add anything that requires disabling SIP or injecting into the Dock.

By contributing, you agree that your contributions are licensed under the [GNU General Public License v3.0 or later](LICENSE).
