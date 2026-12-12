#!/usr/bin/env python3
"""SK Machines: virtual machines on Windows, Mac and Linux, in the style of VMware Workstation.

Runs other operating systems (Windows 11, Windows 10, Linux, ...) in a window with QEMU, using each computer's own
fast virtualisation: KVM on Linux, Hypervisor.framework on Mac, Windows Hypervisor Platform on Windows.
Each machine lives in  <home>/SK Machines/<name>/  (machine.json, disk.qcow2, uefi-vars.fd, tpm/) - the same
folders as SK Machines on Spire OS, so machines move between the two.

Copyright (C) 2026 Chausima Systems.
This program is free software: you can redistribute it and/or modify it under the terms of the GNU General Public
License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later
version. It is distributed WITHOUT ANY WARRANTY; see the LICENSE file for details.
"""
import json, os, platform, re, shutil, socket, subprocess, sys, tempfile, time, webbrowser

APP = "SK Machines"
VERSION = "1.0"
HOME = os.path.join(os.path.expanduser("~"), "SK Machines")
WIN, MAC, LINUX = sys.platform.startswith("win"), sys.platform == "darwin", sys.platform.startswith("linux")
HOST_ARM = platform.machine().lower() in ("arm64", "aarch64")
QEMU_HELP = ("https://www.qemu.org/download/#windows" if WIN else "https://www.qemu.org/download/#macos" if MAC
             else "https://www.qemu.org/download/#linux")
QEMU_HOW = ("Install QEMU for Windows (the 64-bit installer), then open SK Machines again." if WIN else
            "Install QEMU with Homebrew:  brew install qemu   (and  brew install swtpm  for Windows 11)." if MAC else
            "Install QEMU:  sudo apt install qemu-system-x86 qemu-utils ovmf swtpm   (or your distribution's packages).")

# kind: (memory MB, CPUs, disk GB, UEFI, TPM, Secure Boot, guest architecture)
PRESETS = {
    "Windows 11": (8192, 4, 80, True, True, True, "x86_64"),
    "Windows 10": (4096, 2, 64, True, False, False, "x86_64"),
    "Linux": (4096, 2, 32, True, False, False, "x86_64"),
    "Linux (ARM)": (4096, 4, 32, True, False, False, "aarch64"),
    "Other": (2048, 2, 20, False, False, False, "x86_64"),
}


# ---------------------------------------------------------------- finding QEMU and firmware
def _search_dirs():
    d = []
    if WIN:
        for env in ("ProgramFiles", "ProgramW6432", "ProgramFiles(x86)"):
            if os.environ.get(env):
                d.append(os.path.join(os.environ[env], "qemu"))
        d.append(r"C:\msys64\ucrt64\bin")
    elif MAC:
        d += ["/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin"]
    else:
        d += ["/usr/bin", "/usr/local/bin"]
    return d


def find_tool(name):
    exe = name + (".exe" if WIN else "")
    p = shutil.which(exe)
    if p:
        return p
    for d in _search_dirs():
        c = os.path.join(d, exe)
        if os.path.isfile(c):
            return c
    return None


def firmware(arch, secure):
    """UEFI firmware (code, variables template) for the guest, or (None, None)."""
    dirs = ["/usr/share/OVMF", "/usr/share/ovmf", "/usr/share/edk2/ovmf", "/usr/share/AAVMF", "/usr/share/edk2/aarch64",
            "/usr/share/qemu"]
    q = find_tool("qemu-system-" + arch)
    if q:   # QEMU's own copies: <bin>/../share/qemu (Homebrew, Linux) or <install>/share (Windows)
        b = os.path.dirname(os.path.realpath(q))
        dirs = [os.path.join(b, "..", "share", "qemu"), os.path.join(b, "share")] + dirs
    if arch == "aarch64":
        pairs = [("AAVMF_CODE.fd", "AAVMF_VARS.fd"), ("edk2-aarch64-code.fd", "edk2-arm-vars.fd")]
    else:
        pairs = ([("OVMF_CODE_4M.secboot.fd", "OVMF_VARS_4M.ms.fd"), ("OVMF_CODE.secboot.fd", "OVMF_VARS.ms.fd"),
                  ("edk2-x86_64-secure-code.fd", "edk2-i386-vars.fd")] if secure else []) + \
                [("OVMF_CODE_4M.fd", "OVMF_VARS_4M.fd"), ("OVMF_CODE.fd", "OVMF_VARS.fd"), ("edk2-x86_64-code.fd", "edk2-i386-vars.fd")]
    for code, vars_ in pairs:
        for d in dirs:
            c, v = os.path.join(d, code), os.path.join(d, vars_)
            if os.path.isfile(c) and os.path.isfile(v):
                return os.path.normpath(c), os.path.normpath(v)
    return None, None


def host_mem_mb():
    try:
        if WIN:
            import ctypes

            class M(ctypes.Structure):
                _fields_ = [("l", ctypes.c_ulong), ("load", ctypes.c_ulong), ("total", ctypes.c_ulonglong)] + \
                           [(f"x{i}", ctypes.c_ulonglong) for i in range(6)]
            m = M(); m.l = ctypes.sizeof(M); ctypes.windll.kernel32.GlobalMemoryStatusEx(ctypes.byref(m))
            return m.total // 1048576
        if MAC:
            return int(subprocess.run(["sysctl", "-n", "hw.memsize"], capture_output=True, text=True).stdout) // 1048576
        return int(re.search(r"MemTotal:\s+(\d+)", open("/proc/meminfo").read()).group(1)) // 1024
    except Exception:
        return 8192


def accel_args(arch):
    """The fastest way this computer can run the guest, with plain emulation (TCG) as the fallback."""
    same = (arch == "aarch64") == HOST_ARM
    if LINUX and same and os.access("/dev/kvm", os.R_OK | os.W_OK):
        return ["-accel", "kvm"], "host", "KVM (fast)"
    if MAC and same:
        return ["-accel", "hvf", "-accel", "tcg"], "host", "Hypervisor.framework (fast)"
    if WIN and same:
        return ["-accel", "whpx,kernel-irqchip=off", "-accel", "tcg"], "max", "Windows Hypervisor Platform (fast, if it's turned on)"
    why = "emulated: slow" + (" (an x86 PC on an ARM computer)" if HOST_ARM and arch == "x86_64" else
                              " (turn on virtualisation in the BIOS for speed)" if LINUX else "")
    return ["-accel", "tcg"], "max", why


def free_port():
    s = socket.socket(); s.bind(("127.0.0.1", 0)); p = s.getsockname()[1]; s.close(); return p


def open_path(path):
    if WIN:
        os.startfile(path)  # noqa
    else:
        subprocess.Popen(["open" if MAC else "xdg-open", path])


# ---------------------------------------------------------------- a machine
class Machine:
    def __init__(self, folder):
        self.dir = folder
        self.cfg = json.load(open(os.path.join(folder, "machine.json")))
        self.cfg.setdefault("arch", "x86_64")
        self.proc = self.tpm = None
        self.qmp_port = 0

    name = property(lambda s: s.cfg["name"])
    disk = property(lambda s: os.path.join(s.dir, "disk.qcow2"))
    windows = property(lambda s: s.cfg.get("kind", "").startswith("Windows"))

    def save(self):
        json.dump(self.cfg, open(os.path.join(self.dir, "machine.json"), "w"), indent=1)

    @staticmethod
    def create(name, kind, iso, mem, cpus, disk_gb):
        img = find_tool("qemu-img")
        if not img:
            raise RuntimeError("QEMU isn't installed (qemu-img not found).")
        safe = re.sub(r'[^\w .-]', "", name).strip() or "Machine"
        folder, n = os.path.join(HOME, safe), 2
        while os.path.exists(folder):
            folder = os.path.join(HOME, f"{safe} {n}"); n += 1
        os.makedirs(folder)
        _, _, _, uefi, tpm, sb, arch = PRESETS.get(kind, PRESETS["Other"])
        cfg = {"name": os.path.basename(folder), "kind": kind, "arch": arch, "iso": iso or "", "memory": int(mem),
               "cpus": int(cpus), "uefi": uefi, "tpm": tpm, "secure_boot": sb, "network": True, "gl": LINUX,
               "created": time.strftime("%Y-%m-%d")}
        json.dump(cfg, open(os.path.join(folder, "machine.json"), "w"), indent=1)
        r = subprocess.run([img, "create", "-q", "-f", "qcow2", os.path.join(folder, "disk.qcow2"), f"{int(disk_gb)}G"],
                           capture_output=True, text=True)
        if r.returncode:
            raise RuntimeError(r.stderr.strip() or "Couldn't make the disk.")
        if uefi or arch == "aarch64":
            _, vars_ = firmware(arch, sb)
            if vars_:
                shutil.copy(vars_, os.path.join(folder, "uefi-vars.fd"))
        return Machine(folder)

    # ---- running
    def running(self):
        return self.proc is not None and self.proc.poll() is None

    def notes(self):
        """Things the user should know before starting (empty when all is well)."""
        c, out = self.cfg, []
        if not find_tool("qemu-system-" + c["arch"]):
            out.append("QEMU isn't installed. " + QEMU_HOW)
        if (c.get("uefi") or c["arch"] == "aarch64") and not firmware(c["arch"], c.get("secure_boot"))[0]:
            out.append("UEFI firmware wasn't found, so it starts in BIOS mode (Windows 11 needs UEFI).")
        if c.get("tpm") and (WIN or not find_tool("swtpm")):
            out.append("No TPM: " + ("swtpm isn't available on Windows." if WIN else "install swtpm.") +
                       " Windows 11's installer checks for one.")
        return out

    def command(self, qmp_port=0, tpm_sock=None):
        c, arch = self.cfg, self.cfg["arch"]
        acc, cpu, _ = accel_args(arch)
        win = self.windows
        cmd = [find_tool("qemu-system-" + arch) or "qemu-system-" + arch, "-name", c["name"],
               "-m", str(c["memory"]), "-smp", str(c["cpus"])]
        mach = "virt" if arch == "aarch64" else "q35"
        if c.get("secure_boot") and arch == "x86_64" and c.get("uefi"):
            mach += ",smm=on"
        cmd += ["-machine", mach] + acc + ["-cpu", cpu]
        # disk: Windows has no virtio drivers until they're installed, so it gets a SATA disk
        if win:
            cmd += ["-drive", f"file={self.disk},if=none,id=d0,cache=writeback,discard=unmap",
                    "-device", "ahci,id=ahci", "-device", "ide-hd,drive=d0,bus=ahci.0"]
        else:
            cmd += ["-drive", f"file={self.disk},if=virtio,cache=writeback,discard=unmap"]
        # screen, keyboard and mouse
        cmd += ["-device", "qemu-xhci", "-device", "usb-tablet"]
        if arch == "aarch64":
            cmd += ["-device", "usb-kbd", "-device", "virtio-gpu-pci"]
        elif win or not c.get("gl", False):
            cmd += ["-vga", "std"]
        else:
            cmd += ["-device", "virtio-vga-gl"]
        if LINUX:
            cmd += ["-display", "gtk,zoom-to-fit=on" + (",gl=on" if c.get("gl") and not win and arch == "x86_64" else "")]
        # sound
        drv = "dsound" if WIN else "coreaudio" if MAC else ("pipewire" if shutil.which("pipewire") else "pa")
        cmd += ["-audiodev", f"{drv},id=snd", "-device", "intel-hda", "-device", "hda-duplex,audiodev=snd"]
        # network
        cmd += ["-nic", ("user,model=" + ("e1000e" if win else "virtio-net-pci")) if c.get("network", True) else "none"]
        # installer disc
        iso = c.get("iso")
        if iso and os.path.exists(iso):
            if arch == "aarch64":
                cmd += ["-drive", f"file={iso},if=none,id=cd,media=cdrom,readonly=on",
                        "-device", "virtio-scsi-pci,id=scsi", "-device", "scsi-cd,drive=cd"]
            else:
                cmd += ["-drive", f"file={iso},media=cdrom,readonly=on"]
        if arch == "x86_64":
            cmd += ["-boot", "order=cd,menu=on"]
        # UEFI
        if c.get("uefi") or arch == "aarch64":
            code, _ = firmware(arch, c.get("secure_boot"))
            vars_ = os.path.join(self.dir, "uefi-vars.fd")
            if code and os.path.exists(vars_):
                cmd += ["-drive", f"if=pflash,format=raw,readonly=on,file={code}", "-drive", f"if=pflash,format=raw,file={vars_}"]
                if c.get("secure_boot") and arch == "x86_64":
                    cmd += ["-global", "driver=cfi.pflash01,property=secure,value=on"]
        if tpm_sock:
            cmd += ["-chardev", f"socket,id=chrtpm,path={tpm_sock}", "-tpmdev", "emulator,id=tpm0,chardev=chrtpm",
                    "-device", ("tpm-tis-device" if arch == "aarch64" else "tpm-tis") + ",tpmdev=tpm0"]
        cmd += ["-rtc", "base=localtime" if win else "base=utc"]
        if qmp_port:
            cmd += ["-qmp", f"tcp:127.0.0.1:{qmp_port},server,nowait"]
        return cmd

    def start(self):
        if self.running():
            return
        if not find_tool("qemu-system-" + self.cfg["arch"]):
            raise RuntimeError("QEMU isn't installed. " + QEMU_HOW)
        tpm_sock = None
        swtpm = find_tool("swtpm")
        if self.cfg.get("tpm") and swtpm and not WIN:
            tdir = os.path.join(self.dir, "tpm"); os.makedirs(tdir, exist_ok=True)
            tpm_sock = os.path.join(tempfile.gettempdir(), f"skm-{os.getpid()}-{abs(hash(self.dir)) % 99999}.sock")
            try:
                os.unlink(tpm_sock)
            except OSError:
                pass
            self.tpm = subprocess.Popen([swtpm, "socket", "--tpmstate", f"dir={tdir}", "--ctrl", f"type=unixio,path={tpm_sock}",
                                         "--tpm2", "--terminate"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            for _ in range(40):
                if os.path.exists(tpm_sock):
                    break
                time.sleep(0.1)
        self.qmp_port = free_port()
        log = open(os.path.join(self.dir, "last-run.log"), "w")
        flags = {"creationflags": 0x08000000} if WIN else {"start_new_session": True}   # no console window on Windows
        self.proc = subprocess.Popen(self.command(self.qmp_port, tpm_sock), stdout=log, stderr=subprocess.STDOUT, **flags)

    def last_error(self):
        try:
            t = open(os.path.join(self.dir, "last-run.log"), errors="replace").read().strip().splitlines()
            return "\n".join(t[-6:])
        except OSError:
            return ""

    def qmp(self, command, args=None):
        if not self.running() or not self.qmp_port:
            return None
        try:
            s = socket.create_connection(("127.0.0.1", self.qmp_port), timeout=3)
            f = s.makefile("rw")
            f.readline()
            f.write(json.dumps({"execute": "qmp_capabilities"}) + "\n"); f.flush(); f.readline()
            f.write(json.dumps({"execute": command, **({"arguments": args} if args else {})}) + "\n"); f.flush()
            while True:
                line = json.loads(f.readline())
                if "return" in line or "error" in line:
                    s.close(); return line
        except Exception:
            return None

    def shutdown(self):
        self.qmp("system_powerdown")

    def force_off(self):
        if self.running() and not self.qmp("quit"):
            self.proc.kill()

    def paused(self):
        r = self.qmp("query-status")
        return bool(r and r.get("return", {}).get("status") == "paused")

    def pause(self, yes):
        self.qmp("stop" if yes else "cont")

    # ---- snapshots (kept inside the disk file; taken while the machine is off)
    def snapshots(self):
        img = find_tool("qemu-img")
        if not img:
            return []
        try:
            out = json.loads(subprocess.run([img, "info", "--output=json", "-U", self.disk], capture_output=True, text=True).stdout)
            return [(s["name"], time.strftime("%Y-%m-%d %H:%M", time.localtime(s.get("date-sec", 0)))) for s in out.get("snapshots", [])]
        except Exception:
            return []

    def snapshot(self, action, name):
        flag = {"take": "-c", "restore": "-a", "delete": "-d"}[action]
        r = subprocess.run([find_tool("qemu-img"), "snapshot", flag, name, self.disk], capture_output=True, text=True)
        if r.returncode:
            raise RuntimeError(r.stderr.strip() or "That didn't work.")

    def disk_used(self):
        try:
            st = os.stat(self.disk)
            return getattr(st, "st_blocks", 0) * 512 or st.st_size
        except OSError:
            return 0


def load_machines():
    os.makedirs(HOME, exist_ok=True)
    out = []
    for n in sorted(os.listdir(HOME), key=str.lower):
        d = os.path.join(HOME, n)
        if os.path.isfile(os.path.join(d, "machine.json")):
            try:
                out.append(Machine(d))
            except Exception:
                pass
    return out


def gb(n):
    return f"{n / 1073741824:.1f} GB"


# ---------------------------------------------------------------- the window
def run_gui():
    import tkinter as tk
    from tkinter import ttk, filedialog, messagebox, simpledialog

    root = tk.Tk()
    root.title(APP); root.geometry("980x600"); root.minsize(760, 460)
    try:
        here = getattr(sys, "_MEIPASS", os.path.dirname(os.path.abspath(__file__)))
        root.iconphoto(True, tk.PhotoImage(file=os.path.join(here, "icon.png")))
    except Exception:
        pass
    st = ttk.Style()
    if LINUX:
        st.theme_use("clam")
    st.configure("Title.TLabel", font=("TkDefaultFont", 18, "bold"))
    st.configure("Soft.TLabel", foreground="#6E6E73")
    st.configure("Warn.TLabel", foreground="#B3261E")

    state = {"machines": [], "running": {}}   # running: folder -> Machine with a live process

    bar = ttk.Frame(root, padding=(12, 10)); bar.pack(fill="x")
    ttk.Button(bar, text="New machine", command=lambda: new_machine()).pack(side="left")
    ttk.Button(bar, text="Open machines folder", command=lambda: open_path(HOME)).pack(side="left", padx=8)
    ttk.Label(bar, text=f"{APP} {VERSION}", style="Soft.TLabel").pack(side="right")

    banner = ttk.Frame(root, padding=(12, 0, 12, 8))
    if not find_tool("qemu-system-x86_64") and not find_tool("qemu-system-aarch64"):
        banner.pack(fill="x")
        ttk.Label(banner, text="QEMU isn't installed yet. " + QEMU_HOW, style="Warn.TLabel", wraplength=760).pack(side="left")
        ttk.Button(banner, text="Get QEMU", command=lambda: webbrowser.open(QEMU_HELP)).pack(side="right")

    body = ttk.PanedWindow(root, orient="horizontal"); body.pack(fill="both", expand=True, padx=12, pady=(0, 12))
    left = ttk.Frame(body); body.add(left, weight=1)
    tree = ttk.Treeview(left, columns=("state",), show="tree headings", selectmode="browse")
    tree.heading("#0", text="Machine"); tree.heading("state", text="")
    tree.column("#0", width=200); tree.column("state", width=80, anchor="e")
    tree.pack(fill="both", expand=True)
    right = ttk.Frame(body, padding=(18, 4, 4, 4)); body.add(right, weight=3)

    def current():
        sel = tree.selection()
        if not sel:
            return None
        m = next((x for x in state["machines"] if x.dir == sel[0]), None)
        return state["running"].get(m.dir, m) if m else None

    def status(m):
        if not m.running():
            return "Off"
        return "Paused" if m.paused() else "Running"

    def reload(select=None):
        live = state["running"]
        state["machines"] = [live.get(m.dir, m) for m in load_machines()]
        tree.delete(*tree.get_children())
        for m in state["machines"]:
            tree.insert("", "end", iid=m.dir, text=m.name, values=("On" if m.running() else "",))
        pick = select or (state["machines"][0].dir if state["machines"] else None)
        if pick and tree.exists(pick):
            tree.selection_set(pick)
        details()

    def details(*_):
        for w in right.winfo_children():
            w.destroy()
        m = current()
        if not m:
            ttk.Label(right, text="No machines yet", style="Title.TLabel").pack(anchor="w")
            ttk.Label(right, text="Make one with New machine: pick Windows, Linux or another system and its installer disc (.iso).",
                      style="Soft.TLabel", wraplength=520).pack(anchor="w", pady=6)
            return
        c, on = m.cfg, m.running()
        ttk.Label(right, text=m.name, style="Title.TLabel").pack(anchor="w")
        ttk.Label(right, text=f"{c.get('kind', 'Other')}  ·  {status(m)}", style="Soft.TLabel").pack(anchor="w", pady=(0, 12))
        grid = ttk.Frame(right); grid.pack(anchor="w")
        rows = [("Memory", f"{c['memory'] / 1024:.0f} GB" if c["memory"] >= 1024 else f"{c['memory']} MB"),
                ("Processors", str(c["cpus"])), ("Disk used", gb(m.disk_used())),
                ("Installer disc", os.path.basename(c.get("iso") or "") or "none"),
                ("Speed", accel_args(c["arch"])[2]),
                ("Firmware", ("UEFI" + (" + Secure Boot" if c.get("secure_boot") else "") if c.get("uefi") or c["arch"] == "aarch64" else "BIOS")
                 + (" + TPM" if c.get("tpm") else ""))]
        for i, (k, v) in enumerate(rows):
            ttk.Label(grid, text=k, style="Soft.TLabel").grid(row=i, column=0, sticky="w", padx=(0, 18), pady=2)
            ttk.Label(grid, text=v).grid(row=i, column=1, sticky="w", pady=2)
        for n in m.notes():
            ttk.Label(right, text=n, style="Warn.TLabel", wraplength=560).pack(anchor="w", pady=(10, 0))
        btns = ttk.Frame(right); btns.pack(anchor="w", pady=16)

        def b(text, fn, ok=True):
            x = ttk.Button(btns, text=text, command=fn); x.pack(side="left", padx=(0, 6))
            if not ok:
                x.state(["disabled"])
        b("Start", lambda: start(m), not on)
        b("Shut down", lambda: (m.shutdown(), root.after(600, details)), on)
        b("Force off", lambda: (m.force_off(), root.after(600, details)), on)
        b("Resume" if on and m.paused() else "Pause", lambda: (m.pause(not m.paused()), details()), on)
        more = ttk.Frame(right); more.pack(anchor="w")
        def b2(text, fn, ok=True):
            x = ttk.Button(more, text=text, command=fn); x.pack(side="left", padx=(0, 6))
            if not ok:
                x.state(["disabled"])
        b2("Installer disc…", lambda: pick_iso(m), not on)
        b2("Settings…", lambda: settings(m), not on)
        b2("Snapshots…", lambda: snapshots(m), not on)
        b2("Open folder", lambda: open_path(m.dir))
        b2("Delete…", lambda: delete(m), not on)
        if not on and m.proc is not None and m.proc.returncode not in (0, None):
            err = m.last_error()
            if err:
                ttk.Label(right, text="It stopped with an error:\n" + err, style="Warn.TLabel", wraplength=600).pack(anchor="w", pady=12)

    def start(m):
        try:
            m.start()
            state["running"][m.dir] = m
        except Exception as e:
            messagebox.showerror(APP, str(e), parent=root)
        root.after(800, lambda: reload(m.dir))

    def tick():
        changed = False
        for k, m in list(state["running"].items()):
            if not m.running():
                if m.tpm and m.tpm.poll() is None:
                    m.tpm.terminate()
                changed = True
                if m.proc.returncode == 0:
                    del state["running"][k]
        if changed:
            sel = tree.selection(); reload(sel[0] if sel else None)
        root.after(1500, tick)

    def ask_iso(parent):
        return filedialog.askopenfilename(parent=parent, title="Installer disc",
                                          filetypes=[("Disc images", "*.iso *.ISO *.img"), ("All files", "*")])

    def pick_iso(m):
        p = ask_iso(root)
        if p:
            m.cfg["iso"] = p; m.save(); details()

    def form(title, fields, ok_text):
        """A small dialog. fields: (key, label, widget kind, default, extra). Returns dict or None."""
        d = tk.Toplevel(root); d.title(title); d.transient(root); d.resizable(False, False)
        f = ttk.Frame(d, padding=16); f.pack(fill="both")
        vals, out = {}, {}
        for i, (key, label, kind, default, extra) in enumerate(fields):
            ttk.Label(f, text=label).grid(row=i, column=0, sticky="w", pady=4, padx=(0, 12))
            v = tk.StringVar(value=str(default)); vals[key] = v
            if kind == "entry":
                w = ttk.Entry(f, textvariable=v, width=34)
            elif kind == "combo":
                w = ttk.Combobox(f, textvariable=v, values=extra, state="readonly", width=31)
            elif kind == "spin":
                w = ttk.Spinbox(f, textvariable=v, from_=extra[0], to=extra[1], increment=extra[2], width=10)
            else:   # file
                w = ttk.Frame(f)
                ttk.Entry(w, textvariable=v, width=24).pack(side="left")
                ttk.Button(w, text="Choose…", command=lambda v=v: v.set(ask_iso(d) or v.get())).pack(side="left", padx=4)
            w.grid(row=i, column=1, sticky="w", pady=4)
        def ok():
            out.update({k: v.get() for k, v in vals.items()}); d.destroy()
        bb = ttk.Frame(f); bb.grid(row=len(fields), column=0, columnspan=2, sticky="e", pady=(12, 0))
        ttk.Button(bb, text="Cancel", command=d.destroy).pack(side="right")
        ttk.Button(bb, text=ok_text, command=ok).pack(side="right", padx=6)
        d.bind("<Return>", lambda e: ok()); d.bind("<Escape>", lambda e: d.destroy())
        d.grab_set(); root.wait_window(d)
        return out or None

    def new_machine():
        mem_max = max(1024, host_mem_mb() * 3 // 4)
        kinds = [k for k in PRESETS if k != "Linux (ARM)" or HOST_ARM or find_tool("qemu-system-aarch64")]
        default_kind = "Linux (ARM)" if HOST_ARM and MAC else "Windows 11"
        mem, cpus, disk = PRESETS[default_kind][:3]
        r = form("New machine", [
            ("kind", "System", "combo", default_kind, kinds),
            ("name", "Name", "entry", default_kind, None),
            ("iso", "Installer disc (.iso)", "file", "", None),
            ("mem", "Memory (MB)", "spin", min(mem, mem_max), (512, mem_max, 512)),
            ("cpus", "Processors", "spin", min(cpus, os.cpu_count() or 2), (1, os.cpu_count() or 2, 1)),
            ("disk", "Disk size (GB)", "spin", disk, (8, 2048, 8)),
        ], "Create")
        if not r:
            return
        try:
            m = Machine.create(r["name"] or r["kind"], r["kind"], r["iso"], int(float(r["mem"])), int(float(r["cpus"])), int(float(r["disk"])))
        except Exception as e:
            messagebox.showerror(APP, f"Couldn't make the machine:\n{e}", parent=root); return
        reload(m.dir)

    def settings(m):
        c = m.cfg
        r = form(f"Settings: {m.name}", [
            ("mem", "Memory (MB)", "spin", c["memory"], (512, max(1024, host_mem_mb() * 3 // 4), 512)),
            ("cpus", "Processors", "spin", c["cpus"], (1, os.cpu_count() or 2, 1)),
            ("net", "Network", "combo", "On" if c.get("network", True) else "Off", ["On", "Off"]),
        ] + ([("gl", "3D graphics (Linux guests)", "combo", "On" if c.get("gl") else "Off", ["On", "Off"])] if LINUX else []), "Save")
        if r:
            c["memory"], c["cpus"], c["network"] = int(float(r["mem"])), int(float(r["cpus"])), r["net"] == "On"
            if "gl" in r:
                c["gl"] = r["gl"] == "On"
            m.save(); details()

    def snapshots(m):
        d = tk.Toplevel(root); d.title(f"Snapshots: {m.name}"); d.transient(root)
        f = ttk.Frame(d, padding=14); f.pack(fill="both", expand=True)
        ttk.Label(f, text="A snapshot saves the machine's disk as it is now, so you can go back to it later.",
                  style="Soft.TLabel", wraplength=420).pack(anchor="w")
        lb = tk.Listbox(f, height=8, width=52); lb.pack(fill="both", expand=True, pady=8)
        def fill():
            lb.delete(0, "end")
            for n, when in m.snapshots():
                lb.insert("end", f"{n}    ({when})")
        def chosen():
            s = lb.curselection()
            return lb.get(s[0]).split("    (")[0] if s else None
        def act(a):
            try:
                if a == "take":
                    n = simpledialog.askstring(APP, "Name for this snapshot:", parent=d, initialvalue=time.strftime("Snapshot %d %b %H.%M"))
                    if n:
                        m.snapshot("take", n.strip())
                else:
                    n = chosen()
                    if not n:
                        return
                    if a == "restore" and not messagebox.askyesno(APP, f"Go back to “{n}”? Changes since then are lost.", parent=d):
                        return
                    if a == "delete" and not messagebox.askyesno(APP, f"Delete the snapshot “{n}”?", parent=d):
                        return
                    m.snapshot(a, n)
            except Exception as e:
                messagebox.showerror(APP, str(e), parent=d)
            fill()
        row = ttk.Frame(f); row.pack(anchor="e")
        for t, a in (("Take snapshot", "take"), ("Go back to it", "restore"), ("Delete", "delete")):
            ttk.Button(row, text=t, command=lambda a=a: act(a)).pack(side="left", padx=3)
        fill(); d.grab_set()

    def delete(m):
        if messagebox.askyesno(APP, f"Delete “{m.name}” and its disk ({gb(m.disk_used())})?\nThis can't be undone.", icon="warning", parent=root):
            shutil.rmtree(m.dir, ignore_errors=True)
            state["running"].pop(m.dir, None); reload()

    tree.bind("<<TreeviewSelect>>", details)
    tree.bind("<Double-1>", lambda e: (lambda m: m and not m.running() and start(m))(current()))
    reload()
    root.after(1500, tick)
    root.mainloop()


# ---------------------------------------------------------------- self-test (no window): used by the builds
def selftest():
    global HOME
    HOME = tempfile.mkdtemp(prefix="skm-test-")
    print(f"{APP} {VERSION} on {sys.platform}/{platform.machine()}, memory {host_mem_mb()} MB")
    print("qemu-img:", find_tool("qemu-img"), "| x86:", find_tool("qemu-system-x86_64"), "| arm:", find_tool("qemu-system-aarch64"))
    for kind in PRESETS:
        arch = PRESETS[kind][6]
        print(f"- {kind}: speed = {accel_args(arch)[2]}; firmware = {firmware(arch, PRESETS[kind][5])[0]}")
        if find_tool("qemu-img"):
            m = Machine.create(kind, kind, "", 1024, 1, 1)
            m.cfg["iso"] = __file__; m.save()
            cmd = m.command(4444, "/tmp/x.sock" if PRESETS[kind][4] else None)
            assert cmd[0] and "-m" in cmd and m.disk in " ".join(cmd), cmd
            print("   ", " ".join(cmd[1:])[:220], "…")
            m.snapshot("take", "first"); assert m.snapshots() and m.snapshots()[0][0] == "first"
            m.snapshot("delete", "first"); assert not m.snapshots()
            print("    machine folder, disk and snapshots: ok", m.notes() or "")
    assert len(load_machines()) == (len(PRESETS) if find_tool("qemu-img") else 0)
    shutil.rmtree(HOME, ignore_errors=True)
    print("selftest passed")


if __name__ == "__main__":
    if "--selftest" in sys.argv:
        selftest()
    elif "--version" in sys.argv:
        print(APP, VERSION)
    else:
        run_gui()
