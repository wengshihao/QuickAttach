//! Native file-area accessibility. No action here can activate a file,
//! submit the enclosing panel or change a user's view mode.
use super::{
    element::{Element, Location},
    Controls,
};
use crate::darwin::accessibility;
use quick_core::placement::Rect;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(i32)]
pub enum Kind {
    List,
    Icons,
    Columns,
}
impl Kind {
    pub fn from(code: i32) -> Option<Self> {
        match code {
            0 => Some(Self::List),
            1 => Some(Self::Icons),
            2 => Some(Self::Columns),
            _ => None,
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Pane {
    pub kind: Kind,
    pub container: Element,
}

impl Pane {
    pub fn locate(controls: &Controls) -> Option<Self> {
        let mut views = controls.iter().filter_map(|(element, role)| {
            if !matches!(
                role.as_str(),
                "AXOutline" | "AXTable" | "AXList" | "AXGrid" | "AXBrowser"
            ) {
                return None;
            }
            Some((
                Kind::from(accessibility::pane(role, &element.id()))?,
                element,
            ))
        });
        let (kind, view) = views.next()?;
        if views.next().is_some() {
            return None;
        }
        if kind != Kind::Columns {
            return Some(Self {
                kind,
                container: view.clone(),
            });
        }
        // Ancestors have their own selected folders. A trailing preview
        // column has no direct list and must never become a selection target.
        for column in view.many("AXColumns", 0, 128).into_iter().rev() {
            match column.role().as_str() {
                "AXList" => {
                    return Some(Self {
                        kind,
                        container: column,
                    })
                }
                "AXScrollArea" => {
                    let mut lists = column
                        .children(8)
                        .into_iter()
                        .filter(|e| e.role() == "AXList");
                    if let Some(container) = lists.next() {
                        return lists.next().is_none().then_some(Self { kind, container });
                    }
                }
                _ => (),
            }
        }
        None
    }

    fn selection_key(&self) -> &'static str {
        match self.kind {
            Kind::List => "AXSelectedRows",
            _ => "AXSelectedChildren",
        }
    }
    pub fn selection(&self) -> Option<Vec<Element>> {
        let attr = self.selection_key();
        match self.container.count(attr) {
            None => self.container.array(attr, 2),
            Some(0) => Some(vec![]),
            Some(count) => {
                let rows = self.container.many(attr, 0, 2);
                (rows.len() == count.min(2)).then_some(rows)
            }
        }
    }
    pub fn items(&self, start: usize, limit: usize, visible: bool) -> Vec<Element> {
        let attr = match (self.kind, visible) {
            (Kind::List, true) => "AXVisibleRows",
            (Kind::List, false) => "AXRows",
            (_, true) => "AXVisibleChildren",
            (_, false) => "AXChildren",
        };
        if self.kind != Kind::Icons {
            return self.container.many(attr, start, limit);
        }
        let sections = self.container.children(128);
        if sections.first().is_some_and(|s| s.role() == "AXGroup") {
            return self.container.many(attr, start, limit);
        }
        let mut output = vec![];
        let mut skip = start;
        for section in sections.into_iter().filter(|s| s.role() == "AXList") {
            let Some(count) = section.count(attr) else {
                break;
            };
            if skip >= count {
                skip -= count;
                continue;
            }
            // Visible icons may be transient wrappers. Resolve the first
            // visible index, then use canonical children for the whole page.
            let mut index = if visible {
                let Some(offset) = section
                    .many(attr, skip, 1)
                    .first()
                    .and_then(|first| first.index("AXIndex"))
                else {
                    return self.items(start, limit, false);
                };
                offset
            } else {
                skip
            };
            let mut remaining = (count - skip).min(limit - output.len());
            while remaining > 0 {
                let page = section.many("AXChildren", index, remaining);
                if page.is_empty() {
                    return output;
                }
                index = index.saturating_add(page.len());
                remaining -= page.len();
                output.extend(page);
            }
            skip = 0;
            if output.len() >= limit {
                break;
            }
        }
        output
    }
    pub fn visible(&self, limit: usize) -> Vec<Element> {
        let shown = self.items(0, limit, true);
        if shown.is_empty() {
            self.items(0, limit, false)
        } else {
            shown
        }
    }
    pub fn displayed_folder(&self) -> Option<String> {
        let mut parent = None;
        for url in self.visible(16).iter().filter_map(Element::row_url) {
            let folder = url.parent()?;
            if parent.as_deref().is_some_and(|p| p != folder) {
                return None;
            }
            parent = Some(folder.to_owned());
        }
        parent
    }
    pub fn disabled(&self, row: &Element, path: &str) -> bool {
        if row.flag("AXEnabled") == Some(false) {
            return true;
        }
        for cell in row.children(5) {
            let parts = if self.kind == Kind::List {
                cell.children(5)
            } else {
                vec![]
            };
            let mut elements = std::iter::once(&cell).chain(parts.iter());
            if let Some(item) = elements.find(|p| p.url().is_some_and(|url| url.path == path)) {
                if cell.flag("AXEnabled") == Some(false) || item.flag("AXEnabled") == Some(false) {
                    return true;
                }
            }
        }
        false
    }
    pub fn select(&self, item: &Element, valid: impl Fn() -> bool) -> bool {
        if self.selection().is_none_or(|rows| rows.len() > 1) {
            return false;
        }
        let attr = self.selection_key();
        if self.container.writable(attr) {
            // Even an AX timeout can mean success. Never issue another
            // write. Only an independent readback may report success.
            return valid() && self.container.set_only(attr, item).is_some();
        }
        if self.kind != Kind::List || !item.writable("AXSelected") || !valid() {
            return false;
        }
        item.set_true("AXSelected");
        true
    }
    pub fn verified(&self, matches: impl Fn(&Location) -> bool) -> Option<Element> {
        let rows = self.selection()?;
        let [row] = rows.as_slice() else {
            return None;
        };
        let url = row.row_url()?;
        if !matches(&url) {
            return None;
        }
        let selected = if self.kind == Kind::List {
            row.flag("AXSelected") == Some(true)
        } else {
            std::iter::once(row)
                .chain(row.children(5).iter())
                .any(|part| {
                    part.url().is_some_and(|u| u.path == url.path)
                        && part.flag("AXSelected") == Some(true)
                })
        };
        selected.then(|| row.clone())
    }
    fn scroll_area(&self) -> Option<Element> {
        self.container
            .one("AXParent")
            .filter(|e| e.role() == "AXScrollArea")
    }
    pub fn revealed(&self, item: &Element) -> bool {
        let Some(clip) = self.scroll_area().and_then(|e| e.rect()) else {
            return false;
        };
        let Some(frame) = item.rect() else {
            return false;
        };
        let header = if self.kind == Kind::List {
            self.container.one("AXHeader").and_then(|e| e.rect())
        } else {
            None
        };
        visible_in(frame, clip, header)
    }
    pub fn scroll_to(&self, item: &Element, valid: impl Fn() -> bool) -> bool {
        let Some(area) = self.scroll_area() else {
            return false;
        };
        let (Some(frame), Some(clip), Some(content)) =
            (item.rect(), area.rect(), self.container.rect())
        else {
            return false;
        };
        let Some(fraction) = scroll_position(frame, clip, content) else {
            return false;
        };
        let Some(bar) = area.one("AXVerticalScrollBar") else {
            return false;
        };
        bar.role() == "AXScrollBar" && bar.writable("AXValue") && valid() && bar.scroll(fraction)
    }
    pub fn reveal(&self, item: &Element, valid: impl Fn() -> bool) {
        const SCROLL: &str = "AXScrollToVisible";
        let cells = if self.kind == Kind::List {
            item.children(1)
        } else {
            vec![]
        };
        for part in std::iter::once(item).chain(cells.iter()) {
            if part.writable(SCROLL) && valid() && part.set_true(SCROLL).success() {
                return;
            }
            if part.actions().iter().any(|a| a == SCROLL)
                && valid()
                && part.perform(SCROLL).success()
            {
                return;
            }
        }
        self.scroll_to(item, valid);
    }
}

fn visible_in(frame: Rect, clip: Rect, header: Option<Rect>) -> bool {
    let bottom = clip.y + clip.height;
    let top = header
        .filter(|h| {
            h.x < clip.x + clip.width
                && h.x + h.width > clip.x
                && h.y < bottom
                && h.y + h.height > clip.y
                && h.y + h.height < bottom
        })
        .map_or(clip.y, |h| h.y + h.height);
    frame.y >= top - 1. && frame.y + frame.height <= bottom + 1.
}

fn scroll_position(frame: Rect, clip: Rect, content: Rect) -> Option<f64> {
    if content.height <= clip.height {
        return None;
    }
    let fraction = (frame.y + frame.height / 2. - content.y - clip.height / 2.)
        / (content.height - clip.height);
    fraction.is_finite().then(|| fraction.clamp(0., 1.))
}

#[cfg(test)]
mod tests {
    use super::*;
    fn rect(y: f64, height: f64) -> Rect {
        Rect {
            x: 0.,
            y,
            width: 400.,
            height,
        }
    }
    #[test]
    fn list_header_occludes_a_row_and_column_group_border_is_tolerated() {
        let clip = rect(12., 240.);
        assert!(!visible_in(rect(16., 20.), clip, Some(rect(12., 23.))));
        assert!(visible_in(rect(34., 20.), clip, Some(rect(12., 23.))));
        assert!(visible_in(rect(220., 33.), clip, None));
        assert!(!visible_in(rect(220., 34.), clip, None));
    }
    #[test]
    fn icons_center_or_clamp_within_the_file_area() {
        let clip = rect(40., 200.);
        let full = rect(-40., 800.);
        assert_eq!(scroll_position(rect(-40., 50.), clip, full), Some(0.));
        assert_eq!(scroll_position(rect(335., 50.), clip, full), Some(0.5));
        assert_eq!(scroll_position(rect(710., 50.), clip, full), Some(1.));
        assert_eq!(scroll_position(clip, clip, clip), None);
    }
}
