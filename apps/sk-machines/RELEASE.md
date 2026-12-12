**SK Machines** runs Windows, Linux and other systems in a window on Windows, Mac and Linux. Free and open source (GPL-3.0).

**You also need QEMU** (it does the actual running):
- **Windows:** the 64-bit installer from qemu.org/download. For speed, turn on *Windows Hypervisor Platform* in "Turn Windows features on or off".
- **Mac:** `brew install qemu` (and `brew install swtpm` for Windows 11). On Apple Silicon Macs, choose **Linux (ARM)** for full speed; x86 systems are emulated (slow).
- **Linux:** `sudo apt install qemu-system-x86 qemu-utils ovmf swtpm`

**Downloads:** Windows (.zip with SK Machines.exe), Mac (.zip with SK Machines.app: the first time, right-click it and choose Open), Linux (.tar.gz).
Check a download against SHA256SUMS.txt.
