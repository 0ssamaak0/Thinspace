<h1 align="center">Thinspace 2.0</h1>

<p align="center">
  Press <kbd>⌥</kbd> <kbd>Space</kbd> in any Mac app to chat with Claude Code, Antigravity or Codex.
</p>

<p align="center">
  <a href="#chat-bar-demo"><strong>Watch the 15-second demo</strong></a> &nbsp;·&nbsp;
  <a href="#install">Install</a> &nbsp;·&nbsp;
  <a href="docs/guide.md">User guide</a> &nbsp;·&nbsp;
  <a href="build_instructions.md">Build from source</a>
</p>

![Thinspace with a sample Claude reply, a typeset equation and a shared sidebar for all three providers.](docs/media/Thinspace.png)

## Chat Bar demo

<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/media/ChatBar-still.webp">
  <img src="docs/media/ChatBar.webp" alt="The Chat Bar opens over a coffee guide. A reader asks how much water to use for 18 g of coffee, then opens the Live Activity to see the answer, 288 g.">
</picture>

<p align="center">
  <a href="https://github.com/0ssamaak0/Thinspace/releases/download/thinspace-v2.0/Thinspace-2.0.mp4">Download the demo (MP4, 15 seconds, 60 fps)</a>
</p>

In **Default view**, drop in a PDF, paste a screenshot or ask a question.
The floating bar expands around the reply. Press <kbd>⇧⌘Return</kbd> to
take the conversation, draft and attachments into the full window.

- **One history.** Press <kbd>⌘F</kbd> to search chat titles across providers. Edit a prompt to branch from an earlier message.
- **Interactive replies.** Read Markdown and LaTeX, copy code, save images and run self-contained HTML demos offline.
- **Silent updates.** On macOS 27.3 or later, a [Live Activity](docs/guide.md#reply-status) tracks a reply while the Chat Bar is closed and Thinspace is out of focus or minimized. Click it to return to the chat.

## Install

Thinspace needs an **Apple silicon Mac** with **macOS 27 or later**.
Look for **Thinspace 2.0** on the [Releases page](https://github.com/0ssamaak0/Thinspace/releases).
Quit any running copy of Thinspace so only one app uses the shortcut.
Open `Thinspace.dmg` and drag Thinspace to Applications.
This build uses an ad hoc signature and has no Apple notarization.

On first launch, choose how you want to chat.

- **Default view** uses an installed, signed-in command-line client. Setup shows which clients are ready. Choose a model, adjust thinking effort and check remaining usage where supported.
- **Web [Legacy]** opens the original provider websites. Sign in on the site to use its own tools.

| Keys | Default view | Web [Legacy] |
| :---: | --- | --- |
| <kbd>⌘</kbd> <kbd>1</kbd> | [Claude Code](https://code.claude.com/docs/en/setup) | [Claude](https://claude.ai) |
| <kbd>⌘</kbd> <kbd>2</kbd> | [Antigravity](https://antigravity.google/docs/cli/) | [Gemini](https://gemini.google.com) |
| <kbd>⌘</kbd> <kbd>3</kbd> | [Codex](https://developers.openai.com/codex/cli/) | [ChatGPT](https://chatgpt.com) |

Switch views in **Settings** or the **Provider** menu. Thinspace remembers your last view and provider.

## Your data

In Default view, Thinspace saves [chat history](docs/guide.md#storage-and-privacy)
on your Mac. Each client runs in `~/Thinspace` and sends requests to its
provider. Press <kbd>⇧⌘N</kbd> for a **Temporary Chat** to skip Thinspace history.
The client or provider may still keep records.

---

[Testing](docs/testing-2.0.md) · [Third-party notices](Resources/ThirdPartyNotices.txt) · [Provider marks](docs/provider-marks.md)

Thinspace adapts [Gemini Desktop](https://github.com/alexcding/gemini-desktop-mac)
by alexcding. This version adds two providers, a native Chat Bar and interactive
replies. [CC BY-NC 4.0](LICENSE) permits sharing and adaptation with credit for noncommercial use.

Thinspace is independent of Anthropic, Google and OpenAI. All trademarks
belong to their respective owners.
