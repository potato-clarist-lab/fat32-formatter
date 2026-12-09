use crate::plan::Invalid;

#[derive(Clone, Copy, Default)]
pub enum Language {
    #[default]
    Chinese,
    English,
}

impl Language {
    pub fn text(self, zh: &'static str, en: &'static str) -> &'static str {
        match self {
            Self::Chinese => zh,
            Self::English => en,
        }
    }

    pub fn invalid(self, reason: Invalid) -> &'static str {
        match reason {
            Invalid::FatLabel => self.text(
                "FAT32 標籤最多 11 個 ASCII 字元，請移除特殊符號。",
                "FAT32 labels use up to 11 ASCII characters. Remove special punctuation.",
            ),
            Invalid::Label => self.text(
                "標籤含無效字元或太長。exFAT 上限 11，NTFS 上限 32。",
                "Check the label characters and length. exFAT allows 11, NTFS allows 32.",
            ),
            Invalid::Capacity => self.text(
                "配置超出可用容量，請減少分割區大小。",
                "Layout exceeds usable device capacity. Reduce the partition sizes.",
            ),
            Invalid::Geometry => self.text(
                "此分割區的容量、起始位置或磁區大小超出 FAT32 可用範圍。",
                "The partition size, offset, or sector size is outside the FAT32 limits.",
            ),
            Invalid::Count => self.text(
                "請加入至少一個分割區。MBR 最多 4 個，GPT 最多 127 個。",
                "Add at least one partition. MBR allows 4 and GPT allows 127.",
            ),
            Invalid::Remaining => self.text(
                "只有最後一個分割區可以使用剩餘空間。",
                "Only the last partition can use the remaining space.",
            ),
            Invalid::TooSmall => self.text(
                "每個新分割區至少需要 32 MiB。FAT32 的下限按磁區大小而定。",
                "New partitions need at least 32 MiB. FAT32 minimum size depends on the sector size.",
            ),
            Invalid::MbrLimit => self.text(
                "此裝置的容量超出 MBR 位址上限，請選 GPT。",
                "The disk exceeds MBR addressing limits. Choose GPT.",
            ),
        }
    }
}
