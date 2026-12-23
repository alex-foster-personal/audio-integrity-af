# Contributing

Issues and pull requests are welcome.

- Run `bash tests/test_audio_doctor.sh` before opening a pull request, and add a test for any behaviour you change.
- Keep the scripts working with `/bin/bash` 3.2, the version macOS ships.
- A signal that cannot be sampled must stay inconclusive, never a pass.
- Do not paste logs that contain host names, user names or other personal details.
