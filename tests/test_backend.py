"""Tests for backend/octo.py that need no server: run with
python3 -m unittest discover -s tests"""

import json
import os
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from unittest import mock

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "backend"))
import octo  # noqa: E402


class Untrusted(unittest.TestCase):
    def test_text_is_flattened_and_bounded(self):
        self.assertEqual(octo.text("a\nb\r\x00c"), "a b c")
        self.assertEqual(len(octo.text("x" * 5000)), octo.MAX_TEXT)
        self.assertEqual(octo.text(None), "")

    def test_markup_stays_text(self):
        # The shell shows it as plain text; the helper passes it on unchanged.
        s = octo.song({"id": "a1", "title": '<img src="https://example.invalid/t">'})
        self.assertEqual(s["title"], '<img src="https://example.invalid/t">')

    def test_ids_are_checked(self):
        self.assertEqual(octo.safe_id("cmx0h2mvl04n33tg12s8n82md"), "cmx0h2mvl04n33tg12s8n82md")
        for bad in ["", "../etc", "a b", "a;rm", "x" * 300, None]:
            with self.assertRaises(octo.Fail):
                octo.safe_id(bad)
        self.assertIsNone(octo.song({"id": "../x", "title": "t"}))

    def test_numbers_are_clamped(self):
        self.assertEqual(octo.number("12"), 12)
        self.assertEqual(octo.number("junk"), 0)
        self.assertEqual(octo.number(10**12), 10**9)
        self.assertEqual(octo.number(-5), 0)


class Normalised(unittest.TestCase):
    def test_subsonic_song(self):
        s = octo.song({"id": "s1", "title": "Go Easy", "artist": "GTA", "album": "VI", "albumId": "al1",
                       "coverArt": "al1_abc", "duration": "192", "track": 7, "starred": "2026-01-01"})
        self.assertEqual(s["cover"], "al1_abc")
        self.assertEqual(s["duration"], 192)
        self.assertTrue(s["starred"])

    def test_outside_song_is_marked(self):
        s = octo.song({"id": "ext-deezer-song-12345", "title": "Go", "isExternal": True})
        self.assertTrue(s["external"])
        self.assertFalse(octo.song({"id": "s1", "title": "Go"})["external"])
        # The mark survives the trip through the shell's queue.
        back = octo.queue_arg({"songs": [s]})[0]
        self.assertTrue(back["external"])

    def test_octo_playlists_are_marked(self):
        self.assertEqual(octo.playlist({"id": "p1", "name": "Deep Cuts", "octoList": "deepCuts"})["octo"], "deepCuts")
        self.assertEqual(octo.playlist({"id": "p2", "name": "Mine"})["octo"], "")

    def test_top_songs_take_library_and_outside_songs(self):
        body = {"entry": [{"rank": 1, "song": {"id": "s1", "title": "A"}},
                          {"rank": 2, "song": {"id": "ext-deezer-song-9", "title": "B", "isExternal": True}},
                          {"rank": 3}]}
        self.assertEqual([s["id"] for s in octo.top_songs(body)], ["s1", "ext-deezer-song-9"])

    def test_download(self):
        d = octo.download({"key": "acq-1", "title": "Go", "artist": "A", "state": "Downloading", "progress": 1.7})
        self.assertEqual((d["state"], d["progress"], d["songId"]), ("downloading", 1.0, ""))
        self.assertEqual(octo.download({"id": "x", "progress": "junk"})["progress"], -1.0)
        half = octo.download({"id": "y", "state": "downloading", "bytesDone": 50, "bytesTotal": 200, "note": "From YouTube"})
        self.assertEqual((half["progress"], half["note"]), (0.25, "From YouTube"))
        self.assertEqual(octo.download({"id": "z", "state": "done", "note": "Kept the version"})["note"], "")


class Config(unittest.TestCase):
    def test_check_config(self):
        # The password is kept as typed: it may start or end with a space.
        self.assertEqual(octo.check_config(" https://m.example/ ", "me", " pw "), ("https://m.example", "me", " pw "))
        for args in [("ftp://x", "u", "k"), ("https://x", "", "k"), ("https://x", "u", "")]:
            with self.assertRaises(octo.Fail):
                octo.check_config(*args)

    def test_configure_writes_private_file(self):
        with tempfile.TemporaryDirectory() as d:
            path = os.path.join(d, "sub", "config.json")
            with mock.patch.dict(os.environ, {"OMARCHY_OCTO_CONFIG": path}), \
                    mock.patch.object(octo, "call", return_value={"type": "navidrome", "serverVersion": "0.65.0"}):
                r = octo.cmd_configure({"url": "https://m.example", "username": "me", "password": "secret"})
            self.assertTrue(r["configured"])
            self.assertEqual(os.stat(path).st_mode & 0o777, 0o600)
            with open(path) as f:
                self.assertEqual(json.load(f)["password"], "secret")
            self.assertNotIn("password", r)

    def test_password_never_travels(self):
        import hashlib
        import urllib.parse
        url = octo.api_url(("https://m.example", "me", "secret"), "stream", {"id": "s1"})
        self.assertNotIn("secret", url)
        q = dict(urllib.parse.parse_qsl(urllib.parse.urlsplit(url).query))
        self.assertEqual(q["t"], hashlib.md5(("secret" + q["s"]).encode()).hexdigest())
        # A new salt every time.
        other = dict(urllib.parse.parse_qsl(urllib.parse.urlsplit(octo.api_url(("https://m", "me", "secret"), "ping")).query))
        self.assertNotEqual(q["s"], other["s"])


class Stations(unittest.TestCase):
    def test_more_leaves_out_what_is_queued(self):
        with mock.patch.object(octo, "call", return_value={"stationSongs": {"entry": [{"id": "n1", "title": "x"}]}}) as call:
            r = octo.cmd_stationmore({"id": "st-1", "after": ["a", "../bad", "b"], "count": 20}, ("https://m", "u", "k"))
        self.assertEqual(call.call_args.kwargs["after"], ["a", "b"])
        self.assertEqual([s["id"] for s in r["songs"]], ["n1"])

    def test_own_playlists_leave_octo_lists_out(self):
        lists = {"playlists": {"playlist": [{"id": "p1", "name": "Mine"}, {"id": "p2", "name": "Deep Cuts", "octoList": "deepCuts"}]}}
        with mock.patch.object(octo, "call", return_value=lists):
            r = octo.cmd_library({"kind": "playlists"}, ("https://m", "u", "k"))
        self.assertEqual([p["id"] for p in r["items"]], ["p1"])


class SaveQueue(unittest.TestCase):
    def test_window_around_current(self):
        ids = ["s%d" % i for i in range(400)]
        with mock.patch.object(octo, "call") as call:
            octo.cmd_savequeue({"ids": ids, "index": 300, "position": 12.5}, ("https://m", "u", "k"))
        kwargs = call.call_args.kwargs
        self.assertEqual(kwargs["current"], "s300")
        self.assertEqual(kwargs["id"][0], "s250")
        self.assertEqual(len(kwargs["id"]), 150)  # s250..s399
        self.assertEqual(kwargs["position"], 12500)

    def test_bad_ids_are_dropped(self):
        with mock.patch.object(octo, "call") as call:
            octo.cmd_savequeue({"ids": ["ok1", "../bad", "ok2"], "index": 1}, ("https://m", "u", "k"))
        self.assertEqual(call.call_args.kwargs["id"], ["ok1", "ok2"])


class Redirects(unittest.TestCase):
    """The token is in the query: it must not follow a redirect to another
    host (a login proxy)."""

    def serve(self, handler):
        import http.server
        srv = http.server.HTTPServer(("127.0.0.1", 0), handler)
        threading.Thread(target=srv.serve_forever, daemon=True).start()
        self.addCleanup(srv.server_close)  # cleanups run last first: after shutdown
        self.addCleanup(srv.shutdown)
        return "http://127.0.0.1:%d" % srv.server_port

    def test_other_host_is_refused_same_host_is_followed(self):
        import http.server
        seen = []

        class Other(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                seen.append(self.path)
                self.send_response(200)
                self.end_headers()
                self.wfile.write(b"{}")

            def log_message(self, *a):
                pass

        other = self.serve(Other)

        class Octo(Other):
            def do_GET(self):
                if self.path.startswith("/away"):
                    self.send_response(302)
                    self.send_header("Location", other + "/login?redirect_url=" + self.path)
                    self.end_headers()
                elif self.path.startswith("/here"):
                    self.send_response(302)
                    self.send_header("Location", "/ok")
                    self.end_headers()
                else:
                    super().do_GET()

        octo_url = self.serve(Octo)
        with self.assertRaises(octo.Fail):
            octo.fetch(octo_url + "/away?t=token&s=salt", 100)
        self.assertEqual(seen, [])
        data, _ = octo.fetch(octo_url + "/here", 100)
        self.assertEqual(data, b"{}")


class Player(unittest.TestCase):
    def test_two_quick_plays_start_one_mpv_and_reap_it(self):
        started = []
        real_popen = subprocess.Popen
        song = {"type": "song", "id": "s1", "title": "T", "artist": "A", "duration": 1}
        with tempfile.TemporaryDirectory() as d, \
                mock.patch.dict(os.environ, {"XDG_RUNTIME_DIR": d}), \
                mock.patch.object(octo, "mpv_alive", side_effect=lambda: threading.Event().wait(0.05) or bool(started)), \
                mock.patch.object(octo, "mpv_command"), \
                mock.patch.object(octo.subprocess, "Popen", side_effect=lambda *a, **k: started.append(real_popen(["true"])) or started[-1]):
            threads = [threading.Thread(target=octo.start_queue, args=(("https://m", "u", "k"), [song], 0))
                       for _ in range(4)]
            for t in threads:
                t.start()
            for t in threads:
                t.join()
        self.assertEqual(len(started), 1)
        deadline = time.monotonic() + 5
        while started[0].returncode is None and time.monotonic() < deadline:
            time.sleep(0.05)
        self.assertIsNotNone(started[0].returncode)  # waited on: no zombie left

    def test_artist_songs_keep_album_order(self):
        def call(_cfg, endpoint, **p):
            if endpoint == "getArtist":
                return {"artist": {"id": "ar", "name": "X", "album": [
                    {"id": "old", "name": "Old", "year": 1990}, {"id": "new", "name": "New", "year": 2020}]}}
            return {"album": {"song": [{"id": p["id"] + "1", "title": "a"}, {"id": p["id"] + "2", "title": "b"}]}}

        with mock.patch.object(octo, "call", side_effect=call):
            r = octo.cmd_artistsongs({"id": "ar"}, ("https://m", "u", "k"))
        self.assertEqual([s["id"] for s in r["songs"]], ["new1", "new2", "old1", "old2"])


class Worker(unittest.TestCase):
    def test_unknown_command_is_an_error_not_a_crash(self):
        with self.assertRaises(octo.Fail):
            octo.run("nope", {})

    def test_status_without_config(self):
        with tempfile.TemporaryDirectory() as d, \
                mock.patch.dict(os.environ, {"OMARCHY_OCTO_CONFIG": os.path.join(d, "none.json")}):
            self.assertEqual(octo.run("status", {}), {"configured": False, "reason": "not configured"})


def clip(title, artist="Pitty", kind="", duration=255, views=0, vid="x7WHL-o5tMo"):
    return {"id": vid, "kind": kind, "title": title, "artist": artist, "duration": duration, "views": views}


class Video(unittest.TestCase):
    def score(self, c, artist="Pitty", title="Equalize", duration=232):
        return octo.score_clip(c, artist, title, duration)

    def test_official_clip_beats_a_label_upload_of_the_album_track(self):
        official = self.score(clip("Pitty - Equalize (Clipe Oficial)"))
        upload = self.score(clip("Pitty - Equalize", artist="Deck", duration=233))
        self.assertGreater(official, upload)

    def test_the_label_counts_when_youtube_music_gives_it(self):
        labelled = self.score(clip("Equalize", kind="MUSIC_VIDEO_TYPE_OMV", views=76_000_000))
        self.assertGreater(labelled, self.score(clip("Equalize")))

    def test_art_tracks_covers_and_live_takes_are_out(self):
        for c in [clip("Equalize", kind="MUSIC_VIDEO_TYPE_ATV"),
                  clip("Pitty - Equalize (Ao Vivo)"),
                  clip("Equalize - Pitty - Cover banda reggaetown", artist="Raphael souza"),
                  clip("Pitty - Equalize (Letra)", artist="Jessica Stein")]:
            self.assertIsNone(self.score(c), c["title"])

    def test_a_word_of_the_song_title_keeps_its_result(self):
        # "Live" in the song's own title is no reason to drop it.
        self.assertIsNotNone(octo.score_clip(clip("Live Forever (Official Video)", artist="Oasis"),
                                             "Oasis", "Live Forever", 255))

    def test_other_songs_and_other_artists_are_out(self):
        self.assertIsNone(self.score(clip("Teto De Vidro (Clipe Oficial)")))
        self.assertIsNone(self.score(clip("Equalize (Official Video)", artist="Someone Else")))

    def test_a_far_shorter_or_far_longer_cut_is_out(self):
        self.assertIsNone(self.score(clip("Equalize (Clipe Oficial)", duration=100)))
        self.assertIsNone(self.score(clip("Equalize (Clipe Oficial)", duration=500)))

    def test_feat_and_brackets_in_the_song_title_are_ignored(self):
        self.assertIsNotNone(octo.score_clip(clip("Its Goin Down (Official Video)", artist="Linkin Park"),
                                             "Linkin Park", "Its Goin Down (Feat Mike Shinoda)", 249))

    def test_a_joint_songs_video_on_one_of_its_artists_channels_counts(self):
        # "Joseph" is posted under Serj Tankian, the last of three credited.
        self.assertIsNotNone(octo.score_clip(
            clip("Joseph", artist="Serj Tankian", kind="MUSIC_VIDEO_TYPE_OMV", duration=258),
            "Falling In Reverse, Corey Taylor & Serj Tankian", "Joseph", 258))

    def test_youtube_music_search_is_read(self):
        def item(vid, kind, title, meta):
            return {"musicResponsiveListItemRenderer": {
                "playlistItemData": {"videoId": vid},
                "overlay": {"watchEndpointMusicConfig": {"musicVideoType": kind}},
                "flexColumns": [
                    {"musicResponsiveListItemFlexColumnRenderer": {"text": {"runs": [{"text": title}]}}},
                    {"musicResponsiveListItemFlexColumnRenderer": {"text": {"runs": [
                        {"text": t} for t in meta]}}}]}}
        body = {"contents": [item("vjVkXlxsO8Q", "MUSIC_VIDEO_TYPE_OMV", "Papercut",
                                  ["Linkin Park", " • ", "383M views", " • ", "3:13"]),
                             item("x7WHL-o5tMo", "", "Pitty - Equalize (Clipe Oficial)",
                                  ["Pitty", " • ", "4:15"])]}
        resp = mock.MagicMock()
        resp.read.return_value = json.dumps(body).encode()
        resp.__enter__.return_value = resp
        with mock.patch.object(octo.urllib.request, "urlopen", return_value=resp):
            found = octo.ytm_search("linkin park papercut")
        self.assertEqual(found[0], {"id": "vjVkXlxsO8Q", "kind": "MUSIC_VIDEO_TYPE_OMV", "title": "Papercut",
                                    "artist": "Linkin Park", "duration": 193, "views": 383_000_000})
        self.assertEqual(found[1]["duration"], 255)
        self.assertEqual(found[1]["views"], 0)

    def test_the_clip_is_lined_up_with_a_longer_intro(self):
        import random
        rnd = random.Random(7)
        song = [rnd.random() if rnd.random() < 0.3 else 0.0 for _ in range(int(200 * octo.ENV_FPS))]
        intro = int(12.5 * octo.ENV_FPS)
        clip_env = [0.0] * intro + song + [0.0] * int(3 * octo.ENV_FPS)
        offset, sure = octo.best_offset(song, clip_env, 15.5)
        self.assertAlmostEqual(offset, 12.5, places=1)
        self.assertGreater(sure, 0.5)

    def test_too_little_audio_is_not_lined_up(self):
        self.assertEqual(octo.best_offset([0.1] * 10, [0.1] * 10, 0), (0.0, 0.0))

    @unittest.skipUnless(shutil.which("ffmpeg"), "needs ffmpeg")
    def test_a_still_cover_is_not_a_moving_picture(self):
        with tempfile.TemporaryDirectory() as d:
            still, moving = os.path.join(d, "still.mp4"), os.path.join(d, "moving.mp4")
            for src, out in [("color=c=blue:s=160x90:d=20", still), ("testsrc2=s=160x90:d=20", moving)]:
                subprocess.run(["ffmpeg", "-v", "error", "-f", "lavfi", "-i", src, "-pix_fmt", "yuv420p", out],
                               check=True)
            self.assertFalse(octo.is_moving(still))
            self.assertTrue(octo.is_moving(moving))

    def test_a_still_cover_is_skipped_for_the_next_and_the_match_is_cached(self):
        candidates = [dict(clip("Equalize"), id="stillcover1", score=9.0),
                      dict(clip("Equalize (Clipe Oficial)"), id="x7WHL-o5tMo", score=8.0)]
        with tempfile.TemporaryDirectory() as d, \
                mock.patch.dict(os.environ, {"XDG_CACHE_HOME": d}), \
                mock.patch.object(octo, "find_candidates", return_value=candidates) as find, \
                mock.patch.object(octo, "fetch_video", side_effect=self.touch), \
                mock.patch.object(octo, "is_moving", side_effect=lambda p: "stillcover1" not in p), \
                mock.patch.object(octo, "line_up", return_value=(20.6, 0.7)) as line_up:
            args = {"artist": "Pitty", "title": "Equalize", "duration": 232, "id": "1dYFCfmeVrTslAANCHMKJI"}
            r = octo.cmd_video(args, None)
            self.assertEqual((r["videoId"], r["offset"], r["sure"]), ("x7WHL-o5tMo", 20.6, 0.7))
            self.assertEqual(r["tried"], ["stillcover1", "x7WHL-o5tMo"])
            again = octo.cmd_video(args, None)
            self.assertEqual(again["videoId"], "x7WHL-o5tMo")
            self.assertEqual(find.call_count, 1)
            self.assertEqual(line_up.call_count, 1)

    def touch(self, folder, vid, height=480):
        path = os.path.join(folder, "%s.%dp.mp4" % (vid, height))
        open(path, "w").close()
        return path

    SONG = {"artist": "Pitty", "title": "Equalize", "duration": 232, "id": "1dYFCfmeVrTslAANCHMKJI"}

    def cached(self, d, candidates, **patches):
        """cmd_video with YouTube, downloads and lining up stubbed; `find`
        returns the candidates not skipped."""
        def find(artist, title, duration, skip=()):
            return [c for c in candidates if c["id"] not in skip]
        stack = [mock.patch.dict(os.environ, {"XDG_CACHE_HOME": d}),
                 mock.patch.object(octo, "find_candidates", side_effect=find),
                 mock.patch.object(octo, "fetch_video", side_effect=patches.get("fetch", self.touch)),
                 mock.patch.object(octo, "is_moving", return_value=True),
                 mock.patch.object(octo, "line_up", side_effect=patches.get("line_up", lambda *a: (0.0, 0.5)))]
        return stack

    def run_video(self, d, candidates, args, **patches):
        stack = self.cached(d, candidates, **patches)
        for p in stack:
            p.start()
        try:
            return octo.cmd_video(args, None)
        finally:
            for p in reversed(stack):
                p.stop()

    def candidates(self, *ids):
        return [dict(clip("Equalize (Clipe Oficial)"), id=i, score=9.0 - n) for n, i in enumerate(ids)]

    def test_try_again_turns_down_every_clip_seen_then_starts_over(self):
        cands = self.candidates("aaaaaaaaaaa", "bbbbbbbbbbb", "ccccccccccc")
        with tempfile.TemporaryDirectory() as d:
            self.assertEqual(self.run_video(d, cands, self.SONG)["videoId"], "aaaaaaaaaaa")
            again = dict(self.SONG, refresh=True)
            self.assertEqual(self.run_video(d, cands, again)["videoId"], "bbbbbbbbbbb")
            self.assertEqual(self.run_video(d, cands, again)["videoId"], "ccccccccccc")
            none = self.run_video(d, cands, again)
            self.assertFalse(none["found"])
            self.assertTrue(none["exhausted"])
            # Asked without refresh, the answer stays "none left".
            self.assertFalse(self.run_video(d, cands, self.SONG)["found"])
            self.assertEqual(self.run_video(d, cands, again)["videoId"], "aaaaaaaaaaa")

    def test_a_song_whose_length_is_unknown_is_not_lined_up_yet(self):
        cands = [dict(clip("Equalize (Clipe Oficial)", duration=255), id="aaaaaaaaaaa", score=9.0)]
        line_up = mock.Mock(return_value=(20.0, 0.8))
        with tempfile.TemporaryDirectory() as d:
            r = self.run_video(d, cands, dict(self.SONG, duration=0), line_up=line_up)
            self.assertEqual((r["offset"], r["sure"]), (0.0, 0.0))
            line_up.assert_not_called()
            r = self.run_video(d, cands, self.SONG, line_up=line_up)
            self.assertEqual(r["offset"], 20.0)
            line_up.assert_called_once()

    def test_an_offset_set_by_hand_is_kept(self):
        cands = self.candidates("aaaaaaaaaaa")
        with tempfile.TemporaryDirectory() as d, mock.patch.dict(os.environ, {"XDG_CACHE_HOME": d}):
            with self.assertRaises(octo.Fail):
                octo.cmd_videooffset(dict(self.SONG, offset=1), None)
            self.run_video(d, cands, self.SONG, line_up=lambda *a: (3.0, 0.1))
            self.assertEqual(octo.cmd_videooffset(dict(self.SONG, offset="4.5"), None),
                             {"offset": 4.5, "sure": 1.0})
            r = self.run_video(d, cands, self.SONG)
            self.assertEqual((r["offset"], r["sure"]), (4.5, 1.0))
            with self.assertRaises(octo.Fail):
                octo.cmd_videooffset(dict(self.SONG, offset="soon"), None)

    def test_the_quality_asked_for_is_downloaded_within_bounds(self):
        heights = []
        def fetch(folder, vid, height=480):
            heights.append(height)
            return self.touch(folder, vid, height)
        cands = self.candidates("aaaaaaaaaaa")
        with tempfile.TemporaryDirectory() as d:
            r = self.run_video(d, cands, dict(self.SONG, height=720), fetch=fetch)
            self.assertTrue(r["path"].endswith("aaaaaaaaaaa.720p.mp4"))
            self.run_video(d, cands, dict(self.SONG, height=99999), fetch=fetch)
            self.run_video(d, cands, dict(self.SONG, height="junk"), fetch=fetch)
        self.assertEqual(heights[:2], [720, 720])
        self.assertEqual(heights[2:], [2160, 480])
        self.assertIn("height<=720", octo.video_format(720))

    def test_two_asks_for_one_song_download_it_once(self):
        calls = []
        def fetch(folder, vid, height=480):
            calls.append(vid)
            time.sleep(0.05)
            return self.touch(folder, vid, height)
        cands = self.candidates("aaaaaaaaaaa")
        with tempfile.TemporaryDirectory() as d:
            stack = self.cached(d, cands, fetch=fetch)
            for p in stack:
                p.start()
            try:
                threads = [threading.Thread(target=octo.cmd_video, args=(self.SONG, None)) for _ in range(2)]
                for t in threads:
                    t.start()
                for t in threads:
                    t.join()
            finally:
                for p in reversed(stack):
                    p.stop()
        # The first looks and downloads (twice: once to check it moves, once
        # for its path); the second finds it cached and only asks for the path.
        self.assertEqual(len(calls), 3)

    def test_keep_never_drops_below_a_few_videos(self):
        with tempfile.TemporaryDirectory() as d:
            for i in range(8):
                p = os.path.join(d, "v%d.480p.mp4" % i)
                open(p, "w").close()
                os.utime(p, (i, i))
            with mock.patch.object(octo, "prune_videos", wraps=octo.prune_videos) as prune:
                self.run_video(d, self.candidates("aaaaaaaaaaa"), dict(self.SONG, keep=1))
            self.assertEqual(prune.call_args[0][1], octo.VIDEO_KEEP_MIN)


if __name__ == "__main__":
    unittest.main()
