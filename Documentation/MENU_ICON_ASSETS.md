# Menu bar reference artwork

At the user's request, resources are read from the locally installed AlDente Pro 1.39.3 Assets.car. Neither AlDente nor its settings/updater is changed.

`Scripts/import-menu-icons.swift` performs a manual read-only import; builds do not depend on AlDente. It composes the actual menu-bar layers rather than the `aldente_style` settings preview:

- Original `macOS_battery_bg` shell and `macOS_battery_tip`.
- Original `aldente_battery_pause`, `charging`, or `unplugged` glyph with its corresponding clearance mask, retaining the original spacing.
- Shell opacity raised one step (60% at its straight edge) and foreground glyph opacity retained. Interior remains transparent with no capacity fill.
- Three PNGs bundled in MacCharge, 55×32px, displayed at 27.5×16pt as AppKit templates. The optional percentage text reports actual charge separately.

The imported artwork is third-party artwork, not original MacCharge design. The blue M application icon remains separately generated. Source and ownership must remain identified when sharing artifacts.
