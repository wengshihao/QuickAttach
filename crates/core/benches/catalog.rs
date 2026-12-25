//! Exercise the identity ledger without macOS, disk or view construction.
use quick_core::{
    index::{Identity, RECENT_LIMIT},
    snapshot::{Edit, Metadata, Snapshot},
};
use std::{hint::black_box, time::Instant};

fn measure(name: &str, n: usize, mut operation: impl FnMut(usize)) {
    let mut timings = Vec::with_capacity(n);
    for i in 0..=n {
        let start = Instant::now();
        operation(i);
        if i > 0 {
            timings.push(start.elapsed().as_nanos())
        }
    }
    timings.sort_unstable();
    println!(
        "{name} n={n} median={}ns p95={}ns",
        timings[n / 2],
        timings[n * 95 / 100]
    );
}
fn main() {
    let id = |inode| Identity {
        inode,
        ..Default::default()
    };
    let ids: Vec<_> = (1..=600).map(id).collect();
    let metadata = |i: usize, _| Metadata {
        modified: i as i64,
        size: 1,
        ..Default::default()
    };
    let fresh = || {
        let mut ledger = Snapshot::default();
        assert!(ledger.apply(
            Edit {
                start: 0,
                end: 0,
                replacement: &ids
            },
            1000,
            metadata
        ));
        assert_eq!(black_box(ledger.publish(1, 1000)).len(), RECENT_LIMIT);
        ledger
    };
    measure("catalog-initial", 100, |_| {
        black_box(fresh());
    });
    let mut ledger = fresh();
    measure("catalog-warm", 1000, |i| {
        assert_eq!(
            black_box(ledger.publish(i as u64, 1000 + i as i64)).len(),
            RECENT_LIMIT
        );
    });
    measure("catalog-one-replaced", 1000, |i| {
        let item = id(if i % 2 == 0 { 601 } else { 1 });
        let now = 3000 + i as i64;
        assert!(ledger.apply(
            Edit {
                start: 0,
                end: 1,
                replacement: &[item]
            },
            now,
            metadata
        ));
        assert_eq!(black_box(ledger.publish(1, now)).len(), RECENT_LIMIT);
    });
}
