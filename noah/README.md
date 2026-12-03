# HomePod mini (1st gen) as the Mac mini's default speaker

Noah's setup, 2026-11-10. The HomePod ("Kitchen", AudioAccessory5,1, under the
monitor) shows up in Sound settings as **Kitchen (HomePod)**, a real CoreAudio
device, so it can be the default output. Apple only allows that natively on
the HomePod mini 2 and HomePod 2.

Measured with the Samson Q2U (`measure_latency.py`): **~200 ms** behind the
Mac mini's own speaker, vs ~2 s for normal AirPlay. The HomePod's internal
buffer sets that floor; no sender can go lower.

## What's here

- The AirBeam HAL plugin (upstream ChenKS12138/AirBeam via boidushya's fork),
  patched on branch `noah`:
  - works with HomePod software 27.x (no `Audio-Latency` header any more)
  - keeps the stream running with silence; the old code let its clock fall
    behind and the HomePod dropped everything after the first pause
  - reconnects when the session drops, but only once the Mac has real audio
    to play, so it doesn't fight a phone that took the HomePod
  - no SIGPIPE crash when the HomePod hangs up; TCP timeouts
  - lists only HomePods, with readable names
  - latency default 0 (`AIRBEAM_DEFAULT_LATENCY`; 11025 gave ~520 ms)
- `install.sh [latency]`: build the plugin and the keeper, install both,
  restart coreaudiod (audio drops for a few seconds).
- `homepod-keeper.swift` + LaunchAgent `com.noahairmet.homepod-default`
  (binary in `~/.local/bin/homepod-keeper`, on the internal disk so it starts
  at login before this volume is up). It listens to CoreAudio and does two
  things:
  - puts output back on the HomePod when its device (re)appears, or when
    macOS jumps to the Mac mini speakers or the monitor right as that output
    appears (monitor waking). It never overrides AirPods etc. or an output
    picked by hand. Pause with `touch ~/.homepod-default-pause`.
  - holds a silent stream open on the HomePod device. macOS runs audio
    plug-ins in an "adaptive" daemon that drops to background priority
    whenever no app is playing; AirBeam's sender then runs late (most packets,
    by up to 1.5 s under load), so sounds start rough and cut out. With the
    stream open the driver stays in the foreground band. Check with
    `sudo taskinfo $(pgrep -f AirBeamASP.driver) | grep adaptive`: it should say
    `boosted: YES`.
  Log `~/Library/Logs/homepod-default.log` (devices coming and going, every
  default-output change, every switch).
- `measure_latency.py`: `uv run noah/measure_latency.py` (beeps on both).
- Plugin log: `/tmp/airbeam.log` (cleared at reboot). A `STATS` line every
  30 s: `audio` is packets that carried real sound, `late` should be 0 or
  close, `retransmit` is packets the HomePod asked for again (Wi-Fi loss).
  `SESSION LOST` means the HomePod hung up on us, usually because another
  sender took it: a phone, or this Mac's own Music app when Kitchen is picked
  in its AirPlay menu (with that menu on Computer, Music already plays
  through the HomePod as the default output).

## Known quirks

- While connected, the Mac streams silence to the HomePod continuously, and
  the open stream holds a "prevent idle sleep" assertion (the mini is set to
  never sleep anyway; display sleep is unaffected).
- Only one sender can have the HomePod. Anything else that plays to it (a
  phone, Siri, Music's own AirPlay menu) ends the Mac's session; the Mac
  takes it back on its next real sound.
- The first sound after a phone took the HomePod is dropped while the Mac
  reconnects.
- Uninstall: `sudo rm -rf /Library/Audio/Plug-Ins/HAL/AirBeamASP.driver &&
  sudo killall coreaudiod`, then
  `launchctl bootout gui/$(id -u)/com.noahairmet.homepod-default` and
  `rm ~/.local/bin/homepod-keeper`.
