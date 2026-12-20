//! The book's text as Rune shows it: one row per paragraph, and the map between the UTF-16 offsets
//! the Swift side speaks (positions in the whole text, paragraphs joined with "\n") and the UTF-8
//! byte offsets inside each paragraph that Rune's text speaks.

use std::ops::Range;
use std::rc::Rc;

pub struct Paragraph {
    pub text: Rc<str>,
    /// UTF-16 offset of its first character in the whole text.
    pub start16: usize,
    /// Its length in UTF-16 units.
    pub len16: usize,
}

#[derive(Default)]
pub struct BookText {
    pub paragraphs: Vec<Paragraph>,
    /// Length of the whole text in UTF-16 units.
    pub len16: usize,
}

impl BookText {
    /// Rows are split at "\n": the Swift side joins its paragraphs with one, so a UTF-16 offset in
    /// the joined text is an offset here too, whatever the Swift side counts as a paragraph.
    pub fn new(text: &str) -> Self {
        let mut paragraphs = Vec::new();
        let mut start16 = 0;
        for line in text.split('\n') {
            let len16 = line.encode_utf16().count();
            paragraphs.push(Paragraph { text: Rc::from(line), start16, len16 });
            start16 += len16 + 1;
        }
        let len16 = start16.saturating_sub(1);
        if text.is_empty() {
            paragraphs.clear();
        }
        BookText { paragraphs, len16 }
    }

    pub fn is_empty(&self) -> bool { self.paragraphs.is_empty() }

    /// The paragraph that holds UTF-16 `offset` (the "\n" after a paragraph counts as its own).
    pub fn paragraph_at(&self, offset: usize) -> usize {
        match self.paragraphs.binary_search_by(|p| p.start16.cmp(&offset)) {
            Ok(i) => i,
            Err(i) => i.saturating_sub(1),
        }
    }

    /// UTF-16 `offset` (in the whole text) as (paragraph, UTF-8 byte offset in it), snapped to a
    /// character boundary.
    pub fn locate(&self, offset: usize) -> Option<(usize, usize)> {
        if self.is_empty() { return None; }
        let i = self.paragraph_at(offset);
        let p = &self.paragraphs[i];
        Some((i, byte_at(&p.text, offset.saturating_sub(p.start16))))
    }

    /// A UTF-16 range of the whole text as (paragraph, byte range), clipped to the paragraph of
    /// its start.
    pub fn locate_range(&self, range: Range<usize>) -> Option<(usize, Range<usize>)> {
        let (i, start) = self.locate(range.start)?;
        let p = &self.paragraphs[i];
        let end16 = range.end.max(range.start).min(p.start16 + p.len16);
        let end = byte_at(&p.text, end16.saturating_sub(p.start16));
        Some((i, start..end.max(start)))
    }

    /// Byte offset `byte` in paragraph `i` as a UTF-16 offset in the whole text.
    pub fn offset16(&self, i: usize, byte: usize) -> usize {
        let p = &self.paragraphs[i];
        let byte = floor_boundary(&p.text, byte);
        p.start16 + p.text[..byte].encode_utf16().count()
    }
}

/// The byte offset of UTF-16 offset `at16` in `s`, rounded down to a character boundary and
/// clamped to the end.
pub fn byte_at(s: &str, at16: usize) -> usize {
    let mut units = 0;
    for (byte, c) in s.char_indices() {
        if units >= at16 { return byte; }
        units += c.len_utf16();
        if units > at16 { return byte; }
    }
    s.len()
}

fn floor_boundary(s: &str, mut byte: usize) -> usize {
    byte = byte.min(s.len());
    while !s.is_char_boundary(byte) { byte -= 1; }
    byte
}

/// How a run of text is drawn, as the AppKit page drew it (`ShadedLayout`).
#[derive(Clone, Copy, PartialEq, Debug)]
pub enum Ink {
    Spoken,
    /// The text colour at this strength (0...1), in steps of 1/50.
    Text(f32),
}

/// The word, the sentence it is in, and the contrast setting: what decides each word's ink.
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct Shade {
    /// UTF-16 range of the word being read.
    pub word: (usize, usize),
    /// UTF-16 range of its sentence.
    pub sentence: (usize, usize),
    pub high_contrast: bool,
}

impl Shade {
    /// The ink of the text at UTF-16 offset `at`: the word in the accent, the rest of its sentence
    /// at full strength, words already read dimmed, words still to come in between, both fading
    /// with the distance from the word.
    pub fn ink(&self, at: usize) -> Ink {
        let (word, end) = (self.word.0, self.word.0 + self.word.1);
        if at >= word && at < end { return Ink::Spoken; }
        let past = at < word;
        if !past && at >= self.sentence.0 && at < self.sentence.1 { return Ink::Text(1.0); }
        let distance = at.abs_diff(word) as f32;
        let high = self.high_contrast;
        let (near, far, reach) = if past {
            (if high { 0.7 } else { 0.55 }, if high { 0.6 } else { 0.32 }, 220.0)
        } else {
            (if high { 0.9 } else { 0.8 }, if high { 0.7 } else { 0.5 }, 320.0)
        };
        Ink::Text(((far + (near - far) * (-distance / reach).exp()) * 50.0).round() / 50.0)
    }

    /// The runs of paragraph `p` that share an ink, as byte ranges. A run starts at each word (a
    /// word keeps the spaces after it) and at the word being read's two ends, as on the AppKit page.
    pub fn runs(&self, p: &Paragraph) -> Vec<(Range<usize>, Ink)> {
        let mut runs: Vec<(Range<usize>, Ink)> = Vec::new();
        let (word, word_end) = (self.word.0, self.word.0 + self.word.1);
        let mut at16 = p.start16;
        let mut run_start = 0;
        let mut ink = self.ink(at16);
        let mut after_space = false;
        for (byte, c) in p.text.char_indices() {
            let starts_word = after_space && !c.is_whitespace();
            if byte > 0 && (starts_word || at16 == word || at16 == word_end) {
                let next = self.ink(at16);
                if next != ink {
                    runs.push((run_start..byte, ink));
                    run_start = byte;
                    ink = next;
                }
            }
            after_space = c.is_whitespace();
            at16 += c.len_utf16();
        }
        if run_start < p.text.len() || runs.is_empty() {
            runs.push((run_start..p.text.len(), ink));
        }
        runs
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const TEXT: &str = "“It is a truth universally acknowledged,” said he — “indeed.”\nChapter 2\nShe smiled.";

    #[test]
    fn paragraphs_carry_utf16_starts() {
        let book = BookText::new(TEXT);
        assert_eq!(book.paragraphs.len(), 3);
        let first = TEXT.split('\n').next().unwrap().encode_utf16().count();
        assert_eq!(book.paragraphs[1].start16, first + 1);
        assert_eq!(book.len16, TEXT.encode_utf16().count());
    }

    #[test]
    fn curly_quotes_and_dashes_map_between_utf16_and_utf8() {
        let book = BookText::new(TEXT);
        let whole: Vec<u16> = TEXT.encode_utf16().collect();
        // "said" in UTF-16 units.
        let at = String::from_utf16(&whole).unwrap().find("said").unwrap();
        let at16 = TEXT[..at].encode_utf16().count();
        let (i, byte) = book.locate(at16).unwrap();
        assert_eq!(i, 0);
        assert_eq!(&book.paragraphs[0].text[byte..byte + 4], "said");
        assert_eq!(book.offset16(i, byte), at16);
        // "smiled" in the third paragraph.
        let at = TEXT.find("smiled").unwrap();
        let at16 = TEXT[..at].encode_utf16().count();
        let (i, range) = book.locate_range(at16..at16 + 6).unwrap();
        assert_eq!(i, 2);
        assert_eq!(&book.paragraphs[2].text[range.clone()], "smiled");
        assert_eq!(book.offset16(i, range.start), at16);
    }

    #[test]
    fn emoji_surrogate_pairs_snap_to_a_boundary() {
        let s = "a😀b";
        assert_eq!(byte_at(s, 1), 1);
        assert_eq!(byte_at(s, 2), 1); // inside the pair
        assert_eq!(byte_at(s, 3), 5);
        assert_eq!(byte_at(s, 9), 6);
    }

    #[test]
    fn shading_matches_the_appkit_page() {
        let book = BookText::new("One two three four. Five six seven.");
        let p = &book.paragraphs[0];
        // "three" (8..13), sentence 0..19.
        let shade = Shade { word: (8, 5), sentence: (0, 19), high_contrast: false };
        let runs = shade.runs(p);
        let ink_of = |word: &str| {
            let at = p.text.find(word).unwrap();
            runs.iter().find(|(r, _)| r.contains(&at)).unwrap().1
        };
        assert_eq!(ink_of("three"), Ink::Spoken);
        assert_eq!(ink_of("four"), Ink::Text(1.0));
        assert!(matches!(ink_of("One"), Ink::Text(a) if (a - 0.54).abs() < 0.011));
        assert!(matches!(ink_of("Five"), Ink::Text(a) if (a - 0.78).abs() < 0.021));
        // Runs cover the paragraph without gaps.
        assert_eq!(runs.first().unwrap().0.start, 0);
        assert_eq!(runs.last().unwrap().0.end, p.text.len());
        assert!(runs.windows(2).all(|w| w[0].0.end == w[1].0.start && w[0].1 != w[1].1));
    }
}
