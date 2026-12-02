# Native SwiftUI preview 1

[Download the pinned release](https://github.com/sebassdc/textfold/releases/tag/ios-native-0.1.0-preview.1). Source commit `c98eae553776c0fb82733841b15328fcd8988476` builds the separate `app.textfold.native` target, version 0.1.0 build 1. The release ZIP targets the simulator. The physical Duo uses a privately signed archive built from the same commit.

| Check | Observed result |
| --- | --- |
| Reinstall the published simulator ZIP | Downloaded assets passed the release tool’s commit, checksum and product checks. Installed over the development app. The library opened, and Reading the River displayed the original passage and its three evidence sentences. |
| Physical installation | The paired physical Duo listed both TextFold and TextFold Native after installation. Physical launch and interaction are pending. |
| Change reading levels in development | Full, Brief, Key, Takeaway and Topic each became selected, and returning to Full restored the source passage. Some adjacent summaries shared text in this fixture. |
| Fold and rotate in development and on the published simulator ZIP | The native reader remained visible in all nine combinations of closed, half-open and open with portrait and both landscapes. These checks establish visibility and foreground state only. |
| Native app-hosted suite | Seven tests passed on iPhone 17 and iPad Air simulators in development. |
| Later annotation work | Commit `7a5b387`, after preview 1, adds accessible passage marks. On an iPhone 17 simulator a note jump selected its source sentence and retained the Key level. Spoken VoiceOver and word-level highlights still need coverage. |

## Remaining acceptance work

Exercise note creation, editing, keyboard use, and reading position across fold transitions and relaunches. Verify PDF location mapping with a real desktop transfer. Test generated and translated layers across export and reimport, opt-in model requests, authenticated Zotero, and the remaining [feature matrix](reader-matrix.md) on the native app. The release is a preview and has no blanket desktop parity signoff.

## Generated layer interchange after preview 1

The native iPhone simulator test exported a two-sentence Markdown document with generated English levels, French translation and an inline variable. The test saves the exact export as an XCTest attachment. Passing that JSON into the desktop static HTML exporter and opening the resulting local file in desktop Chrome exercised the production reader controls. The expected passage text appeared at all five levels in both languages. Brief showed the cited second sentence, Full restored both sentences, and the variable rendered at both levels. The section heading stayed in English. This check used deterministic model responses and covers the static reader. Opening the JSON through the installed Electron library is still unverified.
