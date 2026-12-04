use std::{
    fs::{File, OpenOptions},
    io::{self, Read, Seek, SeekFrom, Write},
    path::Path,
    sync::{Arc, Mutex},
};

const COMPACT_CHUNK_SIZE: usize = 64 * 1024;

pub(crate) type SharedLogFile = Arc<Mutex<RotatingLogFile>>;

pub(crate) struct RotatingLogFile {
    file: File,
    current_len: u64,
    max_bytes: u64,
}

impl RotatingLogFile {
    pub(crate) fn create(path: impl AsRef<Path>, max_bytes: u64) -> io::Result<Self> {
        let file = OpenOptions::new()
            .read(true)
            .write(true)
            .create(true)
            .truncate(true)
            .open(path)?;
        Ok(Self {
            file,
            current_len: 0,
            max_bytes,
        })
    }

    pub(crate) fn set_max_bytes(&mut self, max_bytes: u64) -> io::Result<()> {
        self.max_bytes = max_bytes;
        if max_bytes > 0 && self.current_len > max_bytes {
            self.compact_to(max_bytes)?;
        }
        Ok(())
    }

    pub(crate) fn clear(&mut self) -> io::Result<()> {
        self.file.set_len(0)?;
        self.file.seek(SeekFrom::Start(0))?;
        self.file.flush()?;
        self.current_len = 0;
        Ok(())
    }

    pub(crate) fn write_bytes(&mut self, buf: &[u8]) -> io::Result<usize> {
        if buf.is_empty() {
            return Ok(0);
        }

        if self.max_bytes == 0 || self.current_len.saturating_add(buf.len() as u64) <= self.max_bytes
        {
            let written = self.file.write(buf)?;
            self.current_len += written as u64;
            return Ok(written);
        }

        if buf.len() as u64 >= self.max_bytes {
            let tail_len = self.max_bytes as usize;
            let tail = &buf[buf.len() - tail_len..];
            self.file.set_len(0)?;
            self.file.seek(SeekFrom::Start(0))?;
            self.file.write_all(tail)?;
            self.current_len = tail.len() as u64;
            return Ok(buf.len());
        }

        let max_keep_before_buf = self.max_bytes - buf.len() as u64;
        let target_keep = (self.max_bytes / 2).min(max_keep_before_buf);
        self.compact_to(target_keep)?;
        self.file.write_all(buf)?;
        self.current_len += buf.len() as u64;
        Ok(buf.len())
    }

    fn compact_to(&mut self, target_keep: u64) -> io::Result<()> {
        if self.current_len <= target_keep {
            return Ok(());
        }

        if target_keep == 0 {
            self.file.set_len(0)?;
            self.file.seek(SeekFrom::Start(0))?;
            self.current_len = 0;
            return Ok(());
        }

        let discard_from = self.current_len.saturating_sub(target_keep);
        let keep_start = self.find_line_start(discard_from)?;

        let mut buf = vec![0u8; COMPACT_CHUNK_SIZE];
        let mut read_pos = keep_start;
        let mut write_pos = 0u64;

        while read_pos < self.current_len {
            let to_read = (self.current_len - read_pos).min(COMPACT_CHUNK_SIZE as u64) as usize;
            self.file.seek(SeekFrom::Start(read_pos))?;
            let n = self.file.read(&mut buf[..to_read])?;
            if n == 0 {
                break;
            }
            self.file.seek(SeekFrom::Start(write_pos))?;
            self.file.write_all(&buf[..n])?;
            read_pos += n as u64;
            write_pos += n as u64;
        }

        self.file.set_len(write_pos)?;
        self.file.seek(SeekFrom::Start(write_pos))?;
        self.current_len = write_pos;
        Ok(())
    }

    fn find_line_start(&mut self, offset: u64) -> io::Result<u64> {
        let mut buf = vec![0u8; COMPACT_CHUNK_SIZE];
        let mut pos = offset;
        self.file.seek(SeekFrom::Start(pos))?;

        while pos < self.current_len {
            let to_read = (self.current_len - pos).min(COMPACT_CHUNK_SIZE as u64) as usize;
            let n = self.file.read(&mut buf[..to_read])?;
            if n == 0 {
                break;
            }
            if let Some(idx) = buf[..n].iter().position(|&b| b == b'\n') {
                return Ok(pos + idx as u64 + 1);
            }
            pos += n as u64;
        }

        Ok(self.current_len)
    }

    pub(crate) fn flush(&mut self) -> io::Result<()> {
        self.file.flush()
    }
}

#[derive(Clone)]
pub(crate) struct SharedLogWriter {
    pub(crate) file: SharedLogFile,
}

pub(crate) struct SharedLogWriteGuard {
    file: SharedLogFile,
}

impl<'a> tracing_subscriber::fmt::MakeWriter<'a> for SharedLogWriter {
    type Writer = SharedLogWriteGuard;
    fn make_writer(&'a self) -> Self::Writer {
        SharedLogWriteGuard {
            file: self.file.clone(),
        }
    }
}

impl Write for SharedLogWriteGuard {
    fn write(&mut self, buf: &[u8]) -> io::Result<usize> {
        self.file
            .lock()
            .map_err(lock_io_error)?
            .write_bytes(buf)
    }

    fn flush(&mut self) -> io::Result<()> {
        self.file.lock().map_err(lock_io_error)?.flush()
    }
}

fn lock_io_error<T>(error: std::sync::PoisonError<T>) -> io::Error {
    io::Error::new(io::ErrorKind::Other, error.to_string())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;
    use std::path::PathBuf;
    use std::time::{SystemTime, UNIX_EPOCH};

    fn temp_log_path(name: &str) -> PathBuf {
        let nanos = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        std::env::temp_dir().join(format!("easytier-{name}-{nanos}.log"))
    }

    #[test]
    fn unlimited_preserves_all_data() {
        let path = temp_log_path("unlimited");
        let mut log = RotatingLogFile::create(&path, 0).unwrap();
        let mut expected = String::new();
        for i in 0..50 {
            let line = format!("line-{i:04}-payload\n");
            expected.push_str(&line);
            assert_eq!(log.write_bytes(line.as_bytes()).unwrap(), line.len());
        }
        log.flush().unwrap();
        let content = fs::read_to_string(&path).unwrap();
        assert_eq!(content, expected);
        let _ = fs::remove_file(&path);
    }

    #[test]
    fn rolling_trim_drops_oldest_lines_on_line_boundary() {
        let path = temp_log_path("rolling");
        let max_bytes = 200u64;
        let mut log = RotatingLogFile::create(&path, max_bytes).unwrap();
        for i in 0..40 {
            let line = format!("entry-{i:03}-abcdef\n");
            assert_eq!(log.write_bytes(line.as_bytes()).unwrap(), line.len());
        }
        log.flush().unwrap();

        let bytes = fs::read(&path).unwrap();
        assert!(bytes.len() as u64 <= max_bytes);
        let text = String::from_utf8(bytes).unwrap();
        assert!(text.ends_with("entry-039-abcdef\n"));
        assert!(!text.contains("entry-000-abcdef\n"));

        let first_line = text.lines().next().unwrap();
        assert!(
            first_line.starts_with("entry-"),
            "expected complete line boundary, got {first_line:?}"
        );
        let _ = fs::remove_file(&path);
    }

    #[test]
    fn oversized_single_write_keeps_trailing_bytes() {
        let path = temp_log_path("oversized");
        let mut log = RotatingLogFile::create(&path, 16).unwrap();
        log.write_bytes(b"prefix\n").unwrap();
        let big = b"0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ";
        assert_eq!(log.write_bytes(big).unwrap(), big.len());
        log.flush().unwrap();
        assert_eq!(fs::read(&path).unwrap(), &big[big.len() - 16..]);
        let _ = fs::remove_file(&path);
    }

    #[test]
    fn set_max_bytes_compacts_existing_content() {
        let path = temp_log_path("resize");
        let mut log = RotatingLogFile::create(&path, 500).unwrap();
        for i in 0..20 {
            let line = format!("row-{i:02}-1234567890\n");
            log.write_bytes(line.as_bytes()).unwrap();
        }
        log.set_max_bytes(80).unwrap();
        log.flush().unwrap();
        let bytes = fs::read(&path).unwrap();
        assert!(bytes.len() <= 80);
        let text = String::from_utf8(bytes).unwrap();
        assert!(text.ends_with("row-19-1234567890\n"));
        assert!(!text.contains("row-00-1234567890\n"));
        let _ = fs::remove_file(&path);
    }

    #[test]
    fn clear_resets_file_and_tracked_length() {
        let path = temp_log_path("clear");
        let mut log = RotatingLogFile::create(&path, 60).unwrap();
        for i in 0..10 {
            let line = format!("old-{i:02}-line\n");
            log.write_bytes(line.as_bytes()).unwrap();
        }
        log.clear().unwrap();
        assert_eq!(fs::read(&path).unwrap().len(), 0);

        for i in 0..10 {
            let line = format!("new-{i:02}-line\n");
            log.write_bytes(line.as_bytes()).unwrap();
        }
        log.flush().unwrap();
        let bytes = fs::read(&path).unwrap();
        assert!(bytes.len() <= 60);
        let text = String::from_utf8(bytes).unwrap();
        assert!(text.ends_with("new-09-line\n"));
        assert!(!text.contains("old-"));
        let _ = fs::remove_file(&path);
    }
}
