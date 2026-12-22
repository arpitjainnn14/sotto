<img src="docs/icon.png" width="96" alt="Sotto icon">

# Sotto

Live English subtitles for any sound your Mac plays. Sotto shows them in a small box that floats over your video, also in full screen.

It understands **Japanese, Korean, Spanish, French and English**, and can work out the language by itself.

![The Sotto box with its language list open](docs/sotto.png)

## What it does

- Works with the sound of any app or website. Some sites may block this.
- Runs on your Mac. Your audio is not uploaded, and there is no account or fee.
- Puts each sentence on its own line, with a yellow bar beside the newest one.
- Keeps a transcript that you can search, copy or save as an `.srt` file.
- Shows or hides from any app with Control-Option-S.

## You need

- A Mac with Apple silicon
- macOS 27 or later

## Install

1. Download `Sotto.zip` from the [latest release](../../releases/latest) and open it.
2. Drag **Sotto** to your Applications folder and open it.
3. macOS will say that it cannot check the app, because Sotto is not notarized by Apple. If you trust it, go to **System Settings > Privacy & Security**, scroll down and click **Open Anyway**. You can also build it yourself, as shown below.
4. Allow Sotto to record system audio when macOS asks. It does not record your screen.
5. For Japanese, Korean, Spanish or French, add the language in **System Settings > General > Language & Region > Translation Languages**. Sotto tells you if one is missing.

The first start also downloads Apple's speech packs, which can take a few minutes.

## Build it yourself

You need Xcode.

```sh
git clone https://github.com/arpitjainnn14/sotto.git
cd sotto
./build.sh
open Sotto.app
```

## Limits

- Subtitles come about 1 to 2.5 seconds after the words.
- Quiet, mumbled or overlapping speech is often missed or wrong.
- After you jump to a new scene, the first 10 to 20 seconds can be missed.
- Auto takes a few seconds to notice when the language changes.

## Licence

[MIT](LICENSE)
