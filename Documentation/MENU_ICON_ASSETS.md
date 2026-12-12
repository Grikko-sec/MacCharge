# Menu bar icons

Since build 28 the three menu-bar icons are drawn in code by `Sources/MacCharge/MenuBarBatteryIcon.swift`. No image files and no third-party artwork are bundled.

- Shell: a 45×24 px rounded battery outline (2 px stroke, 60% ink) with a half-round tip, in a 55×32 px canvas shown at 27.5×16 pt as an AppKit template.
- Charging: Apple SF Symbol `powerplug.fill` laid flat inside the shell, followed by a plus.
- Holding (AC attached, not charging): the same plug followed by two pause bars.
- Discharging: a single minus bar.

Earlier builds (up to 27) bundled three PNGs imported from a locally installed AlDente Pro. Those files, their import script and the resource bundle were removed in build 28 so the project can be published without third-party artwork. SF Symbols are used under Apple's terms for apps on Apple platforms.
