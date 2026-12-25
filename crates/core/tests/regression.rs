use quick_core::*;
use serde_json::{json, Value};
fn decide(v: Value) -> Value {
    Engine::default().request(v.to_string().as_bytes()).unwrap()
}
#[test]
fn shared_fixtures() {
    let cases: Vec<Value> =
        serde_json::from_str(include_str!("../../../tests/fixtures/replay.json")).unwrap();
    for c in cases {
        let actual = decide(c.clone());
        for (field, out) in [
            ("id", "ids"),
            ("recentAt", "recentAt"),
            ("reasons", "reasons"),
        ] {
            let arr: Vec<_> = actual["items"]
                .as_array()
                .unwrap()
                .iter()
                .map(|p| p[field].clone())
                .collect();
            assert_eq!(json!(arr), c["expected"][out]);
        }
    }
}
fn event(n: u64, kind: &str) -> Event {
    Event {
        id: "A".into(),
        event_id: n.to_string(),
        at: 100,
        revision: n,
        kind: kind.into(),
        mtime: 10,
        file_kind: Some("pdf".into()),
        ..Event::default()
    }
}
#[test]
fn newest_write_survives_a_coalesced_batch() {
    let mut engine = Engine::default();
    let mut query = Context {
        now: 120,
        policy: "recent-v2".into(),
        limit: Some(5),
        ..Context::default()
    };
    for n in 1..=6 {
        let mut write = event(n, "changed");
        write.id = n.to_string();
        write.mtime = 40 + n as i64;
        engine.ingest(vec![write]);
    }
    let result = engine.suggest(&query);
    assert_eq!(result.items[0].id, "6");
    assert_eq!(result.items[0].recent_at, 100);
    assert_eq!(result.items.len(), 5);
    query.policy = "recent-v1".into();
    assert_eq!(engine.suggest(&query).items[0].id, "1");
    query.policy = "recent-v2".into();
    let mut download = event(7, "added");
    download.at = 110;
    download.mtime = 1;
    engine.ingest(vec![download]);
    assert_eq!(engine.suggest(&query).items[0].id, "A");
}
#[test]
fn lifecycle() {
    let mut e = Engine::default();
    let q = Context {
        now: 120,
        ..Context::default()
    };
    e.ingest(vec![event(1, "added"), event(2, "moved")]);
    assert_eq!(e.suggest(&q).items[0].recent_at, 100);
    assert!(!e.resolves("A", 1));
    e.ingest(vec![
        event(4, "removed"),
        event(3, "changed"),
        event(4, "added"),
    ]);
    assert!(e.suggest(&q).items.is_empty());
    e.ingest(vec![event(5, "snapshot")]);
    assert_eq!(e.suggest(&q).items[0].recent_at, 10);
    let mut last = event(6, "changed");
    last.availability = Some(false);
    e.ingest(vec![last]);
    assert!(!e.resolves("A", 6));
}
#[test]
fn types_and_session() {
    let mut e = Engine::default();
    e.ingest(vec![event(1, "added")]);
    let mut c = Context {
        now: 120,
        allowed_kinds: Some(vec![]),
        trigger: "auto".into(),
        ..Context::default()
    };
    assert!(e.suggest(&c).items.is_empty());
    c.allowed_kinds = Some(vec!["image".into()]);
    assert!(e.suggest(&c).items.is_empty());
    c.allowed_kinds = None;
    assert_eq!(e.suggest(&c).mode, "manual");
    c.verified = true;
    c.adaptive = true;
    c.policy = "context-v1".into();
    assert_eq!(e.suggest(&c).mode, "list");
}
#[test]
fn ablation() {
    let mut q = json!({"version":1,"events":[
        {"eventId":"x","at":600000,"id":"A","revision":1,"kind":"snapshot","mtime":600000},
        {"eventId":"y","at":0,"id":"B","revision":1,"kind":"added","generatedIn":"s"}],
        "query":{"now":600000,"policy":"context-v1","sessionId":"s","switchAt":10000,"adaptive":true}});
    let r = decide(q.clone());
    assert_eq!(r["mode"], "list");
    assert_eq!(r["items"][0]["id"], "B");
    assert_eq!(r["items"][0]["score"], 0.625);
    assert_eq!(r["items"][1]["score"], 0.55);
    q["query"]["sessionId"] = json!("other");
    q["query"]["switchAt"] = Value::Null;
    assert_eq!(decide(q)["items"][0]["id"], "A");
}
#[test]
fn page_ties_and_quiet() {
    assert_eq!(
        page(
            &[
                Page {
                    area: 5,
                    interior: 1
                },
                Page {
                    area: 5,
                    interior: 3
                }
            ],
            false
        ),
        Some(1)
    );
    assert_eq!(page(&[], false), None);
    let q = Context {
        now: 100,
        trigger: "auto".into(),
        verified: true,
        adaptive: true,
        ..Context::default()
    };
    assert_eq!(Engine::default().suggest(&q).mode, "quiet");
}
#[test]
fn gate_and_stale_actions() {
    use quick_core::session::*;
    let mut s = Session::default();
    let good = Evidence {
        standard_file_open: true,
        approved_host: true,
        foreground: true,
        fits: true,
        identity: true,
    };
    assert!(s.observe(1, good).is_none());
    s.trust(true);
    for e in [
        Evidence {
            standard_file_open: false,
            ..good
        },
        Evidence {
            approved_host: false,
            ..good
        },
        Evidence {
            foreground: false,
            ..good
        },
        Evidence {
            identity: false,
            ..good
        },
        Evidence {
            fits: false,
            ..good
        },
    ] {
        assert!(s.observe(1, e).is_none());
    }
    let first = s.observe(1, good).unwrap();
    assert!(!s.accepts(first));
    assert!(s.enter(first));
    assert!(s.accepts(first));
    s.close();
    assert!(s.observe(1, good).is_none());
    let second = s.observe(2, good).unwrap();
    assert!(s.enter(second));
    assert!(!s.accepts(first));
    s.trust(false);
    assert!(!s.accepts(second));
    assert_eq!(s.phase, Phase::Idle);
    s.manual();
    assert_eq!(s.phase, Phase::Manual);
    s.close();
    assert_eq!(s.phase, Phase::Idle);
}
#[test]
fn preference_uses_only_prior_explicit_choices() {
    let mut engine = Engine::default();
    let mut a = event(1, "snapshot");
    a.source_id = "source".into();
    engine.ingest(vec![a]);
    let mut c = Context {
        now: 200,
        host_class: Some("mail".into()),
        policy: "context-v1".into(),
        personalized: true,
        ..Context::default()
    };
    let signal = |at: i64, kind: &str| Event {
        id: "A".into(),
        revision: 1,
        at,
        event_id: format!("{}{}", at, kind),
        source_id: "source".into(),
        kind: kind.into(),
        evidence: "mail".into(),
        ..Event::default()
    };
    engine.ingest(vec![signal(190, "shown"), signal(240, "selected")]);
    assert!(!engine.suggest(&c).items[0].reasons.contains(&"history"));
    engine.ingest(vec![signal(191, "selected")]);
    assert!(engine.suggest(&c).items[0].reasons.contains(&"history"));
    c.personalized = false;
    assert!(!engine.suggest(&c).items[0].reasons.contains(&"history"));
}
#[test]
fn pasted_image_only_pinned_in_its_session() {
    let mut q = json!({"version":1,"events":[
        {"eventId":"p","at":10,"id":"P","revision":1,"kind":"paste","generatedIn":"s"},
        {"eventId":"n","at":20,"id":"N","revision":1,"kind":"added"}],
        "query":{"now":100,"sessionId":"s","policy":"recent-v1"}});
    assert_eq!(decide(q.clone())["items"][0]["id"], "P");
    q["query"]["sessionId"] = json!("other");
    assert_eq!(decide(q)["items"][0]["id"], "N");
}
