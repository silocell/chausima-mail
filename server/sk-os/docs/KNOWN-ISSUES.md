# Known issues (preview)

- **The installer is new.** The live session (try without installing) is tested by booting in a virtual machine on
  every build; installing to a disk hasn't been tested on real computers yet. Back up first, and try it on a spare
  computer or in a virtual machine before installing next to Windows.
- **Windows programs:** many work with Wine, not all. Anti-cheat games and programs that need Windows drivers usually
  don't. Bottles makes harder programs easier. Microsoft Office, Adobe apps and the Microsoft Store don't run.
- **Mac apps:** no Linux system runs most Mac apps yet. Darling (the Mac layer) is experimental and only runs some
  command-line tools; Spire OS opens .dmg files as folders so you can get the files out.
- **Android apps (Waydroid)** need a one-time ~1 GB download, work best on an installed system, and need a graphics
  card with good Linux support (Intel/AMD best; NVIDIA often doesn't work).
- **Secure Boot:** if the USB stick won't start, turn Secure Boot off.
- **Size:** the ISO is a few GB, so releases split it into parts.
