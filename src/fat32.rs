use std::io::{self, Seek, SeekFrom, Write};

const RESERVED: u32 = 32;
const MIN_CLUSTERS: u32 = 65_525;
const MAX_CLUSTERS: u32 = 0x0fff_ffee;

pub struct Geometry {
    sector: usize,
    sectors: u32,
    cluster_sectors: u32,
    fat_sectors: u32,
    clusters: u32,
    hidden: u32,
}

impl Geometry {
    pub fn new(bytes: u64, sector: u32, offset: u64) -> Option<Self> {
        if !matches!(sector, 512 | 1024 | 2048 | 4096) {
            return None;
        }
        let unit = u64::from(sector);
        if !bytes.is_multiple_of(unit) || !offset.is_multiple_of(unit) {
            return None;
        }
        let sectors = u32::try_from(bytes / unit).ok()?;
        let hidden = u32::try_from(offset / unit).ok()?;
        let usable = sectors.checked_sub(RESERVED)?;
        let preferred = match bytes {
            0..=536_870_912 => 512,
            536_870_913..=8_589_934_592 => 4096,
            8_589_934_593..=17_179_869_184 => 8192,
            17_179_869_185..=34_359_738_368 => 16384,
            _ => 32768,
        };
        let mut cluster_sectors = (preferred / sector).max(1);
        loop {
            let clusters_for = |fat: u32| usable.saturating_sub(fat * 2) / cluster_sectors;
            let entries_per_sector = sector / 4;
            let mut low = 1;
            let mut high = (clusters_for(0) + 2).div_ceil(entries_per_sector);
            while low < high {
                let mid = low + (high - low) / 2;
                if mid * entries_per_sector >= clusters_for(mid) + 2 {
                    high = mid;
                } else {
                    low = mid + 1;
                }
            }
            let clusters = clusters_for(low);
            if (MIN_CLUSTERS..=MAX_CLUSTERS).contains(&clusters) {
                return Some(Self {
                    sector: sector as usize,
                    sectors,
                    cluster_sectors,
                    fat_sectors: low,
                    clusters,
                    hidden,
                });
            }
            if cluster_sectors == 1 || clusters > MAX_CLUSTERS {
                return None;
            }
            cluster_sectors /= 2;
        }
    }

    pub fn write(
        &self,
        mut volume: impl Write + Seek,
        label: [u8; 11],
        serial: u32,
    ) -> io::Result<()> {
        // The native volume writer uses sector-aligned I/O even on 4 KiB media.
        #[repr(align(4096))]
        struct Block([u8; 65536]);
        let mut buffer = Box::new(Block([0; 65536]));
        let block = &mut buffer.0;
        let sector = self.sector;
        let root_sector = RESERVED + 2 * self.fat_sectors;
        let non_boot_bytes = u64::from(root_sector + self.cluster_sectors - 1) * sector as u64;

        volume.seek(SeekFrom::Start(sector as u64))?;
        let mut remaining = non_boot_bytes;
        while remaining > 0 {
            let count = remaining.min(block.len() as u64) as usize;
            volume.write_all(&block[..count])?;
            remaining -= count as u64;
        }
        // Clear signatures at the final sector, including a previous NTFS backup.
        write_sectors(&mut volume, self.sectors - 1, &block[..sector])?;

        put32(block, 0, 0x0fff_fff8);
        put32(block, 4, 0xffff_ffff);
        put32(block, 8, 0x0fff_ffff);
        write_sectors(&mut volume, RESERVED, &block[..sector])?;
        write_sectors(&mut volume, RESERVED + self.fat_sectors, &block[..sector])?;

        block[..sector].fill(0);
        if label != *b"NO NAME    " {
            block[..11].copy_from_slice(&label);
            block[11] = 0x08;
            write_sectors(&mut volume, root_sector, &block[..sector])?;
        }

        block[..sector].fill(0);
        put16(block, 510, 0xaa55);
        write_sectors(&mut volume, 2, &block[..sector])?;
        write_sectors(&mut volume, 8, &block[..sector])?;
        put32(block, 0, 0x4161_5252);
        put32(block, 484, 0x6141_7272);
        put32(block, 488, self.clusters - 1);
        put32(block, 492, 3);
        write_sectors(&mut volume, 1, &block[..sector])?;
        write_sectors(&mut volume, 7, &block[..sector])?;

        block[..sector].fill(0);
        block[..11].copy_from_slice(b"\xeb\x58\x90MSWIN4.1");
        put16(block, 11, sector as u16);
        block[13] = self.cluster_sectors as u8;
        put16(block, 14, RESERVED as u16);
        block[16] = 2;
        block[21] = 0xf8;
        put16(block, 24, 63);
        put16(block, 26, 255);
        put32(block, 28, self.hidden);
        put32(block, 32, self.sectors);
        put32(block, 36, self.fat_sectors);
        put32(block, 44, 2);
        put16(block, 48, 1);
        put16(block, 50, 6);
        block[64] = 0x80;
        block[66] = 0x29;
        put32(block, 67, serial);
        block[71..82].copy_from_slice(&label);
        block[82..90].copy_from_slice(b"FAT32   ");
        // Non-bootable data volume. Halt if a legacy BIOS attempts to boot it.
        block[90..94].copy_from_slice(b"\xfa\xf4\xeb\xfd");
        put16(block, 510, 0xaa55);
        write_sectors(&mut volume, 6, &block[..sector])?;
        write_sectors(&mut volume, 0, &block[..sector])?;
        volume.flush()
    }
}

fn put16(bytes: &mut [u8], at: usize, value: u16) {
    bytes[at..at + 2].copy_from_slice(&value.to_le_bytes());
}

fn put32(bytes: &mut [u8], at: usize, value: u32) {
    bytes[at..at + 4].copy_from_slice(&value.to_le_bytes());
}

fn write_sectors(disk: &mut (impl Write + Seek), start: u32, sector: &[u8]) -> io::Result<()> {
    disk.seek(SeekFrom::Start(u64::from(start) * sector.len() as u64))?;
    disk.write_all(sector)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::{Cursor, Read};

    // Only the filesystem metadata and the first data clusters need backing.
    struct Image {
        data: Cursor<Vec<u8>>,
        position: u64,
        length: u64,
    }

    impl Seek for Image {
        fn seek(&mut self, from: SeekFrom) -> io::Result<u64> {
            self.position = match from {
                SeekFrom::Start(bytes) => bytes,
                SeekFrom::Current(bytes) => self.position.checked_add_signed(bytes).unwrap(),
                SeekFrom::End(bytes) => self.length.checked_add_signed(bytes).unwrap(),
            };
            Ok(self.position)
        }
    }

    impl Write for Image {
        fn write(&mut self, buf: &[u8]) -> io::Result<usize> {
            assert!(self.position + buf.len() as u64 <= self.length);
            if self.position < 128 * 1024 * 1024 {
                self.data.set_position(self.position);
                self.data.write_all(buf)?;
            } else {
                assert!(buf.iter().all(|byte| *byte == 0));
            }
            self.position += buf.len() as u64;
            Ok(buf.len())
        }

        fn flush(&mut self) -> io::Result<()> {
            Ok(())
        }
    }

    impl Read for Image {
        fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
            assert!(self.position + buf.len() as u64 <= self.length);
            buf.fill(0);
            self.data.set_position(self.position);
            let _data_bytes = self.data.read(buf)?;
            self.position += buf.len() as u64;
            Ok(buf.len())
        }
    }

    #[test]
    fn mounts_and_round_trips_on_128_gib_images() {
        for sector in [512, 4096] {
            let bytes = 128 * 1024 * 1024 * 1024;
            let geometry = Geometry::new(bytes, sector, 1024 * 1024).unwrap();
            let mut image = Image {
                data: Cursor::new(Vec::new()),
                position: 0,
                length: bytes,
            };
            geometry.write(&mut image, *b"LEGACY USB ", 42).unwrap();
            let data = image.data.get_ref();
            let sector = sector as usize;
            assert_eq!(&data[..sector], &data[6 * sector..7 * sector]);
            assert_eq!(&data[sector..2 * sector], &data[7 * sector..8 * sector]);
            assert_eq!(&data[28..32], &(1024 * 1024 / sector as u32).to_le_bytes());
            let start = RESERVED as usize * sector;
            let width = geometry.fat_sectors as usize * sector;
            assert_eq!(
                &data[start..start + width],
                &data[start + width..start + 2 * width]
            );
            image.seek(SeekFrom::Start(0)).unwrap();
            let fs = fatfs::FileSystem::new(image, fatfs::FsOptions::new()).unwrap();
            assert_eq!(fs.fat_type(), fatfs::FatType::Fat32);
            assert_eq!(fs.volume_label(), "LEGACY USB");
            fs.root_dir()
                .create_file("Test file.txt")
                .unwrap()
                .write_all(b"round trip")
                .unwrap();
            let mut text = String::new();
            fs.root_dir()
                .open_file("Test file.txt")
                .unwrap()
                .read_to_string(&mut text)
                .unwrap();
            assert_eq!(text, "round trip");
        }
    }

    #[test]
    fn rejects_bad_or_unrepresentable_geometry() {
        for (bytes, sector, offset) in [
            (32 * 1024 * 1024, 512, 0),
            (u64::MAX, 512, 0),
            (64 << 30, 512, 12),
            (64 << 30, 123, 0),
            (2 << 40, 512, 0),
        ] {
            assert!(Geometry::new(bytes, sector, offset).is_none());
        }
    }
}
