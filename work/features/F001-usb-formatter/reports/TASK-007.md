# TASK-007 report

The authorized physical USB exposed three Windows behaviors. A cache flush to a dismounted volume returned ERROR_NOT_READY after the writes had completed. Clearing the USB kept an initialized empty MBR. The filesystem on a new RAW partition rejected an extended I/O request.

FAT32 uses aligned write-through writes confined to the metadata area and verifies the new volume serial after remounting. Rebuild verifies the disk is empty and reuses the requested partition style, initializes RAW disks, or converts an empty disk to the requested style.

```text
> cargo fmt --all -- --check
  PASS
> cargo clippy --locked --all-targets -- -D warnings
  PASS
> cargo test --locked
  PASS
ALL CHECKS PASSED (3 ran)
```

- Existing 128 GB FAT32 partition: mounted after formatting and passed a file round-trip.
- Real MBR rebuild: 64 GiB FAT32, 8 GiB exFAT, and the remaining space as NTFS each passed a file round-trip.
- Restored E: as one full-capacity FAT32 partition and passed another file round-trip.
- GPT conversion was covered by the mocked Storage contract. The physical USB test used MBR.