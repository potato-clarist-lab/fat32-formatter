use crate::{
    plan::{self, Filesystem, Format, Partition, Style},
    storage::{self, Disk, ExistingPartition, Operation},
    strings::Language,
};
use slint::{CloseRequestResponse, ComponentHandle, ModelRc, SharedString, VecModel};
use std::cell::RefCell;
use std::io;
use std::rc::Rc;
use std::sync::mpsc::{Receiver, Sender, channel};
use windows_sys::Win32::UI::WindowsAndMessaging::{MB_ICONERROR, MB_OK, MessageBoxW};

slint::include_modules!();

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

/// Runs storage work off the UI thread and wakes the window when a message is ready.
#[derive(Clone)]
struct Worker {
    sender: Sender<Message>,
    window: slint::Weak<AppWindow>,
}

impl Worker {
    fn spawn(&self, job: impl FnOnce(&dyn Fn(Message)) + Send + 'static) {
        let worker = self.clone();
        std::thread::spawn(move || {
            let send = |message| {
                let _ = worker.sender.send(message);
                let _ = worker.window.upgrade_in_event_loop(|ui| ui.invoke_poll());
            };
            job(&send);
        });
    }
}

/// Everything the window shows, kept apart from the widgets so it can be tested.
struct State {
    language: Language,
    disks: Vec<Disk>,
    device: Option<usize>,
    target: Option<usize>,
    rebuilding: bool,
    existing: Format,
    style: Style,
    rows: Vec<Draft>,
    active_row: Option<usize>,
    admin: bool,
    busy: bool,
    status: String,
    progress: f32,
    pending: Option<Operation>,
    error: String,
    worker: Option<Worker>,
}

impl State {
    fn new(admin: bool) -> Self {
        Self {
            language: Language::default(),
            disks: Vec::new(),
            device: None,
            target: None,
            rebuilding: false,
            existing: Format::default(),
            style: Style::default(),
            rows: vec![Draft::default()],
            active_row: Some(0),
            admin,
            busy: false,
            status: String::new(),
            progress: -1.0,
            pending: None,
            error: String::new(),
            worker: None,
        }
    }

    fn t(&self, zh: &'static str, en: &'static str) -> &'static str {
        self.language.text(zh, en)
    }

    fn disk(&self) -> Option<&Disk> {
        self.disks.get(self.device?)
    }

    fn data_partitions(disk: &Disk) -> impl Iterator<Item = &ExistingPartition> {
        disk.partitions.iter().filter(|part| part.data)
    }

    fn target_partition<'a>(&self, disk: &'a Disk) -> Option<&'a ExistingPartition> {
        Self::data_partitions(disk).nth(self.target?)
    }

    fn disk_name(&self, d: &Disk) -> String {
        let number = self.t("磁碟", "Disk");
        let model = if d.model.is_empty() { "USB" } else { &d.model };
        format!(
            "{model}  ·  {:.1} GiB  ·  {number} {}",
            d.bytes as f64 / (1_u64 << 30) as f64,
            d.number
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
        let label = if p.label.is_empty() {
            String::new()
        } else {
            format!("  ·  {}", p.label)
        };
        format!(
            "{letter}{fs}  ·  {:.1} GiB{label}  ·  {number} {}",
            p.bytes as f64 / (1_u64 << 30) as f64,
            p.number
        )
    }

    fn device_detail(&self) -> String {
        if let Some(d) = self.disk() {
            return format!(
                "{} {}  ·  {} {}  ·  {} {} B",
                self.t("分割表", "Partition table"),
                d.style,
                d.partitions.len(),
                self.t("個分割區", "partitions"),
                self.t("磁區大小", "Sector size"),
                d.sector
            );
        }
        if self.busy {
            return String::new();
        }
        match self.disks.len() {
            0 => self
                .t(
                    "未偵測到 USB 裝置。插入後按「重新掃描」。",
                    "No USB device found. Connect one and select Refresh.",
                )
                .into(),
            count => format!(
                "{} {count} {}",
                self.t("找到", "Found"),
                self.t(
                    "個 USB 裝置，請從清單中選擇。",
                    "USB device(s). Pick one from the list."
                )
            ),
        }
    }

    fn style_hint(&self) -> &'static str {
        match self.style {
            Style::Mbr => self.t(
                "最多 4 個分割區，幾乎所有裝置都能讀取。",
                "Up to 4 partitions. Works with almost every device.",
            ),
            Style::Gpt => self.t(
                "最多 127 個分割區，適合 2 TiB 以上的裝置。",
                "Up to 127 partitions. Needed above 2 TiB.",
            ),
        }
    }

    fn operation(&self) -> Result<Operation, &'static str> {
        let disk = self
            .disk()
            .cloned()
            .ok_or_else(|| self.t("請選擇 USB 裝置。", "Select a USB device."))?;
        if self.rebuilding {
            let partitions = self
                .rows
                .iter()
                .map(Draft::partition)
                .collect::<Result<Vec<_>, _>>()
                .map_err(|_| {
                    self.t(
                        "分割區大小請輸入整數 MiB。",
                        "Enter partition sizes as whole MiB.",
                    )
                })?;
            plan::validate_layout(&partitions, self.style, disk.bytes, disk.sector)
                .map_err(|reason| self.language.invalid(reason))?;
            Ok(Operation::Rebuild(disk, self.style, partitions))
        } else {
            let part = self.target_partition(&disk).cloned().ok_or_else(|| {
                self.t(
                    "請選擇要格式化的分割區。",
                    "Select the partition to format.",
                )
            })?;
            let format = self.existing.clone();
            format
                .validate(part.bytes, disk.sector, part.offset)
                .map_err(|reason| self.language.invalid(reason))?;
            Ok(Operation::Format(disk, part, format))
        }
    }

    fn idle_status(&self) -> &'static str {
        if self.admin {
            ""
        } else {
            self.t(
                "寫入 USB 需要系統管理員權限。",
                "Administrator access is required to write to USB.",
            )
        }
    }

    fn set_busy(&mut self, busy: bool, status: &str) {
        self.busy = busy;
        self.status = status.into();
        self.progress = -1.0;
    }

    fn select_device(&mut self, index: Option<usize>) {
        self.device = index.filter(|index| *index < self.disks.len());
        self.target = None;
    }

    fn replace_disks(&mut self, disks: Vec<Disk>) {
        let prior = self.disk().cloned();
        // Keep the selection only when it is still the very same device and layout.
        let selected = prior.and_then(|old| {
            disks.iter().position(|disk| {
                disk.path == old.path
                    && disk.id == old.id
                    && disk.serial == old.serial
                    && disk.layout == old.layout
            })
        });
        self.disks = disks;
        self.select_device(selected);
    }

    fn edit_format(&mut self, fs: usize, label: String) {
        self.existing = Format {
            fs: Filesystem::ALL[fs.min(Filesystem::ALL.len() - 1)],
            label,
        };
    }

    fn edit_row(&mut self, size: String, fs: usize, label: String) {
        if let Some(row) = self.active_row.and_then(|index| self.rows.get_mut(index)) {
            *row = Draft {
                size,
                format: Format {
                    fs: Filesystem::ALL[fs.min(Filesystem::ALL.len() - 1)],
                    label,
                },
            };
        }
    }

    fn add_row(&mut self) {
        // New rows go before the row that fills the remaining space.
        let index = self
            .rows
            .iter()
            .position(|row| row.size.trim().is_empty())
            .unwrap_or(self.rows.len());
        let size = if self.rows.is_empty() {
            String::new()
        } else {
            "1024".into()
        };
        self.rows.insert(
            index,
            Draft {
                size,
                format: Format::default(),
            },
        );
        self.active_row = Some(index);
    }

    fn remove_row(&mut self) {
        if let Some(index) = self.active_row.filter(|index| *index < self.rows.len()) {
            self.rows.remove(index);
            self.active_row = self.rows.len().checked_sub(1).map(|last| index.min(last));
        }
    }

    fn move_row(&mut self, delta: isize) {
        let Some(index) = self.active_row else {
            return;
        };
        let Some(other) = index.checked_add_signed(delta) else {
            return;
        };
        if other < self.rows.len() {
            self.rows.swap(index, other);
            self.active_row = Some(other);
        }
    }

    fn row_view(&self, row: &Draft) -> PartitionRow {
        let size = row.size.trim();
        PartitionRow {
            fs: row.format.fs.name().into(),
            size: if size.is_empty() {
                self.t("剩餘空間", "Remaining space").into()
            } else {
                format!("{size} MiB").into()
            },
            label: row.format.label.clone().into(),
        }
    }

    fn confirm_details(&self) -> String {
        match &self.pending {
            Some(Operation::Format(disk, part, format)) => format!(
                "{}\n{}\n{} → {}",
                self.disk_name(disk),
                self.partition_name(part),
                self.t("新格式", "New format"),
                format.fs.name(),
            ),
            Some(Operation::Rebuild(disk, style, rows)) => format!(
                "{}\n{} {}  ·  {} {}",
                self.disk_name(disk),
                self.t("分割表", "Partition table"),
                style.name(),
                rows.len(),
                self.t("個新分割區", "new partitions"),
            ),
            None => String::new(),
        }
    }

    fn scan(&mut self) {
        self.set_busy(true, self.t("正在讀取 USB 裝置…", "Reading USB devices…"));
        if let Some(worker) = &self.worker {
            worker.spawn(|send| send(Message::Disks(storage::list())));
        }
    }

    fn request_apply(&mut self) {
        if let Ok(operation) = self.operation() {
            self.pending = Some(operation);
        }
    }

    fn start_pending(&mut self) {
        let Some(operation) = self.pending.take() else {
            return;
        };
        self.set_busy(
            true,
            self.t("正在確認目標 USB…", "Verifying the USB target…"),
        );
        if let Some(worker) = &self.worker {
            worker.spawn(move |send| {
                let result = storage::execute(operation, |step, total| {
                    send(Message::Progress(step, total));
                });
                send(Message::Finished(result, storage::list()));
            });
        }
    }

    fn receive(&mut self, message: Message) {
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
                if step == 0 {
                    self.status = self
                        .t("正在建立分割表…", "Creating the partition layout…")
                        .into();
                    self.progress = -1.0;
                } else {
                    self.status = format!(
                        "{} {step}/{total}",
                        self.t("正在格式化分割區", "Formatting partition")
                    );
                    self.progress = step as f32 / total.max(1) as f32;
                }
            }
            Message::Finished(result, scan) => {
                self.replace_disks(scan.unwrap_or_default());
                match result {
                    Ok(()) => self.set_busy(false, self.t("完成！", "Done!")),
                    Err(error) => {
                        self.set_busy(false, self.t("操作未完成。", "Operation did not complete."));
                        self.error = format!(
                            "{}\n\n{error}",
                            self.t(
                                "裝置可能已部分變更。請檢查目前配置。",
                                "The device may have changed. Check its current layout.",
                            )
                        );
                    }
                }
            }
        }
    }

    /// Pushes everything except the editor fields to the window.
    fn render(&self, ui: &AppWindow) {
        let index = |value: Option<usize>| value.map_or(-1, |value| value as i32);
        // Pickers start with a placeholder so nothing destructive is preselected.
        let picker = |placeholder: &str, items: Vec<String>| {
            ModelRc::new(VecModel::from(
                std::iter::once(placeholder.to_owned())
                    .chain(items)
                    .map(SharedString::from)
                    .collect::<Vec<_>>(),
            ))
        };
        let picked = |value: Option<usize>| value.map_or(0, |value| value as i32 + 1);
        ui.global::<Tr>()
            .set_english(matches!(self.language, Language::English));
        ui.set_devices(picker(
            self.t("選擇裝置…", "Choose a device…"),
            self.disks.iter().map(|d| self.disk_name(d)).collect(),
        ));
        ui.set_device_index(picked(self.device));
        ui.set_device_detail(self.device_detail().into());
        ui.set_mode(self.rebuilding as i32);
        ui.set_targets(picker(
            self.t("選擇分割區…", "Choose a partition…"),
            self.disk().map_or_else(Vec::new, |d| {
                Self::data_partitions(d)
                    .map(|p| self.partition_name(p))
                    .collect()
            }),
        ));
        ui.set_target_index(picked(self.target));
        ui.set_style_index(matches!(self.style, Style::Gpt) as i32);
        ui.set_style_hint(self.style_hint().into());
        ui.set_rows(ModelRc::new(VecModel::from(
            self.rows
                .iter()
                .map(|row| self.row_view(row))
                .collect::<Vec<_>>(),
        )));
        ui.set_row_index(index(self.active_row));
        let count = self.rows.len();
        ui.set_can_add(count < self.style.max_partitions());
        ui.set_can_remove(self.active_row.is_some());
        ui.set_can_move_up(self.active_row.is_some_and(|row| row > 0));
        ui.set_can_move_down(self.active_row.is_some_and(|row| row + 1 < count));
        ui.set_admin(self.admin);
        ui.set_busy(self.busy);
        ui.set_status(self.status.clone().into());
        ui.set_progress(self.progress);
        let operation = self.operation();
        ui.set_problem(operation.as_ref().err().copied().unwrap_or("").into());
        ui.set_can_apply(self.admin && operation.is_ok());
        ui.set_confirming(self.pending.is_some());
        ui.set_confirm_details(self.confirm_details().into());
        ui.set_error_text(self.error.clone().into());
    }

    /// Loads the filesystem, label and size fields from the current mode and row.
    fn load_editor(&self, ui: &AppWindow) {
        let row = if self.rebuilding {
            self.active_row
                .and_then(|index| self.rows.get(index).cloned())
                .unwrap_or_default()
        } else {
            Draft {
                size: String::new(),
                format: self.existing.clone(),
            }
        };
        let fs = Filesystem::ALL
            .iter()
            .position(|fs| *fs == row.format.fs)
            .unwrap_or(0);
        ui.set_fs_index(fs as i32);
        ui.set_volume_label(row.format.label.into());
        ui.set_row_size(row.size.into());
    }
}

fn selection(value: i32) -> Option<usize> {
    usize::try_from(value).ok()
}

/// Maps a picker index back past its placeholder entry.
fn picked(value: i32) -> Option<usize> {
    selection(value - 1)
}

/// Wraps a window callback so it updates the state and then redraws the window.
fn handler<A>(
    ui: &AppWindow,
    state: &Rc<RefCell<State>>,
    action: impl Fn(&mut State, &AppWindow, A) + 'static,
) -> impl Fn(A) + 'static {
    let window = ui.as_weak();
    let state = state.clone();
    move |argument| {
        let Some(ui) = window.upgrade() else {
            return;
        };
        let mut state = state.borrow_mut();
        action(&mut state, &ui, argument);
        state.render(&ui);
    }
}

fn bind(ui: &AppWindow, state: &Rc<RefCell<State>>, receiver: Receiver<Message>) {
    let on = |action: fn(&mut State, &AppWindow, i32)| handler(ui, state, action);
    let on0 = |action: fn(&mut State, &AppWindow)| {
        let call = handler(ui, state, move |state, ui, ()| action(state, ui));
        move || call(())
    };
    ui.on_language_changed(on(|state, _, index| {
        state.language = if index == 1 {
            Language::English
        } else {
            Language::Chinese
        };
        if !state.busy {
            state.status = state.idle_status().into();
        }
    }));
    ui.on_refresh(on0(|state, _| state.scan()));
    ui.on_device_selected(on(|state, _, index| state.select_device(picked(index))));
    ui.on_mode_selected(on(|state, ui, mode| {
        state.rebuilding = mode == 1;
        state.load_editor(ui);
    }));
    ui.on_target_selected(on(|state, _, index| state.target = picked(index)));
    ui.on_format_edited(on0(|state, ui| {
        state.edit_format(
            selection(ui.get_fs_index()).unwrap_or(0),
            ui.get_volume_label().into(),
        )
    }));
    ui.on_style_selected(on(|state, _, index| {
        state.style = if index == 1 { Style::Gpt } else { Style::Mbr };
    }));
    ui.on_row_selected(on(|state, ui, index| {
        state.active_row = selection(index).filter(|index| *index < state.rows.len());
        state.load_editor(ui);
    }));
    ui.on_row_edited(on0(|state, ui| {
        state.edit_row(
            ui.get_row_size().into(),
            selection(ui.get_fs_index()).unwrap_or(0),
            ui.get_volume_label().into(),
        )
    }));
    ui.on_add_row(on0(|state, ui| {
        state.add_row();
        state.load_editor(ui);
    }));
    ui.on_remove_row(on0(|state, ui| {
        state.remove_row();
        state.load_editor(ui);
    }));
    ui.on_move_row(on(|state, _, delta| state.move_row(delta as isize)));
    ui.on_apply(on0(|state, _| {
        if state.admin && !state.busy {
            state.request_apply();
        }
    }));
    ui.on_confirm_accepted(on0(|state, _| state.start_pending()));
    ui.on_confirm_cancelled(on0(|state, _| state.pending = None));
    ui.on_error_dismissed(on0(|state, _| state.error.clear()));
    ui.on_elevate(on0(|state, _| match storage::elevate() {
        Ok(()) => {
            let _ = slint::quit_event_loop();
        }
        Err(error) => {
            state.error = format!(
                "{}\n{error}",
                state.t(
                    "無法取得系統管理員權限。",
                    "Could not obtain administrator access."
                )
            );
        }
    }));
    let poll = handler(ui, state, move |state, _, ()| {
        while let Ok(message) = receiver.try_recv() {
            state.receive(message);
        }
    });
    ui.on_poll(move || poll(()));
    let state = state.clone();
    ui.window().on_close_requested(move || {
        if state.borrow().busy {
            CloseRequestResponse::KeepWindowShown
        } else {
            CloseRequestResponse::HideWindow
        }
    });
}

pub fn run() -> Result<(), slint::PlatformError> {
    let ui = AppWindow::new()?;
    let (sender, receiver) = channel();
    let mut initial = State::new(storage::is_admin());
    initial.worker = Some(Worker {
        sender,
        window: ui.as_weak(),
    });
    let state = Rc::new(RefCell::new(initial));
    bind(&ui, &state, receiver);
    {
        let mut state = state.borrow_mut();
        state.scan();
        state.load_editor(&ui);
        state.render(&ui);
    }
    ui.run()
}

pub fn show_error(title: &str, message: &str) {
    let wide = |text: &str| text.encode_utf16().chain([0]).collect::<Vec<_>>();
    let (title, message) = (wide(title), wide(message));
    // Both strings are terminated UTF-16 and outlive the modal call.
    unsafe {
        MessageBoxW(
            std::ptr::null_mut(),
            message.as_ptr(),
            title.as_ptr(),
            MB_OK | MB_ICONERROR,
        )
    };
}

#[cfg(test)]
mod tests {
    use super::*;

    fn disk() -> Disk {
        Disk {
            path: "disk-path".into(),
            id: "id".into(),
            serial: "serial".into(),
            model: "Test USB".into(),
            number: 3,
            bytes: 64 << 30,
            sector: 512,
            style: "MBR".into(),
            layout: "layout".into(),
            partitions: vec![ExistingPartition {
                token: "token".into(),
                number: 1,
                offset: 1 << 20,
                bytes: (64 << 30) - (2 << 20),
                letter: "E".into(),
                fs: "FAT32".into(),
                label: "OLD".into(),
                data: true,
            }],
        }
    }

    #[test]
    fn state_switches_language_and_edits_the_layout() {
        let mut state = State::new(true);
        assert_eq!(state.row_view(&state.rows[0]).size, "剩餘空間");
        assert_eq!(state.operation().err(), Some("請選擇 USB 裝置。"));
        state.language = Language::English;
        assert_eq!(state.row_view(&state.rows[0]).size, "Remaining space");
        assert_eq!(
            state.device_detail(),
            "No USB device found. Connect one and select Refresh."
        );

        state.rebuilding = true;
        state.add_row();
        state.edit_row("65536".into(), 1, String::new());
        assert_eq!(state.rows.len(), 2);
        assert_eq!(state.rows[0].partition().unwrap().size_mib, Some(65536));
        assert_eq!(state.rows[0].format.fs, Filesystem::Exfat);
        assert_eq!(state.rows[1].partition().unwrap().size_mib, None);
        state.move_row(1);
        assert_eq!(state.active_row, Some(1));
        assert_eq!(state.rows[1].format.fs, Filesystem::Exfat);
        state.move_row(1);
        assert_eq!(state.active_row, Some(1));
        state.remove_row();
        assert_eq!(state.rows.len(), 1);
        assert_eq!(state.active_row, Some(0));
    }

    #[test]
    fn state_builds_operations_only_for_a_selected_target() {
        let mut state = State::new(true);
        state.replace_disks(vec![disk()]);
        assert_eq!(state.device, None);
        assert!(state.device_detail().contains('1'));
        state.select_device(Some(0));
        assert_eq!(state.operation().err(), Some("請選擇要格式化的分割區。"));
        state.target = Some(0);
        state.request_apply();
        assert!(matches!(state.pending, Some(Operation::Format(..))));
        assert!(state.confirm_details().contains("FAT32"));
        state.pending = None;

        state.rebuilding = true;
        state.style = Style::Gpt;
        state.request_apply();
        assert!(matches!(
            state.pending,
            Some(Operation::Rebuild(_, Style::Gpt, _))
        ));

        // A rescan that changes the device's layout drops the selection.
        let mut changed = disk();
        changed.layout = "other".into();
        state.replace_disks(vec![changed]);
        assert_eq!(state.device, None);
    }
}
