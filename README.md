# USB 格式化工具 · USB Formatter

適用於 Windows 10／11 x64 的 Rust 免安裝工具。開啟 `usb-formatter.exe` 後，可在右上角切換繁體中文與 English。寫入時需以系統管理員身分開啟。

## 使用方法

1. 插入 USB 裝置，按「重新掃描」，從清單選擇裝置，並核對型號、磁碟編號及容量。
2. 選擇一種操作。
   - **格式化一個分割區**可選 FAT32、exFAT 或 NTFS，並設定磁碟區標籤。只會清除所選分割區的資料。
   - **重新分割整支 USB**可選 MBR 或 GPT，新增、移除和排列分割區，並設定各自的大小及格式。最後一個分割區的大小可留空，使用剩餘空間。套用會清除整支 USB 的資料和原有分割表。
3. 按「格式化…」或「重建 USB…」，在確認視窗核對即將寫入的目標。操作完成前請保持裝置連接。

介面會跟隨 Windows 的淺色／深色模式，並支援高 DPI 顯示器。

FAT32 支援超過 32 GiB 的分割區，單一檔案須小於 4 GiB。舊裝置若有容量上限，可在重建模式指定較小的 FAT32 分割區。若說明書要求 MBR，請在重建模式選 MBR。

## English

Run the standalone `usb-formatter.exe` on Windows 10 or 11 x64. Use the language picker to switch to English. Administrator access is required for writes.

- **Format one partition** quick-formats one selected USB data partition as FAT32, exFAT, or NTFS. Other partitions stay intact.
- **Repartition the whole drive** erases the entire USB drive and creates the specified MBR or GPT layout. Add, remove, reorder, and edit rows before confirming. Leave the last size blank to fill the remaining space.
- Nothing is preselected: pick the device and partition yourself, then check the target in the confirmation dialog before anything is written.
- The window follows the Windows light or dark theme and scales on high-DPI displays.
- FAT32 supports volumes above 32 GiB. Each file must be smaller than 4 GiB. Check the target device's partition scheme and capacity requirements when preparing USB media for older hardware.

## Build and test

Use the Rust MSVC toolchain and Visual Studio C++ Build Tools.

```powershell
.\ai check
cargo build --release --locked
```

Cargo puts the executable at `build/cargo/release/usb-formatter.exe`. The interface is written in [Slint](https://slint.dev) (`ui/app.slint`, Fluent style, software renderer) and `src/gui.rs` keeps the window state apart from the widgets so it can be unit tested. The app uses the Windows Storage module included with Windows and its own FAT32 formatter. One Windows PowerShell process stays open while the app runs, so the Storage cmdlets load once instead of on every request. The test suite checks FAT32 using 128 GiB filesystem images and exercises the Windows Storage operation contract with simulated devices.

PR checks run rustfmt, Clippy, and the tests on a GitHub-hosted Windows runner. Pushing a version tag that matches Cargo's package version builds and checks the Windows executable on GitHub and publishes it with a SHA-256 checksum in [Releases](https://github.com/potato-clarist-lab/fat32-formatter/releases).

## Credits

The user interface is built with Slint under the Slint Royalty-free Desktop, Mobile, and Web Applications License 2.0.

[![Made with Slint](https://raw.githubusercontent.com/slint-ui/slint/master/logo/MadeWithSlint-logo-light.svg)](https://slint.dev)
