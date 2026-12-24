use quick_core::index::{Identity, Index, Sample};
use quick_core::pdf::difference;
use quick_core::placement::{place, Rect};
use quick_core::Page;

fn sample(inode: u64, modified: i64) -> Sample {
    Sample {
        identity: Identity {
            inode,
            ..Default::default()
        },
        modified,
        stable: 1,
        ..Default::default()
    }
}

#[test]
fn ordered_per_source_with_canonical_textual_ties_and_retries() {
    let mut index = Index::default();
    let input = [
        sample(2, 14),
        sample(10, 16),
        Sample {
            source: 1,
            ..sample(3, 100)
        },
        Sample {
            stable: 0,
            notified: 1,
            ..sample(99, 17)
        },
        sample(1, 1),
    ];
    let rows = index.plan(&input, 12, true);
    // Both times are in the future, and lexical "10" precedes "2".
    assert_eq!(
        rows.iter().map(|r| r.index).collect::<Vec<_>>(),
        [1, 0, 4, 2, 3]
    );
    assert_eq!(rows.last().unwrap().retry, 1);
    assert!(rows.iter().all(|r| r.observed == 0));
    let saved = Sample {
        stable: 1,
        ..input[3]
    };
    let settled = index.plan(&[saved], 20, false);
    assert_eq!(settled[0].observed_at, 20);
    assert_eq!(index.plan(&[saved], 50, false)[0].observed_at, 20);
}

#[test]
fn preserve_cold_stamps_and_dont_promote_unobserved_writes() {
    let mut index = Index::default();
    let a = sample(5, 1);
    let b = sample(4, 2);
    index.plan(&[a, b], 10, true);
    index.plan(&[b], 11, false);
    // An event without a content change (e.g. Finder tag) is not a save.
    let event = Sample { notified: 1, ..a };
    assert_eq!(index.plan(&[event, b], 12, false)[0].index, 1);
    let edit = Sample {
        mtime_ns: 22,
        ..event
    };
    let result = index.plan(&[edit, b], 13, false);
    assert_eq!((result[0].index, result[0].observed_at), (0, 13));
    assert_eq!(index.plan(&[edit, b], 14, true)[0].observed_at, 13);
    let missed = Sample { size: 1, ..a };
    let audit = index.plan(&[missed, b], 20, true);
    assert_eq!(audit[0].index, 1);
    assert!(audit.iter().all(|r| r.observed == 0));
    index.plan(&[], 21, true);
    let event = Sample {
        notified: 1,
        ..missed
    };
    assert_eq!(index.plan(&[event], 22, false)[0].observed_at, 22);
}

#[test]
fn cold_memory_sweep_only_after_limit() {
    let mut index = Index::default();
    let samples: Vec<_> = (0..1025).map(|i| sample(i, i as i64)).collect();
    index.plan(&samples[..1024], 5000, false);
    assert!(!index.needs_sweep());
    index.plan(&samples[1024..], 5001, false);
    assert!(index.needs_sweep());
    index.plan(&[], 5002, true);
    assert!(!index.needs_sweep());
}

#[test]
fn rgb_threshold_margin_and_bad_lengths() {
    let a = [0u8; 80];
    let mut b = a;
    b[0] = 13; // header
    b[4] = 12; // threshold
    b[8 + 3] = 250; // alpha
    b[12 + 1] = 225; // first interior row
    b[64 + 2] = 255; // last interior row
    b[68] = 42; // footer
    assert_eq!(
        difference(&a, &b, 1, 20),
        Some(Page {
            area: 4,
            interior: 2
        })
    );
    assert_eq!(difference(&b, &a, 1, 20), difference(&a, &b, 1, 20));
    assert_eq!(difference(&a, &a, 1, 20), Some(Page::default()));
    assert!(difference(&a, &b[1..], 1, 20).is_none());
    assert!(difference(&[], &[], 0, 0).is_none());
    assert!(difference(&[], &[], usize::MAX, 1).is_none());
}

#[test]
fn panel_respects_display_order_and_actions() {
    let screen = Rect {
        x: 0.0,
        y: 0.0,
        width: 1280.0,
        height: 800.0,
    };
    let second = Rect {
        x: -1280.0,
        ..screen
    };
    let sheet = Rect {
        x: -300.0,
        y: 200.0,
        width: 600.0,
        height: 400.0,
    };
    let screens = [screen, second];
    assert_eq!(place(sheet, &screens, 9, &[]).unwrap().frame.x, 310.0);
    assert!(place(sheet, &[], 4, &[]).is_none());
    assert!(place(screen, &screens, 0, &[]).is_none());
    assert!(place(
        Rect {
            x: 2000.0,
            ..screen
        },
        &screens,
        3,
        &[]
    )
    .is_none());
    assert!(
        place(
            Rect {
                y: 240.0,
                height: 400.0,
                ..screen
            },
            &screens,
            3,
            &[]
        )
        .unwrap()
        .horizontal
    );
    let button = Rect {
        x: 1100.0,
        y: 120.0,
        width: 100.0,
        height: 40.0,
    };
    let p = place(screen, &screens, 5, &[button]).unwrap();
    assert!(p.frame.y >= button.y + button.height + 10.0);
    assert!(p.alternate.unwrap().x < p.frame.x);
}

#[test]
fn refill_depends_on_accepted_counts_and_resets_after_full_scan() {
    let mut index = Index::default();
    assert!(!index.finish(&[200, 30]));
    assert!(!index.finish(&[100, 0]));
    assert!(index.finish(&[99, 12]));
    index.plan(&[], 55, true);
    assert!(!index.finish(&[99, 12]));
}

#[test]
fn change_classification_keeps_old_time_for_moves_but_not_edits() {
    use quick_core::{Change, LiveCatalog};
    let mut live = LiveCatalog::default();
    let mut edit = Change {
        revision: 1,
        now: 101,
        modified: 50,
        size: 3,
        observed: 1,
        observed_at: 100,
        ..Default::default()
    };
    assert!(live.record("1", edit, "", ""));
    edit.relocated = 1;
    edit.revision += 1;
    edit.now = 110;
    edit.observed_at = 200;
    assert!(live.record("1", edit, "", ""));
    assert_eq!(live.recent("s", 120, 1)[0].recent, 100);
    edit.revision += 1;
    edit.size = 4;
    assert!(live.record("1", edit, "", ""));
    assert_eq!(live.recent("s", 120, 1)[0].recent, 110);
    edit.removed = 1;
    assert!(live.record("1", edit, "", ""));
    assert!(live.recent("s", 120, 1).is_empty());
}
