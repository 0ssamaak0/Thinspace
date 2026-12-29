# Thinspace

**Big AI. Very little app.**

Thinspace is an unofficial macOS wrapper for the official
[Claude](https://claude.ai), [Gemini](https://gemini.google.com), and
[ChatGPT](https://chatgpt.com) web apps. It
keeps the familiar websites intact while providing one lightweight native app,
one floating Chat Bar, and one set of shortcuts.

Press **⌥Space** to summon the floating Chat Bar. The same browser view
moves between the Chat Bar and the main window, so the conversation and
draft stay together. The websites provide the editor, file uploads, model
picker and replies. You only need your website sign-ins.

**[Download Thinspace 1.3](https://github.com/0ssamaak0/Thinspace/releases/tag/thinspace-v1.3)** for Apple silicon and macOS 27 or later.

## Quick controls

| Shortcut | Action |
| --- | --- |
| ⌥Space | Show or hide the Chat Bar |
| ⌘1, ⌘2, ⌘3 | Switch to Claude, Gemini or ChatGPT |
| ⌘N | Start a new chat |
| ⇧⌘N | Enter or leave the provider’s private chat |
| ⌘F | Find in the current page |
| ⌘G, ⇧⌘G | Find the next or previous match |
| ⌘R | Reload the page |

The toolbar, menu bar and Settings use the same provider selection. Thinspace
keeps one active browser view and separate sign-ins for each provider.
Switching providers opens the selected home page. If Thinspace detects an
unsent draft or attachment, it asks before discarding it.

## Screenshots

### Main window — Claude selected

![Thinspace main window with Claude selected](docs/desktop.png)

### Provider switching

![Thinspace settings showing Claude, Gemini, and ChatGPT](docs/provider_settings.png)

### Floating Chat Bar — Claude selected

![Thinspace floating Chat Bar with Claude selected](docs/chat_bar.png)

## Features

- Claude, Gemini, and ChatGPT in one native macOS app
- Provider selection shared by the main window and floating Chat Bar
- Separate persistent login data for every provider
- Consistent native commands with provider-specific website integrations
- New Chat with `Command-N`
- Private Chat with `Command-Shift-N`, mapped to Claude Incognito Chat or
  Gemini/ChatGPT Temporary Chat. Check the website’s indicator if Thinspace
  cannot confirm private mode.
- Provider-aware toolbar actions, including Claude-only features where available
- Find, back, forward, reload, sidebar, zoom, and always-on-top controls
- Customizable native toolbar
- Floating Chat Bar with global shortcuts
- Light, dark, and system themes
- Shared text size for the main window and Chat Bar
- Launch at login, optional hidden Dock icon, and optional hidden launch window
- Uploads, downloads, camera, and microphone support when a provider requests them
- Optional Text Capture: opens the Chat Bar with the text selected in another
  app already quoted, labelled with its app and document name
- A Downloads panel with progress, cancellation and Show in Finder
- In-window navigation errors with Retry and a loading indicator

Because Thinspace integrates with live websites, a provider can change its page
structure or embedded-browser behavior at any time.

## Privacy and authentication

Each provider handles authentication on its own website. Thinspace does not
intercept your credentials, proxy conversations through an app-owned server, or
add analytics. Web content, cookies, cache, and sessions use macOS WebKit storage.

The Reset Website Data action clears the stored website data for all providers.

### Text Capture

Text Capture is off by default. Only enabling it in Settings requests
Accessibility permission. Disable it at any time to stop reading selections.

With it on, opening the Chat Bar quotes the text you had selected in the app you
were using, labelled with the app and, where the app exposes one, the document
name or window title. The caret is left above the quotation, so you type your
instruction and send as usual.

```
Explain this            <- the caret starts here

--- Preview · quantization.pdf ---
[the text you had selected]
```

The quotation is ordinary composer text, so Enter, Command-Enter and the send
button all behave normally, and you can edit or delete it before sending.
Thinspace keeps no separate log of selections. The website may save drafts.
Because the quotation becomes part of your message, it is sent to whichever
provider is active — review it before sending anything you would not paste in
yourself.

Reading another app’s selection uses macOS Accessibility services. Thinspace
runs outside the App Sandbox with a hardened runtime. Website content runs in
WebKit’s own processes.

## Requirements

- macOS 27.0 or later
- Apple silicon Mac

## Install

Download `Thinspace.dmg` from [Releases](https://github.com/0ssamaak0/Thinspace/releases/latest).
Open it and drag Thinspace into Applications. Quit older copies before launching
the new one so only one app registers the global shortcut. The public 1.3 build
is ad hoc signed and has no Apple notarization. macOS may ask you to review it
in Privacy & Security.

## Build and test

```bash
git clone https://github.com/0ssamaak0/Thinspace.git
cd Thinspace
open Thinspace.xcodeproj
```

Select the `Thinspace` scheme in Xcode and run it on **My Mac**. For an unsigned
command-line release build and DMG instructions, see
[build_instructions.md](build_instructions.md).

The [1.3 verification guide](docs/testing-1.3.md) covers the Chat Bar,
provider switching, downloads and timing. Run the automated tests locally
with this command.

```bash
xcodebuild test \
  -project Thinspace.xcodeproj \
  -scheme Thinspace \
  -destination 'platform=macOS,arch=arm64' \
  -only-testing:ThinspaceTests -parallel-testing-enabled NO \
  CODE_SIGNING_ALLOWED=NO
```

The project targets macOS 27 and arm64. Its only Swift package dependency is
[KeyboardShortcuts](https://github.com/sindresorhus/KeyboardShortcuts), pinned to
version 3.0.1.

## Unofficial app and trademarks

Thinspace is not affiliated with, endorsed by, or sponsored by Anthropic, Google,
or OpenAI. Claude is a trademark of Anthropic PBC. Gemini and Google are
trademarks of Google LLC. ChatGPT and OpenAI are trademarks of OpenAI. All
provider names, marks, website content, and services belong to their respective
owners.

## License and attribution

This repository is distributed under the
[Creative Commons Attribution-NonCommercial 4.0 International License](LICENSE).
The license permits sharing and adaptation with attribution for noncommercial
purposes; it does not permit commercial use.

Thinspace is an adapted work based on
[Gemini Desktop](https://github.com/alexcding/gemini-desktop-mac) by alexcding.
The original copyright and license notice is preserved in [LICENSE](LICENSE).
Changes were made to add Claude and ChatGPT support and combine all three web
apps into this provider-switching app.
