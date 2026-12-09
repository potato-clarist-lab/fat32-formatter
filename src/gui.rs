use crate::{
    plan::{self, Filesystem, Format, Partition, Style},
    storage::{self, Disk, ExistingPartition, Operation},
    strings::Language,
};
use native_windows_gui as nwg;
use std::cell::{Cell, RefCell};
use std::io;
use std::rc::Rc;
use std::sync::mpsc::{Receiver, Sender, channel};
use windows_sys::Win32::UI::WindowsAndMessaging::{
    IDYES, MB_DEFBUTTON2, MB_ICONWARNING, MB_YESNO, MessageBoxW,
};

#[derive(Clone, Default)]
struct Draft {
    size: String,
    format: Format,
}

impl Draft {
    fn partition(&self) -> Result<Partition, std::num::ParseIntError> {
        let size = self.size.trim();
        Ok(Partition {
            size_mib: if size.is_empty() {
                None
            } else {
                Some(size.parse()?)
            },
            format: self.format.clone(),
        })
    }
}

enum Message {
    Disks(io::Result<Vec<Disk>>),
    Progress(usize, usize),
    Finished(io::Result<()>, io::Result<Vec<Disk>>),
}

#[derive(Default)]
struct Controls {
    window: nwg::Window,
    heading: nwg::Label,
    heading_font: nwg::Font,
    language: nwg::ComboBox<String>,
    device_label: nwg::Label,
    devices: nwg::ComboBox<String>,
    refresh: nwg::Button,
    device_detail: nwg::Label,
    mode_label: nwg::Label,
    mode: nwg::ComboBox<String>,
    target_label: nwg::Label,
    targets: nwg::ComboBox<String>,
    single_hint: nwg::Label,
    style_label: nwg::Label,
    style: nwg::ComboBox<String>,
    layout_label: nwg::Label,
    layout: nwg::ListBox<String>,
    add: nwg::Button,
    remove: nwg::Button,
    up: nwg::Button,
    down: nwg::Button,
    size_label: nwg::Label,
    size: nwg::TextInput,
    fs_label: nwg::Label,
    fs: nwg::ComboBox<String>,
    label_label: nwg::Label,
    label: nwg::TextInput,
    validation: nwg::Label,
    status: nwg::Label,
    elevate: nwg::Button,
    apply: nwg::Button,
    notice: nwg::Notice,
}

impl Controls {
    fn create(visible: bool) -> Result<Self, nwg::NwgError> {
        let mut c = Self::default();
        let mut flags = nwg::WindowFlags::WINDOW | nwg::WindowFlags::MINIMIZE_BOX;
        flags.set(nwg::WindowFlags::VISIBLE, visible);
        nwg::Window::builder()
            .flags(flags)
            .size((720, 627))
            .center(true)
            .title("USB Formatter")
            .build(&mut c.window)?;
        nwg::Font::builder()
            .family("Segoe UI")
            .size(19)
            .weight(600)
            .build(&mut c.heading_font)?;
        macro_rules! control {
            ($field:ident, $kind:ident, $x:expr, $y:expr, $w:expr, $h:expr) => {
                nwg::$kind::builder()
                    .parent(&c.window)
                    .position(($x, $y))
                    .size(($w, $h))
                    .build(&mut c.$field)?;
            };
        }
        control!(heading, Label, 24, 19, 378, 38);
        c.heading.set_font(Some(&c.heading_font));
        control!(language, ComboBox, 548, 24, 148, 125);
        c.language
            .set_collection(vec!["繁體中文".into(), "English".into()]);
        c.language.set_selection(Some(0));
        control!(device_label, Label, 24, 70, 410, 22);
        control!(devices, ComboBox, 24, 94, 520, 215);
        control!(refresh, Button, 556, 93, 140, 28);
        control!(device_detail, Label, 24, 129, 672, 25);
        control!(mode_label, Label, 24, 157, 440, 22);
        control!(mode, ComboBox, 24, 181, 360, 125);
        control!(target_label, Label, 24, 230, 540, 22);
        control!(targets, ComboBox, 24, 254, 672, 215);
        control!(single_hint, Label, 24, 353, 672, 68);
        control!(style_label, Label, 24, 230, 220, 22);
        control!(style, ComboBox, 24, 254, 142, 110);
        c.style.set_collection(vec!["MBR".into(), "GPT".into()]);
        c.style.set_selection(Some(0));
        control!(layout_label, Label, 24, 292, 672, 22);
        control!(layout, ListBox, 24, 316, 672, 100);
        control!(add, Button, 24, 420, 135, 30);
        control!(remove, Button, 167, 420, 135, 30);
        control!(up, Button, 310, 420, 135, 30);
        control!(down, Button, 453, 420, 135, 30);
        control!(size_label, Label, 24, 468, 264, 22);
        control!(size, TextInput, 24, 493, 256, 25);
        control!(fs_label, Label, 292, 468, 132, 22);
        control!(fs, ComboBox, 292, 493, 132, 139);
        c.fs.set_collection(Filesystem::ALL.map(|fs| fs.name().into()).to_vec());
        control!(label_label, Label, 436, 468, 260, 22);
        control!(label, TextInput, 436, 493, 260, 25);
        control!(validation, Label, 24, 529, 672, 35);
        control!(status, Label, 24, 572, 410, 47);
        control!(elevate, Button, 449, 575, 247, 36);
        control!(apply, Button, 504, 575, 192, 36);
        nwg::Notice::builder()
            .parent(&c.window)
            .build(&mut c.notice)?;
        Ok(c)
    }
}

struct App {
    c: Controls,
    language: Cell<Language>,
    disks: RefCell<Vec<Disk>>,
    rows: RefCell<Vec<Draft>>,
    existing: RefCell<Format>,
    active_row: Cell<Option<usize>>,
    admin: bool,
    rebuilding: Cell<bool>,
    updating: Cell<bool>,
    busy: Cell<bool>,
    sender: Sender<Message>,
    receiver: Receiver<Message>,
}

impl App {
    fn new(visible: bool) -> Result<Self, nwg::NwgError> {
        let (sender, receiver) = channel();
        Ok(Self {
            c: Controls::create(visible)?,
            language: Cell::default(),
            disks: RefCell::default(),
            rows: RefCell::new(vec![Draft::default()]),
            existing: RefCell::default(),
            active_row: Cell::new(Some(0)),
            admin: storage::is_admin(),
            rebuilding: Cell::new(false),
            updating: Cell::new(false),
            busy: Cell::new(false),
            sender,
            receiver,
        })
    }

    fn t(&self, zh: &'static str, en: &'static str) -> &'static str {
        self.language.get().text(zh, en)
    }

    fn title(&self) -> &'static str {
        self.t("USB 格式化工具", "USB Formatter")
    }

    fn style(&self) -> Style {
        if self.c.style.selection() == Some(1) {
            Style::Gpt
        } else {
            Style::Mbr
        }
    }

    fn disk(&self) -> Option<Disk> {
        self.disks
            .borrow()
            .get(self.c.devices.selection()?)
            .cloned()
    }

    fn target(&self, disk: &Disk) -> Option<ExistingPartition> {
        disk.partitions
            .iter()
            .filter(|part| part.data)
            .nth(self.c.targets.selection()?)
            .cloned()
    }

    fn disk_name(&self, d: &Disk) -> String {
        let number = self.t("磁碟", "Disk");
        let model = if d.model.is_empty() { "USB" } else { &d.model };
        format!(
            "{number} {}  |  {model}  |  {:.1} GiB",
            d.number,
            d.bytes as f64 / (1_u64 << 30) as f64
        )
    }

    fn partition_name(&self, p: &ExistingPartition) -> String {
        let number = self.t("分割區", "Partition");
        let letter = if p.letter.is_empty() {
            String::new()
        } else {
            format!("{}:  ", p.letter)
        };
        let fs = if p.fs.is_empty() { "RAW" } else { &p.fs };
        format!(
            "{number} {}  |  {letter}{fs}  |  {:.1} GiB  {}",
            p.number,
            p.bytes as f64 / (1_u64 << 30) as f64,
            p.label
        )
    }

    fn configure_language(&self) {
        self.updating.set(true);
        let selected = self.c.devices.selection();
        self.c.window.set_text(self.title());
        self.c.heading.set_text(self.title());
        self.c
            .device_label
            .set_text(self.t("USB 裝置", "USB device"));
        self.c.refresh.set_text(self.t("重新掃描", "Refresh"));
        self.c.mode_label.set_text(self.t("操作模式", "Operation"));
        self.c.mode.set_collection(vec![
            self.t("格式化現有分割區", "Format existing partition")
                .into(),
            self.t("重新分割整支 USB", "Rebuild the USB drive").into(),
        ]);
        self.c
            .mode
            .set_selection(Some(self.rebuilding.get() as usize));
        self.c
            .target_label
            .set_text(self.t("現有資料分割區", "Existing data partition"));
        self.c.single_hint.set_text(self.t(
            "快速格式化會清除所選分割區的資料。其他分割區會保留。",
            "Quick format erases data in the selected partition. Other partitions are preserved.",
        ));
        self.c
            .style_label
            .set_text(self.t("分割表", "Partition table"));
        self.c.layout_label.set_text(self.t(
            "新分割區配置 · 套用後會清除整支 USB",
            "New partition layout · Applying erases the entire USB drive",
        ));
        self.c.add.set_text(self.t("新增", "Add"));
        self.c.remove.set_text(self.t("移除", "Remove"));
        self.c.up.set_text(self.t("上移", "Move up"));
        self.c.down.set_text(self.t("下移", "Move down"));
        self.c.size_label.set_text(self.t(
            "大小 MiB（留空使用剩餘空間）",
            "Size in MiB (blank fills remaining)",
        ));
        self.c.fs_label.set_text(self.t("檔案系統", "Filesystem"));
        self.c
            .label_label
            .set_text(self.t("磁碟區標籤（選填）", "Volume label (optional)"));
        self.c
            .elevate
            .set_text(self.t("以系統管理員身分重新開啟", "Restart as administrator"));
        self.c.devices.set_collection(
            self.disks
                .borrow()
                .iter()
                .map(|d| self.disk_name(d))
                .collect(),
        );
        self.c.devices.set_selection(selected);
        self.updating.set(false);
        self.update_device(false);
        self.set_mode();
    }

    fn update_device(&self, reset_target: bool) {
        let selection = if reset_target {
            None
        } else {
            self.c.targets.selection()
        };
        let disk = self.disk();
        let targets = disk.as_ref().map(|d| {
            d.partitions
                .iter()
                .filter(|p| p.data)
                .map(|p| self.partition_name(p))
                .collect()
        });
        self.c.targets.set_collection(targets.unwrap_or_default());
        self.c.targets.set_selection(selection);
        let detail = match disk {
            Some(d) => format!(
                "{}  |  {} {}  |  {} {} B",
                d.style,
                d.partitions.len(),
                self.t("個分割區", "partitions"),
                self.t("邏輯磁區", "Logical sector"),
                d.sector
            ),
            None => String::new(),
        };
        self.c.device_detail.set_text(&detail);
        self.update_actions();
    }

    fn set_mode(&self) {
        let rebuild = self.rebuilding.get();
        self.c.target_label.set_visible(!rebuild);
        self.c.targets.set_visible(!rebuild);
        self.c.single_hint.set_visible(!rebuild);
        self.c.style_label.set_visible(rebuild);
        self.c.style.set_visible(rebuild);
        self.c.layout_label.set_visible(rebuild);
        self.c.layout.set_visible(rebuild);
        self.c.add.set_visible(rebuild);
        self.c.remove.set_visible(rebuild);
        self.c.up.set_visible(rebuild);
        self.c.down.set_visible(rebuild);
        self.c.size_label.set_visible(rebuild);
        self.c.size.set_visible(rebuild);
        let y = if rebuild { 468 } else { 310 };
        let x = if rebuild { 292 } else { 24 };
        self.c.fs_label.set_position(x, y);
        self.c.fs.set_position(x, y + 25);
        self.c.label_label.set_position(x + 144, y);
        self.c.label.set_position(x + 144, y + 25);
        self.c.apply.set_text(if rebuild {
            self.t("檢查並重建", "Review and rebuild")
        } else {
            self.t("檢查並格式化", "Review and format")
        });
        self.render_rows();
        self.load_editor();
    }

    fn render_rows(&self) {
        let rows = self.rows.borrow();
        let names = rows
            .iter()
            .enumerate()
            .map(|(index, row)| {
                let size = if row.size.trim().is_empty() {
                    self.t("剩餘空間", "Remaining space").into()
                } else {
                    format!("{} MiB", row.size.trim())
                };
                format!(
                    "{}  |  {}  |  {}  {}",
                    index + 1,
                    row.format.fs.name(),
                    size,
                    row.format.label
                )
            })
            .collect();
        self.c.layout.set_collection(names);
        self.c.layout.set_selection(self.active_row.get());
    }

    fn load_editor(&self) {
        self.updating.set(true);
        let row = if self.rebuilding.get() {
            self.active_row
                .get()
                .and_then(|index| self.rows.borrow().get(index).cloned())
                .unwrap_or_default()
        } else {
            Draft {
                size: String::new(),
                format: self.existing.borrow().clone(),
            }
        };
        self.c.size.set_text(&row.size);
        self.c.label.set_text(&row.format.label);
        self.c
            .fs
            .set_selection(Filesystem::ALL.iter().position(|fs| *fs == row.format.fs));
        self.updating.set(false);
        self.update_actions();
    }

    fn edit(&self) {
        let format = Format {
            fs: Filesystem::ALL[self.c.fs.selection().unwrap_or(0)],
            label: self.c.label.text(),
        };
        if self.rebuilding.get() {
            if let Some(row) = self.active_row.get() {
                self.rows.borrow_mut()[row] = Draft {
                    size: self.c.size.text(),
                    format,
                };
                self.render_rows();
            }
        } else {
            *self.existing.borrow_mut() = format;
        }
        self.update_actions();
    }

    fn change_rows(&self, handle: nwg::ControlHandle) {
        let mut rows = self.rows.borrow_mut();
        let mut selected = self.active_row.get();
        if handle == self.c.add.handle {
            let index = rows
                .iter()
                .position(|row| row.size.trim().is_empty())
                .unwrap_or(rows.len());
            let size = if rows.is_empty() {
                String::new()
            } else {
                "1024".into()
            };
            rows.insert(
                index,
                Draft {
                    size,
                    format: Format::default(),
                },
            );
            selected = Some(index);
        } else if let Some(index) = selected {
            if handle == self.c.remove.handle {
                rows.remove(index);
                selected = rows.len().checked_sub(1).map(|last| index.min(last));
            } else {
                let other = if handle == self.c.up.handle {
                    index.checked_sub(1)
                } else {
                    Some(index + 1)
                };
                if let Some(other) = other.filter(|other| *other < rows.len()) {
                    rows.swap(index, other);
                    selected = Some(other);
                }
            }
        }
        self.active_row.set(selected);
        drop(rows);
        self.render_rows();
        self.load_editor();
    }

    fn operation(&self) -> Result<Operation, &'static str> {
        let disk = self
            .disk()
            .ok_or_else(|| self.t("請選擇 USB 裝置。", "Select a USB device."))?;
        if self.rebuilding.get() {
            let style = self.style();
            let partitions = self
                .rows
                .borrow()
                .iter()
                .map(Draft::partition)
                .collect::<Result<Vec<_>, _>>()
                .map_err(|_| {
                    self.t(
                        "分割區大小請輸入整數 MiB。",
                        "Enter partition sizes as whole MiB.",
                    )
                })?;
            plan::validate_layout(&partitions, style, disk.bytes, disk.sector)
                .map_err(|reason| self.language.get().invalid(reason))?;
            Ok(Operation::Rebuild(disk, style, partitions))
        } else {
            let part = self.target(&disk).ok_or_else(|| {
                self.t(
                    "請選擇要格式化的分割區。",
                    "Select the partition to format.",
                )
            })?;
            let format = self.existing.borrow().clone();
            format
                .validate(part.bytes, disk.sector, part.offset)
                .map_err(|reason| self.language.get().invalid(reason))?;
            Ok(Operation::Format(disk, part, format))
        }
    }

    fn update_actions(&self) {
        let busy = self.busy.get();
        let rebuild = self.rebuilding.get();
        let active = self.active_row.get();
        let count = self.rows.borrow().len();
        let operation = self.operation();
        self.c.validation.set_text(if busy {
            ""
        } else {
            operation.as_ref().err().copied().unwrap_or("")
        });
        self.c.apply.set_visible(self.admin);
        self.c
            .apply
            .set_enabled(!busy && self.admin && operation.is_ok());
        self.c.elevate.set_visible(!self.admin);
        self.c.elevate.set_enabled(!busy);
        self.c.refresh.set_enabled(!busy);
        self.c.devices.set_enabled(!busy);
        self.c.language.set_enabled(!busy);
        self.c.mode.set_enabled(!busy);
        self.c.targets.set_enabled(!busy);
        self.c
            .fs
            .set_enabled(!busy && (!rebuild || active.is_some()));
        self.c
            .label
            .set_enabled(!busy && (!rebuild || active.is_some()));
        self.c.size.set_enabled(!busy && active.is_some());
        self.c.style.set_enabled(!busy);
        self.c.layout.set_enabled(!busy);
        self.c
            .add
            .set_enabled(!busy && count < self.style().max_partitions());
        self.c.remove.set_enabled(!busy && active.is_some());
        self.c
            .up
            .set_enabled(!busy && active.is_some_and(|i| i > 0));
        self.c
            .down
            .set_enabled(!busy && active.is_some_and(|i| i + 1 < count));
    }

    fn set_busy(&self, busy: bool, message: &str) {
        self.busy.set(busy);
        self.c.status.set_text(message);
        self.update_actions();
    }

    fn scan(&self) {
        self.set_busy(true, self.t("正在讀取 USB 裝置…", "Reading USB devices…"));
        let sender = self.sender.clone();
        let notify = self.c.notice.sender();
        std::thread::spawn(move || {
            let _ = sender.send(Message::Disks(storage::list()));
            notify.notice();
        });
    }

    fn replace_disks(&self, disks: Vec<Disk>) {
        let prior = self.disk();
        let selected = prior.and_then(|old| {
            disks.iter().position(|disk| {
                disk.path == old.path
                    && disk.id == old.id
                    && disk.serial == old.serial
                    && disk.layout == old.layout
            })
        });
        self.c
            .devices
            .set_collection(disks.iter().map(|d| self.disk_name(d)).collect());
        *self.disks.borrow_mut() = disks;
        self.c.devices.set_selection(selected);
        self.update_device(true);
    }

    fn idle_status(&self) -> &'static str {
        if !self.admin {
            self.t(
                "寫入 USB 需要系統管理員權限。",
                "Administrator access is required to write to USB.",
            )
        } else if self.disks.borrow().is_empty() {
            self.t(
                "插入 USB 裝置後重新掃描。",
                "Connect a USB device and select Refresh.",
            )
        } else {
            ""
        }
    }

    fn confirm(&self, message: &str) -> bool {
        let wide = |text: &str| text.encode_utf16().chain([0]).collect::<Vec<_>>();
        let title = wide(self.title());
        let content = wide(message);
        let window = self.c.window.handle.hwnd().expect("created window");
        // The message and caption are terminated UTF-16 and live through the modal call.
        let choice = unsafe {
            MessageBoxW(
                window.cast(),
                content.as_ptr(),
                title.as_ptr(),
                MB_YESNO | MB_ICONWARNING | MB_DEFBUTTON2,
            )
        };
        choice == IDYES
    }

    fn apply(&self) {
        let Ok(operation) = self.operation() else {
            return;
        };
        let description = match &operation {
            Operation::Format(disk, part, format) => format!(
                "{}\r\n{}\r\n{} {}\r\n\r\n{}",
                self.disk_name(disk),
                self.partition_name(part),
                self.t("新格式", "New format"),
                format.fs.name(),
                self.t(
                    "所選分割區內的資料會被清除。確定要格式化？",
                    "All data in the selected partition will be erased. Format this partition?"
                ),
            ),
            Operation::Rebuild(disk, style, rows) => format!(
                "{}\r\n{}  |  {} {}\r\n\r\n{}",
                self.disk_name(disk),
                style.name(),
                rows.len(),
                self.t("個新分割區", "new partitions"),
                self.t(
                    "整支 USB 的分割區與資料都會被清除。確定要重建？",
                    "All partitions and data on this USB drive will be erased. Rebuild this drive?"
                ),
            ),
        };
        if !self.confirm(&description) {
            return;
        }
        self.set_busy(
            true,
            self.t("正在確認目標 USB…", "Verifying the USB target…"),
        );
        let sender = self.sender.clone();
        let notify = self.c.notice.sender();
        std::thread::spawn(move || {
            let result = storage::execute(operation, |step, total| {
                let _ = sender.send(Message::Progress(step, total));
                notify.notice();
            });
            let _ = sender.send(Message::Finished(result, storage::list()));
            notify.notice();
        });
    }

    fn read_messages(&self) {
        while let Ok(message) = self.receiver.try_recv() {
            match message {
                Message::Disks(Ok(disks)) => {
                    self.replace_disks(disks);
                    self.set_busy(false, self.idle_status());
                }
                Message::Disks(Err(error)) => {
                    self.replace_disks(Vec::new());
                    let status = if self.admin {
                        format!(
                            "{} {error}",
                            self.t("無法讀取裝置。", "Could not read USB devices.")
                        )
                    } else {
                        self.idle_status().into()
                    };
                    self.set_busy(false, &status);
                }
                Message::Progress(step, total) => {
                    let text = if step == 0 {
                        self.t("正在建立分割表…", "Creating the partition layout…")
                            .into()
                    } else {
                        format!(
                            "{} {step}/{total}",
                            self.t("正在格式化分割區", "Formatting partition")
                        )
                    };
                    self.c.status.set_text(&text);
                }
                Message::Finished(result, scan) => {
                    self.replace_disks(scan.unwrap_or_default());
                    match result {
                        Ok(()) => self.set_busy(false, self.t("操作完成。", "Operation complete.")),
                        Err(error) => {
                            self.set_busy(
                                false,
                                self.t("操作未完成。", "Operation did not complete."),
                            );
                            let body = format!(
                                "{}\r\n\r\n{error}",
                                self.t(
                                    "裝置可能已部分變更。請檢查目前配置。",
                                    "The device may have changed. Check its current layout.",
                                )
                            );
                            nwg::error_message(self.title(), &body);
                        }
                    }
                }
            }
        }
    }

    fn event(&self, event: nwg::Event, data: nwg::EventData, handle: nwg::ControlHandle) {
        use nwg::Event::*;
        if event == OnWindowClose && handle == self.c.window.handle {
            if self.busy.get() {
                if let nwg::EventData::OnWindowClose(close) = data {
                    close.close(false);
                }
            } else {
                nwg::stop_thread_dispatch();
            }
            return;
        }
        if event == OnNotice && handle == self.c.notice.handle {
            self.read_messages();
        }
        if self.busy.get() || self.updating.get() {
            return;
        }
        match event {
            OnComboxBoxSelection if handle == self.c.language.handle => {
                self.language
                    .set(if self.c.language.selection() == Some(1) {
                        Language::English
                    } else {
                        Language::Chinese
                    });
                self.configure_language();
                self.c.status.set_text(self.idle_status());
            }
            OnComboxBoxSelection if handle == self.c.devices.handle => self.update_device(true),
            OnComboxBoxSelection if handle == self.c.mode.handle => {
                self.rebuilding.set(self.c.mode.selection() == Some(1));
                self.set_mode();
            }
            OnComboxBoxSelection if handle == self.c.fs.handle => self.edit(),
            OnComboxBoxSelection => self.update_actions(),
            OnListBoxSelect if handle == self.c.layout.handle => {
                self.active_row.set(self.c.layout.selection());
                self.load_editor();
            }
            OnTextInput if handle == self.c.size.handle || handle == self.c.label.handle => {
                self.edit()
            }
            OnButtonClick if handle == self.c.refresh.handle => self.scan(),
            OnButtonClick if handle == self.c.apply.handle && self.admin => self.apply(),
            OnButtonClick if handle == self.c.elevate.handle && !self.admin => {
                match storage::elevate() {
                    Ok(()) => nwg::stop_thread_dispatch(),
                    Err(error) => {
                        let text = format!(
                            "{}\r\n{error}",
                            self.t(
                                "無法取得系統管理員權限。",
                                "Could not obtain administrator access."
                            )
                        );
                        nwg::error_message(self.title(), &text);
                    }
                }
            }
            OnButtonClick
                if self.rebuilding.get()
                    && [
                        self.c.add.handle,
                        self.c.remove.handle,
                        self.c.up.handle,
                        self.c.down.handle,
                    ]
                    .contains(&handle) =>
            {
                self.change_rows(handle);
            }
            _ => {}
        }
    }
}

pub fn run() -> Result<(), nwg::NwgError> {
    nwg::init()?;
    nwg::Font::set_global_family("Segoe UI")?;
    let app = Rc::new(App::new(true)?);
    app.configure_language();
    let weak = Rc::downgrade(&app);
    let handler = nwg::full_bind_event_handler(&app.c.window.handle, move |event, data, handle| {
        if let Some(app) = weak.upgrade() {
            app.event(event, data, handle);
        }
    });
    app.scan();
    nwg::dispatch_thread_events();
    nwg::unbind_event_handler(&handler);
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn native_controls_switch_language_and_edit_the_layout() {
        nwg::init().unwrap();
        let app = App::new(false).unwrap();
        app.configure_language();
        assert_eq!(app.c.heading.text(), "USB 格式化工具");
        app.c.language.set_selection(Some(1));
        app.event(
            nwg::Event::OnComboxBoxSelection,
            nwg::EventData::NoData,
            app.c.language.handle,
        );
        assert_eq!(app.c.heading.text(), "USB Formatter");
        assert_eq!(app.c.apply.text(), "Review and format");
        app.c.mode.set_selection(Some(1));
        app.event(
            nwg::Event::OnComboxBoxSelection,
            nwg::EventData::NoData,
            app.c.mode.handle,
        );
        assert_eq!(app.c.apply.text(), "Review and rebuild");
        app.change_rows(app.c.add.handle);
        app.c.size.set_text("65536");
        app.c.fs.set_selection(Some(1));
        app.edit();
        {
            let rows = app.rows.borrow();
            assert_eq!(rows.len(), 2);
            assert_eq!(rows[0].partition().unwrap().size_mib, Some(65536));
            assert_eq!(rows[0].format.fs, Filesystem::Exfat);
            assert_eq!(rows[1].partition().unwrap().size_mib, None);
        }
        app.change_rows(app.c.remove.handle);
        assert_eq!(app.rows.borrow().len(), 1);
        app.c.language.set_selection(Some(0));
        app.event(
            nwg::Event::OnComboxBoxSelection,
            nwg::EventData::NoData,
            app.c.language.handle,
        );
        assert_eq!(app.c.heading.text(), "USB 格式化工具");
        assert_eq!(app.c.apply.text(), "檢查並重建");
    }
}
