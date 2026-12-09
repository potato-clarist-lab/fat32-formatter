use crate::fat32::Geometry;
use std::fs::{File, OpenOptions};
use std::io;
use std::mem::size_of;
use std::os::windows::{fs::OpenOptionsExt, io::AsRawHandle};
use std::ptr::{null, null_mut};
use std::time::{Duration, SystemTime, UNIX_EPOCH};
use windows_sys::Win32::{
    Foundation::{ERROR_INVALID_FUNCTION, ERROR_NOT_SUPPORTED},
    Storage::FileSystem::{
        FILE_FLAG_NO_BUFFERING, FILE_FLAG_WRITE_THROUGH, FILE_SHARE_READ, FILE_SHARE_WRITE,
        GetVolumeInformationW, IOCTL_VOLUME_GET_VOLUME_DISK_EXTENTS,
    },
    System::{IO::DeviceIoControl, Ioctl::*},
};

fn control<T>(file: &File, code: u32, output: Option<&mut T>) -> io::Result<u32> {
    let (buffer, count) = output
        .map(|value| ((value as *mut T).cast(), size_of::<T>() as u32))
        .unwrap_or((null_mut(), 0));
    let mut actual = 0;
    // The opened volume and optional output object outlive the synchronous call.
    let ok = unsafe {
        DeviceIoControl(
            file.as_raw_handle(),
            code,
            null(),
            0,
            buffer,
            count,
            &mut actual,
            null_mut(),
        )
    };
    if ok == 0 {
        Err(io::Error::last_os_error())
    } else {
        Ok(actual)
    }
}

fn read_control<T: Default>(file: &File, code: u32) -> io::Result<T> {
    let mut output = T::default();
    if control(file, code, Some(&mut output))? != size_of::<T>() as u32 {
        return Err(io::Error::other(
            "Windows returned incomplete storage information",
        ));
    }
    Ok(output)
}

pub struct VerifiedVolume {
    pub path: String,
    pub disk: u32,
    pub partition: u32,
    pub offset: u64,
    pub bytes: u64,
}

impl VerifiedVolume {
    fn verify_extent(&self, file: &File) -> io::Result<()> {
        let matches =
            match read_control::<VOLUME_DISK_EXTENTS>(file, IOCTL_VOLUME_GET_VOLUME_DISK_EXTENTS) {
                Ok(extents) => {
                    let extent = &extents.Extents[0];
                    extents.NumberOfDiskExtents == 1
                        && extent.DiskNumber == self.disk
                        && u64::try_from(extent.StartingOffset) == Ok(self.offset)
                        && u64::try_from(extent.ExtentLength) == Ok(self.bytes)
                }
                Err(err)
                    if matches!(
                        err.raw_os_error().map(|code| code as u32),
                        Some(ERROR_INVALID_FUNCTION | ERROR_NOT_SUPPORTED)
                    ) =>
                {
                    let device = read_control::<STORAGE_DEVICE_NUMBER>(
                        file,
                        IOCTL_STORAGE_GET_DEVICE_NUMBER,
                    )?;
                    let partition = read_control::<PARTITION_INFORMATION_EX>(
                        file,
                        IOCTL_DISK_GET_PARTITION_INFO_EX,
                    )?;
                    device.DeviceNumber == self.disk
                        && device.PartitionNumber == self.partition
                        && partition.PartitionNumber == self.partition
                        && u64::try_from(partition.StartingOffset) == Ok(self.offset)
                        && u64::try_from(partition.PartitionLength) == Ok(self.bytes)
                }
                Err(err) => return Err(err),
            };
        if !matches {
            return Err(io::Error::other(
                "The opened volume no longer matches the confirmed partition",
            ));
        }
        Ok(())
    }

    pub fn format(&self, geometry: &Geometry, label: [u8; 11]) -> io::Result<u32> {
        let at =
            |step| move |error: io::Error| io::Error::new(error.kind(), format!("{step}: {error}"));
        let path = self
            .path
            .strip_suffix('\\')
            .ok_or_else(|| io::Error::other("Missing volume root"))?;
        let mut handle = OpenOptions::new()
            .read(true)
            .write(true)
            .share_mode(FILE_SHARE_READ | FILE_SHARE_WRITE)
            .custom_flags(FILE_FLAG_NO_BUFFERING | FILE_FLAG_WRITE_THROUGH)
            .open(path)
            .map_err(at("Open raw volume"))?;
        self.verify_extent(&handle)
            .map_err(at("Verify volume extent"))?;
        control::<()>(&handle, FSCTL_LOCK_VOLUME, None).map_err(at("Lock volume"))?;
        self.verify_extent(&handle)
            .map_err(at("Verify locked volume extent"))?;
        control::<()>(&handle, FSCTL_DISMOUNT_VOLUME, None).map_err(at("Dismount volume"))?;
        let serial = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap_or_default()
            .as_nanos() as u32;
        geometry
            .write(&mut handle, label, serial)
            .map_err(at("Write FAT32 metadata"))?;
        // The metadata writes are write-through. A cache flush addressed to the
        // dismounted filesystem can fail with ERROR_NOT_READY after they succeed.
        Ok(serial)
    }

    pub fn verify_mount(&self, expected_serial: u32) -> io::Result<()> {
        let path: Vec<u16> = self.path.encode_utf16().chain([0]).collect();
        let mut last_error = io::Error::other("Windows did not mount the volume as FAT32");
        for _ in 0..12 {
            let mut filesystem = [0; 32];
            let mut serial = 0;
            // The GUID root is NUL-terminated and the output array has the reported capacity.
            let ok = unsafe {
                GetVolumeInformationW(
                    path.as_ptr(),
                    null_mut(),
                    0,
                    &mut serial,
                    null_mut(),
                    null_mut(),
                    filesystem.as_mut_ptr(),
                    filesystem.len() as u32,
                )
            };
            if ok != 0 {
                if filesystem.starts_with(&[70, 65, 84, 51, 50, 0]) && serial == expected_serial {
                    return Ok(());
                }
                last_error = io::Error::other("Windows did not mount the new FAT32 filesystem");
            } else {
                last_error = io::Error::last_os_error();
            }
            std::thread::sleep(Duration::from_millis(250));
        }
        Err(io::Error::new(
            last_error.kind(),
            format!("Mount FAT32: {last_error}"),
        ))
    }
}
