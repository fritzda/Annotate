"""Run the public RFC 9383 exchange with an already-installed PairingProbe."""

import json
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
import time
import uuid


def exchange(device, app, host, directory):
    with (app / "Info.plist").open("rb") as stream:
        info = plistlib.load(stream)
    if info["CFBundleExecutable"] != "PairingProbe":
        raise ValueError("The app must be PairingProbe.app")
    bundle = info["CFBundleIdentifier"]
    target = ["--device", device, "--timeout", "15", "--quiet"]
    container = ["--domain-type", "appDataContainer", "--domain-identifier", bundle]
    directory.mkdir()
    run_id = subprocess.check_output([host, "start", directory], text=True).strip()
    uuid.UUID(run_id)

    def device_command(args, **options):
        return subprocess.run(["xcrun", "devicectl", "device", *args], **options)

    def send(kind):
        filename = kind + ".json"
        device_command(["copy", "to", *target, *container, "--source", directory / filename,
                        "--destination", "Documents/" + filename], check=True)

    def launch(step):
        device_command(["process", "launch", *target, "--terminate-existing", bundle, "--",
                        "-M0Step", step, "-M0RunID", run_id], check=True)

    def receive(kind):
        filename = kind + ".json"
        deadline = time.monotonic() + 30
        while time.monotonic() < deadline:
            with tempfile.TemporaryDirectory(dir=directory) as scratch:
                out = Path(scratch) / filename
                copy = device_command(["copy", "from", *target, *container, "--source", "Documents/" + filename,
                                       "--destination", out], capture_output=True)
                if copy.returncode == 0:
                    message = json.loads(out.read_text())
                    if message.get("runID") == run_id and message.get("kind") == kind:
                        out.replace(directory / filename)
                        if message.get("status") == "failed":
                            raise ValueError(f"iPad rejected {kind}: {message.get('reason')}")
                        return
            time.sleep(0.5)
        raise TimeoutError(f"Missing fresh {filename} from iPad for run {run_id}")

    send("offer")
    launch("respond")
    receive("reply")
    subprocess.run([host, "confirm", directory], check=True)
    send("confirmation")
    launch("verify")
    receive("result")
    subprocess.run([host, "check", directory], check=True)


if __name__ == "__main__":
    if len(sys.argv) != 5:
        sys.exit("usage: run-device.py COREDEVICE_ID SIGNED_PAIRING_APP PAIRING_HOST NEW_RUN_DIRECTORY")
    try:
        exchange(sys.argv[1], *(Path(arg).resolve() for arg in sys.argv[2:]))
    except (OSError, ValueError, subprocess.SubprocessError) as exc:
        sys.exit(str(exc))
