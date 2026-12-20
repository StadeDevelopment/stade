import os
import plistlib
import shutil
import signal
import subprocess
import sys
import tempfile
from pathlib import Path

PURPOSES = {
    "dev.stade.app": "STADE_VAULT_BINDING,STADE_ONION_PROTECTION",
    "net.wault.app": "WAULT_ONION_PROTECTION",
}
VERIFIED_NATIVES = {
    "dev.stade.app": "dev.stade.audio.OpusCodec",
}
HERE = Path(__file__).resolve().parent


def main(arguments):
    if len(arguments) != 1:
        print("usage: macos_keychain_launch.py <application bundle>", file=sys.stderr)
        return 2
    app = Path(arguments[0]).resolve()
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    purposes = PURPOSES.get(info.get("CFBundleIdentifier"))
    if purposes is None:
        print("FAIL the app has no known Keychain purposes")
        return 1
    executable = app / "Contents/MacOS" / info["CFBundleExecutable"]
    javac = shutil.which("javac")
    if javac is None:
        print("FAIL javac is required to build the probe")
        return 1
    with tempfile.TemporaryDirectory(prefix="keychain-launch-") as folder:
        folder = Path(folder).resolve()
        home = folder / "home"
        classes = folder / "classes"
        home.mkdir(mode=0o700)
        subprocess.run([javac, "--release", "17", "-d", str(classes), str(HERE / "KeychainLaunchProbe.java")], check=True)
        output = folder / "probe.txt"
        options = [f"-Xbootclasspath/a:{classes}", "-Djava.system.class.loader=KeychainLaunchProbe",
                   "-Djava.util.prefs.PreferencesFactory=KeychainLaunchProbe$MemoryPreferences",
                   f"-Duser.home={home}", f"-Djava.io.tmpdir={folder}", f"-Dprobe.out={output}",
                   f"-Dprobe.purposes={purposes}",
                   f"-Dprobe.natives={VERIFIED_NATIVES.get(info.get('CFBundleIdentifier'), '')}"]
        environment = {"PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": str(home), "TMPDIR": f"{folder}/",
                       "LANG": "en_US.UTF-8", "JAVA_TOOL_OPTIONS": " ".join(options)}
        log = folder / "app.log"
        with log.open("wb") as stream:
            process = subprocess.Popen([str(executable)], env=environment, stdout=stream, stderr=subprocess.STDOUT,
                                       start_new_session=True, cwd=str(home))
            try:
                process.wait(240)
            except subprocess.TimeoutExpired:
                os.killpg(process.pid, signal.SIGKILL)
                process.wait()
        lines = output.read_text().splitlines() if output.exists() else []
        app_output = [line for line in log.read_text(errors="replace").splitlines()
                      if "Exception" in line or "Error" in line or line.startswith("Caused by")][:12]
    for line in lines:
        print(line)
    if process.returncode == 0 and "RESULT PASS" in lines:
        print("PASS the signed app launches and keeps its own Keychain key")
        return 0
    for line in app_output:
        print(f"app: {line}")
    print(f"FAIL the signed app did not pass the Keychain launch probe (exit {process.returncode})")
    return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
