"""Deliver one local test invitation to the signed app on a USB-paired iPad."""

import argparse
import json
import os
from pathlib import Path
import plistlib
import stat
import subprocess
import sys
import tempfile
import uuid


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("ipad_app", type=Path, help="the signed LivePencil.app already installed on the iPad")
    parser.add_argument("--host", type=Path, default=Path.home() / "Applications/Annotate Feasibility/ScreenProbe.app")
    parser.add_argument("--device", help="CoreDevice identifier, required if multiple paired iPads are attached")
    args = parser.parse_args()
    app_info = plistlib.loads((args.ipad_app / "Info.plist").read_bytes())
    if app_info.get("CFBundleExecutable") != "LivePencil":
        sys.exit("Select the signed LivePencil.app built for this iPad.")
    host_info = plistlib.loads((args.host / "Contents/Info.plist").read_bytes())
    if not host_info.get("AnnotateDevelopmentInvitations"):
        sys.exit("The local test bridge requires a Mac build with LIVE_DEVELOPMENT_INVITATIONS=1 and an iPad "
                 "build with the ANNOTATE_DEVELOPMENT_INVITATIONS compilation condition. Launch the Mac with "
                 "--development-invitations. Use Pair for normal sharing.")
    host_id = host_info["CFBundleIdentifier"]
    cache = Path.home() / "Library/Caches" if host_info.get("AnnotateDirectCableHost") else (
        Path.home() / "Library/Containers" / host_id / "Data/Library/Caches")
    invitation = cache / "AnnotateLive/invitation.json"
    if not invitation.is_file():
        sys.exit("Launch the opted-in development Mac host with --development-invitations, then choose a display and click Share with iPad.")
    metadata = invitation.lstat()
    if not stat.S_ISREG(metadata.st_mode) or metadata.st_uid != os.getuid() or stat.S_IMODE(metadata.st_mode) != 0o600:
        sys.exit("The invitation must be the Mac app’s private session file.")
    envelope = json.loads(invitation.read_text())
    uuid.UUID(envelope["runID"])
    if not isinstance(envelope.get("invitation"), str) or not envelope["invitation"].startswith(("M0TLS1|", "LIVEP2P1|", "LIVEUSB1|", "LIVEBLE1|")):
        sys.exit("Invalid Annotate Live invitation.")

    with tempfile.TemporaryDirectory() as directory:
        inventory = Path(directory) / "devices.json"
        subprocess.run(["xcrun", "devicectl", "list", "devices", "--quiet", "--timeout", "15",
                        "--json-output", str(inventory)], check=True)
        devices = [d for d in json.loads(inventory.read_text())["result"]["devices"]
                   if d["hardwareProperties"]["productType"].startswith("iPad")
                   and d["connectionProperties"].get("pairingState") == "paired"
                   and d["connectionProperties"].get("transportType") == "wired"
                   and (args.device is None or d["identifier"] == args.device)]
        if len(devices) != 1:
            sys.exit("Connect one paired iPad by USB, or select it with --device.")
        device = devices[0]["identifier"]
        def ctl(command):
            result = subprocess.run(["xcrun", "devicectl", "device", *command], capture_output=True)
            if result.returncode:
                if b"locked" in (result.stderr + result.stdout).lower():
                    sys.exit("Unlock the iPad, then repeat this command.")
                sys.exit("CoreDevice could not complete " + " ".join(command[:2]) + ".")
        common = ["--device", device, "--quiet", "--timeout", "30"]
        bundle = app_info["CFBundleIdentifier"]
        ctl(["copy", "to", *common, "--domain-type", "appDataContainer", "--domain-identifier", bundle,
             "--source", str(invitation), "--destination", "tmp/live-invitation.json"])
        ctl(["process", "launch", *common, "--terminate-existing", bundle, "--development-invitations"])
        route = {"LIVEUSB1": "USB cable", "LIVEBLE1": "Bluetooth"}.get(envelope["invitation"].split("|", 1)[0], "Wi-Fi")
        print(f"Opened Annotate Live on the paired iPad with a {route} invitation.")


if __name__ == "__main__":
    try:
        main()
    except (OSError, KeyError, ValueError, subprocess.CalledProcessError) as error:
        sys.exit(str(error))
