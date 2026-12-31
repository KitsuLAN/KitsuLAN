// SPDX-License-Identifier: AGPL-3.0-or-later
//! Each pinned session handles one request at a time. Only the coordinator writes
//! the contiguous prefix, so a failed lane cannot leave holes in a checkpoint.
use super::{Cancellation, Duration, Error, Instant, MIB};
use std::{
    collections::{BTreeMap, VecDeque},
    ops::Range,
    sync::mpsc,
    thread,
};

pub(super) const LANES: usize = 4;
const WINDOW: u64 = 2 * LANES as u64 * MIB;

#[derive(Default)]
pub(super) struct Sample {
    pub bytes: u64,
    pub elapsed: Duration,
    pub failed: bool,
}

pub(super) fn receive<F>(
    readers: Vec<F>,
    offset: &mut u64,
    size: u64,
    cancel: &Cancellation,
    mut observe: impl FnMut(usize, &Sample),
    mut append: impl FnMut(&[u8]) -> Result<(), Error>,
    mut progress: impl FnMut(u64) -> bool,
) -> Result<Vec<Sample>, Error>
where
    F: Fn(Range<u64>) -> Result<Vec<u8>, Error> + Send,
{
    if readers.is_empty() || readers.len() > LANES || *offset > size {
        return Err(Error::Invalid);
    }
    thread::scope(|scope| {
        let (send, results) = mpsc::channel();
        let mut jobs = Vec::new();
        let mut samples = Vec::new();
        for (index, read) in readers.into_iter().enumerate() {
            let (submit, queue) = mpsc::channel::<Range<u64>>();
            let send = send.clone();
            thread::Builder::new().spawn_scoped(scope, move || {
                while let Ok(range) = queue.recv() {
                    if cancel.cancelled() {
                        break;
                    }
                    let started = Instant::now();
                    let block = read(range.clone());
                    let failed = block.is_err();
                    if send.send((index, range, block, started.elapsed())).is_err() || failed {
                        break;
                    }
                }
            })?;
            jobs.push(submit);
            samples.push(Sample::default());
        }
        drop(send);
        let mut idle: VecDeque<_> = (0..jobs.len()).collect();
        let mut pending = BTreeMap::new();
        let mut retry = VecDeque::new();
        let mut next = *offset;
        let mut active = 0;
        let mut last = Instant::now();
        while *offset < size {
            if cancel.cancelled() {
                return Err(Error::Cancelled);
            }
            while let Some(&index) = idle.front() {
                let range = if let Some(range) = retry.pop_front() {
                    range
                } else if next < size && next - *offset < WINDOW {
                    let start = next;
                    next = (next + MIB).min(size);
                    start..next
                } else {
                    break;
                };
                idle.pop_front();
                jobs[index].send(range).map_err(|_| Error::Cancelled)?;
                active += 1;
            }
            if active == 0 {
                break;
            }
            let (index, range, block, elapsed) =
                match results.recv_timeout(Duration::from_millis(100)) {
                    Ok(result) => result,
                    Err(mpsc::RecvTimeoutError::Timeout) => continue,
                    Err(_) => return Err(Error::Transport),
                };
            active -= 1;
            let sample = &mut samples[index];
            let bytes = range.end - range.start;
            match block {
                Ok(data) if data.len() as u64 == bytes => {
                    sample.bytes += bytes;
                    sample.elapsed += elapsed;
                    idle.push_back(index);
                    pending.insert(range.start, data);
                }
                _ => {
                    sample.failed = true;
                    retry.push_back(range);
                }
            }
            observe(index, sample);
            while let Some(data) = pending.remove(offset) {
                if cancel.cancelled() {
                    return Err(Error::Cancelled);
                }
                append(&data)?;
                *offset += data.len() as u64;
                if last.elapsed() >= Duration::from_millis(150) || *offset == MIB || *offset == size
                {
                    if !progress(*offset) {
                        return Err(Error::Cancelled);
                    }
                    last = Instant::now();
                }
            }
        }
        Ok(samples)
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn fast_lane_fills_bounded_window_and_repairs_failed_first_range() {
        let (signal, gate) = mpsc::channel();
        let size = WINDOW + 3 * MIB + 5;
        let mut offset = MIB;
        let mut written = Vec::new();
        let readers = [Some(gate), None]
            .into_iter()
            .map(|gate| {
                let signal = signal.clone();
                move |r: Range<u64>| {
                    if let Some(gate) = &gate {
                        gate.recv_timeout(Duration::from_secs(3)).unwrap();
                        return Err(Error::Integrity);
                    }
                    if r.start == WINDOW {
                        signal.send(()).unwrap();
                    }
                    Ok(vec![(r.start / MIB) as u8; (r.end - r.start) as usize])
                }
            })
            .collect();
        let samples = receive(
            readers,
            &mut offset,
            size,
            &Cancellation::default(),
            |_, _| {},
            |bytes| {
                written.push((bytes[0], bytes.len()));
                Ok(())
            },
            |_| true,
        )
        .unwrap();
        assert_eq!(offset, size);
        assert!(samples[0].failed);
        assert_eq!(samples[1].bytes, size - MIB);
        assert_eq!(
            written.iter().map(|v| v.0).collect::<Vec<_>>(),
            (1..=11).collect::<Vec<_>>()
        );
        assert_eq!(written.last().unwrap().1, 5);
    }

    #[test]
    fn failures_leave_only_the_contiguous_prefix() {
        let readers = (0..LANES)
            .map(|_| {
                move |r: Range<u64>| {
                    if r.start == MIB {
                        return Err(Error::Transport);
                    }
                    Ok(vec![0; MIB as usize])
                }
            })
            .collect();
        let mut offset = 0;
        let mut writes = 0;
        let samples = receive(
            readers,
            &mut offset,
            WINDOW,
            &Cancellation::default(),
            |_, _| {},
            |_| {
                writes += 1;
                Ok(())
            },
            |_| true,
        )
        .unwrap();
        assert_eq!((writes, offset), (1, MIB));
        assert!(samples.iter().all(|s| s.failed));
    }

    #[test]
    fn cancellation_stops_publication_even_with_buffered_blocks() {
        let readers = (0..LANES)
            .map(|_| move |_: Range<u64>| Ok(vec![0; MIB as usize]))
            .collect();
        let mut offset = 0;
        let result = receive(
            readers,
            &mut offset,
            WINDOW,
            &Cancellation::default(),
            |_, _| {},
            |_| Ok(()),
            |_| false,
        );
        assert!(matches!(result, Err(Error::Cancelled)));
        assert_eq!(offset, MIB);
    }
}
