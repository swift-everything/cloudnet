<p align="right"><strong>English</strong> · <a href="README_CN.md">简体中文</a></p>

<p align="center"><img src="docs/icon.png" width="96" alt=""></p>
<h1 align="center">cloudnet</h1>

<p align="center"><strong>A lightweight, native NetEase Cloud Music client for macOS</strong></p>
<p align="center">Browse your library in an Apple Music–inspired layout. Ask your AI client to play a song, arrange the queue, or recap your week in music.</p>

![cloudnet Home with new albums, recommended playlists, and a floating player bar](docs/screenshots/en/home.webp)

## Install

Requires **macOS 15 or later** on Apple Silicon or Intel. The universal DMG for version 0.1.0 is about 22 MB. This test build is ad hoc signed and has not been notarized by Apple.

1. Open the DMG and drag **cloudnet** to Applications. If you have the source archive, [build the app](#build-from-source) first.
2. If **Before You Start** appears on first launch, answer the two arithmetic questions and click **Get Started**.
3. Click **Sign In** at the bottom of the sidebar. Scan the QR code with the NetEase Cloud Music mobile app to access your liked songs, playlists, and daily recommendations.

Switching from [Kumone](https://github.com/missuo/kumone)? Quit it before opening cloudnet. Both apps share sign-in data, your library, and playback history. Existing `kumone://` links still work.

## Listen

Click the cover in the player bar to open **Now Playing**. The background picks up colors from the artwork. Switch between lyrics, comments, and the queue at the bottom right. Click a synced line to jump to it or press `Esc` to return.

![Now Playing with album artwork, playback controls, and the current lyric centered on the right](docs/screenshots/en/now-playing.webp)

- **Lyrics** — Choose centered or left-aligned lyrics in the bottom-right controls. With lyrics visible in the main window, use `⌘ +`, `⌘ −`, and `⌘ 0` to increase, decrease, or reset the text size.
- **Player bar** — Hover over the timeline to preview the time and lyrics. Right-click shuffle or repeat to pick a mode.
- **Offline listening** — Download tracks from the song menu or a playlist, then open **Downloaded** in the sidebar. Availability and audio quality depend on the track and your account.
- **Mini player** — Click the small window button at the top left of Now Playing. Open lyrics or the queue, then drag the bottom edge to adjust the height.
- **Listening stats** — Open **Settings → General** to see listening time, plays, and skips by day, month, or year. Reports cover only playback recorded on this Mac.

<p align="center">
  <img src="docs/screenshots/en/mini.webp" width="42%" alt="Mini player with lyrics and queue controls over the album artwork">
  &nbsp;&nbsp;
  <img src="docs/screenshots/en/report.webp" width="38%" alt="Listening Stats with a calendar showing daily listening activity">
</p>

## Play music with AI

cloudnet includes a local MCP server, disabled by default. Once connected, try asking your AI client for a mix, a new queue order, or a listening report.

> Play 15 Mandopop songs for an evening walk. Keep them in the queue without saving a playlist.

> Reorder the next tracks so the same artist never plays twice in a row. Keep the current song playing.

> Compare my listening time this week with last week and name the three artists I spent the most time listening to.

Press `⌘ ,` and open **AI & MCP**. Turn on **Enable local MCP**, then click **Copy Prompt**. Paste the prompt into a trusted AI client on the same Mac that supports local `stdio` servers. Follow its setup steps and keep cloudnet running.

**Listening history and playlist changes require separate permissions.** cloudnet asks for confirmation before creating a private playlist or adding or removing tracks. The AI client may send data it can read to its model provider. Keep the connection prompt private. See the [MCP setup and permissions guide](docs/mcp-en.md).

## Build from source

Use Xcode 26 or later. Run the following from the project root. If the MLX Metal library is missing, the script uses Python 3 to download and verify a pinned copy.

```bash
SWIFT_BUILD_FLAGS="--build-system native" \
ARCHES="arm64 x86_64" \
FETCH_MLX_METALLIB=1 \
Scripts/build-app.sh release
```

You’ll find the app at `.build/app/cloudnet.app`. Automatic updates are off by default for local builds. Screenshots use cloudnet’s offline demo with sample music, lyrics, and listening history.

[Changelog](CHANGELOG.md) · [iCloud sync](docs/icloud-sync/icloud-sync.md) · [iOS and CarPlay](docs/ios.md)

## Credits and license

cloudnet builds on [Kumone](https://github.com/missuo/kumone) and uses Swift and AppKit for its Mac interface. The upstream project drew on [YesPlayMusic](https://github.com/qier222/YesPlayMusic), [kaset](https://github.com/sozercan/kaset), [LyricsX](https://github.com/ddddxxx/LyricsX), and open-source music matching projects.

cloudnet is an independent, unofficial client with no affiliation to NetEase Cloud Music or Apple. The code is licensed under [LGPL-3.0-only](LICENSE), with the [GPL-3.0 text](COPYING) included. Music and related content belong to their respective rights holders.
