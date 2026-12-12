# SK Machines

Virtual machines on **Windows, Mac and Linux**, in the style of VMware Workstation, by Chausima Systems.
Free and open source under the GNU GPL v3 (see LICENSE).

- New machine: Windows 11, Windows 10, Linux, Linux (ARM) or Other, with sensible memory, processors and disk
- Start, shut down, force off, pause; change the installer disc; settings; snapshots; delete
- Uses each computer's fast virtualisation: KVM (Linux), Hypervisor.framework (Mac), Windows Hypervisor Platform (Windows)
- UEFI, Secure Boot and TPM for Windows 11 where the computer has them (TPM needs swtpm: Linux and Mac)
- Machines live in `~/SK Machines/<name>/`, the same as SK Machines on Spire OS

Needs QEMU installed (see RELEASE.md). Run from source: `python3 sk_machines.py` (Python 3.9+ with Tk).
`python3 sk_machines.py --selftest` checks it without opening a window.

Builds: `.github/workflows/sk-machines.yml` makes the Windows, Mac and Linux apps on every change and puts them on the
GitHub release `sk-machines-v<version>`.
