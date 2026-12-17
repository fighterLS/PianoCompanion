//! Homr sometimes emits the piano grand staff plus extra single-staff parts for
//! the same measures. Fold those notes back into one piano part so the score
//! stays importable.

const STEPS: [(&str, i32); 7] = [("C", 0), ("D", 2), ("E", 4), ("F", 5), ("G", 7), ("A", 9), ("B", 11)];

pub fn fold_extra_parts(xml: &str) -> String {
    let parts = part_blocks(xml);
    if parts.len() <= 1 {
        return xml.to_string();
    }
    let primary = choose_primary(xml, &parts);
    let Some(primary_index) = parts.iter().position(|part| part.id == primary) else {
        return xml.to_string();
    };
    let primary_measures = measures(&parts[primary_index].body);
    let other_measures: Vec<Vec<Measure>> = parts
        .iter()
        .enumerate()
        .filter(|(index, _)| *index != primary_index)
        .map(|(_, part)| measures(&part.body))
        .collect();
    let mut numbers: Vec<String> = primary_measures.iter().map(|measure| measure.number.clone()).collect();
    for table in &other_measures {
        for measure in table {
            if !numbers.iter().any(|number| number == &measure.number) {
                numbers.push(measure.number.clone());
            }
        }
    }
    let mut rebuilt = String::new();
    for number in &numbers {
        let primary_xml = primary_measures
            .iter()
            .find(|measure| &measure.number == number)
            .map(|measure| measure.raw.clone())
            .unwrap_or_else(|| measure_xml(number, ""));
        let extras: Vec<&Measure> = other_measures
            .iter()
            .filter_map(|table| table.iter().find(|measure| &measure.number == number))
            .collect();
        rebuilt.push_str(&fill_measure(&primary_xml, &extras));
    }
    let mut updated = replace_once(
        xml,
        &parts[primary_index].raw,
        &format!("<part id=\"{primary}\">{rebuilt}</part>"),
    );
    for (index, part) in parts.iter().enumerate() {
        if index == primary_index {
            continue;
        }
        updated = remove_score_part(&updated, &part.id);
        updated = updated.replace(&part.raw, "");
    }
    updated
}

struct PartBlock {
    id: String,
    raw: String,
    body: String,
}

struct Measure {
    number: String,
    raw: String,
}

fn part_blocks(xml: &str) -> Vec<PartBlock> {
    let mut blocks = Vec::new();
    let mut rest = xml;
    let mut consumed = 0;
    while let Some(start) = rest.find("<part id=\"") {
        let absolute = consumed + start;
        let after_id = absolute + "<part id=\"".len();
        let Some(id_end) = xml[after_id..].find('"') else { break };
        let id = xml[after_id..after_id + id_end].to_string();
        let Some(close) = xml[absolute..].find("</part>") else { break };
        let end = absolute + close + "</part>".len();
        let raw = xml[absolute..end].to_string();
        let body_start = xml[absolute..].find('>').map(|offset| absolute + offset + 1).unwrap_or(end);
        let body = xml[body_start..absolute + close].to_string();
        blocks.push(PartBlock { id, raw, body });
        consumed = end;
        rest = &xml[consumed..];
    }
    blocks
}

fn choose_primary(xml: &str, parts: &[PartBlock]) -> String {
    let named: Vec<&PartBlock> = parts.iter().filter(|part| part_name(xml, &part.id) == "Piano").collect();
    if named.len() == 1 {
        return named[0].id.clone();
    }
    parts
        .iter()
        .max_by_key(|part| pitch_count(&part.body))
        .map(|part| part.id.clone())
        .unwrap_or_else(|| "P1".into())
}

fn part_name(xml: &str, id: &str) -> String {
    let open = format!("<score-part id=\"{id}\">");
    let Some(start) = xml.find(&open) else { return String::new() };
    let Some(end) = xml[start..].find("</score-part>") else { return String::new() };
    let block = &xml[start..start + end];
    tag_text(block, "part-name").unwrap_or_default()
}

fn measures(body: &str) -> Vec<Measure> {
    let mut found = Vec::new();
    let mut rest = body;
    let mut consumed = 0;
    while let Some(start) = rest.find("<measure") {
        let absolute = consumed + start;
        let Some(tag_end) = body[absolute..].find('>') else { break };
        let tag = &body[absolute..absolute + tag_end + 1];
        let Some(number) = attribute(tag, "number") else {
            consumed = absolute + tag_end + 1;
            rest = &body[consumed..];
            continue;
        };
        let raw = if tag.ends_with("/>") {
            tag.to_string()
        } else {
            let Some(close) = body[absolute..].find("</measure>") else { break };
            body[absolute..absolute + close + "</measure>".len()].to_string()
        };
        let next = absolute + raw.len();
        found.push(Measure { number, raw });
        consumed = next;
        rest = &body[consumed..];
    }
    found
}

fn fill_measure(primary_xml: &str, extras: &[&Measure]) -> String {
    if pitch_count(primary_xml) > 0 {
        return primary_xml.to_string();
    }
    let mut usable: Vec<(i32, &Measure)> = extras
        .iter()
        .copied()
        .filter(|measure| pitch_count(&measure.raw) > 0)
        .filter_map(|measure| mean_pitch(&measure.raw).map(|pitch| (pitch, measure)))
        .collect();
    if usable.is_empty() {
        return primary_xml.to_string();
    }
    usable.sort_by(|left, right| right.0.cmp(&left.0));
    usable.truncate(2);
    let mut pieces = String::new();
    let upper = retarget(&inner(&usable[0].1.raw), 1);
    if !upper.contains("<print") && primary_xml.contains("<print") {
        pieces.push_str(r#"<print new-system="yes"/>"#);
    }
    pieces.push_str(&upper);
    if usable.len() == 2 {
        let lower = retarget(&inner(&usable[1].1.raw), 2);
        pieces.push_str(&format!("<backup><duration>{}</duration></backup>", sounding(&upper)));
        pieces.push_str(&lower);
    }
    let number = attribute(primary_xml, "number").unwrap_or_else(|| usable[0].1.number.clone());
    measure_xml(&number, &pieces)
}

fn retarget(xml: &str, staff: u8) -> String {
    let mut text = replace_tag_number(xml, "staff", staff);
    text = replace_attribute_number(&text, "clef", "number", staff);
    if staff == 2 {
        text = text.replace("<voice>1</voice>", "<voice>5</voice>");
        text = text.replace("<voice>2</voice>", "<voice>6</voice>");
        text = remove_empty_tags(&text, "print");
    }
    text
}

fn inner(measure_xml: &str) -> String {
    if measure_xml.ends_with("/>") {
        return String::new();
    }
    let Some(start) = measure_xml.find('>') else { return String::new() };
    let Some(end) = measure_xml.rfind("</measure>") else { return String::new() };
    measure_xml[start + 1..end].to_string()
}

fn measure_xml(number: &str, content: &str) -> String {
    format!("<measure number=\"{number}\">{content}</measure>")
}

fn pitch_count(xml: &str) -> usize {
    xml.matches("<pitch>").count()
}

fn mean_pitch(xml: &str) -> Option<i32> {
    let mut total = 0;
    let mut count = 0;
    let mut rest = xml;
    while let Some(start) = rest.find("<pitch>") {
        let pitch = &rest[start..];
        let Some(end) = pitch.find("</pitch>") else { break };
        let body = &pitch[..end];
        if let (Some(step), Some(octave)) = (tag_text(body, "step"), tag_text(body, "octave")) {
            if let Some((_, value)) = STEPS.iter().find(|(name, _)| *name == step) {
                let alter = tag_text(body, "alter").and_then(|text| text.parse::<i32>().ok()).unwrap_or(0);
                let octave: i32 = octave.parse().unwrap_or(4);
                total += (octave + 1) * 12 + value + alter;
                count += 1;
            }
        }
        rest = &pitch[end + "</pitch>".len()..];
    }
    (count > 0).then_some(total / count)
}

fn sounding(xml: &str) -> i32 {
    let mut total = 0;
    let mut rest = xml;
    while let Some(start) = rest.find("<note") {
        let Some(end) = rest[start..].find("</note>") else { break };
        let note = &rest[start..start + end];
        if !note.contains("<grace") && !note.contains("<chord") {
            if let Some(duration) = tag_text(note, "duration").and_then(|text| text.parse::<i32>().ok()) {
                total += duration;
            }
        }
        rest = &rest[start + end + "</note>".len()..];
    }
    total
}

fn tag_text(xml: &str, name: &str) -> Option<String> {
    let open = format!("<{name}>");
    let close = format!("</{name}>");
    let start = xml.find(&open)? + open.len();
    let end = xml[start..].find(&close)? + start;
    Some(xml[start..end].to_string())
}

fn attribute(tag: &str, name: &str) -> Option<String> {
    let key = format!("{name}=\"");
    let start = tag.find(&key)? + key.len();
    let end = tag[start..].find('"')? + start;
    Some(tag[start..end].to_string())
}

fn replace_tag_number(xml: &str, name: &str, value: u8) -> String {
    let mut result = String::new();
    let mut rest = xml;
    let open = format!("<{name}>");
    let close = format!("</{name}>");
    while let Some(start) = rest.find(&open) {
        result.push_str(&rest[..start]);
        result.push_str(&format!("<{name}>{value}</{name}>"));
        let after = start + open.len();
        if let Some(end) = rest[after..].find(&close) {
            rest = &rest[after + end + close.len()..];
        } else {
            rest = &rest[after..];
        }
    }
    result.push_str(rest);
    result
}

fn replace_attribute_number(xml: &str, tag: &str, name: &str, value: u8) -> String {
    let needle = format!("<{tag} {name}=\"");
    let mut result = String::new();
    let mut rest = xml;
    while let Some(start) = rest.find(&needle) {
        result.push_str(&rest[..start]);
        result.push_str(&format!("<{tag} {name}=\"{value}\""));
        let after = start + needle.len();
        if let Some(end) = rest[after..].find('"') {
            rest = &rest[after + end + 1..];
        } else {
            rest = &rest[after..];
        }
    }
    result.push_str(rest);
    result
}

fn remove_empty_tags(xml: &str, name: &str) -> String {
    let mut result = String::new();
    let mut rest = xml;
    let open = format!("<{name}");
    while let Some(start) = rest.find(&open) {
        let Some(end) = rest[start..].find("/>") else { break };
        let tag = &rest[start..start + end + 2];
        if tag.contains(' ') || tag.ends_with("/>") {
            result.push_str(&rest[..start]);
            rest = &rest[start + end + 2..];
        } else {
            break;
        }
    }
    result.push_str(rest);
    result
}

fn remove_score_part(xml: &str, id: &str) -> String {
    let open = format!("<score-part id=\"{id}\">");
    let Some(start) = xml.find(&open) else { return xml.to_string() };
    let Some(end) = xml[start..].find("</score-part>") else { return xml.to_string() };
    let mut updated = String::new();
    updated.push_str(&xml[..start]);
    updated.push_str(&xml[start + end + "</score-part>".len()..]);
    updated
}

fn replace_once(xml: &str, from: &str, to: &str) -> String {
    match xml.find(from) {
        Some(start) => {
            let mut updated = String::new();
            updated.push_str(&xml[..start]);
            updated.push_str(to);
            updated.push_str(&xml[start + from.len()..]);
            updated
        }
        None => xml.to_string(),
    }
}

#[cfg(test)]
mod tests {
    use super::fold_extra_parts;

    #[test]
    fn folds_an_empty_piano_measure_from_two_voice_parts() {
        let xml = r#"<score-partwise><part-list><score-part id="P1"><part-name>Piano</part-name></score-part><score-part id="P2"><part-name>Voice</part-name></score-part><score-part id="P3"><part-name>Voice</part-name></score-part></part-list><part id="P1"><measure number="1"><note><pitch><step>C</step><octave>4</octave></pitch><staff>1</staff></note></measure><measure number="2"><print new-system="yes"/></measure></part><part id="P2"><measure number="2"><note><pitch><step>E</step><octave>5</octave></pitch><duration>2</duration><voice>1</voice><staff>1</staff></note></measure></part><part id="P3"><measure number="2"><note><pitch><step>G</step><octave>3</octave></pitch><duration>2</duration><voice>1</voice><staff>1</staff></note></measure></part></score-partwise>"#;
        let folded = fold_extra_parts(xml);
        assert_eq!(folded.matches("<part id=").count(), 1);
        assert_eq!(folded.matches("<score-part ").count(), 1);
        assert!(folded.contains("<staff>2</staff>"));
        assert!(folded.contains("<voice>5</voice>"));
        assert!(folded.contains("<backup><duration>2</duration></backup>"));
        assert!(folded.contains(r#"<print new-system="yes"/>"#));
        assert_eq!(folded.matches("<pitch>").count(), 3);
    }
}
