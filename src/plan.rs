use crate::fat32::Geometry;

pub const MIB: u64 = 1024 * 1024;

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum Filesystem {
    #[default]
    Fat32,
    Exfat,
    Ntfs,
}

impl Filesystem {
    pub const ALL: [Self; 3] = [Self::Fat32, Self::Exfat, Self::Ntfs];

    pub fn name(self) -> &'static str {
        match self {
            Self::Fat32 => "FAT32",
            Self::Exfat => "exFAT",
            Self::Ntfs => "NTFS",
        }
    }

    pub fn mbr_type(self) -> u8 {
        match self {
            Self::Fat32 => 12,
            Self::Exfat | Self::Ntfs => 7,
        }
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum Style {
    #[default]
    Mbr,
    Gpt,
}

impl Style {
    pub fn name(self) -> &'static str {
        match self {
            Self::Mbr => "MBR",
            Self::Gpt => "GPT",
        }
    }

    pub fn max_partitions(self) -> usize {
        match self {
            Self::Mbr => 4,
            Self::Gpt => 127,
        }
    }

    pub fn overhead(self) -> u64 {
        // Allow for alignment, headers, and the GPT Microsoft Reserved Partition.
        match self {
            Self::Mbr => 2 * MIB,
            Self::Gpt => 18 * MIB,
        }
    }
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Format {
    pub fs: Filesystem,
    pub label: String,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Partition {
    pub size_mib: Option<u64>,
    pub format: Format,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Invalid {
    FatLabel,
    Label,
    Capacity,
    Geometry,
    Count,
    Remaining,
    TooSmall,
    MbrLimit,
}

impl Format {
    pub fn validate(&self, bytes: u64, sector: u32, offset: u64) -> Result<(), Invalid> {
        let label = self.label.trim();
        let forbidden = "\\/:*?\"<>|";
        if label
            .chars()
            .any(|ch| ch.is_control() || forbidden.contains(ch))
        {
            return Err(Invalid::Label);
        }
        match self.fs {
            Filesystem::Fat32 => {
                if !label.is_ascii()
                    || label.len() > 11
                    || label.chars().any(|ch| "+,.;=[]".contains(ch))
                {
                    return Err(Invalid::FatLabel);
                }
                Geometry::new(bytes, sector, offset).ok_or(Invalid::Geometry)?;
            }
            Filesystem::Exfat if label.encode_utf16().count() > 11 => return Err(Invalid::Label),
            Filesystem::Ntfs if label.encode_utf16().count() > 32 => return Err(Invalid::Label),
            _ => {}
        }
        Ok(())
    }

    pub fn fat_label(&self) -> [u8; 11] {
        let label = self.label.trim();
        if label.is_empty() {
            return *b"NO NAME    ";
        }
        let mut result = [b' '; 11];
        for (dest, byte) in result.iter_mut().zip(label.bytes()) {
            *dest = byte.to_ascii_uppercase();
        }
        result
    }
}

pub fn validate_layout(
    partitions: &[Partition],
    style: Style,
    bytes: u64,
    sector: u32,
) -> Result<(), Invalid> {
    if partitions.is_empty() || partitions.len() > style.max_partitions() {
        return Err(Invalid::Count);
    }
    if !matches!(sector, 512 | 1024 | 2048 | 4096) {
        return Err(Invalid::Geometry);
    }
    if style == Style::Mbr && bytes / u64::from(sector) > u64::from(u32::MAX) {
        return Err(Invalid::MbrLimit);
    }
    let mut available = bytes
        .checked_sub(style.overhead())
        .ok_or(Invalid::Capacity)?;
    let mut offset = style.overhead();
    for (index, part) in partitions.iter().enumerate() {
        let size = match part.size_mib {
            Some(mib) => mib.checked_mul(MIB).ok_or(Invalid::Capacity)?,
            None if index + 1 == partitions.len() => available,
            None => return Err(Invalid::Remaining),
        };
        if size < 32 * MIB {
            return Err(Invalid::TooSmall);
        }
        available = available.checked_sub(size).ok_or(Invalid::Capacity)?;
        part.format.validate(size, sector, offset)?;
        if part.size_mib.is_none() && part.format.fs == Filesystem::Fat32 {
            // Windows determines the exact remaining span. Check its upper bound as well.
            let upper = size + style.overhead();
            part.format.validate(upper, sector, offset)?;
        }
        offset = offset.checked_add(size).ok_or(Invalid::Capacity)?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn row(size_mib: Option<u64>, fs: Filesystem) -> Partition {
        Partition {
            size_mib,
            format: Format {
                fs,
                label: String::new(),
            },
        }
    }

    #[test]
    fn accepts_large_mixed_layouts_and_unused_space() {
        let disk = 128 * 1024 * MIB;
        let fat = row(Some(64 * 1024), Filesystem::Fat32);
        let ntfs = row(Some(100), Filesystem::Ntfs);
        let fill = row(None, Filesystem::Exfat);
        for style in [Style::Mbr, Style::Gpt] {
            assert!(
                validate_layout(&[fat.clone(), ntfs.clone(), fill.clone()], style, disk, 512)
                    .is_ok()
            );
            assert!(validate_layout(std::slice::from_ref(&fat), style, disk, 512).is_ok());
        }
        assert_eq!(
            validate_layout(&[fill, ntfs], Style::Mbr, disk, 512),
            Err(Invalid::Remaining)
        );
    }

    #[test]
    fn rejects_overflow_oversized_and_overallocated_layouts() {
        let part = row(Some(64), Filesystem::Ntfs);
        assert_eq!(
            validate_layout(&vec![part; 5], Style::Mbr, 64 << 30, 512),
            Err(Invalid::Count)
        );
        assert_eq!(
            validate_layout(
                &[row(Some(u64::MAX), Filesystem::Exfat)],
                Style::Gpt,
                64 << 30,
                512
            ),
            Err(Invalid::Capacity)
        );
        assert_eq!(
            validate_layout(
                &[row(Some(65536), Filesystem::Fat32)],
                Style::Mbr,
                64 << 30,
                512
            ),
            Err(Invalid::Capacity)
        );
        assert_eq!(
            validate_layout(&[row(None, Filesystem::Ntfs)], Style::Mbr, 3 << 40, 512),
            Err(Invalid::MbrLimit)
        );
    }

    #[test]
    fn validates_windows_labels() {
        let mut format = Format {
            fs: Filesystem::Fat32,
            label: " legacy ".into(),
        };
        assert!(format.validate(64 << 30, 512, MIB).is_ok());
        assert_eq!(format.fat_label(), *b"LEGACY     ");
        format.label = "舊機 USB".into();
        assert_eq!(format.validate(64 << 30, 512, MIB), Err(Invalid::FatLabel));
        format.fs = Filesystem::Exfat;
        assert!(format.validate(64 << 30, 512, MIB).is_ok());
        format.label = "one\r\ntwo".into();
        assert_eq!(format.validate(64 << 30, 512, MIB), Err(Invalid::Label));
    }
}
