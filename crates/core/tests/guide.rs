use quick_core::placement::{access_guide, Direction::*, Rect};
fn rect(x: f64, y: f64, width: f64, height: f64) -> Rect {
    Rect {
        x,
        y,
        width,
        height,
    }
}
#[test]
fn access_strip_stays_on_the_settings_display() {
    let left = rect(-1600., -100., 1600., 960.);
    let primary = rect(0., 0., 1440., 878.);
    for (window, screen, expected) in [
        (rect(-940., 200., 740., 600.), left, Up),
        (rect(-605., 0., 940., 640.), left, Up),
        (rect(100., 20., 800., 540.), primary, Down),
        (rect(100., 20., 800., 820.), primary, Left),
        (rect(530., 20., 800., 820.), primary, Right),
        (primary, primary, Up),
    ] {
        let (guide, direction) = access_guide(window, &[primary, left]).unwrap();
        assert_eq!(direction, expected);
        assert!(guide.x >= screen.x && guide.y >= screen.y);
        assert!(guide.x + guide.width <= screen.x + screen.width);
        assert!(guide.y + guide.height <= screen.y + screen.height);
    }
    assert!(access_guide(rect(3000., 100., 500., 500.), &[primary, left]).is_none());
    assert!(access_guide(primary, &[rect(0., 0., 400., 600.)]).is_none());
    assert!(access_guide(primary, &[]).is_none());
}
