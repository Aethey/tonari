# Tonari

[Explore Tonari](https://aethey.github.io/tonari/)

Tonari pairs your iPhone with your Mac over Bluetooth. An animated companion shows you what Codex is doing while you work.

## Features

- **Live task board** — Track parallel sessions and subtasks, see the latest step, and spot tasks waiting for your input.
- **Daily activity** — Review completed tasks, check token usage, and see when your Codex quota resets.
- **Desktop companion** — Drag your companion from iPhone to Mac. Let it peek in from any screen edge, even upside down from the top.
- **Six room styles** — Choose a whiteboard, a departures board, sticky notes, or another layout. Lighting and scenery change with local time, weather, and the seasons.
- **Tonari Studio** — Turn sprite sheets or image sequences into custom animations on your Mac and sync them to your iPhone.
- **Privacy controls** — Choose whether to share task titles, project names, and usage with your paired phone.

## Getting started

1. Open [tonarimac](tonarimac/tonarimac.xcodeproj) and [tonariapp](tonariapp/tonariapp.xcodeproj) in Xcode. Select your signing team and unique bundle identifiers for each target.
2. On your Mac, allow read access to the Codex directory and enable Bluetooth. Select **Pair iPhone** from the menu bar.
3. Select the Mac in Tonari on iPhone and enter the pairing key. Task titles are private by default.

[Optional Codex hooks](codex-hooks/README.md) provide earlier status updates.
