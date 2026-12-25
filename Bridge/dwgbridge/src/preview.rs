use crate::convert::{check_version, is_before_r13};
use crate::Failure;
use acadrust::document::PreviewFormat;
use acadrust::io::dwg::preview::{overall_size, parse_preview};

const MAX_BYTES: usize = 16 * 1024 * 1024;

/// The picture saved in the file, as a BMP or PNG file.
///
/// Its address is at the same place in every version since R13. The rest of the header is not read: it
/// needs the page maps, which are lost in a file that is cut.
pub fn preview(data: &[u8]) -> Result<Vec<u8>, Failure> {
    match check_version(data) {
        // A newer version most likely has it there too, and what is there says if it is one.
        Ok(()) | Err(Failure::UnsupportedVersion) => {}
        Err(failure) => return Err(failure),
    }
    let address = data.get(13..17).ok_or(Failure::Damaged)?;
    let address = u32::from_le_bytes([address[0], address[1], address[2], address[3]]);
    let start = usize::try_from(address).map_err(|_| Failure::Damaged)?;
    if start == 0 || is_before_r13(data) {
        return Err(Failure::Damaged);
    }
    let container = data.get(start..).ok_or(Failure::Damaged)?;
    let container = &container[..container.len().min(MAX_BYTES)];
    let Some(picture) = parse_preview(container, u64::from(address)) else {
        let is_large = overall_size(container).is_some_and(|size| size > MAX_BYTES)
            && data.len() - start > MAX_BYTES;
        return Err(if is_large {
            Failure::TooLarge
        } else {
            Failure::Damaged
        });
    };
    match picture.format {
        PreviewFormat::Png => Ok(picture.data),
        PreviewFormat::Bmp => bmp_file(&picture.data).ok_or(Failure::Damaged),
        PreviewFormat::Wmf => Err(Failure::Damaged),
    }
}

/// The file has a bitmap without the header of a BMP file, which says where the pixels start.
fn bmp_file(bitmap: &[u8]) -> Option<Vec<u8>> {
    if bitmap.starts_with(b"BM") {
        return Some(bitmap.to_vec());
    }
    let u16_at = |at: usize| Some(u16::from_le_bytes(bitmap.get(at..at + 2)?.try_into().ok()?));
    let u32_at = |at: usize| Some(u32::from_le_bytes(bitmap.get(at..at + 4)?.try_into().ok()?));
    let header = u32_at(0)?;
    // The oldest header, of 12 bytes, has a palette of three bytes per colour.
    let (bits, compression, used, entry) = match header {
        12 => (u16_at(10)?, 0, 0, 3),
        40.. => (u16_at(14)?, u32_at(16)?, u32_at(32)?, 4),
        _ => return None,
    };
    let colors = match (used, bits) {
        (0, 1..=8) => 1 << bits,
        (used, _) => used,
    };
    // Masks of the colours stand between the oldest long header and the palette.
    let masks = match (header, compression) {
        (40, 3) => 12,
        (40, 6) => 16,
        _ => 0,
    };
    const FILE_HEADER: u64 = 14;
    let pixels = FILE_HEADER + u64::from(header) + masks + u64::from(colors) * entry;
    let size = FILE_HEADER + bitmap.len() as u64;
    if pixels >= size {
        return None;
    }
    let mut file = Vec::with_capacity(size as usize);
    file.extend_from_slice(b"BM");
    file.extend_from_slice(&u32::try_from(size).ok()?.to_le_bytes());
    file.extend_from_slice(&[0; 4]);
    file.extend_from_slice(&u32::try_from(pixels).ok()?.to_le_bytes());
    file.extend_from_slice(bitmap);
    Some(file)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn bitmap(header: u32, bits: u16, compression: u32, used: u32, rest: usize) -> Vec<u8> {
        let mut bytes = vec![0; header as usize];
        bytes[..4].copy_from_slice(&header.to_le_bytes());
        if header == 12 {
            bytes[10..12].copy_from_slice(&bits.to_le_bytes());
        } else {
            bytes[14..16].copy_from_slice(&bits.to_le_bytes());
            bytes[16..20].copy_from_slice(&compression.to_le_bytes());
            bytes[32..36].copy_from_slice(&used.to_le_bytes());
        }
        bytes.resize(header as usize + rest, 7);
        bytes
    }

    fn pixels(file: Vec<u8>) -> u32 {
        assert_eq!(file[2..6], (file.len() as u32).to_le_bytes());
        u32::from_le_bytes(file[10..14].try_into().unwrap())
    }

    #[test]
    fn the_file_header_says_where_the_pixels_are() {
        let at = |bitmap: Vec<u8>| bmp_file(&bitmap).map(pixels);
        assert_eq!(at(bitmap(40, 24, 0, 0, 12)), Some(54));
        assert_eq!(at(bitmap(40, 8, 0, 0, 2000)), Some(54 + 1024));
        assert_eq!(at(bitmap(40, 8, 0, 16, 2000)), Some(54 + 64));
        assert_eq!(at(bitmap(40, 32, 3, 0, 100)), Some(54 + 12));
        assert_eq!(at(bitmap(12, 4, 0, 0, 100)), Some(26 + 48));
        assert_eq!(at(bitmap(124, 32, 3, 0, 100)), Some(138));
    }

    #[test]
    fn a_bitmap_without_pixels_is_no_picture() {
        assert_eq!(bmp_file(&bitmap(40, 8, 0, 0, 1024)), None);
        assert_eq!(bmp_file(&bitmap(40, 8, 0, u32::MAX, 1024)), None);
        assert_eq!(bmp_file(&[40, 0, 0]), None);
        assert_eq!(bmp_file(&[]), None);
    }
}
