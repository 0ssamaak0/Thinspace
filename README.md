# Thinspace

**Big AI. Very little app.**

Thinspace is an unofficial macOS chat app. Choose **Web** or **Native** during
setup. Switch later from **Provider** in the menu bar or the provider button
in the toolbar. **Setup and Connections** shows the installed CLI versions,
sign-in state and setup help.

| Shortcut | Web | Native |
| --- | --- | --- |
| ⌘1 | [Claude](https://claude.ai) | [Claude Code](https://code.claude.com/docs/en/setup) |
| ⌘2 | [Gemini](https://gemini.google.com) | [Antigravity CLI (agy)](https://antigravity.google/docs/cli/) |
| ⌘3 | [ChatGPT](https://chatgpt.com) | [Codex](https://developers.openai.com/codex/cli/) |

Thinspace remembers the last mode and a separate provider for each mode.
Both modes share the global ⌥Space shortcut and a floating Chat Bar.
Their sign-ins, drafts and conversations are separate.

## Native

Use a CLI you have installed and signed in to on this Mac. Setup checks
common Homebrew, local and system executable directories and the app’s
PATH. The provider handles authentication and usage limits. If you need
to sign in, run the relevant command in Terminal and click **Check Again**.

| Client | Sign-in command |
| --- | --- |
| Claude Code | `claude auth login` |
| agy | `agy login` |
| Codex | `codex login` |

Press ⌥Space to open the Split launcher. On a new chat the model controls
float above the text field and **+**. The first message expands the panel
to show the conversation. Expand to the main window for one integrated
composer and a searchable sidebar of this provider’s saved chats.

- Click the model name to choose a model and, when available, thinking
  effort. Thinspace queries the CLI, remembers your choices per provider
  and uses the CLI default if the list is unavailable. Use ⌘R to refresh.
- Drop files onto the chat or the editor, click **+**, or paste an image
  or PDF selection. Review the attachment chips before sending.
- For PDFs and text documents, Thinspace gives the agent the file path.
  The agent can request specific pages, render a chart or scan, or read
  sections of UTF-8 or UTF-16 files including Markdown, code, CSV and JSON.
  Ask about another page in a follow-up. If you move or change a file,
  attach it again.
- Each message can include up to 12 files. **PDFs have no page limit.**
  Images have a combined 20 MiB limit. For PDF data copied to the clipboard
  over 64 MiB, use **+** or drag the original file. The text prompt has a
  150,000-character limit. Models can impose lower limits or accept text only.
- Return sends, Shift-Return starts a new line and Stop cancels a response.
  You can draft a follow-up while a reply is arriving.
- Ask for sources when searching. The provider decides when to use search.
  Availability of search and image generation depends on the CLI, model
  and account. A native connection does not include website-specific tools.
- Ask for a downloadable TXT, Markdown, CSV, JSON, HTML or SVG document.
  Explicitly marked document blocks and supported image events appear as
  files in the reply. Click for Quick Look, choose **Save a Copy** or use
  the context menu to reveal a file in Finder.
- Click the eye or press ⇧⌘N to start a purple **Temporary Chat**. Thinspace
  skips its own chat history. The CLI or provider can still retain records.
  Save copies of temporary outputs before ending the chat.

## Web

Web uses the provider’s full website in both the main window and Chat Bar.
Sign in on the website. Use its own input, model menu, attachments and tools.
Each provider has its own persistent WebKit data store. Switching providers
opens the selected site’s home page. Thinspace checks for an unsent draft
or attachment before replacing a page.

The toolbar offers Back, Find (⌘F), Downloads and provider-specific actions.
Find Next (⌘G) and Find Previous (⇧⌘G) step through matches. Website zoom,
upload sheets, download progress, retry and the provider’s private mode work
as in the 1.3 interface. If the private state is unconfirmed, check the
website’s indicator before sending.

## Storage and privacy

Web and Native communicate directly with their respective providers.
Thinspace does not run a chat relay or add analytics. Reset Website Data
clears WebKit sessions and leaves CLI sign-ins and native history alone.

Native starts each CLI in `~/Thinspace`, separate from the source checkout.
On first use it adds `AGENTS.md` and `CLAUDE.md` if missing. The instructions
ask for conversation and web search by default. Thinspace updates its own
unchanged templates and preserves custom instructions.

The CLI and provider can see document paths, requested content and submitted
images. While answering, the CLI can start a local, read-only `read_attachment`
tool over standard input and output. It accepts documents selected for the
current chat, including earlier successful messages. It checks the original
file’s identity before each read. A path in a prompt cannot grant access.
Thinspace removes the temporary list of allowed files when the turn ends.
It declines requests to execute commands, edit files or open additional folders.
A local CLI runs with its own account, settings and capabilities. The working
directory and assistant instructions alone do not sandbox a process.

Regular native conversations, attachment references and CLI session IDs are
saved locally in `~/Library/Application Support/Thinspace/Chats`. Generated
files live under `~/Thinspace/Artifacts`, and pasted files under
`~/Thinspace/Pastes`. Removing a history entry removes Thinspace’s transcript.
The CLI’s history, generated files and copies saved elsewhere remain.

Temporary chats use recent conversation text for follow-up context. Thinspace
does not reuse a regular session ID. It requests ephemeral Codex threads and
disables Claude Code session persistence for those turns. agy starts a fresh
session and can retain it. Thinspace’s temporary attachments are removed
when the temporary chat ends or the app quits normally.

### Text Capture

Text Capture is off by default. Enabling it in Settings requires macOS
Accessibility permission. When you open the Chat Bar, Thinspace can quote
the current selection with its app and document name. In Native, click the
quote chip to edit or remove it. In Web, supported website editors receive
the quotation directly. Review it before sending, as it becomes part of
the message and may appear in chat history.

## Earlier Web screenshots

![Thinspace main window with Claude selected](docs/desktop.png)

![Thinspace settings showing Claude, Gemini, and ChatGPT](docs/provider_settings.png)

![Thinspace floating Chat Bar with Claude selected](docs/chat_bar.png)

## Requirements

- macOS 27.0 or later
- Apple silicon Mac

## Install

Download `Thinspace.dmg` from this repository's **Releases** page, or build from
source.

Local builds are unsigned. You can also build from Xcode.

```bash
git clone https://github.com/0ssamaak0/Thinspace.git
cd Thinspace
open Thinspace.xcodeproj
```

Select the `Thinspace` scheme in Xcode and run it on **My Mac**. For an unsigned
command-line release build and DMG instructions, see
[build_instructions.md](build_instructions.md).

See [Testing Web and Native](docs/testing-2.0.md) for the current checks and
[Testing Thinspace 1.3](docs/testing-1.3.md) for the performance baseline.
Run the automated tests from the command line.

```bash
xcodebuild test \
  -project Thinspace.xcodeproj \
  -scheme Thinspace \
  -destination 'platform=macOS,arch=arm64' \
  -only-testing:ThinspaceTests \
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
