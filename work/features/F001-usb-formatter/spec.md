---
feature: F001
status: approved
---

# USB Formatter

- Portable Rust GUI for Windows 10 and 11 x64. English and Traditional Chinese.
- Format a chosen USB data partition as FAT32, exFAT, or NTFS. FAT32 must support volumes above 32 GiB.
- Rebuild a USB device as MBR or GPT with user-controlled partition order, size, filesystem and label.
- Show the exact target and planned operation before confirmation. Refuse system disks, non-USB disks, read-only disks, and targets whose identity or layout changed.
- Use quick format and leave size and offset of an existing partition intact. Rebuilds can leave unused space or fill the final partition.
- Publish a release executable locally. Verify through the repository gate, filesystem image tests, and a Windows GUI smoke test if the session permits it.
