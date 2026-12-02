# Package and reinstall an iOS release

Use a Mac with the Xcode and iOS SDK recorded in the release metadata. Install XcodeGen if the project is generated. Run the commands from the repository root with [uv](https://docs.astral.sh/uv/).

## Build the simulator ZIP

Set the local iOS release tag or its full commit. These commands use the web app target. Use the same bundle ID each time you rebuild that app.

```sh
pin=ios-web-1.0.0
project=ios/TextFold.xcodeproj
spec=ios/WebApp/project.yml
scheme=TextFold
product=TextFold.app
bundle=app.textfold.web
sim_release="$HOME/Downloads/textfold-web-simulator"
tool="$PWD/tools/ios-release/release.py"

uv run --no-project python "$tool" build-simulator \
  --ref "$pin" --project "$project" --project-spec "$spec" --scheme "$scheme" \
  --product "$product" --bundle-id "$bundle" --release-dir "$sim_release"
```

For a checked-in Xcode project, omit `--project-spec`. Use `--repo` if the source is in another clone. Keep generated app inputs reproducible from the pin and commit any Swift package locks. The tool builds in a fresh detached worktree. Use a new output directory outside the source checkout for each build.

The output contains `simulator.zip`, `release.json` and `SHA256SUMS`. Review the simulator app and release evidence for private data before publishing. On [the public fork](https://github.com/sebassdc/textfold), use a dedicated `ios-web-*` or `ios-native-*` tag and publish without making it the latest release. The desktop and PyPI workflows use `v*` tags, and desktop downloads use the latest release.

## Verify and reinstall on a simulator

Get the ZIP, metadata and checksum manifest from the release. Get the full expected commit from a trusted copy of the source tag or the release owner. A checksum supplied alongside a ZIP can detect corruption. Trust the publisher before extracting or installing the app.

```sh
commit=$(git rev-parse --verify "refs/tags/$pin^{commit}")

uv run --no-project python "$tool" verify \
  --release-dir "$sim_release" --commit "$commit"

uv run --no-project python "$tool" install-simulator \
  --release-dir "$sim_release" --commit "$commit" --device "$SIMULATOR_UDID"
```

Boot a compatible simulator and use its UUID for `SIMULATOR_UDID`. For a clean reinstall, use a disposable simulator or add `--clean` after backing up its app data. That flag uninstalls the existing app and deletes its local data. The default installs over the current app. Launch separately and record the checks in the [validation plan](release-and-validation.md).

If the old ZIP is unavailable, rerun the build with the original full commit, Xcode, SDK and project settings. Use the new manifest for that build. A source pin identifies the inputs. Each manifest verifies the bytes it accompanies.

## Archive and reinstall on a registered iPhone

Use a private output directory and a team that can provision the app and its extensions for the phone. Set the signing configuration in the pinned Xcode project or override it with `--team`, `--signing-style`, `--identity` and `--profile`. Use per-target profiles in Xcode when the app and extensions require separate profiles. Add `--allow-provisioning-updates` if the team permits Xcode to manage signing.

```sh
private_release="$HOME/PrivateReleases/textfold-web-device"
uv run --no-project python "$tool" archive-device \
  --ref "$pin" --project "$project" --project-spec "$spec" --scheme "$scheme" \
  --product "$product" --bundle-id "$bundle" --team "$APPLE_TEAM_ID" \
  --signing-style Automatic --release-dir "$private_release"
```

This creates `device-archive.zip` with the signed app inside its xcarchive, plus private metadata and checksums. If the team can export an IPA, pass `--export-options /path/to/ExportOptions.plist` to include `device.ipa`. Generate the export options for the chosen Xcode distribution route and store them privately. Keep the device archive, IPA, signed app, profiles, export options and signing logs in access-controlled storage.

Back up test documents and connect the registered, trusted iPhone. Enable Developer Mode if the development install requires it. Set `DEVICE_ID` to the identifier from `xcrun devicectl list devices`. Install the development-signed app from the private archive.

```sh
uv run --no-project python "$tool" install-device \
  --release-dir "$private_release" --commit "$commit" --device "$DEVICE_ID"
```

For an exported IPA, verify the private release with `verify` and use the installer for that distribution route. If installation fails, check the phone's registration, Developer Mode and the profile's expiry. When signing expires, rebuild and re-sign the pinned commit using a current profile and the original bundle ID. Launch the app on the phone and check that it can reopen a saved test document.
