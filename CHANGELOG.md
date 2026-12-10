# Changelog

## 1.5.0

- Watch a podcast episode's video. Many shows also post their episodes on YouTube: **Watch video**, in an episode's menu or on Now, finds the episode's upload (its title, from a channel named like the show, about as long). Its sound plays in place of the feed's audio, from the same point, streamed from YouTube within seconds, and its picture shows on Now once downloaded; it can be hidden or pinned like a music video. **Try another video** for a wrong match, **Back to audio** to go back. Where you are is kept in the feed's time, so it holds whichever one plays next. Only on request; the most recent episode video stays on disk, more if Settings says so (**Podcast videos kept on disk**, 1 to 20). If YouTube won't stream it, the episode goes on in the feed's audio.
- Settings: where videos come from. **Download** (videos download before they play; a watched episode waits for its whole video), **Both** (the default, as above; songs' videos download as before) or **Stream** (nothing is downloaded: songs' and episodes' videos stream in a window of their own, floating in the pinned video's corner, kept in step with the sound; a song's video is still lined up with it).
- mpv runs `yt-dlp`, but only for the YouTube addresses the widget writes from a video id it checked; a feed's address never goes through it. An mpv started by an earlier version is replaced the first time an episode streams.

## 1.4.0

- Podcasts, a new tab (`6`). Navidrome doesn't implement Subsonic's podcast requests, so the widget reads each show's RSS or Atom feed itself and plays the episodes in its own player, songs and episodes mixed in one queue. Episodes never go to Octo: no likes, scrobbles, keeps or saved queue.
- Subscribe by pasting a feed address (checked to be a podcast first), by importing an OPML file, or by searching Apple's podcast directory by name. Export your podcasts to `~/podcasts.opml`.
- New episodes across your shows, and a page for each show: its description, and its episodes newest first with date, length, and played or time left.
- Episodes pick up where you left off, after a restart too, and count as played past 95%. Mark one played or not played from its menu. Kept on this computer only.
- Feeds are kept an hour (Refresh all, or a show's menu, reads them again). A feed that can't be read is marked and keeps what was read before; the rest of the list is unaffected.
- Now shows an episode's show (it opens the show) and artwork, with no like, music video or lyrics.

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
