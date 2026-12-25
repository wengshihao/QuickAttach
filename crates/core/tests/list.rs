use quick_core::list::*;

#[test]
fn scrolling_then_keyboard_input_uses_the_visible_page() {
    assert_eq!(navigate(100, 35., Some(1), Key::Number(3)).select, Some(37));
    assert_eq!(navigate(100, 35., Some(1), Key::Down).select, Some(35));
    assert_eq!(navigate(100, 35., Some(1), Key::Up).select, Some(39));
    assert_eq!(
        navigate(100, 35., Some(38), Key::PageDown),
        Movement {
            scroll: Some(40),
            select: Some(43)
        }
    );
    assert_eq!(
        navigate(100, 94., Some(98), Key::PageDown),
        Movement {
            scroll: Some(95),
            select: Some(99)
        }
    );
    assert_eq!(navigate(3, 0., None, Key::Number(4)), Movement::default());
    assert_eq!(navigate(0, 0., None, Key::End), Movement::default());
    assert_eq!(hover_target(3, 10, Some((0, 2))), Some(5));
    assert_eq!(hover_target(3, 10, Some((6, 0))), Some(0));
    assert_eq!(hover_target(3, 0, None), None);
}

#[test]
fn fractional_cards_gaps_and_accessible_ranges() {
    for width in [184., 246., 399., 760., 852., 1440.] {
        for count in [1, 2, 5, 80, 100] {
            let g = Geometry::new(count, width, 52., 4., true);
            for i in 0..count {
                let card = g.row(i);
                assert_eq!(g.hit(count, card.x), Some(i));
                assert_eq!(g.hit(count, card.x + card.width - 0.5), Some(i));
                assert_eq!(g.hit(count, card.x + card.width), None);
            }
        }
    }
    let g = Geometry::new(100, 380., 60., 4., false);
    assert_eq!(
        g.viewport(100, 64. * 35., 316., false),
        Viewport {
            first: 35,
            last: 39,
            begin: 34,
            end: 41
        }
    );
    assert_eq!(
        g.viewport(100, 64. * 35., 316., true),
        Viewport {
            first: 35,
            last: 39,
            begin: 0,
            end: 100
        }
    );
    assert_eq!(g.viewport(0, 0., 316., false), Viewport::default());
    assert_eq!(g.hit(100, -0.1), None);
    assert_eq!(g.hit(100, 64. * 100.), None);
}

#[test]
fn shared_folder_names_need_only_the_shortest_distinct_suffix() {
    assert_eq!(
        suffix_lengths(&[&[0, 1, 2, 3], &[0, 4, 2, 3], &[0, 1, 2], &[0, 1, 9]]),
        [3, 3, 1, 1]
    );
    assert_eq!(suffix_lengths(&[&[1], &[2, 1]]), [0, 2]);
    assert_eq!(suffix_lengths(&[&[0, 1], &[0, 1]]), [0, 0]);
}

#[test]
fn local_shortcuts_must_not_steal_editing_or_global_bindings() {
    assert_eq!(shortcut(b'c', COMMAND, None), Chord::StandardEdit);
    assert_eq!(shortcut(b'V', COMMAND, None), Chord::StandardEdit);
    assert_eq!(shortcut(b'c', COMMAND | OPTION, None), Chord::Available);
    assert_eq!(shortcut(b'1', 0, None), Chord::Reserved);
    assert_eq!(shortcut(b'a', OPTION | SHIFT, Some(b'A')), Chord::Reserved);
    assert_eq!(shortcut(b' ', OPTION | SHIFT, Some(b' ')), Chord::Reserved);
    assert_eq!(shortcut(b' ', 0, None), Chord::Available);
    assert_eq!(shortcut(b'\r', 0, None), Chord::Available);
}
