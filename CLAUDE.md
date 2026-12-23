# Notes for coding agents

- `audio_doctor.sh` is one check, `audio_watchdog.sh` repeats it. Tests: `bash tests/test_audio_doctor.sh`.
- Target `/bin/bash` 3.2. No associative arrays, and no expanding an empty array without a `:-` guard.
- Never make sound or read real audio state in a test. Stub the command on `PATH`, as the existing tests do.
- All thresholds are applied in `_classify`. Do not add verdict logic elsewhere.
- Unsampled means exit 3, never 0.
- The config file is parsed, never sourced.
- A new setting goes in the defaults, `_load_config`, `config.example` and the README.
- Do not attach `heap` or `vmmap` to `coreaudiod`: they suspend it and cut audio.
