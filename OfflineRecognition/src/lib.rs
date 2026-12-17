mod fold;
mod marks;

use partsong_native_reader::{PageIn, Reader};
use roxmltree::{Document, Node};
use std::{
    ffi::{c_char, CStr, CString},
    fs,
    panic::{catch_unwind, AssertUnwindSafe},
    path::Path,
    ptr,
    slice,
    sync::atomic::{AtomicBool, Ordering},
};

const MODELS: [&str; 3] = ["segnet.onnx", "encoder.onnx", "decoder.onnx"];

#[repr(C)]
pub struct ImagePage {
    pixels: *const u8,
    width: u32,
    height: u32,
}

#[no_mangle]
pub extern "C" fn piano_omr_cancel_new() -> *mut AtomicBool {
    Box::into_raw(Box::new(AtomicBool::new(false)))
}

#[no_mangle]
pub unsafe extern "C" fn piano_omr_cancel_request(flag: *const AtomicBool) {
    if let Some(flag) = flag.as_ref() {
        flag.store(true, Ordering::Relaxed);
    }
}

#[no_mangle]
pub unsafe extern "C" fn piano_omr_cancel_free(flag: *mut AtomicBool) {
    if !flag.is_null() {
        drop(Box::from_raw(flag));
    }
}

#[no_mangle]
pub unsafe extern "C" fn piano_omr_string_free(text: *mut c_char) {
    if !text.is_null() {
        drop(CString::from_raw(text));
    }
}

#[no_mangle]
pub unsafe extern "C" fn piano_omr_read(
    model_directory: *const c_char,
    pages: *const ImagePage,
    count: usize,
    cancellation: *const AtomicBool,
    output: *mut *mut c_char,
) -> i32 {
    if model_directory.is_null()
        || pages.is_null()
        || cancellation.is_null()
        || output.is_null()
        || !(1..=6).contains(&count)
    {
        return 1;
    }
    *output = ptr::null_mut();
    let result = catch_unwind(AssertUnwindSafe(|| {
        read(
            Path::new(CStr::from_ptr(model_directory).to_str().map_err(|e| e.to_string())?),
            slice::from_raw_parts(pages, count),
            &*cancellation,
        )
    }))
    .unwrap_or_else(|_| Err("Offline reader panicked".into()));
    let (status, text) = match result {
        Ok(xml) => (0, xml),
        Err(error) => (1, error),
    };
    if let Ok(text) = CString::new(text) {
        *output = text.into_raw();
    }
    status
}

fn read(directory: &Path, pages: &[ImagePage], stop: &AtomicBool) -> Result<String, String> {
    let [segnet, encoder, decoder] = MODELS.map(|name| fs::read(directory.join(name)));
    let mut reader = Reader::new(
        &segnet.map_err(|e| e.to_string())?,
        &encoder.map_err(|e| e.to_string())?,
        &decoder.map_err(|e| e.to_string())?,
        2,
    )?;
    reader.read_ahead = false;
    let mut xml = Vec::with_capacity(pages.len());
    for (index, image) in pages.iter().enumerate() {
        if stop.load(Ordering::Relaxed) {
            return Err("Cancelled".into());
        }
        let w = image.width as usize;
        let h = image.height as usize;
        if image.pixels.is_null() || !(1..=2500).contains(&w) || !(1..=2500).contains(&h) {
            return Err(format!("Page {} has an invalid image size", index + 1));
        }
        let page = PageIn {
            // The Swift caller keeps each tightly packed RGBA buffer alive for this call.
            rgba: unsafe { slice::from_raw_parts(image.pixels, w * h * 4) },
            w,
            h,
            systems: Vec::new(),
            photo_w: 0,
            drawing: None,
        };
        let score = reader
            .recognise(&page, None, &|_| {}, stop)
            .map_err(|error| format!("Page {}: {}", index + 1, error.msg))?;
        // Image coordinates in the reader's comments are local to this page.
        // Extra single-staff parts are the same measures read beside the piano part.
        xml.push(fold::fold_extra_parts(&marks::annotate(score.musicxml, page.rgba, w, h)));
    }
    merge_pages(&xml)
}

fn measures<'a, 'input>(root: Node<'a, 'input>) -> Result<Vec<Node<'a, 'input>>, String> {
    let parts: Vec<_> = root.children().filter(|node| node.has_tag_name("part")).collect();
    if !root.has_tag_name("score-partwise") || parts.len() != 1 {
        return Err("Expected one piano part".into());
    }
    let measures: Vec<_> = parts[0].children().filter(|node| node.has_tag_name("measure")).collect();
    let any_note = measures.iter().any(|measure| measure.descendants().any(|node| node.has_tag_name("pitch")));
    if !any_note {
        return Err("No playable notes".into());
    }
    Ok(measures)
}

fn merge_pages(pages: &[String]) -> Result<String, String> {
    let mut result = String::new();
    let mut ending = "";
    let mut number = 0;
    for (index, text) in pages.iter().enumerate() {
        let document = Document::parse(text).map_err(|e| e.to_string())?;
        let bars = measures(document.root_element()).map_err(|error| format!("Page {}: {error}", index + 1))?;
        if index == 0 {
            result.push_str(&text[..bars[0].range().start]);
            ending = &text[bars.last().unwrap().range().end..];
        }
        for (offset, bar) in bars.into_iter().enumerate() {
            number += 1;
            let attribute = bar.attribute_node("number").ok_or("Measure is missing its number")?;
            let value = attribute.range_value();
            let range = bar.range();
            result.push_str(&text[range.start..value.start]);
            result.push_str(&number.to_string());
            let content = &text[value.end..range.end];
            // The first system of a separately recognized page has no break.
            // Keep the original line boundary on our continuous scrolling score.
            if index > 0 && offset == 0 && !bar.children().any(|n| n.has_tag_name("print")) {
                let start = content.find('>').ok_or("Invalid measure tag")? + 1;
                result.push_str(&content[..start]);
                result.push_str(r#"<print new-system="yes"/>"#);
                result.push_str(&content[start..]);
            } else {
                result.push_str(content);
            }
            result.push('\n');
        }
    }
    result.push_str(ending);
    Ok(result)
}

#[cfg(test)]
mod tests {
    use super::merge_pages;
    use roxmltree::Document;

    fn page(step: &str) -> String {
        format!(
            r#"<score-partwise><part id="P1"><measure number="1"><note><pitch><step>{step}</step><octave>4</octave></pitch></note></measure></part></score-partwise>"#
        )
    }

    #[test]
    fn combines_pages_in_order_and_renumbers_measures() {
        let xml = merge_pages(&[page("C"), page("D")]).unwrap();
        let document = Document::parse(&xml).unwrap();
        let root = document.root_element();
        let parts: Vec<_> = root.children().filter(|node| node.has_tag_name("part")).collect();
        assert_eq!(parts.len(), 1);
        let bars: Vec<_> = parts[0].children().filter(|node| node.has_tag_name("measure")).collect();
        assert_eq!(bars.len(), 2);
        assert_eq!(bars[0].attribute("number"), Some("1"));
        assert_eq!(bars[1].attribute("number"), Some("2"));
        assert!(!bars[0].children().any(|n| n.has_tag_name("print")));
        assert_eq!(bars[1].first_element_child().unwrap().attribute("new-system"), Some("yes"));
        let pitches: Vec<_> = parts[0]
            .descendants()
            .filter(|node| node.has_tag_name("step"))
            .filter_map(|node| node.text())
            .collect();
        assert_eq!(pitches, ["C", "D"]);
    }

    #[test]
    fn refuses_to_save_only_the_pages_that_recognized_successfully() {
        let empty_page = "<score-partwise><part id=\"P1\"/></score-partwise>".to_string();
        assert_eq!(merge_pages(&[page("C"), empty_page]), Err("Page 2: No playable notes".into()));
    }
}
