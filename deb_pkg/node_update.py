"""Run from the private pre-install directory before dpkg/rpm unpacks the payload."""

import fcntl
import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import time


def sync_parent(path):
    fd = os.open(path.parent, os.O_RDONLY | os.O_DIRECTORY)
    try:
        os.fsync(fd)
    finally:
        os.close(fd)


def mark(path, build):
    with path.open("x") as stream:
        stream.write(build + "\n")
        stream.flush()
        os.fsync(stream.fileno())
    sync_parent(path)


def writers(root):
    native = set()
    for record in (root / "local/app_native").glob("*.json"):
        if not record.name.endswith(".failure.json"):
            pid = json.loads(record.read_bytes()).get("pid")
            if type(pid) is int and pid > 1:
                native.add(pid)
    found = []
    for entry in Path("/proc").iterdir():
        if not entry.name.isdigit():
            continue
        try:
            exe = Path(os.readlink(entry / "exe").removesuffix(" (deleted)"))
        except FileNotFoundError:
            continue
        pid = int(entry.name)
        if root in exe.parents or (pid in native and exe.name in ("deno", "opendan")):
            found.append(pid)
    return found


def stop_writers(root, profile):
    for sig, attempts in ((signal.SIGTERM, 100), (signal.SIGKILL, 50)):
        remaining = writers(root)
        if not remaining:
            break
        for pid in remaining:
            try:
                os.kill(pid, sig)
            except ProcessLookupError:
                pass
        for _ in range(attempts):
            if not writers(root):
                break
            time.sleep(.1)
    if writers(root):
        raise RuntimeError("Processes still running from " + str(root))
    if profile == "full":
        query = ["docker", "ps", "-q", "--filter", "label=buckyos.app_instance_id"]
        containers = subprocess.check_output(query, text=True).split()
        if containers:
            subprocess.run(["docker", "rm", "-f", *containers], check=True)
        if subprocess.check_output(query, text=True).strip():
            raise RuntimeError("BuckyOS application containers are still running")


def prepare(root, build, target_profile, work, unit_dir, package_type):
    updater = work / "node_updater"
    pending = Path(str(root) + ".offline-pending")
    hold = Path(str(root) + ".offline-hold")
    security = os.environ.get("BUCKYOS_SECURITY_ROOT")
    expected = {"target_build": build, "package": package_type, "profile": target_profile}
    if Path(str(root) + ".online-pending.json").exists():
        raise RuntimeError("Complete the interrupted online installation first")
    if hold.exists() and not pending.exists():
        raise RuntimeError("Offline recovery information is incomplete; keep the service stopped")
    resuming = pending.exists()
    if resuming:
        prior = json.loads(pending.read_bytes())
        if any(prior.get(k) != v for k, v in expected.items()) or (security and security != prior["security_root"]):
            raise RuntimeError("Reinstall the pending offline package " + pending.read_text().strip())
        security = prior["security_root"]
    security = security or str(root / "security")
    if subprocess.check_output([updater, "--version"], text=True).strip() != build:
        raise RuntimeError("Bundled node_updater build differs from package " + build)
    profile_file = root / "etc/product.json"
    if profile_file.exists() and json.loads(profile_file.read_bytes())["edition"] != target_profile:
        raise RuntimeError("Package edition differs from installed profile")
    mode = "silent" if os.getenv("BUCKYOS_INSTALL_SILENT") == "1" or os.getenv("DEBIAN_FRONTEND") == "noninteractive" else "interactive"

    def run_updater(phase):
        result = work / (phase + ".json")
        run = subprocess.run([updater, phase, "--root", root, "--target-build", build,
                              "--mode", mode, "--profile", target_profile, "--security-root",
                              security, "--result", result])
        report = json.loads(result.read_bytes())
        if report["target_build"] != build:
            raise RuntimeError("Updater returned a different target build")
        if run.returncode or report["status"] != "success":
            print(json.dumps(report), file=sys.stderr)
            if report["status"] not in ("unsupported_schema", "migration_failed"):
                return "incomplete"
            recovery = report.get("recovery")
            return recovery if recovery in ("unchanged", "rolled_back") else "incomplete"
        return "success"

    existing = root.exists() and any(root.iterdir())
    if existing and not resuming and run_updater("preflight") != "success":
        raise RuntimeError("Compatibility preflight failed")
    if not resuming:
        mark(pending, json.dumps(dict(expected, security_root=security)))
    if not existing and not resuming:
        return
    active = subprocess.run(["systemctl", "is-active", "--quiet", "buckyos.service"]).returncode == 0
    if not hold.exists():
        mark(hold, build)
    dropin = unit_dir / "buckyos.service.d"
    dropin.mkdir(parents=True, exist_ok=True)
    condition = dropin / "90-offline-install.conf"
    with condition.open("w") as stream:
        stream.write("[Unit]\nConditionPathExists=!" + str(hold) + "\n")
        stream.flush()
        os.fsync(stream.fileno())
    sync_parent(condition)
    sync_parent(dropin)
    subprocess.run(["systemctl", "daemon-reload"], check=True)
    state = subprocess.check_output(["systemctl", "show", "-p", "LoadState", "--value", "buckyos.service"], text=True).strip()
    if state != "not-found":
        subprocess.run(["systemctl", "stop", "buckyos.service"], check=True)
        if subprocess.run(["systemctl", "is-active", "--quiet", "buckyos.service"]).returncode == 0:
            raise RuntimeError("buckyos.service is still active")
    stop_writers(root, target_profile)
    recovery = run_updater("migrate")
    if recovery == "success":
        return
    if not resuming and recovery in ("unchanged", "rolled_back"):
        hold.unlink()
        sync_parent(hold)
        if active:
            subprocess.run(["systemctl", "start", "buckyos.service"], check=True)
        pending.unlink()
        sync_parent(pending)
    raise RuntimeError("Node migration failed: " + recovery)


if __name__ == "__main__":
    root = Path(sys.argv[1]).resolve()
    lock = os.open(str(root) + ".online-install.lock", os.O_NOFOLLOW | os.O_RDWR | os.O_CREAT, 0o600)
    fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    prepare(root, sys.argv[2], sys.argv[3], Path(__file__).parent, Path("/etc/systemd/system"), sys.argv[4])
