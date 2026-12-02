#!/usr/bin/env python3
"""Deploy Connect IQ .prg files to a USB-connected Garmin watch via OpenMTP's Kalam MTP library.

Usage:
  python3 scripts/deploy.py probe   # Push builds/SmartWakeProbe.prg + enable log file
  python3 scripts/deploy.py app     # Push builds/SmartWake.prg + enable log file
  python3 scripts/deploy.py logs    # Pull /GARMIN/Apps/LOGS/ to ./logs/
"""
import ctypes
import json
import os
import pathlib
import sys
import tempfile

LIB_DIR = "/Applications/OpenMTP.app/Contents/Resources/bin/arm64"
ROOT = pathlib.Path(__file__).resolve().parent.parent


class KalamMTP:
    def __init__(self):
        ctypes.CDLL(f"{LIB_DIR}/libusb.dylib", mode=ctypes.RTLD_GLOBAL)
        self.lib = ctypes.CDLL(f"{LIB_DIR}/kalam.dylib")
        self.CB = ctypes.CFUNCTYPE(None, ctypes.c_char_p)
        self._done = []
        self._prog = []

        @self.CB
        def on_done(msg):
            self._done.append(msg.decode("utf-8", errors="replace") if msg else None)

        @self.CB
        def on_noop(msg):
            if msg:
                self._prog.append(msg.decode("utf-8", errors="replace"))

        self._on_done = on_done
        self._on_pre = on_noop
        self._on_prog = on_noop
        self.sid = None

    def _call(self, fn, *args):
        self._done.clear()
        fn(*args, self._on_done)
        raw = self._done[-1] if self._done else None
        res = json.loads(raw) if raw else {}
        if res.get("error"):
            raise RuntimeError(f"MTP error ({res.get('errorType')}): {res.get('error')}")
        return res.get("data")

    def connect(self):
        info = self._call(self.lib.Initialize)
        model = info.get("mtpDeviceInfo", {}).get("Model", "Garmin")
        fw = info.get("mtpDeviceInfo", {}).get("DeviceVersion", "?")
        storages = self._call(self.lib.FetchStorages)
        if not storages:
            raise RuntimeError("No MTP storage found on watch")
        self.sid = storages[0]["Sid"]
        print(f"Connected: {model} (fw {fw}, storageId={self.sid})")

    def close(self):
        try:
            self._call(self.lib.Dispose)
        except Exception:
            pass

    def ls(self, path):
        payload = json.dumps({
            "storageId": self.sid,
            "fullPath": path,
            "skipHiddenFiles": False,
        }).encode()
        return self._call(self.lib.Walk, payload) or []

    def delete_if_exists(self, full_path):
        parent = str(pathlib.PurePosixPath(full_path).parent)
        name = pathlib.PurePosixPath(full_path).name
        items = self.ls(parent)
        for it in items:
            if it.get("name", "").lower() == name.lower():
                remote_path = it.get("fullPath") or it.get("fullpath") or f"{parent}/{it['name']}"
                payload = json.dumps({
                    "storageId": self.sid,
                    "files": [remote_path],
                }).encode()
                self._call(self.lib.DeleteFile, payload)
                print(f"Replaced existing {remote_path}")
                return

    def upload(self, local_paths, dest_dir):
        self._done.clear()
        self._prog.clear()
        payload = json.dumps({
            "storageId": self.sid,
            "sources": [str(p) for p in local_paths],
            "destination": dest_dir,
        }).encode()
        self.lib.UploadFiles(payload, self._on_pre, self._on_prog, self._on_done)
        raw = self._done[-1] if self._done else None
        res = json.loads(raw) if raw else {}
        if res.get("error"):
            raise RuntimeError(f"Upload error: {res.get('error')}")
        return res.get("data")

    def download(self, remote_paths, local_dir):
        self._done.clear()
        self._prog.clear()
        os.makedirs(local_dir, exist_ok=True)
        payload = json.dumps({
            "storageId": self.sid,
            "sources": remote_paths,
            "destination": str(local_dir),
        }).encode()
        self.lib.DownloadFiles(payload, self._on_pre, self._on_prog, self._on_done)
        raw = self._done[-1] if self._done else None
        res = json.loads(raw) if raw else {}
        if res.get("error"):
            raise RuntimeError(f"Download error: {res.get('error')}")
        return res.get("data")


def push_target(target):
    if target == "probe":
        prg = ROOT / "builds" / "SmartWakeProbe.prg"
        log_name = "SmartWakeProbe.TXT"
    elif target == "app":
        prg = ROOT / "builds" / "SmartWake.prg"
        log_name = "SmartWake.TXT"
    else:
        raise SystemExit("Usage: deploy.py [probe|app|logs]")

    if not prg.exists():
        raise SystemExit(f"Missing build: {prg} — run scripts/build.sh {target} first.")

    mtp = KalamMTP()
    mtp.connect()
    try:
        mtp.delete_if_exists(f"/GARMIN/Apps/{prg.name}")
        mtp.upload([prg], "/GARMIN/Apps")
        print(f"Uploaded {prg.name} ({prg.stat().st_size} bytes) -> /GARMIN/Apps/")

        # Create empty log file in /GARMIN/Apps/LOGS so Connect IQ writes println logs
        existing_logs = {x.get("name", "").lower() for x in mtp.ls("/GARMIN/Apps/LOGS")}
        if log_name.lower() not in existing_logs:
            with tempfile.TemporaryDirectory() as td:
                lf = pathlib.Path(td) / log_name
                lf.write_text("", encoding="utf-8")
                mtp.upload([lf], "/GARMIN/Apps/LOGS")
                print(f"Created /GARMIN/Apps/LOGS/{log_name} for debug logging")

        apps = mtp.ls("/GARMIN/Apps")
        found = [x for x in apps if x.get("name", "").lower() == prg.name.lower()]
        if not found:
            raise RuntimeError("Upload verification failed — file not listed in /GARMIN/Apps")
        found_path = found[0].get("fullPath") or found[0].get("fullpath") or f"/GARMIN/Apps/{found[0].get('name')}"
        print(f"Verified on watch: {found_path} ({found[0].get('size')} bytes)")
    finally:
        mtp.close()


def pull_logs():
    mtp = KalamMTP()
    mtp.connect()
    out_dir = ROOT / "logs"
    try:
        items = mtp.ls("/GARMIN/Apps/LOGS")
        files = [
            x.get("fullPath") or x.get("fullpath") or f"/GARMIN/Apps/LOGS/{x.get('name')}"
            for x in items
            if not x.get("isFolder")
        ]
        if not files:
            print("No files in /GARMIN/Apps/LOGS")
            return
        mtp.download(files, out_dir)
        print(f"Downloaded {len(files)} file(s) to {out_dir}:")
        for f in sorted(out_dir.iterdir()):
            if f.is_file():
                print(f"  - {f.name} ({f.stat().st_size} bytes)")
    finally:
        mtp.close()


if __name__ == "__main__":
    cmd = sys.argv[1] if len(sys.argv) > 1 else "probe"
    if cmd == "logs":
        pull_logs()
    else:
        push_target(cmd)
