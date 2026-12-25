use quick_core::{
    index::{Identity, Sample, SOURCE_LIMIT},
    runtime::{Effect, Library, Signal},
    snapshot::{Edit, Metadata, Snapshot},
};
fn id(inode: u64) -> Identity {
    Identity {
        inode,
        ..Default::default()
    }
}
fn file(n: u64) -> Sample {
    Sample {
        identity: id(n),
        modified: n as i64,
        stable: 1,
        ..Default::default()
    }
}

#[test]
fn prime_empty_full_retry_and_queued_audit() {
    let mut lib = Library::default();
    assert_eq!(lib.request(Signal::Prime, 10.).effect, Effect::Read);
    assert!(lib.shallow() && !lib.publish_on_open());
    assert_eq!(lib.sampled(true).effect, Effect::Read);
    assert!(lib.full() && !lib.shallow());
    assert_eq!(lib.audit_delay(10., true), None);
    assert_eq!(lib.sampled(false).delay, 0.110);
    let mut files = [file(1), file(2)];
    files[1].stable = 0;
    let mut seen = vec![];
    let cycle = lib.settle(&files, 1, 500, |row, prev| {
        seen.push((row.index, row.retry, prev));
        true
    });
    assert_eq!(seen, [(0, 0, None), (1, 1, None)]);
    let step = lib.completed(cycle, 10.14);
    assert!(step.publish && lib.publish_on_open());
    assert_eq!((step.effect, step.delay), (Effect::Verify, 0.11));
    let ticket = lib.ticket();
    assert_eq!(lib.request(Signal::Audit, 10.2).effect, Effect::None);
    files[1].stable = 1;
    let cycle = lib.settle(&files, 1, 600, |row, prev| {
        assert_eq!(prev, (row.index == 0).then_some(0));
        true
    });
    assert_eq!(lib.completed(cycle, 10.28).effect, Effect::Read);
    assert!(lib.full() && lib.ticket() != ticket);
    let cycle = lib.settle(&files, 1, 700, |_, _| true);
    assert_eq!(lib.completed(cycle, 10.45).effect, Effect::Audit);
    assert!(!lib.busy());
    assert_eq!(lib.audit_delay(10.45, true), Some(3.));
    assert_eq!(lib.audit_delay(10.45, false), Some(180.));
}

#[test]
fn partial_results_coalescing_and_cancellation() {
    let mut lib = Library::default();
    lib.request(Signal::Prime, 1.);
    assert_eq!(lib.sampled(false).effect, Effect::Verify);
    let cycle = lib.settle(&[file(1)], 1, 300, |_, _| true);
    let step = lib.completed(cycle, 1.2);
    assert!(step.publish && lib.full() && !lib.shallow());
    assert_eq!(step.effect, Effect::Read);
    let cycle = lib.settle(&[file(2), file(1)], 1, 400, |_, _| true);
    lib.completed(cycle, 1.7);
    assert!(lib.audit_delay(1.7, true).unwrap() > 7.);
    assert_eq!(lib.request(Signal::Event, 2.).effect, Effect::Read);
    let ticket = lib.ticket();
    assert!(lib.incremental());
    assert_eq!(lib.request(Signal::Event, 2.1).effect, Effect::None);
    assert_eq!(lib.request(Signal::Reconcile, 2.2).effect, Effect::None);
    assert!(lib.busy() && !lib.incremental() && !lib.full());
    assert_eq!(lib.ticket(), ticket);
    assert_eq!(lib.request(Signal::Reset, 2.3).effect, Effect::Read);
    assert_ne!(lib.ticket(), ticket);
}

#[test]
fn unavailable_rows_are_backfilled_and_large_deletions_refill_once() {
    let mut files = (1..=203).map(file).collect::<Vec<_>>();
    files.push(Sample {
        source: 1,
        ..file(204)
    });
    let mut lib = Library::default();
    lib.request(Signal::Reset, 0.);
    let mut accepted = vec![];
    let cycle = lib.settle(&files, 2, 500, |row, _| {
        if [201, 202].contains(&row.index) {
            return false;
        }
        accepted.push(row.index);
        true
    });
    assert_eq!(accepted.len(), SOURCE_LIMIT + 1);
    assert_eq!(
        (
            accepted[0],
            accepted[SOURCE_LIMIT - 1],
            accepted[SOURCE_LIMIT]
        ),
        (200, 1, 203)
    );
    assert_eq!(lib.completed(cycle, 0.12).effect, Effect::Audit);
    lib.request(Signal::Event, 1.);
    let cycle = lib.settle(&files[..2], 2, 550, |_, _| true);
    assert_eq!(lib.completed(cycle, 1.12).effect, Effect::Read);
    assert!(lib.full());
    let cycle = lib.settle(&files[..2], 2, 600, |_, _| true);
    assert_eq!(lib.completed(cycle, 1.25).effect, Effect::Audit);
}

#[test]
fn edited_range_can_overlap_an_unchanged_suffix_and_move_a_paste() {
    let mut snap = Snapshot::default();
    let initial = [id(1), id(2), id(3)];
    assert!(snap.apply(
        Edit {
            start: 0,
            end: 0,
            replacement: &initial
        },
        50,
        |i, old| {
            assert_eq!(old, None);
            Metadata {
                modified: 10 + i as i64,
                temporary: (i == 2) as u8,
                session: 7,
                family: 1,
                ..Default::default()
            }
        }
    ));
    assert!(snap.picks(7, 100)[0].pinned);
    assert!(!snap.picks(8, 100)[0].pinned);
    // Frame [2,2,3]. Reject the fast path and keep the first instance of 2.
    let mut seen = vec![];
    assert!(snap.apply(
        Edit {
            start: 0,
            end: 1,
            replacement: &[id(2)]
        },
        71,
        |i, old| {
            seen.push((i, old));
            Metadata {
                unchanged: 1,
                ..Default::default()
            }
        }
    ));
    assert_eq!(seen, [(0, Some(1)), (2, Some(2))]);
    let rows = snap.picks(7, 80);
    assert_eq!(rows.len(), 2);
    assert_eq!((rows[0].slot, rows[1].slot), (2, 0));
    assert!(rows.iter().all(|r| r.conflict == Some("1")));
    assert!(snap.apply(
        Edit {
            start: 0,
            end: 2,
            replacement: &[]
        },
        90,
        |i, old| {
            assert_eq!((i, old), (0, Some(2)));
            Metadata {
                unchanged: 1,
                ..Default::default()
            }
        }
    ));
    assert_eq!(snap.picks(7, 100)[0].conflict, None);
    assert!(!snap.apply(
        Edit {
            start: 0,
            end: 2,
            replacement: &[]
        },
        100,
        |_, _| unreachable!()
    ));
    assert!(snap.apply(
        Edit {
            start: 0,
            end: 1,
            replacement: &[]
        },
        101,
        |_, _| unreachable!()
    ));
    assert!(snap.picks(7, 102).is_empty());
}

#[test]
fn hard_links_watcher_duplicates_and_new_rows_are_paired_by_identity() {
    let mut lib = Library::default();
    lib.request(Signal::Reset, 0.);
    let mut inspected = vec![];
    let mut accepted = vec![];
    let cycle = lib.observe(
        &[id(2), id(1), id(1)],
        &[id(1), id(1), id(2), id(3)],
        1,
        500,
        |i, old| {
            inspected.push((i, old));
            file(i as u64)
        },
        |row, previous| {
            accepted.push((row.index, row.retry, previous));
            true
        },
    );
    assert_eq!(inspected, [(0, Some(1)), (2, Some(0)), (3, None)]);
    assert_eq!(accepted, [(2, 0, None), (0, 0, None), (3, 1, None)]);
    assert_eq!(lib.completed(cycle, 0.15).effect, Effect::Verify);
    let mut slots = vec![];
    lib.observe(
        &[id(1), id(2)],
        &[id(2), id(1)],
        1,
        600,
        |i, _| Sample {
            notified: (i == 1) as u8,
            ..file(5)
        },
        |row, old| {
            slots.push((row.index, old));
            true
        },
    );
    slots.sort();
    assert_eq!(slots, [(0, Some(0)), (1, None)]);
}

/// Compare compact edits with rebuilding the complete input. Duplicate
/// identities can enter or leave either end of an otherwise shared suffix.
#[test]
fn incremental_frames_match_full_frames_across_the_top_100_cutoff() {
    let mut edited = Snapshot::default();
    let mut full = Snapshot::default();
    let mut rows: Vec<_> = (0..135).map(id).collect();
    let mut end = 0;
    let mut start = 0;
    let mut stop = rows.len();
    for round in 0..256 {
        let now = 5000 + round as i64;
        for (snapshot, part) in [(&mut edited, true), (&mut full, false)] {
            let edit = if part {
                Edit {
                    start,
                    end,
                    replacement: &rows[start..stop],
                }
            } else {
                Edit {
                    start: 0,
                    end: end + rows.len() - stop,
                    replacement: &rows,
                }
            };
            assert!(snapshot.apply(edit, now, |i, old| {
                let n = rows[i].inode;
                Metadata {
                    modified: (n % 17) as i64,
                    family: n % 9,
                    session: 2,
                    temporary: (n % 23 == 0) as u8,
                    observed: (n % 3 == 0) as u8,
                    observed_at: now - 100,
                    unchanged: old.is_some() as u8,
                    ..Default::default()
                }
            }));
        }
        let collect = |frame: &Snapshot| {
            frame
                .picks(round as u64 % 3, now)
                .into_iter()
                .map(|r| {
                    (
                        r.slot,
                        r.id.to_owned(),
                        r.revision,
                        r.recent,
                        r.pinned,
                        r.observed,
                        r.conflict.map(str::to_owned),
                    )
                })
                .collect::<Vec<_>>()
        };
        assert_eq!(collect(&edited), collect(&full), "edit {round}");
        start = round * 17 % rows.len();
        end = (start + round % 3).min(rows.len());
        stop = start + (round + 1) % 3;
        rows.splice(
            start..end,
            (start..stop).map(|i| id(((round * 7 + i) % 157) as u64)),
        );
    }
}

#[test]
fn cached_publications_follow_sequential_events_even_across_clock_corrections() {
    use quick_core::{Change, LiveCatalog};
    let mut oracle = LiveCatalog::default();
    let mut snapshot = Snapshot::default();
    let mut previous = 0;
    let key = |k: Identity| format!("{}.{}.{}.{}", k.device, k.inode, k.birth, k.birth_ns);
    for generation in 1..=4 {
        let start = generation * 7;
        let mut ids: Vec<_> = (start..start + 151).map(id).collect();
        ids.push(ids[7]); // overlapping grant: only first occurrence wins
        if previous > 0 {
            for inode in start - 7..start {
                assert!(oracle.record(
                    &key(id(inode)),
                    Change {
                        removed: 1,
                        ..Default::default()
                    },
                    "",
                    ""
                ));
            }
        }
        let now = 500 + generation as i64;
        let edit = Edit {
            start: 0,
            end: previous,
            replacement: &ids,
        };
        assert!(snapshot.apply(edit, now, |slot, prev| {
            assert_ne!(slot, 151);
            let k = ids[slot];
            let n = k.inode;
            let pasted = n % 13 == 0;
            let change = Change {
                revision: generation,
                now,
                modified: 410 + (n % 103) as i64,
                size: if n % 3 == 0 { generation } else { n },
                observed: u8::from(n % 5 == 0 && generation < 3),
                observed_at: now - 4,
                temporary: pasted.into(),
                relocated: u8::from(prev.is_some() && generation == 3),
                ..Default::default()
            };
            let family = if n % 4 == 1 { n % 32 } else { 0 };
            let group = if family == 0 {
                String::new()
            } else {
                family.to_string()
            };
            assert!(oracle.record(&key(k), change, &group, if pasted { "2" } else { "" }));
            Metadata {
                observed: change.observed,
                observed_at: change.observed_at,
                temporary: change.temporary,
                modified: change.modified,
                relocated: change.relocated,
                size: change.size,
                family,
                session: if pasted { 2 } else { 0 },
                ..Default::default()
            }
        }));
        previous = ids.len();
        for (session, time) in [
            (1, now),
            (2, 520),
            (2, 530),
            (2, now - 2),
            (2, 540),
            (1, 550),
            (1, 560),
        ] {
            let expected = oracle.recent(&session.to_string(), time, 100);
            let actual = snapshot.publish(session, time);
            assert_eq!(actual.len(), expected.len());
            for (row, reference) in actual.iter().zip(expected) {
                assert_eq!(key(ids[row.slot]), reference.id);
                assert_eq!(row.revision, reference.revision);
                assert_eq!(row.recent, reference.recent);
                assert_eq!(row.observed != 0, reference.observed);
                assert_eq!(row.pinned != 0, reference.pinned);
                assert_eq!(row.score, reference.score);
                assert_eq!(
                    row.conflict,
                    reference.conflict.map_or(0, |g| g.parse().unwrap())
                );
            }
        }
    }
}
