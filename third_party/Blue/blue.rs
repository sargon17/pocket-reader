
// Pocket Reader bridge, appended to polyg2p 0.1.0 at build time.
use std::ffi::{CStr, c_char};

#[unsafe(no_mangle)]
pub unsafe extern "C" fn blue_tokens(dir: *const c_char, input: *const c_char,
                                     output: *mut i64, capacity: usize) -> usize {
    static FRONT: OnceLock<(G2p, serde_json::Value)> = OnceLock::new();
    std::panic::catch_unwind(|| {
        let path = Path::new(unsafe { CStr::from_ptr(dir) }.to_str().unwrap());
        let (engine, vocab) = FRONT.get_or_init(|| {
            let data = std::fs::read(path.join("vocab.json")).unwrap();
            (G2p::new(Some(path)), serde_json::from_slice(&data).unwrap())
        });
        let text = unsafe { CStr::from_ptr(input) }.to_str().unwrap();
        let mut ipa = engine.phonemize(text, Lang::En).trim().to_owned();
        if ipa.is_empty() { return 0; }
        if !ipa.ends_with(&['.', '!', '?', ';', ':', ',', '\'', '"', ')', ']', '}'][..]) {
            ipa.push('.');
        }
        let tagged = format!("<en>{ipa}</en>");
        let count = tagged.chars().count();
        if count <= capacity {
            let ids = unsafe { std::slice::from_raw_parts_mut(output, capacity) };
            for (id, ch) in ids.iter_mut().zip(tagged.chars()) {
                *id = vocab["char_to_id"][ch.to_string()].as_i64().unwrap_or(0);
            }
        }
        count
    }).unwrap_or(0)
}
