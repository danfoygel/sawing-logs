#!/usr/bin/env python3
"""Copies every night from the iPhone to this Mac: audio, logs, results and Health readings. Changes nothing in them.

    scripts/pull-nights.py [--wait MINUTES] [--no-audio] [--device ID] [--to FOLDER]

Needs a Debug build of the app on an iPhone paired with this Mac, by cable or on the same network. Unlocked, the app
opens and saves fresh Health readings first. Locked, Health can't be read, so this fetches the ones it saved last, or
with --wait, waits for the iPhone to be unlocked. Nights already copied are
skipped, except for their small files. Nights deleted on the iPhone stay here until you delete them.

The folder holds bedroom audio and health data, so keep it out of the repository.
"""
import argparse, concurrent.futures, json, pathlib, shutil, subprocess, sys, tempfile, time

NOTIFICATION = "com.danfoygel.sawinglogs.save-health"  # as in NightExport.swift


def devicectl(*args, timeout=30):
    """The command's JSON result, or None if it failed."""
    with tempfile.NamedTemporaryFile(suffix=".json") as out:
        done = subprocess.run(["xcrun", "devicectl", *args, "--timeout", str(timeout), "-j", out.name, "-q"], capture_output=True, text=True)
        try:
            return json.load(open(out.name)).get("result", {}) if done.returncode == 0 else None
        except ValueError:
            return None


def find_app(device):
    apps = devicectl("device", "info", "apps", "--device", device) or {}
    return next((a["bundleIdentifier"] for a in apps.get("apps", []) if a["bundleIdentifier"].endswith(".sawinglogs")), None)


def find_phone(wanted, saved):
    """The device and bundle ID. Remembered, so other iPhones aren't asked each time."""
    if wanted:
        candidates = [wanted]
    elif saved.exists():
        return saved.read_text().split()
    else:
        devices = (devicectl("list", "devices") or {}).get("devices", [])
        candidates = [d["identifier"] for d in devices
                      if d.get("hardwareProperties", {}).get("reality") == "physical" and d["hardwareProperties"].get("deviceType") == "iPhone"]
    found = [(d, app) for d in candidates if (app := find_app(d))]
    if len(found) != 1:
        sys.exit(f"Found Sawing Logs on {len(found)} iPhones. Connect the right one, or name it with --device.")
    saved.write_text(" ".join(found[0]))
    return found[0]


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--wait", type=float, default=0, metavar="MINUTES", help="how long to wait for a locked iPhone to be unlocked")
    parser.add_argument("--no-audio", action="store_true", help="skip the audio, which is most of the size")
    parser.add_argument("--device", help="the iPhone's identifier or name, if more than one has the app")
    parser.add_argument("--to", type=pathlib.Path, default=pathlib.Path.home() / "Dev/sawing-logs-nights")
    args = parser.parse_args()
    args.to.mkdir(parents=True, exist_ok=True)
    args.to.chmod(0o700)
    device, app = find_phone(args.device, args.to / ".iphone")

    def copy(source, target, timeout=60):
        return devicectl("device", "copy", "from", "--device", device, "--domain-type", "appDataContainer", "--domain-identifier", app,
                         "--source", source, "--destination", str(target), timeout=timeout) is not None

    with tempfile.TemporaryDirectory() as temp:
        temp = pathlib.Path(temp)

        def marker():
            path = temp / "done"
            path.unlink(missing_ok=True)
            return path.read_text() if copy("Library/Caches/Health/done", path, 10) else None

        def is_locked():
            state = devicectl("device", "info", "lockState", "--device", device, timeout=10)
            return state is None or state.get("passcodeRequired", False)

        until = time.monotonic() + args.wait * 60
        while is_locked() and time.monotonic() < until:
            time.sleep(4)
        before, fresh = marker(), False
        # Opening the app makes it save. If it was open already, the notification does.
        if devicectl("device", "process", "launch", "--device", device, app) is not None:
            devicectl("device", "notification", "post", "--device", device, "--name", NOTIFICATION)
            deadline = time.monotonic() + 40
            while not fresh and time.monotonic() < deadline:
                time.sleep(1)
                fresh = marker() not in (None, before)
        if not fresh:
            print("Couldn't get fresh Health readings: the iPhone is locked, recording, or hasn't been asked for Health access. Using the last ones saved.")

        listing = devicectl("device", "info", "files", "--device", device, "--domain-type", "appDataContainer", "--domain-identifier", app,
                            "--subdirectory", "Documents/Nights")
        if listing is None:
            sys.exit("Couldn't reach the app on the iPhone. Connect it by cable, or check that it's on the same network.")
        sizes = {pathlib.PurePosixPath(f["relativePath"]): f["metadata"]["size"] for f in listing["files"]}
        files = sorted(p for p in sizes if len(p.parts) == 2 and p.suffix in (".aac", ".json", ".jsonl"))
        health = temp / "Health"
        copy("Library/Caches/Health", health)

        def fetch(numbered):
            """The file's path if it couldn't be copied."""
            number, path = numbered
            target = args.to / path
            if path.suffix == ".aac" and args.no_audio:
                return None
            # Audio and the classifier's results only ever grow. The other files are small, and can change without changing size.
            if (path.suffix == ".aac" or path.name.endswith(".windows.json")) and target.exists() and target.stat().st_size == sizes[path]:
                return None
            target.parent.mkdir(exist_ok=True)
            part = temp / f"part-{number}"
            if not copy(f"Documents/Nights/{path}", part):
                return str(path)
            shutil.move(part, target)

        with concurrent.futures.ThreadPoolExecutor(4) as pool:
            failed = [path for path in pool.map(fetch, enumerate(files)) if path]
        for night in sorted({p.parts[0] for p in files}):
            source, target = health / f"{night}.json", args.to / night / "health.json"
            if source.exists():
                shutil.copyfile(source, target)
            ring = (json.loads(target.read_text()).get("ring") or {}) if target.exists() else {}
            audio = len(list((args.to / night).glob("*.aac")))
            print(f"{args.to / night}: {audio} audio files, {len(ring.get('spo2', []))} SpO2 and {len(ring.get('heartRate', []))} heart rate readings")
        if failed:
            sys.exit("Couldn't copy: " + ", ".join(failed))


if __name__ == "__main__":
    main()
