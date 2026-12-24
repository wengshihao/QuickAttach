use quick_core::{Context, Engine, Event, LiveCatalog};

/// Compare the live adapter with the replay engine across snapshots, rename,
/// rollback of the wall clock, pinned images, removals and ties across the cutoff.
#[test]
fn live_matches_recent_v2() {
    let mut live = LiveCatalog::default();
    let mut reference = Engine::default();
    for revision in 1..=5 {
        for n in 0..625 {
            if revision != 1 && n % 5 != 0 {
                continue;
            }
            let kind = match revision {
                1 if n % 57 == 0 => "paste",
                1 if n % 3 == 0 => "added",
                1 => "snapshot",
                2 => "changed",
                3 => "moved",
                4 => "removed",
                _ => "snapshot",
            };
            let event = Event {
                id: format!("f{n}"),
                event_id: format!("f{n}-{revision}"),
                kind: kind.to_owned(),
                at: 200 + (n % 3),
                revision,
                mtime: 100 + (n % 153),
                group: (n % 4 == 0).then(|| format!("group{}", n % 400)),
                generated_in: (kind == "paste").then(|| "current".to_string()),
                ..Event::default()
            };
            assert!(live.update(event.clone()));
            reference.ingest(vec![event]);
        }
        for (now, session, limit) in [
            (199, "current", 100),
            (201, "current", 5),
            (202, "current", 100),
            (203, "next", 100),
            (250, "", 0),
            (i64::MAX, "next", 1000),
        ] {
            let query = Context {
                now,
                session_id: session.to_string(),
                limit: Some(limit),
                policy: "recent-v2".into(),
                ..Context::default()
            };
            let original = reference.suggest(&query);
            let fast = live.recent(session, now, limit);
            assert_eq!(fast.len(), original.items.len());
            for (a, b) in fast.iter().zip(original.items.iter()) {
                assert_eq!(a.id, b.id);
                assert_eq!(a.revision, b.revision);
                assert_eq!(a.recent, b.recent_at);
                assert_eq!(a.score, b.score);
                assert_eq!(a.observed, b.reasons.contains(&"observed"));
                assert_eq!(a.pinned, b.reasons.contains(&"pinned"));
                assert_eq!(a.conflict, b.conflict_group.as_deref());
            }
        }
    }
}
