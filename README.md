# Tonari

[Explore Tonari](https://aethey.github.io/tonari/)

Tonari brings Codex activity from your Mac to an animated companion on your iPhone. Follow parallel tasks, review completed work, and bring the companion onto your desktop.

## Getting started

1. Open [tonarimac](tonarimac/tonarimac.xcodeproj) and [tonariapp](tonariapp/tonariapp.xcodeproj) in Xcode. Select your signing team and unique bundle identifiers for each target.
2. On your Mac, allow read access to the Codex directory and enable Bluetooth. Select **Pair iPhone** from the menu bar.
3. Select the Mac in Tonari on iPhone and enter the pairing key. Task titles are private by default.

[Optional Codex hooks](codex-hooks/README.md) provide earlier status updates.

## Website

Open [website/index.html](website/index.html) locally. The [Pages workflow](.github/workflows/pages.yml) publishes only the website directory when the site or workflow changes on main.
