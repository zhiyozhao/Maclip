# Development

Maclip requires macOS 14 or later and Swift 6.2. Use Xcode 26.3 and XcodeGen
2.48.0 for the application bundle. Package.resolved pins the same dependencies
for the native app and SwiftPM tests. See [third-party notices](THIRD_PARTY.md).

```sh
make check
make perf-search
MACLIP_VERSION=1.0.0 Scripts/build-app.sh
```

`make check` validates the plist, deployment target and shell scripts, then runs
Swift Testing serially and builds the SwiftPM targets. The deployment-target
guard checks that Package.swift and project.yml agree. Generated projects,
downloads and build products stay outside version control.

Some integration suites create key windows and send key events. On a shared
desktop, run the non-desktop checks and record the skipped suites:

```sh
make check TEST_ARGS='--skip SearchInputRaceTests --skip SettingsWindowTests --skip SearchKeyEventTests'
```

Tests use temporary databases, independent defaults suites and named pasteboards.
Never use the general pasteboard or a live history database for tests.
`MACLIP_MATCH_AUDIT_COPY` is an optional, explicit read-only SQLite backup path
under the temporary directory; leave it unset for synthetic-only tests.

## Code

MaclipCore contains search syntax, fzfp integration, immutable record indexes and
the single-worker scheduler. A new query supersedes the previous one; stale
results cannot replace current results. Matching covers the whole text.
Positions are requested lazily for visible rows and previews.

Maclip contains the AppKit/SwiftUI panel, capture, SQLite storage and paste-back.
One clipboard record contains ordered items with ordered UTI representations
and original bytes. Large representations live in a local blobs directory.
Delayed providers are retried within a bounded interval; unavailable or
over-limit representations cannot be restored. Promised files are unsupported.
HTML/RTF are preserved but not parsed or rendered; search and text preview use
the plain-text representation when available.

The native search field is the source of truth for edits. SwiftUI receives its
value; it must not echo stale values back to an active editor. Programmatic
writes (completion, reset, session setup) pass the existing write gate. Marked
text belongs to the input method. Coloring uses TextKit rendering attributes,
never replacement of the editor's text storage during composition.

## Packaging

project.yml describes a native Xcode application target consuming MaclipCore.
Xcode puts package resource bundles in Contents/Resources and generates
relocatable Bundle.module accessors. Do not patch dependency checkouts or
generated accessors. Source/debug prefix maps remove compiler paths. Release
apps build both arm64 and x86_64; lipo verifies both before signing/packaging.

Build scripts use the existing DEV X identity, sign nested bundles before the
app, and fail if it is unavailable. Xcode adds standard DT* SDK/compiler metadata
to Info.plist; those keys do not change permissions or the deployment target.

`make release` stages sources in a neutral directory, scans private markers and
paths, hides staged build products, and runs the relocated app's
`--verify-bundle-resources`. This runs before the application starts and does
not access clipboard history, defaults or permissions. See [RELEASE.md](RELEASE.md).

## Promotional artwork

All demo text is invented. The website panel is drawn with HTML/CSS; it is an
interface illustration, not a capture of a user's desktop. The icon is existing
project artwork. Run `make demo`, then `make shots` in another terminal with
playwright-cli installed. The renderer uses an isolated headless browser at 2x.
It never starts Maclip or reads a clipboard. See [ARTWORK.md](ARTWORK.md).
