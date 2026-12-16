//! Read only small, isolated symbols whose position is constrained by a line
//! or a voice. All distances are relative to the local staff spacing.
use super::{coordinates, pitch, Edits, Event, Image};

const EIGHT: &[&str] = &[
    ".....####...",
    "....###.###.",
    "...###...##.",
    "...###...##.",
    "..####...##.",
    "...#######..",
    "...######...",
    "..#######...",
    ".###..####..",
    ".##....###..",
    "###....###..",
    ".##....###..",
    ".########...",
    "...####.....",
];

const LEFT_HAND: &[&str] = &[
    "..##.......###..##..",
    "..##.......##...##..",
    "..#........##...#...",
    "..#........##..##...",
    ".##........######...",
    ".##........#...##...",
    ".#...#....##...#....",
    "######..#.##..##...#",
];

const PED: &[&str] = &[
    "...####...........",
    ".#######..........",
    ".#..##.##.###.....",
    "##.#####....##....",
    "######...#...##...",
    ".#..##..###.####..",
    ".....#..###.#.##..",
    "....##..##.##..#..",
    "...#######.##.##.#",
    "..##.######.###..#",
];

impl Image {
    // Count evenly spaced filled heads independently of the rhythm decoder.
    // This is evidence only: the score layer also checks meter and both voices.
    pub(super) fn repeated_heads(&self, bounds: [usize; 4], events: &[Event], edits: &mut Edits) {
        let gap = (bounds[3] - bounds[1] + 2) / 4;
        for run in events.chunk_by(|a, b| a.notes[0].parent() == b.notes[0].parent()) {
            if run.len() < 7
                || !run.iter().all(|e| {
                    e.notes.len() == 1
                        && pitch(&e.notes[0]) == pitch(&run[0].notes[0])
                        && e.notes[0]
                            .children()
                            .any(|n| n.has_tag_name("type") && n.text() == Some("16th"))
                })
            {
                continue;
            }
            let last = run.last().unwrap();
            let mut ys: Vec<_> = run
                .iter()
                .filter_map(|e| coordinates::<2>(e.notes[0], "imgpos:").map(|p| p[1]))
                .collect();
            ys.sort_unstable();
            let y = ys[ys.len() / 2];
            let left = run[0].x.saturating_sub(3 * gap);
            let right = (last.x + 3 * gap).min(self.w);
            let mut hits = 0;
            for row in y.saturating_sub(gap)..(y + gap).min(self.h) {
                let mut x = left;
                let mut heads = Vec::new();
                while x < right {
                    let start = x;
                    while x < right && self.gray[row * self.w + x] < 145 {
                        x += 1;
                    }
                    if (gap * 3 / 4..=gap * 3 / 2).contains(&(x - start)) {
                        heads.push((start + x) / 2);
                    }
                    x += 1;
                }
                if heads.len() != run.len() + 1 || heads[0].abs_diff(run[0].x) > gap {
                    continue;
                }
                let spacing = (heads[run.len()] - heads[0] + run.len() / 2) / run.len();
                if spacing > gap
                    && heads
                        .windows(2)
                        .all(|w| (w[1] - w[0]).abs_diff(spacing) <= gap / 3)
                {
                    hits += 1;
                }
            }
            if hits >= gap / 3 {
                let pos = last.notes[0].range().end - "</note>".len();
                edits.push((pos..pos, format!("<!-- homr-heads: {} -->", run.len() + 1)));
            }
        }
    }

    // An explicit L.H. next to an up-stem accent can refer to the upper
    // voice alone. Do not reassign the whole treble staff.
    pub(super) fn left_hand(&mut self, bounds: [usize; 4], events: &[Event], edits: &mut Edits) {
        let gap = (bounds[3] - bounds[1] + 2) / 4;
        if !events.iter().any(|e| {
            e.notes[0]
                .children()
                .any(|n| n.has_tag_name("stem") && n.text() == Some("down"))
        }) {
            return;
        }
        for e in events {
            let note = e.notes[0];
            if !note
                .children()
                .any(|n| n.has_tag_name("stem") && n.text() == Some("up"))
                || !note.descendants().any(|n| n.has_tag_name("accent"))
            {
                continue;
            }
            if let Some((x, y)) = self.glyph(
                LEFT_HAND,
                (
                    e.x.saturating_sub(4 * gap),
                    bounds[1].saturating_sub(4 * gap),
                ),
                (gap, 2 * gap),
                gap * 5 / 4,
            ) {
                if !note
                    .children()
                    .any(|n| n.is_comment() && n.text().is_some_and(|s| s.contains("L.H.")))
                {
                    let pos = note.range().end - "</note>".len();
                    edits.push((pos..pos, "<!-- homr-hand: L.H. -->".into()));
                }
                // The vertical stroke of L can look like fingering 1.
                for row in y..(y + 2 * gap).min(self.h) {
                    let offset = row * self.w;
                    self.gray[offset + x..offset + (x + 4 * gap).min(self.w)].fill(255);
                }
            }
        }
    }

    // Printed Ped. lines have no opening hook. Often only a single held
    // chord (or a full-measure rest) lies under the entire line.
    pub(super) fn printed_pedals(
        &self,
        [left, top, right, bottom]: [usize; 4],
        events: &[Event],
        edits: &mut Edits,
    ) {
        let gap = (bottom - top + 2) / 4;
        let mut spans = Vec::new();
        for y in bottom + gap..(bottom + 10 * gap).min(self.h) {
            let mut x = left;
            while x < right {
                let start = x;
                while x < right && self.gray[y * self.w + x] < 190 {
                    x += 1;
                }
                let end = x;
                x += 1;
                if end - start < 5 * gap
                    || spans
                        .iter()
                        .any(|&(_, r, _, _): &(usize, usize, bool, bool)| r.abs_diff(end) < gap)
                {
                    continue;
                }
                let hook = (end.saturating_sub(2)..(end + 2).min(self.w))
                    .any(|c| (1..=gap * 2 / 3).all(|dy| self.gray[(y - dy) * self.w + c] < 195));
                if !hook && right - end > gap {
                    continue;
                }
                let origin = y.saturating_sub(gap * 3 / 2);
                let label = self
                    .glyph(
                        PED,
                        (start.saturating_sub(gap * 7 / 2), origin),
                        (gap, gap / 2),
                        gap * 5 / 3,
                    )
                    // Parenthesized (Ped.) on a continuation can overlap the line.
                    .or_else(|| {
                        self.glyph(PED, (start + gap, origin), (gap, gap / 2), gap * 5 / 3)
                    });
                if let Some((label_x, _)) = label {
                    spans.push((label_x, end, label_x >= start, !hook));
                }
            }
        }
        spans.sort_unstable();
        let mut previous = 0;
        for (x, end, resumed, open) in spans {
            let mut covered = events.iter().filter(|e| e.x + gap >= x && e.x < end);
            let Some(first) = covered.next() else {
                continue;
            };
            let last = covered.next_back().unwrap_or(first);
            let down = first.notes[0].range().start;
            let up = last.notes.last().unwrap().range().end;
            if down < previous
                || (first.x.abs_diff(x) > 3 * gap
                    && !first.notes[0].children().any(|n| n.has_tag_name("rest")))
            {
                continue;
            }
            previous = up;
            for (pos, kind, continuation) in [(down, "start", resumed), (up, "stop", open)] {
                let marker = if continuation {
                    "<!-- homr-pedal: continuation -->"
                } else {
                    ""
                };
                edits.push((pos..pos,format!(r#"<direction placement="below"><direction-type><pedal type="{kind}" line="yes" sign="yes"/></direction-type><staff>2</staff>{marker}</direction>"#)));
            }
        }
    }

    // Contrast-normalized dot product with a binary glyph, sampled at several
    // nearby sizes. The search area is small even on high-resolution photos.
    fn glyph(
        &self,
        mask: &[&str],
        center: (usize, usize),
        radius: (usize, usize),
        height: usize,
    ) -> Option<(usize, usize)> {
        let (cols, rows) = (mask[0].len(), mask.len());
        let count = (cols * rows) as f32;
        let black = mask
            .iter()
            .flat_map(|s| s.bytes())
            .filter(|&c| c == b'#')
            .count() as f32;
        let mut best = 0.0;
        let mut location = None;
        for h in height.saturating_sub(2).max(5)..=height + 2 {
            let w = (cols * h + rows / 2) / rows;
            for y in center.1.saturating_sub(radius.1)
                ..=(center.1 + radius.1).min(self.h.saturating_sub(h))
            {
                for x in center.0.saturating_sub(radius.0)
                    ..=(center.0 + radius.0).min(self.w.saturating_sub(w))
                {
                    if x + w > self.w || y + h > self.h {
                        continue;
                    }
                    let (mut sum, mut sq, mut dot) = (0., 0., 0.);
                    for (j, row) in mask.iter().enumerate() {
                        let offset = (y + (2 * j + 1) * h / (2 * rows)) * self.w + x;
                        for (i, c) in row.bytes().enumerate() {
                            let ink =
                                255. - self.gray[offset + (2 * i + 1) * w / (2 * cols)] as f32;
                            sum += ink;
                            sq += ink * ink;
                            if c == b'#' {
                                dot += ink;
                            }
                        }
                    }
                    let variance = sq - sum * sum / count;
                    if variance < 30. * 30. * count {
                        continue;
                    }
                    let score = (dot - sum * black / count)
                        / (variance * black * (1. - black / count)).sqrt();
                    if score > best {
                        best = score;
                        location = Some((x, y));
                    }
                }
            }
        }
        location.filter(|_| best >= 0.50)
    }

    fn octave_lines(
        &self,
        [left, top, right, bottom]: [usize; 4],
        bass: bool,
    ) -> Vec<(usize, usize)> {
        let gap = (bottom - top + 2) / 4;
        let rows = if bass {
            bottom + gap..(bottom + 7 * gap).min(self.h)
        } else {
            top.saturating_sub(7 * gap)..top.saturating_sub(gap)
        };
        let mut lines = Vec::new();
        for y in rows {
            let mut dashes = Vec::new();
            let mut x = left;
            while x < right {
                let start = x;
                while x < right && self.gray[y * self.w + x] < 195 {
                    x += 1;
                }
                if x > start {
                    dashes.push((start, x));
                }
                x += 1;
            }
            // Text, beams and ledger lines don't have a long regular cadence.
            for run in dashes.chunk_by(|&(a, b), &(c, d)| {
                b - a <= gap
                    && d - c <= gap
                    && c - a >= gap / 2
                    && c - a <= gap * 6 / 5
                    && c - b <= gap / 2
            }) {
                if run.len() < 10 {
                    continue;
                }
                let start = run[0].0;
                let end = run.last().unwrap().1;
                if end - start < gap * 7
                    || lines
                        .iter()
                        .any(|&(_, e): &(usize, usize)| e.abs_diff(end) < gap)
                {
                    continue;
                }
                // Require the printed 8 and adjacent superscript/subscript.
                // A dashed guide or lyrics alone must never transpose a note.
                let Some((x, y0)) = self.glyph(
                    EIGHT,
                    (
                        start.saturating_sub(5 * gap / 2),
                        y.saturating_sub(gap * 3 / 4),
                    ),
                    (gap * 6 / 5, gap / 2),
                    gap * 3 / 2,
                ) else {
                    continue;
                };
                let suffix = if bass {
                    y..(y + gap).min(self.h)
                } else {
                    y0..y
                };
                let ink = suffix
                    .flat_map(|row| {
                        (x + gap * 3 / 2..(x + gap * 5 / 2).min(self.w))
                            .map(move |col| self.gray[row * self.w + col])
                    })
                    .filter(|&v| v < 160)
                    .count();
                if ink >= gap * gap / 8 {
                    lines.push((x, end));
                }
            }
        }
        lines
    }

    pub(super) fn octaves(
        &self,
        bounds: [usize; 4],
        bass: bool,
        events: &[Event],
        edits: &mut Edits,
    ) {
        let gap = (bounds[3] - bounds[1]) / 4;
        let (staff, placement, kind) = if bass {
            (2, "below", "up")
        } else {
            (1, "above", "down")
        };
        let mut last_end = 0;
        let mut lines = self.octave_lines(bounds, bass);
        lines.sort_unstable();
        for (left, right) in lines {
            let inside = |e: &Event| e.x + gap >= left && e.x <= right + gap / 2;
            let Some(first) = events.iter().position(inside) else {
                continue;
            };
            let Some(last) = events.iter().rposition(inside) else {
                continue;
            };
            let span = &events[first..=last];
            if first < last_end || !span.iter().all(inside) {
                continue;
            }
            // MusicXML pitches are sounding pitches. The direction moves the
            // printed notes back to the original octave for engraving.
            let mut changes = Vec::new();
            for note in span.iter().flat_map(|e| &e.notes) {
                let Some(octave) = note.descendants().find(|n| n.has_tag_name("octave")) else {
                    continue;
                };
                let Some(value) = octave.text().and_then(|v| v.parse::<i32>().ok()) else {
                    continue;
                };
                let value = value + if bass { -1 } else { 1 };
                if (0..=8).contains(&value) {
                    changes.push((octave.range(), format!("<octave>{value}</octave>")));
                }
            }
            if changes.is_empty()
                || changes.len() != span.iter().map(|e| e.notes.len()).sum::<usize>()
            {
                continue;
            }
            edits.extend(changes);
            last_end = last + 1;
            for (pos, ty) in [
                (events[first].notes[0].range().start, kind),
                (events[last].notes.last().unwrap().range().end, "stop"),
            ] {
                edits.push((pos..pos,format!(r#"<direction placement="{placement}"><direction-type><octave-shift type="{ty}" size="8" number="{staff}"/></direction-type><staff>{staff}</staff></direction>"#)));
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn draw(image: &mut Image, glyph: &[&str], x: usize, y: usize) {
        for (j, row) in glyph.iter().enumerate() {
            for (i, c) in row.bytes().enumerate() {
                if c == b'#' {
                    image.gray[(y + j) * image.w + x + i] = 0;
                }
            }
        }
    }

    #[test]
    fn octave_requires_label_and_shifts_only_covered_notes() {
        let mut image = Image {
            w: 200,
            h: 160,
            gray: vec![255; 200 * 160],
        };
        let bounds = [0, 60, 199, 100];
        for x in (67..155).step_by(6) {
            image.gray[30 * 200 + x..30 * 200 + x + 4].fill(0);
        }
        assert!(image.octave_lines(bounds, false).is_empty());
        draw(&mut image, EIGHT, 40, 23);
        draw(&mut image, &["######", "######", "######"], 55, 24);
        let note = |x| {
            format!("<note><pitch><step>C</step><octave>4</octave></pitch><staff>1</staff><!-- imgpos: {x},80 --><!-- staff-box: 0,60,199,100 --></note>")
        };
        let xml = format!("<measure>{}{}{}</measure>", note(10), note(50), note(180));
        let rgba: Vec<_> = image.gray.iter().flat_map(|v| [*v, *v, *v, 255]).collect();
        let result = super::super::annotate(xml, &rgba, 200, 160);
        let doc = roxmltree::Document::parse(&result).unwrap();
        let values: Vec<_> = doc
            .descendants()
            .filter(|n| n.has_tag_name("octave"))
            .filter_map(|n| n.text())
            .collect();
        assert_eq!(values, ["4", "5", "4"]);
        assert_eq!(result.matches("<octave-shift").count(), 2);
        assert_eq!(
            super::super::annotate(result.clone(), &rgba, 200, 160),
            result
        );
    }

    #[test]
    fn printed_pedal_can_span_one_held_note_but_not_an_unlabelled_rule() {
        let mut image = Image {
            w: 200,
            h: 160,
            gray: vec![255; 200 * 160],
        };
        let bounds = [0, 30, 199, 54];
        image.gray[90 * 200 + 61..90 * 200 + 171].fill(0);
        for y in 82..90 {
            image.gray[y * 200 + 170] = 0;
        }
        let tree = roxmltree::Document::parse("<measure><note><pitch/></note></measure>").unwrap();
        let events = [Event {
            notes: vec![tree.root_element().first_element_child().unwrap()],
            x: 44,
            digits: vec![],
        }];
        let mut edits = Vec::new();
        image.printed_pedals(bounds, &events, &mut edits);
        assert!(edits.is_empty());
        draw(&mut image, PED, 40, 81);
        image.printed_pedals(bounds, &events, &mut edits);
        assert_eq!(edits.len(), 2);
        assert!(edits[0].0.start < edits[1].0.start);
    }
}
