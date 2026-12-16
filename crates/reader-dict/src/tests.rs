use super::*;

/// Seeds an in-memory dictionary that mirrors the shape produced by
/// `scripts/build-dict.py`: independent headwords live in `dict`, and their
/// inflections live in `dict_form`. Pure inflections (`ran`, `children`) are
/// only present in `dict_form`.
fn sample_dict() -> Dictionary {
    let dict = Dictionary::open_in_memory().unwrap();

    // Independent headwords, including the ambiguous cases from the PRD review.
    let heads: &[(&str, &str, i64)] = &[
        ("run", "v. 跑；运转", 100),
        ("find", "v. 发现；觉得", 110),
        ("found", "v. 建立；创立", 900),
        ("leave", "v. 离开", 120),
        ("left", "adj. 左边的\nn. 左边", 130),
        ("see", "v. 看见", 90),
        ("saw", "n. 锯子\nv. 锯", 950),
        ("rise", "v. 上升", 200),
        ("rose", "n. 玫瑰", 960),
        ("build", "v. 建造", 150),
        ("building", "n. 建筑物", 300),
        ("feel", "v. 感觉", 80),
        ("felt", "n. 毡\nv. 感觉（feel 的过去式）", 970),
        ("life", "n. 生命", 140),
        ("live", "v. 生活", 160),
        ("child", "n. 孩子", 70),
        ("make", "v. 制作", 60),
        ("study", "v. 学习", 170),
        ("city", "n. 城市", 180),
        ("news", "n. 新闻", 190),
        ("series", "n. 系列", 400),
        ("good", "adj. 好的", 30),
        ("agree", "v. 同意", 210),
        ("stop", "v. 停止", 220),
        ("big", "adj. 大的", 50),
        ("fine", "adj. 好的；精细的", 240),
        ("Paris", "n. 巴黎", 1200),
    ];
    for (word, translation, rank) in heads {
        let is_proper = word.chars().next().is_some_and(|c| c.is_uppercase());
        let stored = if is_proper {
            word.to_lowercase()
        } else {
            (*word).to_string()
        };
        dict.insert_raw(&stored, None, translation, None, *rank)
            .unwrap();
    }

    // Inflection index. Ambiguous forms intentionally map to two lemmas.
    let forms: &[(&str, &str)] = &[
        ("ran", "run"),
        ("runs", "run"),
        ("running", "run"),
        ("found", "find"),
        ("left", "leave"),
        ("saw", "see"),
        ("rose", "rise"),
        ("building", "build"),
        ("felt", "feel"),
        ("lives", "life"),
        ("lives", "live"),
        ("children", "child"),
        ("makes", "make"),
        ("making", "make"),
        ("studies", "study"),
        ("studied", "study"),
        ("cities", "city"),
        ("news", "news"),
        ("series", "series"),
        ("better", "good"),
        ("agreed", "agree"),
        ("stopped", "stop"),
        ("bigger", "big"),
        ("biggest", "big"),
        ("finer", "fine"),
    ];
    for (form, lemma) in forms {
        dict.insert_form(form, lemma).unwrap();
    }

    dict
}

#[test]
fn independent_headwords_are_returned_as_themselves() {
    let dict = sample_dict();
    // These are the exact regressions called out in the design review: each
    // form exists in both tables and must NOT be rewritten to its verb.
    for (selected, expected) in [
        ("found", "found"),
        ("left", "left"),
        ("saw", "saw"),
        ("rose", "rose"),
        ("building", "building"),
        ("felt", "felt"),
    ] {
        assert_eq!(
            dict.lemmatize(selected).unwrap().as_deref(),
            Some(expected),
            "{selected} must stay an independent headword"
        );
    }
}

#[test]
fn pure_inflections_normalize_to_their_lemma() {
    let dict = sample_dict();
    for (form, lemma) in [
        ("ran", "run"),
        ("running", "run"),
        ("children", "child"),
        ("studies", "study"),
        ("studied", "study"),
        ("cities", "city"),
        ("stopped", "stop"),
        ("agreed", "agree"),
        ("bigger", "big"),
        ("biggest", "big"),
        ("finer", "fine"),
    ] {
        assert_eq!(
            dict.lemmatize(form).unwrap().as_deref(),
            Some(lemma),
            "{form} should normalize to {lemma}"
        );
    }
}

#[test]
fn ambiguous_forms_prefer_the_more_frequent_lemma() {
    let dict = sample_dict();
    // `lives` maps to both `life` (rank 140) and `live` (rank 160), neither of
    // which is a headword for "lives", so the lower rank wins.
    assert_eq!(dict.lemmatize("lives").unwrap().as_deref(), Some("life"));
}

#[test]
fn words_absent_from_the_dictionary_are_not_collectible() {
    let dict = sample_dict();
    assert_eq!(dict.lemmatize("zzzzqqq").unwrap(), None);
    assert_eq!(dict.lemmatize("123").unwrap(), None);
    assert_eq!(dict.lemmatize("中文").unwrap(), None);
    assert_eq!(dict.lemmatize("").unwrap(), None);
}

#[test]
fn normalization_strips_punctuation_and_lowercases() {
    assert_eq!(normalize_word("  Running. ").as_deref(), Some("running"));
    assert_eq!(normalize_word("“Rose”").as_deref(), Some("rose"));
    assert_eq!(normalize_word("don't").as_deref(), Some("don't"));
    assert_eq!(normalize_word("well-known").as_deref(), Some("well-known"));
    assert_eq!(normalize_word("..."), None);
    assert_eq!(normalize_word("a1"), None);
}

#[test]
fn proper_nouns_are_lowercased_before_lookup() {
    let dict = sample_dict();
    assert_eq!(dict.lemmatize("Paris").unwrap().as_deref(), Some("paris"));
    let entry = dict.lookup("Paris").unwrap().unwrap();
    assert_eq!(entry.word, "paris");
}

#[test]
fn translation_is_grouped_by_part_of_speech() {
    let senses = parse_translation("n. 锯子\nv. 锯\nadj. 好的");
    assert_eq!(senses.len(), 3);
    assert_eq!(senses[0].pos, "n.");
    assert_eq!(senses[0].meanings, vec!["锯子".to_string()]);
    assert_eq!(senses[1].pos, "v.");
    assert_eq!(senses[2].pos, "adj.");
}

#[test]
fn translation_lines_without_markers_fall_into_a_catch_all_group() {
    let senses = parse_translation("〈医〉 综合征\nn. 症状");
    assert_eq!(senses[0].pos, "other");
    assert_eq!(senses[0].meanings, vec!["〈医〉 综合征".to_string()]);
    assert_eq!(senses[1].pos, "n.");
}

#[test]
fn lookup_returns_senses_and_examples() {
    let dict = sample_dict();
    dict.insert_raw(
        "run",
        Some("rʌn"),
        "v. 跑",
        Some(r#"[{"en":"I run daily.","zh":"我每天跑步。"}]"#),
        100,
    )
    .unwrap();

    let entry = dict.lookup("run").unwrap().unwrap();
    assert_eq!(entry.phonetic.as_deref(), Some("rʌn"));
    assert_eq!(entry.senses[0].pos, "v.");
    assert_eq!(entry.examples.len(), 1);
    assert_eq!(entry.examples[0].en, "I run daily.");
    assert_eq!(entry.examples[0].zh.as_deref(), Some("我每天跑步。"));
}

#[test]
fn missing_dictionary_file_degrades_to_none() {
    let missing = std::env::temp_dir().join("reader-dict-does-not-exist.sqlite");
    let _ = std::fs::remove_file(&missing);
    assert!(Dictionary::open(&missing).unwrap().is_none());
}

#[test]
fn forms_for_lemma_includes_the_lemma_once() {
    let dict = sample_dict();
    let forms = dict.forms_for_lemma("run").unwrap();
    assert_eq!(forms, vec!["run", "ran", "running", "runs"]);
}

#[test]
fn form_index_maps_every_surface_form() {
    let dict = sample_dict();
    let index = build_form_index(&dict, &["run".to_string(), "child".to_string()]).unwrap();
    assert_eq!(index.get("ran").map(String::as_str), Some("run"));
    assert_eq!(index.get("children").map(String::as_str), Some("child"));
    assert_eq!(index.get("run").map(String::as_str), Some("run"));
    assert!(!index.contains_key("found"));
}

#[test]
fn unknown_suffixes_do_not_produce_false_positives() {
    let dict = sample_dict();
    // `news` and `series` end in -s but are headwords; they must not become
    // `new` or `serie`.
    assert_eq!(dict.lemmatize("news").unwrap().as_deref(), Some("news"));
    assert_eq!(dict.lemmatize("series").unwrap().as_deref(), Some("series"));
}

/// End-to-end check against a database produced by `scripts/build-dict.py`.
///
/// Ignored by default because it needs the generated artifact; run with
/// `READER_DICT_SQLITE=/path/to/dict.sqlite cargo test -p reader-dict -- --ignored`.
#[test]
#[ignore = "requires a generated dict.sqlite (see scripts/build-dict.py)"]
fn generated_database_is_readable_and_lemmatizes() {
    let Ok(path) = std::env::var("READER_DICT_SQLITE") else {
        eprintln!("READER_DICT_SQLITE not set; skipping");
        return;
    };
    let dict = Dictionary::open(&path).unwrap().expect("dictionary opens");

    // Words with their own unrelated sense stay independent.
    for word in ["found", "left", "rose", "saw"] {
        assert_eq!(
            dict.lemmatize(word).unwrap().as_deref(),
            Some(word),
            "{word} carries its own meaning"
        );
    }
    // Pure inflections resolve to their lemma.
    assert_eq!(dict.lemmatize("ran").unwrap().as_deref(), Some("run"));
    assert_eq!(
        dict.lemmatize("children").unwrap().as_deref(),
        Some("child")
    );
    assert_eq!(dict.lemmatize("mice").unwrap().as_deref(), Some("mouse"));
    // Multi-lemma forms still resolve to a real headword.
    assert!(dict.lemmatize("lives").unwrap().is_some());

    // `is` / `was` / `been` must share one lemma, otherwise collecting one
    // never marks the others.
    let is_lemma = dict.lemmatize("is").unwrap().expect("is resolves");
    let was_lemma = dict.lemmatize("was").unwrap().expect("was resolves");
    assert_eq!(is_lemma, was_lemma, "is and was must share a lemma");
    let forms = dict.forms_for_lemma(&is_lemma).unwrap();
    assert!(forms.contains(&"was".to_string()));
    assert!(forms.contains(&"is".to_string()));

    // Every headword must be lookup-able and expose at least one sense.
    let entry = dict.lookup("run").unwrap().expect("run exists");
    assert!(!entry.senses.is_empty());
}
