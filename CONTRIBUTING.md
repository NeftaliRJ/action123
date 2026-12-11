# Contributing to Action123

Start with the [roadmap](ROADMAP.md) and describe the user-visible change in your pull request. For a bug, include your macOS version, capture source, display scaling, exact steps and expected result. Use synthetic content for recordings and screenshots.

## Local checks

1. Run `./scripts/test.sh` with Swift 6 and a macOS 15 or newer SDK.
2. Run `./scripts/build-app.sh --open` and exercise the affected workflow.
3. For capture or rendering changes, record a short clip with two clicks far apart. Stop with ⇧⌘2, scrub through the zoom and compare the preview with the export.
4. For project changes, save and reopen the clip. Check that older projects still load and edit correctly.

Keep the preview and export paths consistent. Add a regression test when fixing timeline or motion behavior. Include the checks you ran and any hardware-dependent behavior that still needs verification.

## Icon

Run `swift scripts/generate-icon.swift` from the repository root after editing the icon generator. Commit the updated `Assets/AppIcon.png` with the source. The bundle script uses that same PNG for every icon size.
