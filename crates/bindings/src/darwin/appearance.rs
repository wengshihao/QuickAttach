//! Shared AppKit rendering for recommendation rows and drag images.
//! Only metadata enters this module. No icon lookup ever opens a file.
use block2::RcBlock;
use objc2::{
    rc::Retained,
    runtime::{AnyObject, Bool},
    AnyThread,
};
use objc2_app_kit::*;
use objc2_foundation::{NSArray, NSDictionary, NSPoint, NSRect, NSSize, NSString};
use quick_core::placement::Rect;
use std::cell::OnceCell;

type Image = Retained<NSImage>;
type Color = Retained<NSColor>;
type Attrs = Retained<NSDictionary<NSString, AnyObject>>;
pub(super) fn rect(x: f64, y: f64, w: f64, h: f64) -> NSRect {
    NSRect::new(NSPoint::new(x, y), NSSize::new(w, h))
}
fn paint(image: &NSImage, frame: NSRect) {
    // Zero source draws the entire representation, including flipped drag images.
    unsafe {
        image.drawInRect_fromRect_operation_fraction_respectFlipped_hints(
            frame,
            NSRect::default(),
            NSCompositingOperation::SourceOver,
            1.,
            true,
            None,
        )
    }
}
fn symbol(name: &str, x: f64, y: f64, size: f64, color: &NSColor) {
    let config = NSImageSymbolConfiguration::configurationWithPointSize_weight(size, unsafe {
        NSFontWeightMedium
    })
    .configurationByApplyingConfiguration(
        &NSImageSymbolConfiguration::configurationWithPaletteColors(&NSArray::from_slice(&[color])),
    );
    if let Some(image) =
        NSImage::imageWithSystemSymbolName_accessibilityDescription(&NSString::from_str(name), None)
            .and_then(|image| image.imageWithSymbolConfiguration(&config))
    {
        let s = image.size();
        paint(
            &image,
            rect(x - s.width / 2., y - s.height / 2., s.width, s.height),
        );
    }
}
fn attributes(font: &NSFont, color: &NSColor, alignment: NSTextAlignment) -> Attrs {
    let style = NSMutableParagraphStyle::new();
    style.setLineBreakMode(NSLineBreakMode::ByTruncatingMiddle);
    style.setAlignment(alignment);
    unsafe {
        NSDictionary::from_slices(
            &[
                NSFontAttributeName,
                NSForegroundColorAttributeName,
                NSParagraphStyleAttributeName,
            ],
            &[font.as_ref(), color.as_ref(), style.as_ref()],
        )
    }
}

#[derive(Clone, Copy)]
enum Paper {
    Pdf,
    Photo,
    Sheet,
    Text,
    Slides,
    Movie,
    Archive,
    Other,
}
impl Paper {
    fn classify(ext: &str, image: bool) -> Self {
        if image {
            return Self::Photo;
        }
        match ext.to_ascii_lowercase().as_str() {
            "pdf" => Self::Pdf,
            "xlsx" | "xls" | "xlsm" | "csv" | "numbers" | "ods" => Self::Sheet,
            "doc" | "docx" | "pages" | "txt" | "rtf" | "md" | "odt" => Self::Text,
            "ppt" | "pptx" | "key" | "odp" => Self::Slides,
            "mp4" | "mov" | "m4v" | "webm" | "mkv" => Self::Movie,
            "zip" | "rar" | "7z" | "tar" | "gz" | "dmg" => Self::Archive,
            _ => Self::Other,
        }
    }
    fn theme(self) -> (Color, Option<&'static str>) {
        match self {
            Self::Pdf => (NSColor::systemRedColor(), None),
            Self::Photo => (NSColor::systemTealColor(), Some("photo.fill")),
            Self::Sheet => (NSColor::systemGreenColor(), Some("tablecells")),
            Self::Text => (NSColor::systemBlueColor(), Some("text.alignleft")),
            Self::Slides => (NSColor::systemOrangeColor(), Some("chart.pie.fill")),
            Self::Movie => (NSColor::systemIndigoColor(), Some("play.fill")),
            Self::Archive => (NSColor::systemBrownColor(), Some("archivebox.fill")),
            Self::Other => (NSColor::systemGrayColor(), Some("ellipsis")),
        }
    }
    fn image(self) -> Image {
        thread_local!(static ICONS:[OnceCell<Image>;8]=const{[const{OnceCell::new()};8]});
        ICONS.with(|cache| {
            cache[self as usize]
                .get_or_init(|| {
                    let draw = RcBlock::new(move |_: NSRect| {
                        self.render();
                        Bool::YES
                    });
                    NSImage::imageWithSize_flipped_drawingHandler(
                        NSSize::new(32., 36.),
                        true,
                        &draw,
                    )
                })
                .clone()
        })
    }
    fn render(self) {
        let (color, mark) = self.theme();
        let p = NSPoint::new;
        let paper = NSBezierPath::bezierPath();
        paper.moveToPoint(p(8., 2.));
        paper.lineToPoint(p(20., 2.));
        paper.lineToPoint(p(29., 11.));
        paper.lineToPoint(p(29., 29.));
        paper.curveToPoint_controlPoint1_controlPoint2(p(24., 34.), p(29., 32.), p(27., 34.));
        paper.lineToPoint(p(8., 34.));
        paper.curveToPoint_controlPoint1_controlPoint2(p(3., 29.), p(5., 34.), p(3., 32.));
        paper.lineToPoint(p(3., 7.));
        paper.curveToPoint_controlPoint1_controlPoint2(p(8., 2.), p(3., 4.), p(5., 2.));
        paper.closePath();
        let white = NSColor::whiteColor();
        let top = color.blendedColorWithFraction_ofColor(0.20, &white);
        let bottom = color.blendedColorWithFraction_ofColor(0.15, &NSColor::blackColor());
        if let Some(gradient) = NSGradient::initWithStartingColor_endingColor(
            NSGradient::alloc(),
            top.as_deref().unwrap_or(&color),
            bottom.as_deref().unwrap_or(&color),
        ) {
            gradient.drawInBezierPath_angle(&paper, 90.);
        }
        let fold = NSBezierPath::bezierPath();
        fold.moveToPoint(p(20., 2.));
        fold.lineToPoint(p(20., 7.));
        fold.curveToPoint_controlPoint1_controlPoint2(p(24., 11.), p(20., 10.), p(21., 11.));
        fold.lineToPoint(p(29., 11.));
        fold.closePath();
        white.colorWithAlphaComponent(0.57).setFill();
        fold.fill();
        if let Some(name) = mark {
            symbol(name, 16., 22., 13., &white);
        } else {
            let font = NSFont::systemFontOfSize_weight(9., unsafe { NSFontWeightHeavy });
            let text = NSString::from_str("PDF");
            let attrs = attributes(&font, &white, NSTextAlignment::Left);
            unsafe {
                let w = text.sizeWithAttributes(Some(&attrs)).width;
                text.drawAtPoint_withAttributes(p(16. - w / 2., 16.), Some(&attrs));
            }
        }
    }
}

#[repr(C)]
pub struct Columns {
    pub icon_center: f64,
    pub text_start: f64,
}
struct Layout {
    large: bool,
    compact: bool,
    inset: f64,
    scale: f64,
}
impl Layout {
    fn new(width: f64, large: bool) -> Self {
        let compact = width < 190.;
        let (inset, scale) = if large {
            (11., 1.125)
        } else if compact {
            (5., 0.75)
        } else {
            (8., 0.9375)
        };
        Self {
            large,
            compact,
            inset,
            scale,
        }
    }
    fn columns(&self) -> Columns {
        Columns {
            icon_center: self.inset + 16. * self.scale,
            text_start: self.inset + 32. * self.scale + if self.compact { 6. } else { 10. },
        }
    }
}

#[no_mangle]
pub extern "C" fn qa_face_columns(width: f64, large: bool) -> Columns {
    Layout::new(width, large).columns()
}
pub(super) struct Face {
    pub(super) icon: Image,
    name: Retained<NSString>,
    folder: Retained<NSString>,
    time: Retained<NSString>,
    size: Retained<NSString>,
}
fn text(value: &NSString, x: f64, y: f64, width: f64, attrs: &Attrs) {
    if width > 0. {
        unsafe { value.drawInRect_withAttributes(rect(x, y, width, 19.), Some(attrs)) }
    }
}
impl Face {
    pub(super) fn new(
        name: Retained<NSString>,
        folder: Retained<NSString>,
        time: Retained<NSString>,
        size: Retained<NSString>,
        ext: &str,
        image: bool,
    ) -> Self {
        Self {
            icon: Paper::classify(ext, image).image(),
            name,
            folder,
            time,
            size,
        }
    }
    pub(super) fn draw(&self, b: Rect, state: u8, hover: bool, pressed: bool) {
        let layout = Layout::new(b.width, b.height >= 60.);
        let large = layout.large;
        let checked = matches!(state, 1 | 3);
        let accent = if state == 3 {
            NSColor::systemGreenColor()
        } else {
            NSColor::controlAccentColor()
        };
        let contrast = NSWorkspace::sharedWorkspace().accessibilityDisplayShouldIncreaseContrast();
        let label = NSColor::labelColor();
        if state != 0 || hover || pressed {
            let shape = NSBezierPath::bezierPathWithRoundedRect_xRadius_yRadius(
                rect(b.x + 0.5, b.y + 0.5, b.width - 1., b.height - 1.),
                10.,
                10.,
            );
            let alpha = if pressed {
                0.20
            } else if state == 0 {
                0.075
            } else {
                0.12
            };
            accent.colorWithAlphaComponent(alpha).setFill();
            shape.fill();
            if contrast {
                label.setStroke();
                shape.stroke();
            }
        }
        let center = b.y + b.height / 2.;
        let scale = layout.scale;
        paint(
            &self.icon,
            rect(layout.inset, center - 18. * scale, 32. * scale, 36. * scale),
        );
        let x = layout.columns().text_start;
        let right = b.width - layout.inset - 2.;
        let available = right - x;
        let title = NSFont::systemFontOfSize_weight(if large { 14. } else { 13. }, unsafe {
            NSFontWeightMedium
        });
        text(
            &self.name,
            x,
            center - if large { 20. } else { 18. },
            available - if checked { 22. } else { 0. },
            &attributes(&title, &label, NSTextAlignment::Left),
        );
        let y = center + if large { 3. } else { 2. };
        let prefix = if layout.compact { 0. } else { 17. };
        let room = available - prefix;
        let subtle = label.colorWithAlphaComponent(if contrast { 1. } else { 0.65 });
        let font = NSFont::systemFontOfSize(if large { 12. } else { 11.5 });
        let left = attributes(&font, &subtle, NSTextAlignment::Left);
        let trailing = attributes(&font, &subtle, NSTextAlignment::Right);
        let width = |s: &NSString| unsafe { s.sizeWithAttributes(Some(&left)).width.ceil() };
        let date = width(&self.time) + 2.;
        let source = width(&self.folder);
        let size = width(&self.size) + 2.;
        let column = if large { 94. } else { 61. };
        // Keep the source visible. Never display half a date or a partial size.
        let show_time = source + date + 8. <= room;
        let show_size =
            b.width >= 230. && date + 8. <= column && source + 8. + size + column <= room;
        if !layout.compact {
            symbol(
                "folder",
                x + 6.,
                y + if large { 7.5 } else { 7. },
                10.5,
                &subtle,
            )
        }
        let reserved = if show_size {
            column + size + 6.
        } else if show_time {
            date + 6.
        } else {
            0.
        };
        text(&self.folder, x + prefix, y, room - reserved, &left);
        if show_size {
            text(&self.size, right - column - size, y, size, &trailing)
        }
        if checked {
            symbol(
                "checkmark.circle",
                right - 7.,
                center - if large { 11. } else { 10. },
                13.,
                &accent,
            )
        }
        if show_time {
            text(&self.time, right - date, y, date, &trailing)
        }
    }
}

/// Each directory counts once. Token equality follows macOS canonical Unicode
/// comparison but the label retains the exact spelling presented by the source.
pub(super) fn labels(folders: &[&str]) -> Vec<String> {
    use std::collections::HashMap;
    let mut ids = HashMap::new();
    let parts: Vec<Vec<_>> = folders.iter().map(|f| f.split('/').collect()).collect();
    let tokens: Vec<Vec<u32>> = parts
        .iter()
        .map(|path| {
            path.iter()
                .map(|part| {
                    let next = ids.len() as u32;
                    *ids.entry(super::tree::canonical(part)).or_insert(next)
                })
                .collect()
        })
        .collect();
    let refs: Vec<_> = tokens.iter().map(Vec::as_slice).collect();
    quick_core::list::suffix_lengths(&refs)
        .into_iter()
        .zip(parts)
        .map(|(len, path)| {
            let start = if len == 0 { 0 } else { path.len() - len };
            path[start..].join("/")
        })
        .collect()
}

/// Menu bar template. Let AppKit apply the status item's active appearance.
pub fn status_icon() -> Retained<NSImage> {
    let draw = RcBlock::new(|_: NSRect| {
        let p = NSPoint::new;
        let clip = NSBezierPath::bezierPath();
        clip.moveToPoint(p(6.6, 9.5));
        clip.lineToPoint(p(11.3, 14.2));
        clip.curveToPoint_controlPoint1_controlPoint2(p(15.1, 10.4), p(14., 16.9), p(17.8, 13.1));
        clip.lineToPoint(p(8.1, 3.4));
        clip.curveToPoint_controlPoint1_controlPoint2(p(2.5, 9.), p(4.1, -0.6), p(-1.5, 5.));
        clip.lineToPoint(p(9.3, 15.8));
        clip.setLineWidth(1.5);
        clip.setLineCapStyle(NSLineCapStyle::Round);
        clip.moveToPoint(p(6.6, 9.5));
        clip.lineToPoint(p(5.5, 8.4));
        clip.curveToPoint_controlPoint1_controlPoint2(p(7.4, 6.5), p(4.1, 7.), p(6., 5.1));
        clip.lineToPoint(p(12.4, 11.5));
        NSColor::blackColor().setStroke();
        clip.stroke();
        Bool::YES
    });
    let image = NSImage::imageWithSize_flipped_drawingHandler(NSSize::new(18., 18.), false, &draw);
    image.setTemplate(true);
    image
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn folder_labels_disambiguate_before_preserving_original_spelling() {
        assert_eq!(
            labels(&[
                "/Projects/Café/Export",
                "/Downloads/Cafe\u{301}/Export",
                "/Desktop"
            ]),
            [
                "Projects/Café/Export",
                "Downloads/Cafe\u{301}/Export",
                "Desktop"
            ]
        );
        assert_eq!(
            labels(&["/Shared", "/Volumes/Shared"]),
            ["/Shared", "Volumes/Shared"]
        );
    }
}
