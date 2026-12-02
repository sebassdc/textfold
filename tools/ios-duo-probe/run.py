"""Build a real static reader, exercise it on a disposable iPhone Duo, and retain evidence."""
import argparse
from contextlib import closing
import json
import os
from pathlib import Path
import platform
import plistlib
import select
import shutil
import subprocess
import sys
import tempfile
import time

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
BUNDLE = "local.textfold.DuoResearch"
DEVICE = "com.apple.CoreSimulator.SimDeviceType.iPhone-Duo"


def output(*args):
    return subprocess.check_output(args, text=True).strip()


def duo_runtime():
    available = json.loads(output("xcrun", "simctl", "list", "-j", "runtimes"))["runtimes"]
    supported = [r for r in available if r["isAvailable"]
                 and any(d["identifier"] == DEVICE for d in r["supportedDeviceTypes"])]
    if not supported:
        raise RuntimeError("Install the iPhone Duo simulator runtime in Xcode Settings > Components.")
    return max(supported, key=lambda r: tuple(int(v) for v in r["version"].split(".")))


def build_app(work):
    # Isolate the library before any Textfold module reads TEXTFOLD_DATA.
    os.environ["TEXTFOLD_DATA"] = str(work / "library")
    sys.dont_write_bytecode = True
    sys.path.insert(0, str(ROOT))
    from textfold import build, local, store

    app = work / "Probe.app"
    app.mkdir()
    pid = local.import_text((HERE / "fixture.md").read_text(encoding="utf-8"), "river.md")
    (app / "reader.html").write_text(build.page(store.assemble(pid)), encoding="utf-8")
    shutil.copyfile(HERE / "check.js", app / "check.js")
    sdk = output("xcrun", "--sdk", "iphonesimulator", "--show-sdk-path")
    sdk_version = output("xcrun", "--sdk", "iphonesimulator", "--show-sdk-version")
    config = {"UISceneConfigurationName": "Default", "UISceneDelegateClassName": "Probe.Scene"}
    info = {
        "CFBundleIdentifier": BUNDLE, "CFBundleName": "Probe", "CFBundleExecutable": "Probe",
        "CFBundlePackageType": "APPL", "CFBundleVersion": "1", "CFBundleShortVersionString": "1",
        "UIDeviceFamily": [1, 2], "UILaunchScreen": {}, "CFBundleSupportedPlatforms": ["iPhoneSimulator"],
        "DTSDKName": "iphonesimulator" + sdk_version,
        "UIApplicationSceneManifest": {
            "UIApplicationSupportsMultipleScenes": False,
            "UISceneConfigurations": {"UIWindowSceneSessionRoleApplication": [config]},
        },
    }
    (app / "Info.plist").write_bytes(plistlib.dumps(info))
    subprocess.run(["xcrun", "--sdk", "iphonesimulator", "swiftc", "-parse-as-library", "-module-name", "Probe",
                    "-target", platform.machine() + "-apple-ios17.0-simulator", "-sdk", sdk,
                    HERE / "Probe.swift", "-o", app / "Probe"], check=True)
    subprocess.run(["codesign", "--force", "--sign", "-", app], check=True)
    return app


def launch_and_read(device):
    container = Path(output("xcrun", "simctl", "get_app_container", device, BUNDLE, "data"))
    result = container / "Documents/result.json"
    # Subscribe before launch so even an immediate atomic write is observed.
    fd = os.open(result.parent, os.O_RDONLY)
    try:
        with closing(select.kqueue()) as queue:
            event = select.kevent(fd, filter=select.KQ_FILTER_VNODE,
                                  flags=select.KQ_EV_ADD | select.KQ_EV_CLEAR, fflags=select.KQ_NOTE_WRITE)
            queue.control([event], 0, 0)
            subprocess.run(["xcrun", "simctl", "launch", device, BUNDLE], check=True)
            deadline = time.monotonic() + 120
            while not result.exists():
                remaining = deadline - time.monotonic()
                if remaining <= 0 or not queue.control([], 1, remaining):
                    raise TimeoutError("The reader did not publish a result within 120 seconds.")
            return json.loads(result.read_text(encoding="utf-8"))
    finally:
        os.close(fd)


def validate(result):
    if "error" in result:
        raise RuntimeError(result["error"])
    levels = result["levels"]
    if [s["level"] for s in levels] != [4, 3, 2, 1, 0, 4]:
        raise ValueError("Incorrect zoom sequence")
    if any(s["overflow"] != 0 for s in levels):
        raise ValueError("Horizontal overflow")
    # innerText can gain spaces or line breaks between individually positioned tokens.
    texts = ["".join(s["text"].split()) for s in levels]
    detail = "Ateamcomparedreadingsoverfouryears."
    if detail not in texts[0] or detail in texts[1] or len(set(texts[:5])) != 5 or texts[0] != texts[-1]:
        raise ValueError("Expected five distinct levels, the detail gone at Brief and restored at Full")
    if not (result["math"] and result["diagram"]):
        raise ValueError("Expected rendered KaTeX and Mermaid")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, required=True, help="new directory for result.json and reader.png")
    args = parser.parse_args()
    runtime = duo_runtime()
    args.output.mkdir(parents=True, exist_ok=False)
    with tempfile.TemporaryDirectory(prefix="duo-reader-") as directory:
        work = Path(directory)
        app = build_app(work)
        device = output("xcrun", "simctl", "create", "Textfold probe " + work.name, DEVICE, runtime["identifier"])
        try:
            subprocess.run(["xcrun", "simctl", "bootstatus", device, "-b"], check=True, timeout=240)
            subprocess.run(["xcrun", "simctl", "install", device, app], check=True)
            result = launch_and_read(device)
            result.update(runtime=runtime["identifier"], runtime_build=runtime["buildversion"],
                          device_type=DEVICE, xcode=output("xcodebuild", "-version"),
                          revision=output("git", "-C", ROOT, "rev-parse", "HEAD"))
            (args.output / "result.json").write_text(json.dumps(result, indent=2) + "\n", encoding="utf-8")
            subprocess.run(["xcrun", "simctl", "io", device, "screenshot", "--display=primary",
                            args.output / "reader.png"], check=True)
            validate(result)
        finally:
            subprocess.run(["xcrun", "simctl", "delete", device], check=True)
    print("PASS", args.output.resolve())


if __name__ == "__main__":
    main()
