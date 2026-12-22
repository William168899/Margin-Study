# Margin Study

Point at a practice question or draw a box around it. Margin Study reads the question, puts a short answer in the Mac menu bar and opens the explanation when you click. In the study window, you can ask for a hint before you see the answer.

## [Download Margin Study for Mac ↓](https://github.com/William168899/Margin-Study/releases/latest/download/Margin-Study-Mac.pkg)

**Apple silicon · macOS 14 or later** · [Release notes and checksum](https://github.com/William168899/Margin-Study/releases/latest)

1. Download **Margin-Study-Mac.pkg** above. If you’re updating, quit Margin Study from its menu-bar icon first.
2. Double-click the package and follow the installer. It installs one copy in your home folder’s Applications folder.
3. Press **⌘ Space**, type **Margin Study** and press Return. Look for the book icon in the menu bar.
4. Click the book → gear → **Try sample**. Click **C. Wind** in the menu bar for the explanation. The sample works offline without sign-in or screen access.

**Mac security** · The installer is unsigned and the app is ad-hoc signed. Apple hasn’t notarized this release, so macOS may block it. [Read Apple’s guidance](https://support.apple.com/en-us/102445) before deciding whether to open it.

For automatic startup, turn on **Settings → General → Open at login**.

<p align="center">
  <img src="docs/sample-panel.png" width="370" alt="Margin Study’s sample answer panel showing C. Wind, its explanation, copy buttons and the two capture shortcuts">
</p>

## Practice with your own material

You can type a question, import an image or choose **Explain Copied Question** in the menu panel. For practice in another app, choose **Settings → General → Allow**, then grant access to the installed app in **Privacy & Security**. Reopen Margin Study if macOS asks.

| Shortcut | In another app | Inside Margin Study |
| --- | --- | --- |
| **Control–Option–C** | Hover over one question and press the shortcut. | Explain the current question. |
| **Control–Option–R** | Drag around one question, including its choices, graph and labels. | Open the image picker. |
| **Escape** | Cancel a selection. | |

Click the menu-bar answer to see the steps. Expand **Captured area** to check the question and choices. If a label is missing or the explanation seems off, select a larger area and check the reasoning against your material. In **Settings → General** you can add Shift to both shortcuts, disable them outside the app or open the panel automatically.

Use the app for practice on material you’re allowed to capture. Protected windows and restricted exam browsers are excluded.

## Choose an answer provider

Open **Settings → Answers**. The default is Apple Intelligence.

| Option | Where the question goes | Setup |
| --- | --- | --- |
| **Apple Intelligence** | Stays on your Mac. | General text help needs an available on-device model on macOS 26 or later. Worksheet images require a compatible vision model on macOS 27 or later and a build with vision support. |
| **ChatGPT plan** | Sends the question and any included image to OpenAI. | Choose **Continue with ChatGPT**, complete browser sign-in, grant plan usage and select an available model. For worksheet images, choose one that accepts images. |
| **OpenAI API (separate billing)** | Sends the question and any included image to OpenAI. | Enter your own API key in Settings only if you intend to use separate API billing. |

If plan access is missing, choose **Allow Plan Usage**. **Manage usage** opens [ChatGPT usage settings](https://chatgpt.com/settings/usage). Check the allowance and credit controls there. When a plan request fails, the app stops without switching to an API key. **Faster answers** requests shorter explanations and lower reasoning effort on supported models. Turn it off for harder problems.

## How it works

1. **Capture.** [PreviewPractice.swift](Sources/PreviewPractice.swift) handles shortcuts and cancellation. [PreviewCapture.swift](Sources/PreviewCapture.swift) checks the active window and uses ScreenCaptureKit to capture the requested material.
2. **Read.** Apple Vision recognizes text and positions. Point mode groups nearby lines and answer choices around the pointer. Region mode uses your selection. [QuestionImage.swift](Sources/QuestionImage.swift) prepares the image and recognized text.
3. **Solve.** [Tutor.swift](Sources/Tutor.swift) can evaluate simple arithmetic locally. For example, `18 + 6 × (4 − 1)` becomes `18 + 6 × 3` and then `36`. For other questions, [PracticeProvider.swift](Sources/PracticeProvider.swift) calls the selected provider and checks the result against the available choices. A cropped question may need more context.
4. **Display.** [MenuAnswer.swift](Sources/MenuAnswer.swift) shortens the answer for the menu bar. [MathNotation.swift](Sources/MathNotation.swift) formats roots and powers for display, and [StudyMenu.swift](Sources/StudyMenu.swift) shows the explanation and capture.

## Optional NotchIsland preview

Install [NotchIsland for Mac](https://github.com/William168899/NotchIsland/releases/latest). Run both installed copies and try the sample with the pointer away from the notch. A short answer appears for 3.6 seconds, or 5 seconds for longer answers. Hover to pause, click to read the explanation, or use **×** to dismiss.

The mint book in NotchIsland opens the latest answer or hint. Uncheck **Show Answer Previews** in its capsule menu to turn off automatic previews. [IslandLink.swift](Sources/IslandLink.swift) shares the short answer through local XPC and supplies the explanation or status when you open the book. Screenshots, original questions, API keys and login tokens stay out of this connection.

## Privacy and removal

The current draft and latest capture stay in memory. A new capture replaces the previous one. The trash button clears the result and keeps your draft. **Settings → Privacy → Clear questions and answers** clears both. Quitting also clears the session. Copies you made can remain on your clipboard.

The app stores connections and API keys separately in macOS Keychain. Online requests use `store: false`. Provider-side records are subject to the provider’s policies. Keep personal information out of selected areas, especially when using an online provider.

Before uninstalling, sign out in **Account**, remove any saved API key in Settings and turn off **Open at Login**. Quit Margin Study and move `~/Applications/Margin Study.app` to the Trash.

## Build from source

Only developers need the Apple command line tools. Quit Margin Study before building into your Applications folder.

```sh
git clone https://github.com/William168899/Margin-Study.git
cd Margin-Study
bash build.sh "$HOME/Applications"
open "$HOME/Applications/Margin Study.app"
```

To package a release, run `bash packaging/build.sh` from the checkout. The script builds and checks the application, verifies the extracted payload, then writes the package and its SHA-256 checksum under `Release/`.

## Run the checks

```sh
bash test.sh
```

The [test script](test.sh) compiles and runs all five [test suites](Tests) on a Mac. They cover answer formatting, arithmetic, window geometry, Vision recognition of synthetic worksheets and simulated ChatGPT sign-in and responses. The sign-in checks use a temporary in-memory signing key and a local callback. They do not use your account or call a paid model.

To test live capture separately, open a practice document containing `18 + 6 × (4 − 1) =`. Try both shortcuts, check for **36** and inspect the captured area. To check an online provider, use a different, non-sensitive question such as “Why does ice float?” The sample and arithmetic skip the network.
