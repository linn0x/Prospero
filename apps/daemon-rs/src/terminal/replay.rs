use rusqlite::{Connection, params};
use std::{
    sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
        mpsc::{Receiver, SyncSender, sync_channel},
    },
    thread::JoinHandle,
};
use tempfile::TempDir;

#[cfg(unix)]
use std::{fs, os::unix::fs::PermissionsExt};

use super::{PAGE_BYTES, TerminalEvent};
use crate::error::{Error, Result};

pub(crate) const MAX_REPLAY_EVENTS: i64 = 4_096;
const REPLAY_PRUNE_BATCH: i64 = 512;

struct Journal {
    connection: Connection,
    floor: i64,
    _directory: TempDir,
}

fn unavailable() -> Error {
    Error::Feature(
        "terminal_replay_unavailable".into(),
        "Terminal replay journal is unavailable".into(),
    )
}

impl Journal {
    #[cfg(test)]
    fn new() -> Result<Self> {
        Self::new_at(0)
    }

    fn new_at(base: i64) -> Result<Self> {
        let directory = tempfile::Builder::new()
            .prefix("prospero-terminal-replay-")
            .tempdir()
            .map_err(|_| unavailable())?;
        #[cfg(unix)]
        fs::set_permissions(directory.path(), fs::Permissions::from_mode(0o700))
            .map_err(|_| unavailable())?;
        let path = directory.path().join("events.sqlite3");
        let connection = Connection::open(path).map_err(|_| unavailable())?;
        #[cfg(unix)]
        fs::set_permissions(
            directory.path().join("events.sqlite3"),
            fs::Permissions::from_mode(0o600),
        )
        .map_err(|_| unavailable())?;
        connection
            .pragma_update(None, "journal_mode", "MEMORY")
            .map_err(|_| unavailable())?;
        connection
            .pragma_update(None, "synchronous", "OFF")
            .map_err(|_| unavailable())?;
        connection
            .pragma_update(None, "cache_size", -4096)
            .map_err(|_| unavailable())?;
        connection
            .pragma_update(None, "mmap_size", 0)
            .map_err(|_| unavailable())?;
        connection
            .execute_batch("CREATE TABLE events(seq INTEGER PRIMARY KEY, payload TEXT NOT NULL);")
            .map_err(|_| unavailable())?;
        Ok(Self {
            floor: base,
            connection,
            _directory: directory,
        })
    }

    const fn floor(&self) -> i64 {
        self.floor
    }

    fn append(&mut self, seq: i64, event: &TerminalEvent) -> Result<()> {
        let payload = serde_json::to_string(event).map_err(|_| unavailable())?;
        self.connection
            .execute(
                "INSERT INTO events(seq,payload) VALUES(?1,?2)",
                params![seq, payload],
            )
            .map_err(|_| unavailable())?;
        if let Some(next_floor) = pruned_floor(seq, self.floor) {
            self.connection
                .execute("DELETE FROM events WHERE seq<=?1", [next_floor])
                .map_err(|_| unavailable())?;
            self.floor = next_floor;
        }
        Ok(())
    }

    fn page(&self, after: i64, latest: i64) -> Result<(i64, Vec<TerminalEvent>)> {
        if after < 0 || after >= latest {
            if after == latest {
                return Ok((self.floor, Vec::new()));
            }
            return Err(unavailable());
        }
        let floor = self
            .connection
            .query_row("SELECT MIN(seq) FROM events", [], |row| {
                row.get::<_, Option<i64>>(0)
            })
            .map_err(|_| unavailable())?
            .map(|seq| seq - 1)
            .unwrap_or(self.floor);
        if floor != self.floor || after < self.floor {
            return Err(unavailable());
        }
        let mut statement = self
            .connection
            .prepare("SELECT seq,payload FROM events WHERE seq>?1 ORDER BY seq LIMIT 64")
            .map_err(|_| unavailable())?;
        let mut rows = statement.query([after]).map_err(|_| unavailable())?;
        let mut expected = after + 1;
        let mut bytes = 0;
        let mut events = Vec::new();
        while let Some(row) = rows.next().map_err(|_| unavailable())? {
            let seq: i64 = row.get(0).map_err(|_| unavailable())?;
            let payload: String = row.get(1).map_err(|_| unavailable())?;
            if seq != expected || seq > latest {
                return Err(unavailable());
            }
            if !events.is_empty() && bytes + payload.len() > PAGE_BYTES {
                break;
            }
            bytes += payload.len();
            events.push(serde_json::from_str(&payload).map_err(|_| unavailable())?);
            expected += 1;
        }
        if events.is_empty() {
            return Err(unavailable());
        }
        Ok((floor, events))
    }
}

const QUEUED_EVENTS: usize = 64;

type Page = Result<(i64, Vec<TerminalEvent>)>;

enum Job {
    Append(i64, TerminalEvent),
    Page(i64, i64, SyncSender<Page>),
}

/// The journal on its own thread, so disk writes do not slow terminal parsing.
/// Reads use the same queue and therefore see every event appended before them.
pub(crate) struct Replay {
    jobs: Option<SyncSender<Job>>,
    worker: Option<JoinHandle<()>>,
    failed: Arc<AtomicBool>,
    floor: i64,
}

impl Replay {
    pub(crate) fn new_at(base: i64) -> Result<Self> {
        Self::start(Journal::new_at(base)?)
    }

    fn start(journal: Journal) -> Result<Self> {
        let (jobs, queue) = sync_channel(QUEUED_EVENTS);
        let failed = Arc::new(AtomicBool::new(false));
        let floor = journal.floor();
        let worker = std::thread::Builder::new()
            .name("prospero-replay".into())
            .spawn({
                let failed = failed.clone();
                move || run(journal, &queue, &failed)
            })
            .map_err(|_| unavailable())?;
        Ok(Self {
            jobs: Some(jobs),
            worker: Some(worker),
            failed,
            floor,
        })
    }

    pub(crate) const fn floor(&self) -> i64 {
        self.floor
    }

    /// Reports a failure of this or any earlier append, possibly late. A page
    /// request never returns events from a journal that has failed.
    pub(crate) fn append(&mut self, seq: i64, event: &TerminalEvent) -> Result<()> {
        if self.failed.load(Ordering::Acquire) {
            return Err(unavailable());
        }
        self.jobs
            .as_ref()
            .and_then(|jobs| jobs.send(Job::Append(seq, event.clone())).ok())
            .ok_or_else(unavailable)?;
        if let Some(floor) = pruned_floor(seq, self.floor) {
            self.floor = floor;
        }
        Ok(())
    }

    pub(crate) fn page(&self, after: i64, latest: i64) -> Page {
        let (reply, page) = sync_channel(1);
        self.jobs
            .as_ref()
            .and_then(|jobs| jobs.send(Job::Page(after, latest, reply)).ok())
            .ok_or_else(unavailable)?;
        page.recv().map_err(|_| unavailable())?
    }
}

impl Drop for Replay {
    fn drop(&mut self) {
        // Ending the queue ends the worker, which removes the journal files.
        self.jobs.take();
        if let Some(worker) = self.worker.take() {
            let _ = worker.join();
        }
    }
}

fn run(mut journal: Journal, queue: &Receiver<Job>, failed: &AtomicBool) {
    for job in queue {
        match job {
            Job::Append(seq, event) => {
                if !failed.load(Ordering::Relaxed) && journal.append(seq, &event).is_err() {
                    failed.store(true, Ordering::Release);
                }
            }
            Job::Page(after, latest, reply) => {
                let page = if failed.load(Ordering::Relaxed) {
                    Err(unavailable())
                } else {
                    journal.page(after, latest)
                };
                let _ = reply.send(page);
            }
        }
    }
}

const fn pruned_floor(seq: i64, floor: i64) -> Option<i64> {
    if seq.saturating_sub(floor) >= MAX_REPLAY_EVENTS + REPLAY_PRUNE_BATCH {
        Some(seq - MAX_REPLAY_EVENTS)
    } else {
        None
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn journal_reports_write_failure() {
        let mut replay = Journal::new().unwrap();
        replay
            .connection
            .execute_batch("DROP TABLE events")
            .unwrap();
        let event = TerminalEvent::Output {
            data_b64: "eA==".into(),
        };
        assert!(replay.append(1, &event).is_err());
    }

    #[test]
    fn journal_rejects_missing_and_unexpected_sequence_ranges() {
        let event = TerminalEvent::Output {
            data_b64: "eA==".into(),
        };
        let mut replay = Journal::new().unwrap();
        replay.append(1, &event).unwrap();
        assert!(replay.page(1, 2).is_err());
        replay.append(3, &event).unwrap();
        assert!(replay.page(0, 3).is_err());
        replay.append(2, &event).unwrap();
        assert!(replay.page(0, 2).is_err());
        replay
            .connection
            .execute("DELETE FROM events WHERE seq=1", [])
            .unwrap();
        assert!(replay.page(1, 3).is_err());
    }

    #[test]
    fn journal_cleans_database_and_sidecars_after_connection_closes() {
        let mut replay = Journal::new().unwrap();
        let directory = replay._directory.path().to_owned();
        replay
            .append(
                1,
                &TerminalEvent::Output {
                    data_b64: "eA==".into(),
                },
            )
            .unwrap();
        #[cfg(unix)]
        {
            assert_eq!(
                fs::metadata(&directory).unwrap().permissions().mode() & 0o077,
                0
            );
            for file in fs::read_dir(&directory).unwrap() {
                assert_eq!(
                    file.unwrap().metadata().unwrap().permissions().mode() & 0o077,
                    0
                );
            }
        }
        drop(replay);
        assert!(!directory.exists());
    }

    #[test]
    fn journal_prunes_in_batches_and_advances_floor() {
        let mut replay = Journal::new_at(10).unwrap();
        let event = TerminalEvent::Output {
            data_b64: "eA==".into(),
        };
        let total = MAX_REPLAY_EVENTS + REPLAY_PRUNE_BATCH + 25;
        for offset in 1..=total {
            replay.append(10 + offset, &event).unwrap();
        }
        assert!(replay.floor() > 10);
        let retained: i64 = replay
            .connection
            .query_row("SELECT count(*) FROM events", [], |row| row.get(0))
            .unwrap();
        assert!(retained <= MAX_REPLAY_EVENTS + REPLAY_PRUNE_BATCH);
        assert!(replay.page(10, 10 + total).is_err());
        let (floor, events) = replay.page(replay.floor(), 10 + total).unwrap();
        assert_eq!(floor, replay.floor());
        assert_eq!(events.len(), 64);
    }

    #[test]
    fn reads_see_every_queued_append_and_the_floor_matches_the_journal() {
        let mut replay = Replay::new_at(10).unwrap();
        let total = MAX_REPLAY_EVENTS + REPLAY_PRUNE_BATCH + 25;
        for offset in 1..=total {
            let event = TerminalEvent::Output {
                data_b64: offset.to_string(),
            };
            replay.append(10 + offset, &event).unwrap();
            if offset % 97 == 0 {
                let (floor, events) = replay.page(9 + offset, 10 + offset).unwrap();
                assert_eq!(floor, replay.floor());
                assert!(
                    matches!(&events[..], [TerminalEvent::Output { data_b64 }] if *data_b64 == offset.to_string())
                );
            }
        }
        assert!(replay.floor() > 10);
    }

    #[test]
    fn a_failed_write_never_yields_a_page_and_is_reported() {
        let journal = Journal::new().unwrap();
        journal
            .connection
            .execute_batch("DROP TABLE events")
            .unwrap();
        let directory = journal._directory.path().to_owned();
        let mut replay = Replay::start(journal).unwrap();
        let event = TerminalEvent::Output {
            data_b64: "eA==".into(),
        };
        let _ = replay.append(1, &event);
        assert!(replay.page(0, 1).is_err());
        assert!(replay.append(2, &event).is_err());
        drop(replay);
        assert!(!directory.exists());
    }
}
