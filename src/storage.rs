use crate::{
    fat32::Geometry,
    plan::{self, Filesystem, Format, Partition, Style},
    volume::VerifiedVolume,
};
use base64::{Engine, engine::general_purpose::STANDARD};
use serde::{Deserialize, Serialize, de::DeserializeOwned};
use serde_json::{Value, json};
use std::ffi::{OsStr, OsString};
use std::io::{self, BufRead, BufReader, Write};
use std::os::windows::{
    ffi::{OsStrExt, OsStringExt},
    process::CommandExt,
};
use std::path::PathBuf;
use std::process::{Child, ChildStdin, ChildStdout, Command, Stdio};
use std::ptr::null;
use std::sync::Mutex;
use windows_sys::Win32::{
    System::SystemInformation::GetSystemDirectoryW,
    UI::{
        Shell::{IsUserAnAdmin, ShellExecuteW},
        WindowsAndMessaging::SW_SHOWNORMAL,
    },
};

#[derive(Clone, Debug, Deserialize, Serialize)]
pub struct Disk {
    pub path: String,
    pub id: String,
    pub serial: String,
    pub model: String,
    pub number: u32,
    pub bytes: u64,
    pub sector: u32,
    pub style: String,
    pub layout: String,
    pub partitions: Vec<ExistingPartition>,
}

#[derive(Clone, Debug, Deserialize, Serialize)]
pub struct ExistingPartition {
    pub token: String,
    pub number: u32,
    pub offset: u64,
    pub bytes: u64,
    pub letter: String,
    pub fs: String,
    pub label: String,
    pub data: bool,
}

#[derive(Clone)]
pub enum Operation {
    Format(Disk, ExistingPartition, Format),
    Rebuild(Disk, Style, Vec<Partition>),
}

pub fn is_admin() -> bool {
    // Queries the current process token without changing it.
    unsafe { IsUserAnAdmin() != 0 }
}

pub fn elevate() -> io::Result<()> {
    let wide = |value: &OsStr| value.encode_wide().chain([0]).collect::<Vec<_>>();
    let path = wide(std::env::current_exe()?.as_os_str());
    let verb = wide(OsStr::new("runas"));
    // The UTF-16 paths are terminated and held until the shell returns.
    let result = unsafe {
        ShellExecuteW(
            std::ptr::null_mut(),
            verb.as_ptr(),
            path.as_ptr(),
            null(),
            null(),
            SW_SHOWNORMAL,
        )
    } as isize;
    if result > 32 {
        Ok(())
    } else {
        Err(io::Error::other(format!(
            "Elevation did not start (Windows shell code {result})"
        )))
    }
}

fn system_directory() -> io::Result<PathBuf> {
    let mut result = [0; 32768];
    // The system directory API receives the declared capacity of the output buffer.
    let size = unsafe { GetSystemDirectoryW(result.as_mut_ptr(), result.len() as u32) } as usize;
    if size == 0 || size >= result.len() {
        return Err(io::Error::other(
            "Cannot locate the Windows system directory",
        ));
    }
    Ok(PathBuf::from(OsString::from_wide(&result[..size])))
}

/// Prefix of the reply line; anything else a cmdlet prints is skipped.
const REPLY_MARKER: &str = "@@usb-formatter@@ ";

/// A Windows PowerShell process running `storage.ps1`, kept open between requests.
struct Session {
    child: Child,
    input: ChildStdin,
    output: BufReader<ChildStdout>,
}

impl Session {
    fn start() -> io::Result<Self> {
        let script = include_str!("storage.ps1");
        let utf16: Vec<u8> = script.encode_utf16().flat_map(u16::to_le_bytes).collect();
        let sys = system_directory()?;
        let mut child = Command::new(sys.join("WindowsPowerShell/v1.0/powershell.exe"))
            .current_dir(sys)
            .args([
                "-NoLogo",
                "-NoProfile",
                "-NonInteractive",
                "-EncodedCommand",
            ])
            .arg(STANDARD.encode(utf16))
            .creation_flags(0x0800_0000) // CREATE_NO_WINDOW
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .spawn()?;
        let input = child.stdin.take().expect("piped child stdin");
        let output = BufReader::new(child.stdout.take().expect("piped child stdout"));
        Ok(Self {
            child,
            input,
            output,
        })
    }

    fn write(&mut self, payload: &str) -> io::Result<()> {
        writeln!(self.input, "{payload}")?;
        self.input.flush()
    }

    fn read(&mut self) -> io::Result<Reply> {
        let mut line = String::new();
        loop {
            line.clear();
            if self.output.read_line(&mut line)? == 0 {
                return Err(io::Error::new(
                    io::ErrorKind::UnexpectedEof,
                    "Windows Storage stopped responding",
                ));
            }
            if let Some(reply) = line.trim_end().strip_prefix(REPLY_MARKER) {
                return Ok(serde_json::from_str(reply)?);
            }
        }
    }
}

impl Drop for Session {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

#[derive(Deserialize)]
struct Reply {
    ok: bool,
    #[serde(default)]
    result: Value,
    #[serde(default)]
    error: String,
}

static SESSION: Mutex<Option<Session>> = Mutex::new(None);

fn request<T: DeserializeOwned>(request: Value) -> io::Result<T> {
    let payload = STANDARD.encode(serde_json::to_vec(&request)?);
    let mut slot = SESSION
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    // A request is only resent when it never reached a session, so no action can run twice.
    let delivered = match slot.as_mut() {
        Some(session) => session.write(&payload).is_ok(),
        None => false,
    };
    if !delivered {
        *slot = None;
        slot.insert(Session::start()?).write(&payload)?;
    }
    let session = slot.as_mut().expect("a session received the request");
    let reply = match session.read() {
        Ok(reply) => reply,
        Err(error) => {
            *slot = None;
            return Err(error);
        }
    };
    if !reply.ok {
        return Err(io::Error::other(format!(
            "Windows Storage: {}",
            reply.error
        )));
    }
    Ok(serde_json::from_value(reply.result)?)
}

pub fn list() -> io::Result<Vec<Disk>> {
    request(json!({"action": "list"}))
}

#[derive(Deserialize)]
struct VolumePath {
    path: String,
    number: u32,
}

fn resolve_volume(disk: &Disk, part: &ExistingPartition) -> io::Result<VerifiedVolume> {
    let volume: VolumePath =
        request(json!({"action": "open-fat32", "disk": disk, "partition": part}))?;
    let guid = volume
        .path
        .strip_prefix(r"\\?\Volume{")
        .and_then(|value| value.strip_suffix("}\\"))
        .filter(|value| {
            value.len() == 36 && value.bytes().all(|b| b.is_ascii_hexdigit() || b == b'-')
        });
    if guid.is_none() {
        return Err(io::Error::other(
            "Windows did not return a volume GUID path",
        ));
    }
    Ok(VerifiedVolume {
        path: volume.path,
        disk: volume.number,
        partition: part.number,
        offset: part.offset,
        bytes: part.bytes,
    })
}

fn format_partition(disk: &Disk, part: &ExistingPartition, format: &Format) -> io::Result<Disk> {
    format
        .validate(part.bytes, disk.sector, part.offset)
        .map_err(|reason| io::Error::other(format!("Unsupported format settings: {reason:?}")))?;
    if !part.data {
        return Err(io::Error::other("The partition is reserved or ineligible"));
    }
    let label = format.label.trim();
    let fs = format.fs.name();
    let mbr_type = format.fs.mbr_type();
    let (action, written_serial) = if format.fs == Filesystem::Fat32 {
        let geometry = Geometry::new(part.bytes, disk.sector, part.offset)
            .ok_or_else(|| io::Error::other("Unsupported FAT32 geometry"))?;
        let volume = resolve_volume(disk, part)?;
        let serial = volume.format(&geometry, format.fat_label())?;
        ("finish-fat32", Some(serial))
    } else {
        ("format", None)
    };
    let current: Disk = request(json!({
        "action": action, "disk": disk, "partition": part, "fs": fs, "label": label, "mbr_type": mbr_type
    }))?;
    let mounted = current
        .partitions
        .iter()
        .find(|entry| {
            entry.data
                && entry.number == part.number
                && entry.offset == part.offset
                && entry.bytes == part.bytes
        })
        .ok_or_else(|| io::Error::other("The partition geometry changed during formatting"))?;
    if let Some(serial) = written_serial {
        resolve_volume(&current, mounted)?.verify_mount(serial)?;
    }
    Ok(current)
}

pub fn execute(operation: Operation, mut progress: impl FnMut(usize, usize)) -> io::Result<()> {
    if !is_admin() {
        return Err(io::Error::new(
            io::ErrorKind::PermissionDenied,
            "Administrator access is required",
        ));
    }
    match operation {
        Operation::Format(disk, part, format) => {
            progress(1, 1);
            format_partition(&disk, &part, &format)?;
        }
        Operation::Rebuild(disk, style, partitions) => {
            plan::validate_layout(&partitions, style, disk.bytes, disk.sector)
                .map_err(|reason| io::Error::other(format!("Invalid layout: {reason:?}")))?;
            let rows: Vec<_> = partitions
                .iter()
                .map(|row| {
                    json!({
                        "bytes": row.size_mib.map(|mib| mib * plan::MIB),
                        "fs": row.format.fs.name()
                    })
                })
                .collect();
            progress(0, partitions.len());
            let mut current: Disk = request(json!({
                "action": "rebuild", "disk": disk, "style": style.name(), "rows": rows
            }))?;
            let created: Vec<_> = current
                .partitions
                .iter()
                .filter(|p| p.data)
                .cloned()
                .collect();
            if created.len() != partitions.len() {
                return Err(io::Error::other(
                    "Windows returned an unexpected number of data partitions",
                ));
            }
            for (row, part) in partitions.iter().zip(&created) {
                if row
                    .size_mib
                    .is_some_and(|size| size * plan::MIB != part.bytes)
                {
                    return Err(io::Error::other(
                        "Windows allocated a different partition size",
                    ));
                }
                row.format
                    .validate(part.bytes, current.sector, part.offset)
                    .map_err(|reason| {
                        io::Error::other(format!(
                            "Windows allocated an unsupported partition: {reason:?}"
                        ))
                    })?;
            }
            for (index, (row, part)) in partitions.iter().zip(created).enumerate() {
                progress(index + 1, partitions.len());
                current = format_partition(&current, &part, &row.format)?;
            }
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn storage_session_survives_errors_and_answers_repeated_requests() {
        let started = std::time::Instant::now();
        list().expect("first listing starts the session");
        let first = started.elapsed();
        let error = request::<Value>(json!({"action": "format"})).unwrap_err();
        assert!(
            error.to_string().starts_with("Windows Storage: "),
            "{error}"
        );
        let started = std::time::Instant::now();
        list().expect("the session keeps answering after an error");
        println!(
            "first listing {first:?}, reused session {:?}",
            started.elapsed()
        );
    }

    #[test]
    fn windows_storage_actions_respect_the_confirmed_scope() {
        let test = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("tests/storage.Tests.ps1");
        let output = Command::new(
            system_directory()
                .unwrap()
                .join("WindowsPowerShell/v1.0/powershell.exe"),
        )
        .args([
            "-NoProfile",
            "-NonInteractive",
            "-ExecutionPolicy",
            "Bypass",
            "-File",
        ])
        .arg(test)
        .output()
        .unwrap();
        assert!(
            output.status.success(),
            "{}\n{}",
            String::from_utf8_lossy(&output.stdout),
            String::from_utf8_lossy(&output.stderr)
        );
    }
}
