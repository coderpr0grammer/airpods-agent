# AirPods Agent

A macOS command-line companion that lets you talk to a coding agent through AirPods.

It registers as the current macOS Now Playing app, listens for AirPods / headphone remote commands, records push-to-talk audio, transcribes it, sends the text to Codex or Claude, posts a notification when the agent is done, and speaks the agent response through the current macOS output device.

## Install

macOS only. Requires the Xcode Command Line Tools (`xcode-select --install`) and the `claude` and/or `codex` CLI you want to drive.

One line:

```sh
curl -fsSL https://raw.githubusercontent.com/coderpr0grammer/airpods-agent/main/scripts/install.sh | bash
```

This clones the source, builds a release binary, and installs `airpods-agent`, `airpods-codex`, and `airpods-claude` into `~/.local/bin`. If that directory is not on your `PATH`, the installer prints the line to add.

From a checkout instead:

```sh
git clone https://github.com/coderpr0grammer/airpods-agent && cd airpods-agent
scripts/install.sh
```

## What works today

- AirPods stem / play-pause toggles recording through `MPRemoteCommandCenter` when AirPods Agent is the active Now Playing target.
- A lower-level media-key event tap remains as a fallback for keyboards and devices that emit key events.
- Voice-activity auto-stop ends recording after a short silence, because AirPods controls may stop being delivered while the AirPods microphone is open.
- Voice-activated mode continuously listens, segments speech by silence, sends each utterance, speaks the response, then resumes listening.
- Return in the terminal also toggles recording.
- `t your message` sends typed text without recording, which is useful for testing.
- `q` quits.
- Codex CLI, Claude Code, or echo backend.
- Apple Speech transcription by default.
- OpenAI Whisper transcription when `OPENAI_API_KEY` is set and `--transcriber openai` is used.
- macOS notification plus spoken response via `say`.

## Important AirPods limitation

macOS does not expose a public "AirPods hold gesture" API to normal apps. Apple routes headphone and accessory playback controls through the Now Playing / remote command system. Press-and-hold is usually reserved by AirPods firmware/macOS for Siri or noise-control behavior.

For the best result, use a single AirPods stem press to start recording, talk, then pause. By default AirPods Agent stops after 1.6 seconds of silence and transcribes. If you are playing music in another app, AirPods Agent may need to become the active Now Playing item first.

## Build

```sh
swift build
```

## Install Globally

Install commands into `~/.local/bin`:

```sh
scripts/install.sh
```

This adds:

```text
airpods-agent
airpods-codex
airpods-claude
```

`airpods-codex` and `airpods-claude` launch the original Codex / Claude Code interface in the foreground and run AirPods Agent as a quiet background voice injector. Your speech is transcribed, pasted into the prompt, and submitted.

For Claude Code, `airpods-claude` also passes a temporary hooks settings file so Claude's tool use, permission notifications, and final assistant message are sent to the sidecar and read aloud without scraping or replacing the Claude interface.

The wrappers capture the terminal app that launched them and only inject transcripts while that same app is frontmost. If you switch to a browser, ChatGPT, Slack, or another app, transcripts are skipped instead of pasted into the wrong input.

Voice sidecar logs are written to:

```text
~/.local/state/airpods-agent/
```

## Run with Codex

```sh
.build/debug/airpods-agent --agent codex --workspace /Users/danielmartinez/Documents/airpods --audio-device default
```

## Run Hands-Free

```sh
.build/debug/airpods-agent --agent codex --workspace /Users/danielmartinez/Documents/airpods --audio-device default --voice-activated
```

In this mode, start talking whenever you want. Pause for about 1.6 seconds and the utterance is transcribed and sent. After the spoken response finishes, listening resumes automatically.

While the agent is speaking, start talking to interrupt it. The app stops speech playback, listens to your interruption, and sends it after you pause. Say `continue`, `go on`, `keep going`, or `resume` to continue the interrupted response from around where it stopped.

## Run with Claude

```sh
.build/debug/airpods-agent --agent claude --workspace /Users/danielmartinez/Documents/airpods --audio-device default
```

## Run a safe smoke test

```sh
.build/debug/airpods-agent --agent echo
```

Then type:

```text
t hello there
```

The app should print and speak `Heard: hello there`.

## Permissions

macOS will need permissions for the terminal app that launches `airpods-agent`.

- Accessibility: required for AirPods/media-key capture.
- Microphone: required for native macOS recording.
- Speech Recognition: required for Apple Speech transcription.
- Notifications: required for completion notifications.

If media-key event tap says unavailable, open:

```text
System Settings -> Privacy & Security -> Accessibility
```

Enable your terminal app, then restart `airpods-agent`.

## AirPods Button Debugging

Run:

```sh
.build/debug/airpods-agent --agent echo --audio-device default --debug-media-keys
```

Then check macOS Control Center's media tile. If AirPods Agent appears as the current Now Playing item, a single AirPods press should print one of:

```text
Remote command received: togglePlayPause
Trigger received: remote command togglePlayPause
```

If you only hear the AirPods chime and the terminal prints nothing, that gesture is staying inside AirPods/macOS rather than being delivered to apps.

## Audio Device

Before starting, connect AirPods and set them as both input and output in Control Center or System Settings.

The recorder uses the current macOS default input device. List CoreAudio input devices with:

```sh
.build/debug/airpods-agent --list-audio-devices
```

The default input is marked with `*`. If your AirPods are not marked, choose them in:

```text
System Settings -> Sound -> Input
```

Native recording currently expects:

```sh
.build/debug/airpods-agent --audio-device default
```

## OpenAI Transcription

Apple Speech is the default. To use OpenAI transcription:

```sh
OPENAI_API_KEY=your_key .build/debug/airpods-agent --transcriber openai
```

## Voice

Use a specific macOS voice:

```sh
.build/debug/airpods-agent --voice Samantha
```

Set TTS speed:

```sh
AIRPODS_AGENT_ARGS="--speech-rate 260" airpods-claude
```

Useful values are `220` for faster, `260` for quite fast, and `300` for very fast.
