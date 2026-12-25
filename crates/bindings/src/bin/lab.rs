use quick_core::Engine;
use serde_json::{json, Value};

fn replay(input: Value) -> Value {
    Engine::default()
        .request(&serde_json::to_vec(&input).unwrap())
        .unwrap()
}
fn main() {
    let events:Vec<_>=(0..3).map(|n|json!({"id":format!("ID{n}"),"eventId":format!("e{n}"),"mtime":100+n,"at":1100,"kind":if n==0{"added"}else{"snapshot"},"revision":1})).collect();
    let output = replay(json!({"version":1,"events":events,"query":{"now":1250}}));
    let ids: Vec<_> = output["items"]
        .as_array()
        .unwrap()
        .iter()
        .map(|v| &v["id"])
        .collect();
    assert_eq!(ids, ["ID0", "ID2", "ID1"]);
    let Some(root) = std::env::args_os().nth(1) else {
        println!("{}", output["items"]);
        return;
    };
    let root = std::path::PathBuf::from(root)
        .canonicalize()
        .expect("generated fixtures");
    let examples: Vec<Value> =
        serde_json::from_slice(&std::fs::read(root.parent().unwrap().join("replay.json")).unwrap())
            .unwrap();
    for mut example in examples {
        example["version"] = 1.into();
        let expected = example["expected"].take();
        let actual = replay(example);
        for (field, key) in [
            ("id", "ids"),
            ("recentAt", "recentAt"),
            ("reasons", "reasons"),
        ] {
            let values = actual["items"]
                .as_array()
                .unwrap()
                .iter()
                .map(|v| v[field].clone())
                .collect();
            assert_eq!(Value::Array(values), expected[key]);
        }
    }
    #[cfg(target_os = "macos")]
    objc2::rc::autoreleasepool(|_| println!("{}", quick_bridge::fixture_report(&root)));
}
