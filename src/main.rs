#![cfg_attr(all(windows, not(debug_assertions)), windows_subsystem = "windows")]

pub mod fat32;
#[cfg(windows)]
mod gui;
pub mod plan;
#[cfg(windows)]
pub mod storage;
#[cfg(windows)]
mod strings;
#[cfg(windows)]
mod volume;

#[cfg(windows)]
fn main() {
    if let Err(error) = gui::run() {
        native_windows_gui::error_message("USB Formatter", &error.to_string());
    }
}

#[cfg(not(windows))]
fn main() {
    eprintln!("USB Formatter requires Windows.");
}
