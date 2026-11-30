# Release

Repository: `zhiyozhao/Maclip`. Tags use `vMAJOR.MINOR.PATCH`.
The first public version is planned as 1.0.0. Repository creation, tags and
publication require maintainer approval.

## Local verification

Use macOS 14+, Xcode 26.3, XcodeGen 2.48.0 and an existing DEV X signing identity.
Never add a certificate or its password to this repository.

The scanner always rejects personal home paths and build paths. Private markers
come from RELEASE_DENYLIST (newline-separated literal strings, case-insensitive)
or an ignored .release-denylist file. Keep that file private with mode 600.
Missing configuration fails the scan; output contains counts, never markers.
The staging copy excludes the file.

```sh
MACLIP_VERSION=1.0.0 make release RELEASE_VERSION=1.0.0
shasum -a 256 Artifacts/Maclip-1.0.0.dmg
```

The script verifies DEV X, scans the executable, compares bundled notices and
runs --verify-bundle-resources after hiding the neutral build tree. It produces
.build/Maclip.app (Universal: Apple silicon + Intel) and
Artifacts/Maclip-1.0.0.dmg. Do not distribute the SwiftPM
command-line executable as the app. Packaging does not install or launch it.

## GitHub Actions

After approval, create the public Maclip repository and configure these Actions
secrets before pushing a release tag:

| Secret | Value |
| --- | --- |
| SIGNING_P12_BASE64 | Base64 of the maintainer's existing DEV X .p12 export |
| SIGNING_P12_PASSWORD | Password for that export |
| RELEASE_DENYLIST | Private newline-separated literal markers |

Use the maintainer's securely stored export, as for other projects; do not commit
it or paste it into logs. CI imports it into an ephemeral runner keychain,
removes the temporary .p12 and deletes the keychain even on failure.
No certificate is needed for contributor `make check` runs.

The tag workflow checks sources, pins XcodeGen's download/checksum, validates
the signed DMG, then attaches it and a SHA-256 file to the Release using
docs/releases/VERSION.md as notes. DEV X is self-signed, not Developer ID;
the app is not notarized. Manual installers may need Open Anyway in Privacy
& Security. Do not describe it as Apple-notarized.

## Pages and Homebrew

Set GitHub Settings → Pages → Source to **GitHub Actions**. The Pages workflow
publishes site/ at https://zhiyozhao.github.io/Maclip/ using relative assets.

After verifying the final downloaded DMG checksum, replace the cask draft's
checksum in packaging/homebrew/maclip.rb, then copy it into Casks/maclip.rb in
zhiyozhao/homebrew-tap. Audit and test the cask before publishing that change.
The draft checksum intentionally blocks premature installation.
The cask quits com.zhiyozhao.maclip on uninstall, clears quarantine after
installation, and zap removes the MacClip data directory and preferences.

Before uninstalling, turn off **Launch at login** in Maclip Settings. A regular
cask uninstall keeps history; `brew uninstall --zap --cask maclip` deletes it.

Retain the previous signed app and a complete SQLite .backup plus its blob files
before installing an update. Quit before restoring an app; restore data only
with its owner's explicit approval.
