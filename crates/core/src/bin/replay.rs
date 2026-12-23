use quick_core::Engine;
use std::io::{self, BufRead};
fn main() {
    for input in io::stdin().lock().lines() {
        let line = input.expect("read scenario");
        let answer = Engine::default()
            .request(line.as_bytes())
            .expect("valid scenario");
        println!("{}", answer);
    }
}
