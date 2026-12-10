# Changelog

## 1.3.0

- Music videos on Now: the song's official video from YouTube plays above it, muted, in step with the music. Found on YouTube Music (its official-video mark, the title, the artist's own channel, views), never an art track, live take, cover or lyric video, and checked to be a moving picture. A video that is another edit than the album's (a longer intro) is lined up with the song by comparing the two recordings. Downloaded with `yt-dlp` and kept in `~/.cache/omarchy-octo/`, the 60 played most recently; the README says what stays on disk. A song by several artists finds its video on any one of their channels ("Joseph" by Falling In Reverse, Corey Taylor & Serj Tankian is posted under Serj Tankian).
- Videos are fetched as a song starts, with the next one in the queue, panel open or not, so Now has them ready.
- **Another video** turns down a wrong match for the next best; once none is left, the next try starts over.
- The video can be moved back or ahead half a second (the arrows on hover, `[` and `]`), and the song keeps it. The controls stay up when the match may be out of step.
- Open the clip on YouTube, where the song is.
- Hide the video for now with the video button on Now, or `v`.
- Pin the video to a corner of the screen: it stays over every window when the panel closes, follows the songs, and goes away when the music stops. Also `omarchy-shell octo pinVideo` and `videoCorner`.
- Settings, behind the gear in the panel's tabs: music videos on or off (off, nothing is looked up or downloaded), video quality, and how many videos are kept on disk. Saved to the widget's entry in `shell.json`.

## 1.2.0

- Volume from anywhere: `omarchy-shell octo volumeUp`, `volumeDown` and `setVolume <0-100>`, for keybindings and scripts. The README shows how to bind them, with play/pause, in `~/.config/hypr/bindings.lua`.
- The README follows the marketplace's layout: a preview, install, remove and keybindings near the top.

## 1.1.0

- The bar shows Octo's octopus when nothing plays, including once a queue has finished, instead of a pause sign. The note and the song show while something plays; the pause sign only while a song is paused.

## 1.0.0

- Octo in the bar, built on the Kima plugin's panel: Now, Search, Library, Home and Explore, with album, artist, playlist, station, chart and genre pages, a row menu and keyboard control.
- Search beyond the library: songs and albums Octo finds online play straight away and carry a globe. Keep (`L`) has Octo download them into the library; Library → Downloads follows them.
- Home has Octo's Made for you lists, stations, popular right now, recently played, added and most played; Explore has charts, Octo's lists, albums to explore and genres. Stations keep going as the queue runs out.
- Follows Octo Player on this computer, live, and controls it. One player at a time: starting one pauses the other. "Play here" takes over from Octo Player or another device.
- Signs in with the Navidrome login, sent as a salted token; the password stays in `~/.config/omarchy-octo/config.json` (mode 600).
