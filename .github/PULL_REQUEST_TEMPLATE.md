## Description

<!-- What does this PR do and why? Link issues it fixes if any -->

## Type of change

- [ ] Bug fix
- [ ] New feature
- [ ] Refactor / cleanup
- [ ] Documentation or packaging
- [ ] Other (describe below)

## AI usage

**Was any part of this contribution written with AI?**

- [ ] No — written entirely by hand
- [ ] Yes — AI was used

**If you checked Yes, both of these are required:**

- [ ] I read and verified **all** AI-written code. I understand what every changed line does; nothing was pasted in blind.
- [ ] I tested **all** new and changed features and confirmed they work correctly.

## Testing

Run from `nix develop` (see CONTRIBUTING):

- [ ] `cmake --preset debug && cmake --build --preset debug -- -j 2 && ctest --preset debug` passes
- [ ] `cmake --build --preset debug --target format_check` is clean
- [ ] Launched Loaf with no QML warnings or console errors

## Comments

- [ ] Comments follow the [comment guidelines](https://github.com/m-uvex/loaf-fm/blob/main/CONTRIBUTING.md#4-comments): they explain why, describe the code as it is now, and contain no AI narration, change history or issue numbers.

## UI changes

<!-- Feel free to share any screenshots or a short recordings for any visual change -->

## Notes

<!-- Any additional notes regarding this PR you'd like to write -->
