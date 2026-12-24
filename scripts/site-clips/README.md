# Site clips

Records the four phone clips on catchlight.app from the real app, so they stay identical to it:
**Shaping a Take** (a note becomes a task and a line is typed), **Setting a reminder**, **Sequence** and **Reordering a list** (the Shot List), in any of the five Scenes, in Daylight and
Night. Nothing is redrawn.

Boot the simulator first (`xcrun simctl boot "Claude iPhone 17"`). The script boots nothing, so a
machine that allows one simulator at a time can make you wait your turn before you boot it. It shuts
the simulator down when the take ends, so boot it again for the next take.

```bash
scripts/site-clips/record.sh --draft          # the four clips in both looks, labelled DRAFT
scripts/site-clips/record.sh                  # the finals: four clips, Daylight and Night (Setting a reminder three times each)
scripts/site-clips/record.sh --clip sequence --appearance night   # one clip
scripts/site-clips/record.sh --appearance night --scene jade --device "iPhone 17 Pro Max"   # one Scene, on another simulator
```

Run one take at a time: a second one stops at once, as takes share one work folder. A full
four-clip take runs well past 10 minutes (about 20). It has finished when `RECORDED.txt` is in its
`--out` folder. A new take first renames an earlier note there to `RECORDED.previous.txt`.

`--scene` defaults to Cobalt, which keeps the plain `<clip>-<look>.*` names. Any other Scene adds
it before the extension: `<clip>-<look>.jade.mp4`. The flow passes it as the launch argument
`-catchlight.scene`, because a `--uitesting` launch clears the saved Scene and a launch argument
sits above the saved value. Give each Scene its own `--out` folder, as `RECORDED.txt` names one Scene.

Files go to `~/Library/Caches/considus/handover/<date>_site-clips[-draft]/`: per clip and look an
MP4 (H.264, 600x1304, 30 fps, at most 200 KB), a WebP still of the final held frame without the
dot (at most 30 KB) and a contact sheet, with `RECORDED.txt` naming the app commit. Needs
`xcodegen`, `ffmpeg` with libx264, and `cwebp`.

## How it works

- **Demo Takes:** `--uitesting-demo` (with `--uitesting`) seeds the site's drawn-phone Takes,
  `Catchlight/App/DemoTakes.swift`. Debug only: the file and the hook are inside `#if DEBUG`, so a
  Release binary holds neither (checked with `strings`).
- **Flows:** `Tests/CatchlightSiteClips/SiteClipFlows.swift`, run from the `CatchlightSiteClips`
  scheme. It is not in the `Catchlight` scheme, so CI and the merge queue never run it. Each flow runs
  twice: a scouting pass finds where each tap lands (and fails if a step can't be reached), then a
  recorded pass relaunches and taps those points on a schedule, so the pacing is the flow's, not the
  runner's lookups.
- **Recording:** `simctl io recordVideo` on "Claude iPhone 17" (created if missing, never deleted,
  already booted by you, shut down at the end) with the status bar fixed at 9:41. The flow says when the app is up, the
  script starts the recorder, then the flow starts.
- **Tap dot:** drawn by `encode.py` at encode time from the logged tap places. Each tap's time is
  where the screen first reacts to it. Size, colour and pulse are the constants at the top of
  `encode.py` (the Art Director owns them). The app and the recording are untouched.
- **Loop and timing:** the last 250 ms cross-fade into the first frame. A final run (no `--draft`) refuses uncommitted changes, so `RECORDED.txt` names a clean commit.
- **Size:** `encode.py` raises the CRF to at most 34 until the MP4 is within the clip's ceiling (250 KB Shaping a Take, 300 KB Setting a reminder, 200 KB the others; the quality is never lowered further, so a clip can be flagged `over_ceiling`), and lowers the WebP quality
  until it is within 30 KB.
- **Before a final run:** `main` must hold the card outline, the Important shade and the Dailies-style Sequence and Shot List headings; look at a recording of each before trusting the build.

## Changing a flow

Edit the `Step` lists in `SiteClipFlows.swift`: each step is where to tap and the beat (seconds
from the last tap). A sheet or menu makes the runner wait before the next tap, so a clip can run
longer than its beats add up to.

## Not shown

The date on screen is the day of recording, and a reminder's words ("Tomorrow", a date) follow it:
the app reads the system clock, which a simulator cannot change. No notification is shown arriving.
