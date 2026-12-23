# audio-integrity-af

A command-line health check for macOS audio that tells you whether CoreAudio is dropping buffers, has just restarted, or cannot play sound. It is for people who depend on a Mac's audio, such as anyone running audio tests or voice tools on a busy machine, and want an exit code instead of a guess.

Started Fri 11 Sep 2026 as a private tool. This public copy was cleaned up and published, with a fresh history, on Wed 23 Dec 2026.

![On made-up readings, a healthy Mac passes the audio check, a Mac dropping sound raises an alert, and a one-minute watch catches a fault that started halfway through.](docs/demo.svg)

## Requirements

- macOS. It uses the system `bash`, `log`, `pmset`, `afplay`, `pgrep`, `ps` and `sysctl`.
- An administrator account, which `log show` needs to read the unified log. Without it the dropout signal is reported as not sampled.
- Optional: `ffmpeg`, only for the capture device check.

## Install

There is nothing to install. Clone the repository and run the scripts from the folder:

```sh
git clone https://github.com/alex-foster-personal/audio-integrity-af.git
cd audio-integrity-af
./audio_doctor.sh
```

A normal run plays a short system sound on your default output.

## Use

```sh
./audio_doctor.sh                       # one check
./audio_doctor.sh --no-capture          # skip the capture check even if the config names a device
./audio_doctor.sh --capture-device "Example Loopback Device"
./audio_doctor.sh --window 300          # average the dropout rate over the last 5 minutes
./audio_doctor.sh --quiet               # print no report, for scripts that only read the exit code
./audio_doctor.sh --no-playback         # silent; playback is then "not sampled", so the exit code is never 0
./audio_watchdog.sh --minutes 20        # repeat for 20 minutes, one verdict at the end
./audio_watchdog.sh --minutes 20 --interval 60 --log watch.log
```

Example output (the values are illustrative):

```
audio_doctor Tue 01 Jan 2030 12:00:00 UTC
  dropouts/min=0  coreaudiod_age=93000s  playback=1  load_per_core=0.8x  contexts=1
  [OK] no alert, and every requested signal was sampled.
```

| Exit code | Meaning |
|:--|:--|
| 0 | No alert, and every requested signal was sampled. Warnings may still be printed. |
| 1 | At least one alert. |
| 2 | Bad arguments or config file. |
| 3 | Inconclusive: a signal could not be sampled. This is not a pass. |

The watchdog uses the same codes. It skips the capture check, and it plays the sound once per sample.

## Settings

Settings are optional. To change them, copy the example and edit it (if you set `XDG_CONFIG_HOME`, use that folder in place of `~/.config`):

```sh
mkdir -p ~/.config/audio-integrity-af
cp config.example ~/.config/audio-integrity-af/config
```

You can also pass `--config FILE` or set `AUDIO_INTEGRITY_CONFIG`. A file named that way must exist. Command-line options override the file. [config.example](config.example) lists every key.

A config file can name a program to run (`silence_check`) and a file to append to (`log_file`), so only use one you trust.

`silence_check` names a program that is asked before any sound plays, for example to stay quiet during calls. Only exit code 0 allows the sound.

## How it works

| Signal | How it is read | Warn | Alert |
|:--|:--|:--|:--|
| Dropouts per minute | Unified log messages containing `skipping cycle due to overload` | 10 | 60 |
| `coreaudiod` age | `ps` | none | under 600 s |
| Playback | `afplay` of a system sound | none | fails |
| Load per core | 1-minute load average / logical cores | 4x | none |
| Held output contexts | `coreaudiod` entries in `pmset -g assertions` | 20 | 50 |
| Capture (off by default) | `ffmpeg` records 1 s from the named device | none | device missing or no data |

The thresholds are starting points picked from experience on one machine, not a standard. Tune them for yours.

The log search excludes the `log` process, because `log show` records its own command line, which contains the search phrase.

Every check appends one line to `~/.audio-integrity-af.log` (setting `log_file`), because the unified log rolls over.

Only one playback probe runs at a time, guarded by a lock in the temporary folder. Two probes starting together can make a healthy machine report a failure.

## Test

```sh
bash tests/test_audio_doctor.sh
```

The tests replace the system commands with stubs, so they play no sound and do not read your audio state or settings.

## Uninstall

Delete the folder. If you created them, also delete `~/.config/audio-integrity-af/` and `~/.audio-integrity-af.log`.

## Known gaps

- It reads messages and assertion names that Apple does not document. A macOS update could rename them, and the count would then read 0 without any error.
- "Playback succeeded" means `afplay` exited cleanly. It does not prove that you could hear it: a muted or wrong output device still passes.
- The capture check takes the first device whose name contains the text you give.
- The capture check only looks for audio data. A device that records pure silence passes. The terminal may need microphone permission.
- Nothing has a timeout. A hung `afplay`, `ffmpeg` or `log show` hangs the check.
- Just after a boot, `coreaudiod` is young, so you get a restart alert for the first 10 minutes.
- The watchdog only counts dropouts in each sample's window. It waits `--interval` seconds after a check finishes, so there are gaps whenever that wait plus the check itself takes longer than `window_s`. With the defaults (60 and 60) the gaps are small; a longer `--interval` widens them.
- A high context count suggests a leak but does not prove one. Since each probe plays a sound, the probe itself may add to a leak.
- The history log is never rotated.

## Licence

Apache-2.0, see [LICENSE](LICENSE). Copyright 2026 Alex Foster.
