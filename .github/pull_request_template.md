## What and why

<!-- One issue per PR. Title in Conventional Commits form, e.g. "feat(ui): add port panel". -->

Closes #

## Design

<!-- Link the validated board, e.g. https://claude.ai/artifact/F3xYHS4LEcNFomcidSBYs9#artboard-Main, and attach desktop + 360 px screenshots. -->

## Checklist

- [ ] Matches the validated design on desktop and at 360 px, light and dark
- [ ] Strings are in `ui/src/i18n/en.json` and `fr.json`, none hard-coded
- [ ] Tests added or updated (unit, component, e2e where relevant)
- [ ] Network-affecting changes go through safe apply (rollback tested)
- [ ] Works on the mock backend
- [ ] Works in the QEMU OpenWrt 25.12 image (or not router-related)
- [ ] Size budget passes (UI < 450 KB gzipped, package < 1 MB)
- [ ] No LuCI files, instance or ACLs touched
