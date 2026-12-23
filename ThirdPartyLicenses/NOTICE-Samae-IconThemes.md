# Samae — third-party notice

Vehicle's Icon Themes implementation is derived in part from the user-supplied
`Samae-main.zip` source (`IconThemeStore.swift`, `IconLayout.swift`,
`IconThemeRepoBrowser.swift` icon ZIP extraction, `AppCatalog.swift`, and
`CSStore` / `CSSandbox` support).

The transferred icon-theme mechanisms include WebClip creation and removal,
`IconState.plist` / `DesiredIconState.plist` transactional updates, backups,
rollback, per-app restore, installed-app filtering, and ZIP PNG extraction by
reverse-DNS Bundle ID filename.

Vehicle's System Tweaks preference catalog and WatchOS pairing values also
reuse the corresponding key names, domains, and NanoRegistry values from
Samae's `SpringBoard.swift` and `SystemActionsStore.swift`. Configuration-profile
and Lock Screen footnote file handling follow the mechanisms in `ProfileStore.swift`.

The transferred/adapted portions are distributed under **GPL-3.0-only**. See
`Samae-GPL-3.0.txt` for the complete license text. Vehicle-specific UI and
integration code are separate adaptations; source-file notices are preserved.
