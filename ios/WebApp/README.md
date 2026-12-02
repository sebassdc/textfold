# TextFold for iOS

`TextFoldWeb` is the SwiftUI app that ships the production TextFold reader in WKWebView. It uses the local library, Swift import and Duo layout packages, and separate Share and Safari extension targets. The app bundle identifier is `app.textfold.web`.

From the repository root, with Xcode 27.2 and `uv` installed:

```sh
xcodegen generate --spec ios/project.yml --project ios --no-env
xcodebuild -project ios/TextFold.xcodeproj -scheme TextFoldWeb \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath /tmp/textfold-web-sim \
  CODE_SIGNING_ALLOWED=NO build
xcodebuild -project ios/TextFold.xcodeproj -scheme TextFoldWeb \
  -destination 'generic/platform=iOS' -derivedDataPath /tmp/textfold-web-device \
  CODE_SIGNING_ALLOWED=NO build
```

The build phase invokes `tools/ios-reader-assets.py` to package the example, production reader, KaTeX, Mermaid and their licenses. XcodeGen is needed only to regenerate the committed project.

For tests, specify an iOS simulator in the destination and use the scheme's `test` action. The app-hosted tests render the bundled reader in WebKit and exercise its native message handler without driving the simulator UI.

## Import and share

Use **Import** to choose a standalone TextFold HTML export, a desktop bundle folder, a supported local source file, or a saved share transfer. **Import Link** fetches a public HTTPS page using an ephemeral connection. **Paste Text** builds a document on the phone. Converted files retain their original bytes. An interactive export includes embedded reader assets and the current notes. The export menu also offers the reader's Markdown, PDF, and notes formats. For a desktop bundle, **Desktop Annotation Edits** returns a revision-bound edits file.

The reader opens the saved document offline. External links open through iOS when selected. Embedded third-party pages display as links. The panel menu switches between the reader, source and notes. It can show two panes on a compatible inner display. Stored notes and bookmarks stay with the local document entry.

To enable the shared app-group inbox, sign the app and both extensions with a provisioning profile for `TEXTFOLD_APP_GROUP_ID` and set `TEXTFOLD_APP_GROUP_ENTITLEMENTS=WebApp/Share/AppGroup.entitlements` when building. The Share extension can save a transfer to Files when the app group is unavailable. Provisioning and physical installation are separate from the unsigned build commands above.
