use fancy_regex::{Captures, Regex, RegexBuilder};
use serde_json::Value;

fn regex(pattern: &str) -> Regex {
    RegexBuilder::new(pattern).build().unwrap()
}

fn spans(captures: &Captures<'_>) -> Value {
    (0..captures.len())
        .map(|group| match captures.get(group) {
            Some(found) => serde_json::json!([found.start(), found.end()]),
            None => Value::Null,
        })
        .collect()
}

/// `published.json` holds what the published crate, 0.16.2 in Oniguruma mode,
/// answers for each pattern on each text, from the start and from the middle.
/// A pattern and place that are not listed have no match.
#[test]
fn matches_and_groups_are_those_of_the_published_crate() {
    let recorded: Value = serde_json::from_str(include_str!("published.json")).unwrap();
    let texts: Vec<&str> = recorded["texts"]
        .as_array()
        .unwrap()
        .iter()
        .map(|text| text.as_str().unwrap())
        .collect();
    let mut matches = 0;
    for entry in recorded["patterns"].as_array().unwrap() {
        let pattern = entry["pattern"].as_str().unwrap();
        let built = RegexBuilder::new(pattern).build();
        let Some(expected) = entry["matches"].as_array() else {
            assert!(built.is_err(), "{pattern} should be refused");
            continue;
        };
        let regex = built.unwrap_or_else(|error| panic!("{pattern}: {error}"));
        for (index, text) in texts.iter().enumerate() {
            let middle = (text.len() / 2..).find(|&at| text.is_char_boundary(at));
            for at in [0, middle.unwrap()] {
                let wanted = expected
                    .iter()
                    .find(|found| found[0] == index && found[1] == at)
                    .map(|found| found[2].clone());
                let found = regex.captures_from_pos(text, at).unwrap();
                matches += usize::from(found.is_some());
                assert_eq!(
                    found.as_ref().map(spans),
                    wanted,
                    "{pattern} on {text:?} from {at}"
                );
            }
        }
    }
    assert!(matches > 1_500, "only {matches} matches were compared");
}

#[test]
fn a_long_line_cannot_make_nested_repeats_take_exponential_time() {
    let line = "x".repeat(2_000);
    for pattern in ["(x+x+)+y", "(?:x|xx)+y", "(?:x?){40}y", "(?=(?:x+)+y)x"] {
        assert!(!regex(pattern).is_match(&line).unwrap(), "{pattern}");
    }
    assert!(regex("(x+x+)+y").is_match(&(line + "y")).unwrap());
}

#[test]
fn a_repeated_search_on_the_same_thread_starts_clean() {
    let regex = regex(r"(a)|(b)");
    let first = regex.captures_from_pos("a", 0).unwrap().unwrap();
    assert!(first.get(1).is_some() && first.get(2).is_none());
    let second = regex.captures_from_pos("b", 0).unwrap().unwrap();
    assert!(second.get(1).is_none() && second.get(2).is_some());
    assert!(regex.captures_from_pos("c", 0).unwrap().is_none());
}
