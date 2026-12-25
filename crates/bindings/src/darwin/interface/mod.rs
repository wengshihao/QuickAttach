//! Native AppKit controls. Frame calculations, localized captions and
//! accessibility labels use the same content, including in the offline lab.
mod rows;
mod scroll;
mod settings;
mod setup;
use super::appearance::rect;
use objc2::{
    define_class, msg_send,
    rc::Retained,
    runtime::{AnyObject, Sel},
    sel, MainThreadMarker, MainThreadOnly,
};
use objc2_app_kit::*;
use objc2_foundation::{NSArray, NSBundle, NSObjectProtocol, NSPoint, NSRect, NSString};

type Text = Retained<NSString>;
fn text(value: &str) -> Text {
    NSString::from_str(value)
}
pub fn local(key: &str) -> Text {
    let value = text(key);
    NSBundle::mainBundle().localizedStringForKey_value_table(&value, Some(&value), None)
}

fn symbol(name: &str) -> Option<Retained<NSImage>> {
    NSImage::imageWithSystemSymbolName_accessibilityDescription(&text(name), None)
}
fn label(view: &NSView, title: &NSString) {
    unsafe {
        let _: () = msg_send![view,setAccessibilityLabel:title];
    }
}

fn place(parent: &NSView, child: &NSView, bounds: NSRect) {
    child.setFrame(bounds);
    parent.addSubview(child);
}

#[derive(Clone, Copy)]
enum Style {
    Body,
    Medium,
    Heading,
    Title,
    Caption,
    Hint,
    Detail,
}
impl Style {
    fn font(self) -> Retained<NSFont> {
        let (point, weight) = unsafe {
            match self {
                Self::Body => (13., NSFontWeightRegular),
                Self::Medium => (13., NSFontWeightMedium),
                Self::Heading => (14., NSFontWeightSemibold),
                Self::Title => (15., NSFontWeightSemibold),
                Self::Hint => (12.5, NSFontWeightRegular),
                Self::Caption => (12., NSFontWeightRegular),
                Self::Detail => (11., NSFontWeightRegular),
            }
        };
        NSFont::systemFontOfSize_weight(point, weight)
    }
    fn color(self) -> Retained<NSColor> {
        match self {
            Self::Hint | Self::Caption | Self::Detail => NSColor::secondaryLabelColor(),
            _ => NSColor::labelColor(),
        }
    }
}
use Style::*;

fn center(field: &NSTextField, x: f64, y: f64, width: f64) {
    let h = field
        .cell()
        .map(|cell| cell.cellSizeForBounds(rect(0., 0., width, 60.)).height)
        .unwrap_or_else(|| field.intrinsicContentSize().height);
    field.setFrame(rect(x, y - 0.5 * h, width, h))
}

trait Layout {
    fn line(
        &self,
        string: &NSString,
        style: Style,
        x: f64,
        y: f64,
        width: f64,
    ) -> Retained<NSTextField>;
    fn icon(&self, name: &str, x: f64, y: f64, color: &NSColor);
    fn separator(&self, y: f64);
    fn card(&self, y: f64, h: f64) -> Retained<QuickAttachCard>;
}

impl Layout for NSView {
    fn line(
        &self,
        string: &NSString,
        style: Style,
        x: f64,
        y: f64,
        width: f64,
    ) -> Retained<NSTextField> {
        let field = NSTextField::labelWithString(string, self.mtm());
        field.setFont(Some(&style.font()));
        field.setTextColor(Some(&style.color()));
        field.setLineBreakMode(NSLineBreakMode::ByTruncatingMiddle);
        field.setMaximumNumberOfLines(1);
        center(&field, x, y, width);
        self.addSubview(&field);
        field
    }
    fn icon(&self, name: &str, x: f64, y: f64, color: &NSColor) {
        let icon = NSImageView::new(self.mtm());
        icon.setImage(symbol(name).as_deref());
        icon.setSymbolConfiguration(Some(
            &NSImageSymbolConfiguration::configurationWithPointSize_weight(15., unsafe {
                NSFontWeightMedium
            }),
        ));
        icon.setContentTintColor(Some(color));
        place(self, &icon, rect(x - 12., y - 12., 24., 24.));
    }
    fn separator(&self, y: f64) {
        let rule = NSBox::new(self.mtm());
        rule.setBoxType(NSBoxType::Separator);
        place(
            self,
            &rule,
            rect(16., y, self.bounds().size.width - 32., 1.),
        );
    }
    fn card(&self, y: f64, h: f64) -> Retained<QuickAttachCard> {
        let frame = rect(20., y, self.bounds().size.width - 40., h);
        let card: Retained<QuickAttachCard> =
            unsafe { msg_send![QuickAttachCard::alloc(self.mtm()),initWithFrame:frame] };
        self.addSubview(&card);
        card
    }
}

define_class!(
    #[unsafe(super=NSView)]
    #[thread_kind=MainThreadOnly]
    struct QuickAttachCard;
    unsafe impl NSObjectProtocol for QuickAttachCard {}
    impl QuickAttachCard {
        #[unsafe(method(drawRect:))]
        fn draw(&self, _dirty: NSRect) {
            let size = self.bounds().size;
            let frame = rect(0.5, 0.5, size.width - 1., size.height - 1.);
            let path = NSBezierPath::bezierPathWithRoundedRect_xRadius_yRadius(frame, 13., 13.);
            NSColor::controlBackgroundColor().setFill();
            path.fill();
            let contrast = NSWorkspace::sharedWorkspace().accessibilityDisplayShouldIncreaseContrast();
            NSColor::separatorColor()
                .colorWithAlphaComponent(if contrast { 0.55 } else { 0.13 })
                .setStroke();
            path.stroke();
        }
    }
);

/// AppKit retains controls in the view hierarchy. The controller owns the
/// window and outlives the weak target/action references on these controls.
struct Controls<'a> {
    target: &'a AnyObject,
    mtm: MainThreadMarker,
}
impl Controls<'_> {
    fn button(&self, title: &NSString, action: Sel) -> Retained<NSButton> {
        let b = unsafe {
            NSButton::buttonWithTitle_target_action(
                title,
                Some(self.target),
                Some(action),
                self.mtm,
            )
        };
        b.setBezelStyle(NSBezelStyle::Push);
        b
    }
    fn link(&self, title: &NSString, action: Sel) -> Retained<NSButton> {
        let b = self.button(title, action);
        b.setBordered(false);
        b.setContentTintColor(Some(&NSColor::controlAccentColor()));
        label(&b, title);
        b
    }
    fn glyph(&self, title: &NSString, name: &str, action: Sel) -> Retained<NSButton> {
        let b = self.link(title, action);
        b.setImage(symbol(name).as_deref());
        b.setImagePosition(NSCellImagePosition::ImageOnly);
        b.setImageHugsTitle(true);
        b.setContentTintColor(Some(&NSColor::secondaryLabelColor()));
        b.setToolTip(Some(title));
        b
    }
    fn checkbox(&self, title: &NSString, action: Sel, checked: bool) -> Retained<NSButton> {
        let b = unsafe {
            NSButton::checkboxWithTitle_target_action(
                title,
                Some(self.target),
                Some(action),
                self.mtm,
            )
        };
        b.setState(isize::from(checked));
        b
    }
    fn popup(&self, action: Sel, caption: &NSString) -> Retained<NSPopUpButton> {
        let menu = NSPopUpButton::initWithFrame_pullsDown(
            NSPopUpButton::alloc(self.mtm),
            NSRect::default(),
            false,
        );
        unsafe {
            menu.setTarget(Some(self.target));
            menu.setAction(Some(action));
        }
        label(&menu, caption);
        menu
    }
}
