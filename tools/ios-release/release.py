"""Build and install a pinned iOS release on a Mac with Xcode."""

import argparse
from contextlib import contextmanager
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import uuid


METADATA = "release.json"
CHECKSUMS = "SHA256SUMS"
ARTIFACTS = {"simulator": "simulator.zip", "device": "device-archive.zip"}
PLATFORMS = {"simulator": "iPhoneSimulator", "device": "iPhoneOS"}


def run(*args, cwd=None, capture=False):
    return subprocess.run(args, cwd=cwd, check=True, text=True, stdout=subprocess.PIPE if capture else None).stdout


def sha256(path):
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


@contextmanager
def pinned_source(repo, checkout, commit):
    run("git", "-C", repo, "worktree", "add", "--quiet", "--detach", checkout, commit)
    try:
        if (checkout / ".gitmodules").is_file():
            run("git", "submodule", "update", "--init", "--recursive", cwd=checkout)
        yield
    finally:
        run("git", "-C", repo, "worktree", "remove", "--force", checkout)


def source_path(checkout, relative):
    path = (checkout / relative).resolve()
    if relative.is_absolute() or not path.is_relative_to(checkout.resolve()):
        raise ValueError("Use a project or spec path relative to the pinned repository.")
    return path


def app_metadata(app, bundle_id, kind):
    if not app.is_dir():
        raise ValueError(f"Expected {app.name}. Check --product and the scheme's app target.")
    with (app / "Info.plist").open("rb") as stream:
        info = plistlib.load(stream)
    if info.get("CFBundleIdentifier") != bundle_id:
        raise ValueError(f"Bundle identifier does not match {bundle_id}. Check the scheme and --bundle-id.")
    if info.get("CFBundleSupportedPlatforms") != [PLATFORMS[kind]]:
        raise ValueError(f"Expected an app built for {PLATFORMS[kind]}.")
    executable = info.get("CFBundleExecutable")
    if (not isinstance(executable, str) or not executable or Path(executable).name != executable
            or not (app / executable).is_file()):
        raise ValueError(f"{app.name} is missing its executable.")
    return {
        "bundle_id": bundle_id,
        "product": app.name,
        "version": info["CFBundleShortVersionString"],
        "build": info["CFBundleVersion"],
        "minimum_os": info.get("MinimumOSVersion"),
    }


def signed_app(app):
    if not (app / "embedded.mobileprovision").is_file():
        raise ValueError("The device app has no provisioning profile. Check the team and signing settings.")
    run("codesign", "--verify", "--deep", "--strict", app)


def pack(source, destination):
    run("ditto", "-c", "-k", "--sequesterRsrc", "--keepParent", source, destination)


def build(args):
    repo = Path(run("git", "rev-parse", "--show-toplevel", cwd=args.repo, capture=True).strip())
    revision = args.ref if re.fullmatch(r"[0-9a-f]{40}", args.ref) else f"refs/tags/{args.ref}"
    commit = run("git", "-C", repo, "rev-parse", "--verify", "--end-of-options",
                 f"{revision}^{{commit}}", capture=True).strip()
    destination = args.release_dir.resolve()
    if destination.is_relative_to(repo.resolve()):
        raise ValueError("Use a release directory outside the source checkout.")
    if destination.exists():
        raise ValueError("Choose a new release directory.")
    destination.parent.mkdir(parents=True, exist_ok=True)

    kind = "simulator" if args.command == "build-simulator" else "device"
    sdk = "iphonesimulator" if kind == "simulator" else "iphoneos"
    artifact = ARTIFACTS[kind]
    with tempfile.TemporaryDirectory(prefix="textfold-ios-source-") as source_dir, \
            tempfile.TemporaryDirectory(prefix=".textfold-ios-release-", dir=destination.parent) as output_dir:
        work = Path(source_dir)
        checkout = work / "source"
        staged = Path(output_dir) / "release"
        staged.mkdir(mode=0o700 if kind == "device" else 0o755)
        with pinned_source(repo, checkout, commit):
            project = source_path(checkout, args.project)
            if args.project_spec:
                spec = source_path(checkout, args.project_spec)
                project.parent.mkdir(parents=True, exist_ok=True)
                run("xcodegen", "generate", "--spec", spec, "--project", project.parent,
                    "--project-root", project.parent, cwd=checkout)
            if not (project / "project.pbxproj").is_file():
                raise ValueError("Xcode project missing at the pin. For XcodeGen, pass --project-spec.")
            command = [
                "xcodebuild", "-project", project, "-scheme", args.scheme, "-configuration", args.configuration,
                "-derivedDataPath", work / "DerivedData", "-sdk", sdk, "-quiet",
                "-onlyUsePackageVersionsFromResolvedFile",
            ]
            if kind == "simulator":
                products = work / "products"
                run(*command, "-destination", "generic/platform=iOS Simulator", "build",
                    "CODE_SIGNING_ALLOWED=NO", f"CONFIGURATION_BUILD_DIR={products}", cwd=checkout)
                app = products / args.product
                if any(app.rglob("embedded.mobileprovision")):
                    raise ValueError("The simulator build contains a provisioning profile. Check its bundled inputs.")
                packaged = app
            else:
                archive = work / "TextFold.xcarchive"
                app = archive / "Products" / "Applications" / args.product
                command += ["-destination", "generic/platform=iOS", "-archivePath", archive]
                provisioning = ["-allowProvisioningUpdates"] if args.allow_provisioning_updates else []
                settings = [
                    f"{key}={value}" for key, value in (
                        ("DEVELOPMENT_TEAM", args.team), ("CODE_SIGN_STYLE", args.signing_style),
                        ("CODE_SIGN_IDENTITY", args.identity), ("PROVISIONING_PROFILE_SPECIFIER", args.profile),
                    ) if value
                ]
                run(*command, *provisioning, "archive", *settings, cwd=checkout)
                packaged = archive

            metadata = app_metadata(app, args.bundle_id, kind)
            if kind == "device":
                signed_app(app)
                if args.export_options:
                    export = work / "export"
                    run("xcodebuild", "-quiet", "-exportArchive", "-archivePath", archive,
                        "-exportOptionsPlist", args.export_options.resolve(), "-exportPath", export, *provisioning)
                    ipas = list(export.glob("*.ipa"))
                    if len(ipas) != 1:
                        raise ValueError("Expected one IPA. Check the export options and signing route.")
                    shutil.copyfile(ipas[0], staged / "device.ipa")

            metadata.update(
                schema=1, commit=commit, ref=args.ref, kind=kind, scheme=args.scheme,
                project=args.project.as_posix(), configuration=args.configuration,
                project_spec=args.project_spec.as_posix() if args.project_spec else None,
                xcode=run("xcodebuild", "-version", capture=True).strip(),
                sdk=run("xcrun", "--sdk", sdk, "--show-sdk-version", capture=True).strip(),
            )
            if args.project_spec:
                metadata["xcodegen"] = run("xcodegen", "--version", capture=True).strip()
            pack(packaged, staged / artifact)
            (staged / METADATA).write_text(json.dumps(metadata, indent=2) + "\n", encoding="utf-8")
            files = [artifact, METADATA]
            if (staged / "device.ipa").is_file():
                files.append("device.ipa")
            (staged / CHECKSUMS).write_text(
                "".join(f"{sha256(staged / name)}  {name}\n" for name in sorted(files)), encoding="utf-8"
            )
        # Reserve the destination before moving any files so concurrent builds cannot overwrite it.
        destination.mkdir(mode=0o700 if kind == "device" else 0o755)
        try:
            for path in staged.iterdir():
                path.rename(destination / path.name)
        except OSError:
            shutil.rmtree(destination)
            raise
    print(f"{commit}  {destination}")


def verified_release(directory, commit):
    checksums = {}
    for line in (directory / CHECKSUMS).read_text(encoding="utf-8").splitlines():
        entry = re.fullmatch(r"([0-9a-f]{64})  ([a-zA-Z0-9.-]+)", line)
        if not entry or entry[2] in checksums:
            raise ValueError("Invalid SHA256SUMS. Get a fresh copy from the release owner.")
        checksums[entry[2]] = entry[1]
    names = set(checksums)
    allowed = ({ARTIFACTS["simulator"], METADATA}, {ARTIFACTS["device"], METADATA},
               {ARTIFACTS["device"], METADATA, "device.ipa"})
    if names not in allowed:
        raise ValueError("Unexpected files in SHA256SUMS. Get the manifest for this release.")
    for name, digest in checksums.items():
        if sha256(directory / name) != digest:
            raise ValueError(f"SHA-256 mismatch for {name}. Get a fresh copy from the release owner.")

    metadata = json.loads((directory / METADATA).read_text(encoding="utf-8"))
    if metadata["schema"] != 1 or ARTIFACTS.get(metadata["kind"]) not in names:
        raise ValueError("The release metadata does not match the packaged artifact.")
    if metadata["commit"] != commit:
        raise ValueError("The release was built from a different commit. Check the source pin.")
    product_name(metadata["product"])
    bundle_id(metadata["bundle_id"])
    return metadata


def install(args, metadata):
    kind = "simulator" if args.command == "install-simulator" else "device"
    if kind != metadata["kind"]:
        raise ValueError(f"Select a {kind} release directory.")
    artifact = args.release_dir.resolve() / ARTIFACTS[kind]
    with tempfile.TemporaryDirectory(prefix="textfold-ios-install-") as directory:
        work = Path(directory)
        run("ditto", "-x", "-k", artifact, work)
        base = work if kind == "simulator" else work / "TextFold.xcarchive" / "Products" / "Applications"
        app = base / metadata["product"]
        details = app_metadata(app, metadata["bundle_id"], kind)
        if any(details[key] != metadata[key] for key in details):
            raise ValueError("The app's version does not match the release metadata.")
        if kind == "device":
            signed_app(app)
            run("xcrun", "devicectl", "device", "install", "app", "--device", args.device, app)
        else:
            if args.clean:
                listed = run("xcrun", "simctl", "listapps", args.device, capture=True)
                xml = subprocess.run(["plutil", "-convert", "xml1", "-o", "-", "--", "-"],
                                     input=listed.encode("utf-8"), stdout=subprocess.PIPE, check=True).stdout
                if details["bundle_id"] in plistlib.loads(xml):
                    run("xcrun", "simctl", "uninstall", args.device, details["bundle_id"])
            run("xcrun", "simctl", "install", args.device, app)
    print(f"Installed {details['bundle_id']} {details['version']} ({details['build']}) at {args.commit}")


def product_name(value):
    if not value.endswith(".app") or value == ".app" or Path(value).name != value:
        raise ValueError("Use the .app product filename, for example TextFold.app.")
    return value


def bundle_id(value):
    if not re.fullmatch(r"[a-zA-Z0-9-]+(?:\.[a-zA-Z0-9-]+)+", value):
        raise ValueError("Use the app's bundle identifier, for example com.example.textfold.")
    return value


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    simulator = commands.add_parser("build-simulator", help="build an unsigned simulator ZIP")
    device = commands.add_parser("archive-device", help="build a private signed archive and optional IPA")
    for command in (simulator, device):
        command.add_argument("--repo", type=Path, default=Path.cwd(), help="source Git repository")
        command.add_argument("--ref", required=True, help="local tag or full source commit")
        command.add_argument("--project", type=Path, required=True, help="repository-relative .xcodeproj path")
        command.add_argument("--project-spec", type=Path, help="repository-relative XcodeGen spec")
        command.add_argument("--scheme", required=True)
        command.add_argument("--configuration", default="Release")
        command.add_argument("--bundle-id", required=True)
        command.add_argument("--product", required=True, help="filename including .app")
        command.add_argument("--release-dir", type=Path, required=True, help="new directory outside the source checkout")
    device.add_argument("--team", help="override DEVELOPMENT_TEAM")
    device.add_argument("--signing-style", choices=("Automatic", "Manual"))
    device.add_argument("--identity", help="override CODE_SIGN_IDENTITY")
    device.add_argument("--profile", help="override PROVISIONING_PROFILE_SPECIFIER")
    device.add_argument("--allow-provisioning-updates", action="store_true")
    device.add_argument("--export-options", type=Path, help="private ExportOptions.plist for IPA export")

    verify = commands.add_parser("verify", help="check the release checksums and commit")
    sim_install = commands.add_parser("install-simulator", help="install onto one booted simulator")
    dev_install = commands.add_parser("install-device", help="install the private signed app onto one device")
    for command in (verify, sim_install, dev_install):
        command.add_argument("--release-dir", type=Path, required=True)
        command.add_argument("--commit", required=True, help="full expected source commit")
    sim_install.add_argument("--device", required=True, help="booted simulator UUID")
    sim_install.add_argument("--clean", action="store_true", help="delete the existing app and its local data first")
    dev_install.add_argument("--device", required=True, help="device identifier from devicectl")

    args = parser.parse_args()
    try:
        if args.command in ("build-simulator", "archive-device"):
            product_name(args.product)
            bundle_id(args.bundle_id)
            if args.project.suffix != ".xcodeproj":
                raise ValueError("Pass an .xcodeproj path to --project.")
            build(args)
        else:
            if not re.fullmatch(r"[0-9a-f]{40}", args.commit):
                raise ValueError("Pass the full 40-character source commit.")
            if args.command == "install-simulator":
                args.device = str(uuid.UUID(args.device))
            metadata = verified_release(args.release_dir, args.commit)
            if args.command == "verify":
                print(f"Verified {metadata['kind']} {args.commit}")
            else:
                install(args, metadata)
    except subprocess.CalledProcessError as error:
        parser.exit(1, f"{Path(error.cmd[0]).name} failed (exit {error.returncode}). See the command output above.\n")
    except (OSError, ValueError, KeyError, TypeError, plistlib.InvalidFileException) as error:
        parser.exit(1, f"{error}\n")


if __name__ == "__main__":
    main()
