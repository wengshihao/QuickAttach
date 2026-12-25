//! Placement regressions from the original macOS smoke suite. Inputs here are
//! AX coordinates. Screen work areas and the result use AppKit coordinates.
use quick_core::placement::{place, Rect};

fn area(x: f64, y: f64, width: f64, height: f64) -> Rect {
    Rect {
        x,
        y,
        width,
        height,
    }
}

fn flip(r: Rect, top: f64) -> Rect {
    Rect {
        y: top - r.y - r.height,
        ..r
    }
}

fn contains(screen: Rect, r: Rect) -> bool {
    r.x >= screen.x
        && r.y >= screen.y
        && r.x + r.width <= screen.x + screen.width
        && r.y + r.height <= screen.y + screen.height
}

fn overlaps(a: Rect, b: Rect) -> bool {
    a.x < b.x + b.width && b.x < a.x + a.width && a.y < b.y + b.height && b.y < a.y + a.height
}

#[test]
fn side_switches_and_straddling_displays_preserve_the_active_screen() {
    let displays = [area(0., 30., 1870., 1020.), area(-1728., 0., 1728., 1090.)];
    let panel =
        |x, y, w, h| place(flip(area(x, y, w, h), 1080.), &displays, 3, &[]).map(|p| p.frame);
    let regular = |x, y| panel(x, y, 880., 448.).unwrap();
    assert_eq!(regular(495., 331.), area(1385., 537., 300., 212.));
    assert_eq!(regular(620., 331.).x, 1510.);
    let full = place(flip(displays[0], 1080.), &displays, 6, &[]).unwrap();
    assert_eq!(full.frame.x + full.frame.width, 1862.);
    assert_eq!(full.alternate.unwrap().x, 8.);
    let left = regular(-1155., 281.);
    assert!(left.x + left.width < 0.);
    let right = regular(985., 331.);
    assert!(right.x + right.width < 985.);
    assert_eq!(regular(-80., 100.).x, 810.);
    let mostly_left = regular(-800., 100.);
    assert_eq!(mostly_left.x + mostly_left.width, -810.);
    assert!(panel(5., 50., 1860., 980.).unwrap().y > 138.);
    assert_eq!(panel(50., 50., 100., 80.).unwrap().x, 160.);
    assert_eq!(panel(0., 0., 0., 0.), None);
    assert_eq!(panel(2495., 331., 880., 448.), None);
    let below = panel(50., 40., 1800., 400.).unwrap();
    assert!(below.y + below.height < 640.);
    assert!(panel(50., 600., 1800., 400.).unwrap().y > 480.);
}

#[test]
fn laptop_resizing_never_hides_the_list_or_covers_confirmation() {
    let display = area(0., 60., 1280., 700.);
    for count in [1, 2, 3, 4, 5, 6, 100] {
        for width in [600., 880., 900., 901., 1100., 1280., 1400.] {
            for height in [448., 484., 485., 700., 800.] {
                for offset in [-100., 0., 100.] {
                    let ax = area(
                        640. - width / 2. + offset,
                        390. - height / 2.,
                        width,
                        height,
                    );
                    let buttons = [240., 120.].map(|dx| {
                        flip(
                            area(ax.x + width - dx, ax.y + height - 54., 104., 32.),
                            800.,
                        )
                    });
                    let sheet = flip(ax, 800.);
                    let layout = place(sheet, &[display], count, &buttons)
                        .unwrap_or_else(|| panic!("missing {count} recommendations at {ax:?}"));
                    for frame in std::iter::once(layout.frame).chain(layout.alternate) {
                        assert!(contains(display, frame), "{layout:?} {sheet:?}");
                        assert!(
                            !buttons.iter().any(|b| overlaps(*b, frame)),
                            "{frame:?} {buttons:?}"
                        );
                        assert!(!overlaps(sheet, frame) || layout.alternate.is_some());
                        if width == 600. {
                            if offset > 0. {
                                assert!(frame.x + frame.width < sheet.x);
                            } else {
                                assert!(frame.x > sheet.x + width);
                            }
                        }
                    }
                }
            }
        }
    }
}
