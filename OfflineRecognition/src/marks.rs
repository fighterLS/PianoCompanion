//! Optional marks outside the staves. Only add notation to notes already read by
//! homr; a missing anchor or an ambiguous image must not change the music.
#[path = "marks/symbols.rs"]
mod symbols;
use roxmltree::{Document, Node};
use std::collections::BTreeMap;
use std::ops::Range;

struct Image {
    gray: Vec<u8>,
    w: usize,
    h: usize,
}

#[derive(Clone, Copy)]
struct Digit {
    x: usize,
    y: usize,
    height: usize,
    value: u8,
}

// Small printed numbers are poorly suited to line-oriented text OCR. Compare
// contrast-normalized glyphs with simple stroke masks, independent of point size.
#[rustfmt::skip]
const DIGITS: [[&str; 10]; 5] = [
    ["..###..", "#####..", "..###..", "..###..", "..###..", "..###..", "..###..", "..###..", "..###..", "#######"],
    ["..###..", ".#..###", "##...##", "###.###", "....##.", "...###.", "..##...", ".###.##", "#######", "#######"],
    ["..###..", "##..##.", "##..###", "....##.", "..####.", "....##.", "##..###", "##..###", "##..###", ".#####."],
    ["....##.", "....##.", "...###.", "..####.", "..#.##.", ".#..##.", "#######", ".#####.", "....##.", "...####"],
    [".######", ".#####.", ".#.....", ".####..", ".#####.", "....###", ".#...##", "##..###", "##..##.", ".####.."],
];

impl Image {
    fn classify(&self, x: usize, y: usize, w: usize, h: usize) -> Option<u8> {
        let mut ink = [0.0f32; 70];
        for (i, sample) in ink.iter_mut().enumerate() {
            // Interpolate tiny anti-aliased glyphs: dropping one pixel can
            // otherwise erase the crossbar of a 4 or the bottom of a 2.
            let u = (i % 7 * (w - 1)) as f32 / 6.0;
            let v = (i / 7 * (h - 1)) as f32 / 9.0;
            let row = |dy: usize| {
                let offset = (y + dy) * self.w + x;
                let left = self.gray[offset + u.floor() as usize] as f32;
                let right = self.gray[offset + u.ceil() as usize] as f32;
                left + (right - left) * u.fract()
            };
            let upper = row(v.floor() as usize);
            *sample = 255.0 - (upper + (row(v.ceil() as usize) - upper) * v.fract());
        }
        let mean = ink.iter().sum::<f32>() / 70.0;
        let norm = ink.iter().map(|v| (v - mean).powi(2)).sum::<f32>().sqrt();
        if norm < 200.0 {
            return None;
        }
        let mut best = (0.0, 0);
        let mut second = 0.0f32;
        for (index, glyph) in DIGITS.iter().enumerate() {
            let mut count = 0.0;
            let mut dot = 0.0;
            for (i, v) in ink.iter().enumerate() {
                if glyph[i / 7].as_bytes()[i % 7] == b'#' {
                    count += 1.0;
                    dot += v - mean;
                }
            }
            let score = dot / (norm * (count * (1.0f32 - count / 70.0)).sqrt());
            if score > best.0 {
                second = best.0;
                best = (score, index as u8 + 1);
            } else {
                second = second.max(score);
            }
        }
        (best.0 >= 0.50 && best.0 - second >= 0.07).then_some(best.1)
    }

    fn digits(&self) -> Vec<Digit> {
        let mut seen = vec![false; self.gray.len()];
        let mut stack = Vec::new();
        let mut digits = Vec::new();
        for i in 0..self.gray.len() {
            if seen[i] || self.gray[i] >= 140 {
                continue;
            }
            let (mut left, top) = (i % self.w, i / self.w);
            let (mut right, mut bottom) = (left, top);
            stack.push(i);
            seen[i] = true;
            while let Some(p) = stack.pop() {
                let (x, y) = (p % self.w, p / self.w);
                left = left.min(x);
                right = right.max(x);
                bottom = bottom.max(y);
                for row in y.saturating_sub(1)..=(y + 1).min(self.h - 1) {
                    for col in x.saturating_sub(1)..=(x + 1).min(self.w - 1) {
                        let next = row * self.w + col;
                        if !seen[next] && self.gray[next] < 140 {
                            seen[next] = true;
                            stack.push(next);
                        }
                    }
                }
            }
            let (w, h) = (right - left + 1, bottom - top + 1);
            if (7..=48).contains(&h) && w * 10 >= 3 * h && w * 10 <= 9 * h {
                if let Some(value) = self.classify(left, top, w, h) {
                    digits.push(Digit {
                        x: left + w / 2,
                        y: top + h / 2,
                        height: h,
                        value,
                    });
                }
            }
        }
        digits
    }

    // A pedal bracket is a long horizontal stroke with short upright ends.
    // A line at the staff margin may continue on the next system.
    fn pedals(
        &mut self,
        [left, top, right, bottom]: [usize; 4],
    ) -> Vec<(Option<usize>, Option<usize>)> {
        let gap = (bottom - top) / 4;
        let mut lines = Vec::new();
        for y in bottom + 2 * gap..(bottom + 7 * gap).min(self.h) {
            let mut x = left;
            while x < right {
                let start = x;
                while x < right && self.gray[y * self.w + x] < 180 {
                    x += 1;
                }
                let end = x.saturating_sub(1);
                x += 1;
                if end < start + 2 * gap {
                    continue;
                }
                let hook = |col: usize| {
                    (col.saturating_sub(1)..=(col + 1).min(self.w - 1)).any(|c| {
                        (1..=gap).all(|dy| self.gray[(y - dy) * self.w + c] < 180)
                            && (gap + 1..=gap * 3)
                                .any(|dy| y >= dy && self.gray[(y - dy) * self.w + c] > 180)
                    })
                };
                let a = hook(start);
                let b = hook(end);
                if (a && b && end - start >= 5 * gap)
                    || (a && !b && right - end <= gap)
                    || (!a && b && start - left <= 10 * gap)
                {
                    lines.push((a.then_some(start), b.then_some(end)));
                    // Detach any fingering touching an upright before finding
                    // connected components. Never touch the reader's RGBA buffer.
                    for col in [a.then_some(start), b.then_some(end)].into_iter().flatten() {
                        let cut = (y - gap * 6 / 5) * self.w;
                        self.gray[cut + col.saturating_sub(2)..cut + (col + 3).min(self.w)]
                            .fill(255);
                    }
                }
            }
        }
        lines.sort_unstable();
        lines.dedup_by(|a, b| {
            a.0.unwrap_or(0).abs_diff(b.0.unwrap_or(0)) < gap
                && a.1.unwrap_or(0).abs_diff(b.1.unwrap_or(0)) < gap
        });
        lines
    }
}

struct Event<'a> {
    notes: Vec<Node<'a, 'a>>,
    x: usize,
    digits: Vec<Digit>,
}

fn coordinates<const N: usize>(node: Node, prefix: &str) -> Option<[usize; N]> {
    let text = node
        .children()
        .filter(Node::is_comment)
        .find_map(|n| n.text()?.trim().strip_prefix(prefix))?;
    text.split(',')
        .map(|s| s.trim().parse().ok())
        .collect::<Option<Vec<_>>>()?
        .try_into()
        .ok()
}

fn pitch(note: &Node) -> Option<(u8, usize)> {
    let pitch = note.children().find(|n| n.has_tag_name("pitch"))?;
    let octave = pitch
        .children()
        .find(|n| n.has_tag_name("octave"))?
        .text()?
        .parse()
        .ok()?;
    let step = pitch.children().find(|n| n.has_tag_name("step"))?.text()?;
    Some((octave, "CDEFGAB".find(step)?))
}

type Edits = Vec<(Range<usize>, String)>;

fn fingerings(
    events: &mut [Event],
    bounds: [usize; 4],
    bass: bool,
    digits: &[Digit],
    edits: &mut Edits,
) {
    let [_, top, _, bottom] = bounds;
    let gap = (bottom - top) / 4;
    for digit in digits {
        let distance = if bass {
            digit.y.checked_sub(bottom)
        } else {
            top.checked_sub(digit.y)
        };
        if !distance.is_some_and(|d| d >= gap / 3 && d <= 7 * gap)
            || digit.height * 10 < gap * 8
            || digit.height * 10 > gap * 16
        {
            continue;
        }
        if let Some(event) = events.iter_mut().min_by_key(|e| e.x.abs_diff(digit.x)) {
            if event.x.abs_diff(digit.x) * 2 <= gap * 3 {
                event.digits.push(*digit);
            }
        }
    }
    for event in events {
        if event.notes.len() != event.digits.len()
            || event.notes.len() > 5
            || event.notes.iter().any(|n| {
                n.descendants().any(|child| {
                    child.has_tag_name("fingering")
                        || (child.has_tag_name("tie") && child.attribute("type") == Some("stop"))
                })
            })
        {
            continue;
        }
        event.digits.sort_by_key(|d| d.y);
        if event.digits.windows(2).any(|d| {
            d[0].x.abs_diff(d[1].x) > gap / 2
                || d[1].y - d[0].y > gap * 2
                || (d[0].value < d[1].value) != bass
                || d[0].value == d[1].value
        }) {
            continue;
        }
        event.notes.sort_by_key(|n| std::cmp::Reverse(pitch(n)));
        let placement = if bass { "below" } else { "above" };
        for (note, digit) in event.notes.iter().zip(&event.digits) {
            let Some(notations) = note.children().find(|n| n.has_tag_name("notations")) else {
                continue;
            };
            let mark = format!(
                r#"<technical><fingering placement="{placement}">{}</fingering></technical>"#,
                digit.value
            );
            let range = notations.range();
            if !notations.has_children() {
                edits.push((range, format!("<notations>{mark}</notations>")));
            } else {
                let pos = range.end - "</notations>".len();
                edits.push((pos..pos, mark));
            }
        }
    }
}

pub fn annotate(xml: String, rgba: &[u8], w: usize, h: usize) -> String {
    let Ok(doc) = Document::parse(&xml) else {
        return xml;
    };
    let mut staves: BTreeMap<_, Vec<Event>> = BTreeMap::new();
    for note in doc.descendants().filter(|n| n.has_tag_name("note")) {
        let Some(bounds @ [left, top, right, bottom]) = coordinates(note, "staff-box:") else {
            continue;
        };
        let Some([x, _]) = coordinates(note, "imgpos:") else {
            continue;
        };
        if left >= right
            || right > w
            || x >= w
            || !(16..=192).contains(&bottom.saturating_sub(top))
            || bottom > h
            || (pitch(&note).is_none() && !note.children().any(|n| n.has_tag_name("rest")))
        {
            continue;
        }
        let bass = note
            .children()
            .find(|n| n.has_tag_name("staff"))
            .and_then(|n| n.text())
            == Some("2");
        let events = staves.entry((top, bounds, bass)).or_default();
        if note.children().any(|n| n.has_tag_name("chord")) {
            if let Some(event) = events.last_mut() {
                event.notes.push(note);
            }
        } else {
            events.push(Event {
                notes: vec![note],
                x,
                digits: Vec::new(),
            });
        }
    }
    if staves.is_empty() {
        return xml;
    }
    let mut image = Image {
        gray: rgba
            .chunks_exact(4)
            .map(|p| ((p[0] as u16 + 2 * p[1] as u16 + p[2] as u16) / 4) as u8)
            .collect(),
        w,
        h,
    };
    let mut edits = Vec::new();
    let mut continuation = None;
    let has_pedal = doc.descendants().any(|n| n.has_tag_name("pedal"));
    let has_octave = doc.descendants().any(|n| n.has_tag_name("octave-shift"));
    for (&(_, bounds, bass), events) in &mut staves {
        if bass && !has_pedal {
            image.printed_pedals(bounds, events, &mut edits);
        }
        // Only text pedals can be anchored to a rest.
        events.retain(|e| pitch(&e.notes[0]).is_some());
        if !has_octave {
            image.octaves(bounds, bass, events, &mut edits);
        }
        if !bass {
            image.left_hand(bounds, events, &mut edits);
            image.repeated_heads(bounds, events, &mut edits);
        }
        if bass && !has_pedal {
            // An open end can only pair with the immediately following system.
            let mut down = continuation.take();
            let nearest = |x: usize| {
                events
                    .iter()
                    .min_by_key(|e| e.x.abs_diff(x))
                    .filter(|e| e.x.abs_diff(x) * 2 <= bounds[3] - bounds[1])
                    .map(|e| e.notes[0].range().start)
            };
            for (a, b) in image.pedals(bounds) {
                if let Some(x) = a {
                    down = nearest(x);
                }
                let Some(x) = b else {
                    continuation = down.take();
                    continue;
                };
                let (Some(start), Some(end)) = (down.take(), nearest(x)) else {
                    continue;
                };
                if start >= end {
                    continue;
                }
                for (pos, kind) in [(start, "start"), (end, "stop")] {
                    edits.push((pos..pos, format!(r#"<direction placement="below"><direction-type><pedal type="{kind}" line="yes" sign="no"/></direction-type><staff>2</staff></direction>"#)));
                }
            }
        }
    }
    let digits = image.digits();
    for ((_, bounds, bass), mut events) in staves {
        fingerings(&mut events, bounds, bass, &digits, &mut edits);
    }
    if edits.is_empty() {
        return xml;
    }
    edits.sort_by_key(|(range, _)| range.start);
    let mut result = String::with_capacity(xml.len());
    let mut pos = 0;
    for (range, text) in edits {
        result.push_str(&xml[pos..range.start]);
        result.push_str(&text);
        pos = range.end;
    }
    result.push_str(&xml[pos..]);
    result
}

#[cfg(test)]
mod tests {
    use super::*;

    const WIDTH: usize = 160;
    const HEIGHT: usize = 240;

    fn note(pitch: &str, x: usize, staff: u8, top: usize, chord: bool) -> String {
        let chord = if chord { "<chord/>" } else { "" };
        format!(
            "<note>{chord}<pitch><step>{pitch}</step><octave>4</octave></pitch>\
            <duration>4</duration><staff>{staff}</staff><notations/>\
            <!-- imgpos: {x}, {top} --><!-- staff-box: 5, {top}, 155, {} --></note>",
            top + 40
        )
    }

    fn draw_digit(data: &mut [u8], x: usize, y: usize, value: usize) {
        for (row, mask) in DIGITS[value - 1].iter().enumerate() {
            for (col, ink) in mask.bytes().enumerate() {
                if ink == b'#' {
                    let i = ((y + row) * WIDTH + x + col) * 4;
                    data[i..i + 3].fill(0);
                }
            }
        }
    }

    #[test]
    fn stacked_digits_follow_pitch_not_xml_order() {
        let xml = format!(
            "<measure>{}{}</measure>",
            note("C", 60, 1, 55, false),
            note("G", 60, 1, 55, true)
        );
        let mut data = vec![255; WIDTH * HEIGHT * 4];
        draw_digit(&mut data, 57, 15, 5);
        assert_eq!(
            annotate(xml.clone(), &data, WIDTH, HEIGHT),
            xml,
            "incomplete chord"
        );
        draw_digit(&mut data, 57, 29, 1);
        let marked = annotate(xml, &data, WIDTH, HEIGHT);
        let doc = Document::parse(&marked).unwrap();
        let fingers: Vec<_> = doc
            .descendants()
            .filter(|n| n.has_tag_name("fingering"))
            .filter_map(|n| n.text())
            .collect();
        assert_eq!(fingers, ["1", "5"]);
        assert_eq!(annotate(marked.clone(), &data, WIDTH, HEIGHT), marked);
    }

    #[test]
    fn pedal_requires_matching_hooks_even_across_systems() {
        let xml = format!(
            "<part>{}{}</part>",
            note("C", 65, 2, 10, false),
            note("G", 70, 2, 120, false)
        );
        let mut data = vec![255; WIDTH * HEIGHT * 4];
        for x in 65..155 {
            data[(90 * WIDTH + x) * 4..][..3].fill(0);
        }
        for x in 10..=70 {
            data[(200 * WIDTH + x) * 4..][..3].fill(0);
        }
        for y in 78..90 {
            data[(y * WIDTH + 65) * 4..][..3].fill(0);
        }
        assert_eq!(annotate(xml.clone(), &data, WIDTH, HEIGHT), xml);
        for y in 188..200 {
            data[(y * WIDTH + 70) * 4..][..3].fill(0);
        }
        let marked = annotate(xml, &data, WIDTH, HEIGHT);
        assert_eq!(marked.matches("<pedal type=\"start\"").count(), 1);
        assert_eq!(marked.matches("<pedal type=\"stop\"").count(), 1);
    }

    #[test]
    fn no_guesses_from_distant_text_or_missing_coordinates() {
        let xml = format!(
            "<measure>{}<note><rest/></note></measure>",
            note("C", 100, 1, 70, false)
        );
        let mut data = vec![255; WIDTH * HEIGHT * 4];
        draw_digit(&mut data, 20, 50, 2);
        draw_digit(&mut data, 100, 140, 4);
        assert_eq!(annotate(xml.clone(), &data, WIDTH, HEIGHT), xml);
    }
}
