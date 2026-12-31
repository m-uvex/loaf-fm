use super::*;

fn dir(name: &str) -> PathBuf {
    let dir = std::env::temp_dir().join(format!("loaf-palette-{name}-{}", std::process::id()));
    let _ = fs::remove_dir_all(&dir);
    fs::create_dir_all(&dir).unwrap();
    dir
}

fn put(dir: &Path, name: &str, body: &str) {
    fs::write(
        dir.join(name),
        format!("loaf = 1\nkind = \"palette\"\n{body}"),
    )
    .unwrap();
}

fn find<'a>(catalog: &'a Catalog, id: &str) -> &'a Palette {
    catalog.palettes.iter().find(|p| p.id == id).unwrap()
}

/// parity.json holds the colours the built-ins had when they lived in QML.
#[test]
fn builtins_match_the_colours_they_had_in_qml() {
    let expected: BTreeMap<String, BTreeMap<String, Colors>> =
        serde_json::from_str(include_str!("parity.json")).unwrap();
    let catalog = load(&dir("parity"));
    assert!(catalog.errors.is_empty());
    assert_eq!(catalog.palettes.len(), BUILTINS.len());
    for (id, modes) in expected {
        let palette = find(&catalog, &id);
        for (mode, colors) in modes {
            let loaded = if mode == "dark" {
                palette.dark.as_ref()
            } else {
                palette.light.as_ref()
            }
            .unwrap();
            assert_eq!(loaded.len(), TOKENS.len());
            for (token, value) in colors {
                assert_eq!(loaded[&token], value, "{id} {mode} {token}");
            }
        }
    }
}

#[test]
fn inherits_from_its_base_and_stays_single_mode() {
    let dir = dir("base");
    put(
        &dir,
        "mine.loaf",
        "name = \"Mine\"\nbase = \"nord\"\n[dark]\nprimary = \"#ff0000\"\n",
    );
    let catalog = load(&dir);
    let mine = find(&catalog, "mine");
    let dark = mine.dark.as_ref().unwrap();
    assert_eq!(dark["primary"], "#ff0000");
    assert_eq!(dark["background"], "#2e3440");
    assert!(mine.light.is_none());
}

#[test]
fn a_user_file_shadows_a_builtin_and_may_build_on_it() {
    let dir = dir("shadow");
    put(
        &dir,
        "nord.loaf",
        "name = \"My Nord\"\nbase = \"nord\"\n[dark]\nprimary = \"#ff0000\"\n",
    );
    let catalog = load(&dir);
    let nord = find(&catalog, "nord");
    assert!(nord.shadows && nord.builtin);
    assert_eq!(nord.dark.as_ref().unwrap()["background"], "#2e3440");
    delete(&dir, "nord").unwrap();
    assert!(!find(&load(&dir), "nord").shadows);
}

#[test]
fn a_bad_file_is_skipped_with_its_line() {
    let dir = dir("bad");
    put(
        &dir,
        "colour.loaf",
        "name = \"x\"\n[dark]\nprimary = \"red\"\n",
    );
    put(
        &dir,
        "key.loaf",
        "name = \"x\"\n[dark]\nprimery = \"#ff0000\"\n",
    );
    put(&dir, "loop.loaf", "name = \"x\"\nbase = \"pool\"\n[dark]\n");
    put(&dir, "pool.loaf", "name = \"x\"\nbase = \"loop\"\n[dark]\n");
    put(&dir, "nord.loaf", "nonsense = 1\n");
    let catalog = load(&dir);
    assert_eq!(catalog.errors.len(), 5, "{:?}", catalog.errors);
    for name in ["colour.loaf", "key.loaf"] {
        let problem = catalog
            .errors
            .iter()
            .find(|e| e.file.ends_with(name))
            .unwrap();
        assert_eq!(problem.line, 5, "{}", problem.message);
    }
    assert_eq!(catalog.palettes.len(), BUILTINS.len());
    assert!(!find(&catalog, "nord").shadows);
}

#[test]
fn saves_imports_and_exports_without_overwriting() {
    let dir = dir("save");
    let draft = Draft {
        name: "Nord".into(),
        author: "a \"quoted\" one".into(),
        dark: Some(Colors::from([("primary".into(), "#ABCDEF".into())])),
        ..Draft::default()
    };
    let id = save(&dir, "", &draft).unwrap();
    assert_eq!(id, "nord-2");
    let out = dir.join("out");
    fs::create_dir_all(&out).unwrap();
    let file = export(&dir, &id, &out).unwrap();
    assert!(export(&dir, &id, &out).is_err());
    assert_eq!(import(&dir, Path::new(&file)).unwrap(), "nord-3");
    let catalog = load(&dir);
    assert_eq!(find(&catalog, "nord-3").author, "a \"quoted\" one");
    assert!(save(&dir, "wallpaper", &draft).is_err());
    assert!(save(&dir, "../x", &draft).is_err());
}

#[test]
fn keybinding_files_save_import_export_and_list() {
    let dir = dir("keys");
    let draft = KeybindingsDraft {
        name: "My Keys".into(),
        keys: BTreeMap::from([
            ("copy".into(), "Ctrl+Shift+C".into()),
            ("quickLook".into(), "Space".into()),
        ]),
    };
    let id = keybindings_save(&dir, "", &draft).unwrap();
    assert_eq!(id, "my-keys");
    let catalog = load_keybindings(&dir);
    assert!(catalog.errors.is_empty(), "{:?}", catalog.errors);
    assert_eq!(catalog.files.len(), 1);
    assert_eq!(catalog.files[0].name, "My Keys");
    assert_eq!(catalog.files[0].keys["copy"], "Ctrl+Shift+C");
    let out = dir.join("out");
    fs::create_dir_all(&out).unwrap();
    let file = keybindings_export(&dir, &id, &out).unwrap();
    assert!(keybindings_export(&dir, &id, &out).is_err());
    assert_eq!(
        keybindings_import(&dir, Path::new(&file)).unwrap(),
        "my-keys-2"
    );
    assert!(keybindings_save(&dir, "../x", &draft).is_err());
    assert!(keybindings_save(
        &dir,
        "",
        &KeybindingsDraft {
            name: "Bad".into(),
            keys: BTreeMap::from([("copy".into(), "".into())]),
        }
    )
    .is_err());
    keybindings_delete(&dir, &id).unwrap();
    assert_eq!(load_keybindings(&dir).files.len(), 1);
    fs::write(
        dir.join("broken.loaf"),
        "loaf = 1\nkind = \"keybindings\"\nname = \"Broken\"\n[keys]\ncopy = \"\"\n",
    )
    .unwrap();
    let catalog = load_keybindings(&dir);
    assert_eq!(catalog.errors.len(), 1);
    assert!(catalog.errors[0].file.ends_with("broken.loaf"));
}

#[test]
fn views_and_saves_loaf_files_outside_the_palette_folder() {
    let dir = dir("view");
    let path = dir.join("outside.loaf");
    fs::write(
        &path,
        "loaf = 1\nkind = \"palette\"\nname = \"Outside\"\nbase = \"nord\"\n[dark]\nprimary = \"#ff0000\"\n",
    )
    .unwrap();
    let view = view_file(&path);
    assert!(view.ok, "{}", view.error);
    assert_eq!(view.kind, "palette");
    let dark = view.dark.as_ref().unwrap();
    assert_eq!(dark["primary"], "#ff0000");
    assert_eq!(dark["background"], "#2e3440");
    assert!(view.light.is_none());
    let draft = Draft {
        name: "Outside".into(),
        base: "nord".into(),
        dark: view.dark.clone(),
        ..Draft::default()
    };
    save_to_path(&path, &draft).unwrap();
    assert_eq!(view_file(&path).name, "Outside");

    let keys = dir.join("keys.loaf");
    fs::write(
        &keys,
        "loaf = 1\nkind = \"keybindings\"\nname = \"Keys\"\n[keys]\ncopy = \"Ctrl+C\"\n",
    )
    .unwrap();
    let view = view_file(&keys);
    assert!(view.ok, "{}", view.error);
    assert_eq!(view.kind, "keybindings");
    assert_eq!(view.keys.len(), 1);
    assert_eq!(view.keys[0].action, "copy");
    assert_eq!(view.keys[0].sequence, "Ctrl+C");
}
