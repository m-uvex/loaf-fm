# Translations

Qt Linguist catalogues for Loaf. Each file is named `loaf_<locale>.ts`.

- `loaf_en_US.ts` is the source template.
- New or changed UI strings are extracted with `lupdate cpp qml -ts translations/loaf_en_US.ts`.
- Build compiles every `.ts` here into an embedded `.qm` (`build.rs`).
- New languages also need an entry in `qml/settings/languages.json`.

Preferred contribution path: Weblate (https://hosted.weblate.org/projects/loaf-fm/). PRs are fine too.
