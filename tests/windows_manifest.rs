#![cfg(all(windows, target_env = "msvc"))]

use std::ffi::OsStr;
use std::os::windows::ffi::OsStrExt;
use std::ptr::{null_mut, without_provenance};
use windows_sys::Win32::{
    Foundation::{FreeLibrary, HMODULE},
    System::LibraryLoader::{
        FindResourceW, LOAD_LIBRARY_AS_DATAFILE, LoadLibraryExW, LoadResource, LockResource,
        SizeofResource,
    },
};

struct DataFile(HMODULE);

impl Drop for DataFile {
    fn drop(&mut self) {
        // The module was opened as a data file by LoadLibraryExW.
        unsafe { FreeLibrary(self.0) };
    }
}

#[test]
fn executable_embeds_common_controls_v6_manifest() {
    let path: Vec<u16> = OsStr::new(env!("CARGO_BIN_EXE_usb-formatter"))
        .encode_wide()
        .chain([0])
        .collect();

    // Read PE resources without executing the image or loading its dependencies.
    let image = unsafe { LoadLibraryExW(path.as_ptr(), null_mut(), LOAD_LIBRARY_AS_DATAFILE) };
    assert!(!image.is_null(), "Cannot open the packaged executable");
    let image = DataFile(image);
    // Integer Win32 resource identifiers for CREATEPROCESS_MANIFEST_RESOURCE_ID and RT_MANIFEST.
    let resource = unsafe { FindResourceW(image.0, without_provenance(1), without_provenance(24)) };
    assert!(
        !resource.is_null(),
        "Application manifest resource is missing"
    );
    let size = unsafe { SizeofResource(image.0, resource) };
    let resource_data = unsafe { LoadResource(image.0, resource) };
    assert!(
        size > 0 && !resource_data.is_null(),
        "Application manifest is unreadable"
    );
    let contents = unsafe { LockResource(resource_data) };
    assert!(
        !contents.is_null(),
        "Application manifest data is unavailable"
    );
    // The data file remains open for the lifetime of the resource bytes.
    let bytes = unsafe { std::slice::from_raw_parts(contents.cast::<u8>(), size as usize) };
    let manifest = String::from_utf8_lossy(bytes);
    assert!(
        manifest.split('<').any(|tag| {
            tag.starts_with("assemblyIdentity")
                && tag.contains("name=\"Microsoft.Windows.Common-Controls\"")
                && tag.contains("version=\"6.0.0.0\"")
        }),
        "Application manifest does not request Common Controls v6"
    );
}
