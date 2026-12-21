<h1 align="center">Tonari</h1>

<p align="center">
  A little company for Codex on Mac and iPhone.<br>
  <a href="https://aethey.github.io/tonari/"><strong>Try the interactive demo</strong></a> · <a href="#getting-started">Getting started</a>
</p>

![Tonari on iPhone showing an active Codex task on the sticky-note board](image/5.PNG)

When Codex starts a task on your Mac, your companion heads to the desk on your iPhone. The sticky note shows the project, task, and current step. You can keep your editor in focus and glance at your phone to see when Codex needs you.

<p align="center">
  <img src="image/animations/think.webp" height="106" alt="Thinking">
  &nbsp;&nbsp;&nbsp;&nbsp;
  <img src="image/animations/work.webp" height="106" alt="Typing on a laptop">
  &nbsp;&nbsp;&nbsp;&nbsp;
  <img src="image/animations/coffee.webp" height="106" alt="Taking a coffee break">
</p>

## Follow several tasks at once

- **Live board** — Follow parallel sessions and subtasks, or pin one session from the Mac menu bar.
- **Today** — Review completed tasks and token counts. Check your remaining Codex quota and the next reset.
- **Sharing controls** — Pair over Bluetooth and choose whether to share project names, task titles, and usage. Task titles stay private by default.

When the queue clears, your companion can settle into the armchair. Choose from six room styles, including sticky notes, a departures board, and a quest log. The view outside changes with the time, weather, and season.

![The same room at night with the companion resting between tasks](image/4.PNG)

## Bring your companion to the Mac

Drag your companion to the edge of your iPhone to move it into a small desktop room. The task board stays on your phone. Allow outings and you might catch a wave from the side of your screen, or a peek upside down from the top.

<p align="center">
  <img src="image/3.png" width="55%" alt="Tonari’s floating desktop room with outings available">
  &nbsp;
  <img src="image/menu-masked.png" width="29%" alt="Mac menu with Bluetooth and sharing controls, identifiers masked">
</p>

## Choose how your companion reacts

In **Tonari Studio**, import a sprite sheet or individual frames, adjust the timing, and assign animations to Codex events. Want more walks and fewer naps? Give walking a higher weight, then sync the changes to your iPhone.

![Tonari Studio showing how often each idle animation plays](image/1.png)

## Getting started

1. Open [tonarimac](tonarimac/tonarimac.xcodeproj) and [tonariapp](tonariapp/tonariapp.xcodeproj) in Xcode. Select your signing team and unique bundle identifiers for each target.
2. On your Mac, allow read access to the Codex directory and enable Bluetooth. Select **Pair iPhone** from the menu bar.
3. Select the Mac in Tonari on iPhone and enter the pairing key. Task titles are private by default.

[Optional Codex hooks](codex-hooks/README.md) provide earlier status updates.
