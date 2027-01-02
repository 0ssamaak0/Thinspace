# Using Thinspace

[Overview](../README.md) · [Install](../README.md#install) · [Default view](#default-view) · [Interactive demos](#interactive-demos) · [Storage and privacy](#storage-and-privacy)

## Getting started

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="media/Welcome-night.webp">
  <img src="media/Welcome-day.webp" width="640" alt="The Thinspace 2.0 welcome tour, with the I-beam seen through a glass pill above a mountain landscape and a Continue button.">
</picture>

The first time you bring the main window forward, the line in the original
icon opens into a [Mac text cursor](../Design/Thinspace-2.0/README.md). Press
Return or Escape to continue at any time. Choose **Help → What’s New in
Thinspace 2.0** or **Settings → About → What’s New…** to reopen the tour.
Click the icon to replay the animation. Reduce Motion shows the final
icon immediately.

Choose **Default view** or **Web [Legacy]** during setup. Switch later
from **Provider** in the menu bar or the provider button in the toolbar.
**Setup and Connections** shows installed command-line clients (CLIs),
their versions, sign-in state and setup help.

| Shortcut | Default view | Web [Legacy] |
| --- | --- | --- |
| ⌘1 | [Claude Code](https://code.claude.com/docs/en/setup) | [Claude](https://claude.ai) |
| ⌘2 | [Antigravity CLI (agy)](https://antigravity.google/docs/cli/) | [Gemini](https://gemini.google.com) |
| ⌘3 | [Codex](https://developers.openai.com/codex/cli/) | [ChatGPT](https://chatgpt.com) |

Thinspace remembers the last view and a separate provider for each view.
Both share the global ⌥Space shortcut and a floating Chat Bar.
Their sign-ins, drafts and conversations are separate. The first toolbar
button toggles the sidebar (⌘.). Double-click the empty space in the main
window’s toolbar to use the title bar action you chose in **System Settings
→ Desktop & Dock**.

Press `⌘,` to open **Settings**. Use the Chat View menu in the sidebar to
switch views from any pane. **General** shows connections and reply
status in Default view, or website and Dock options in Web [Legacy].
**Appearance** previews the theme and reading size. **Chat Bar** lets
you record a shortcut, choose a screen position and set a separate width
for each view. **Privacy** covers text capture and the active view’s
data. **About** includes What’s New and third-party notices.

## Default view

Use a CLI you have installed and signed in to on this Mac. Setup checks
common Homebrew, local and system executable directories and the app’s
`PATH`. The provider handles authentication and usage limits. If you need
to sign in, run the relevant command in Terminal and click **Check Again**.

| Client | Sign-in command |
| --- | --- |
| Claude Code | `claude auth login` |
| agy | `agy login` |
| Codex | `codex login` |

Press ⌥Space to open the Chat Bar. In a new chat, the model and Temporary
Chat controls sit above the message field. Drag the model name or the
space beside it to move the bar. Click the model name to open the picker
or double-click the empty space beside it to open the main window. The first
message expands the bar to show the conversation and adds an expand
button at the top right. Use that button or ⇧⌘Return to continue in
the main window with the same draft and attachments.

The main window brings all three agents together in one history. Use ⌘F
to search by chat title, agent name or CLI name. Selecting a chat restores
its agent, model preferences and unsent draft. Thinspace keeps drafts in
memory while it’s running.

- Click the model name to open the model picker. If the model offers
  multiple thinking effort levels, use the slider to step through them.
  Thinspace remembers your choices per provider and uses the CLI default
  if the model list is unavailable. Use ⌘R to refresh.
- Drop files onto the chat or the editor, click **+**, or paste an image
  or PDF selection. Review the attachment chips before sending.
- For PDFs and text documents, Thinspace gives the agent the file path.
  The agent can request specific pages, render a chart or scan, or read
  sections of UTF-8 or UTF-16 files including Markdown, code, CSV and JSON.
  Ask about another page in a follow-up. If you move or change a file,
  attach it again.
- Thinspace passes PNG, JPEG and WebP files to Codex by local path. For
  other image formats, or when using Claude Code or Antigravity, it sends
  a converted copy up to 2,048 pixels on the longest side. The combined
  limit for these copies is 28 MiB after encoding. Original files stay unchanged.
- Each message can include up to 12 files. **PDFs have no page limit.**
  For image or PDF data over 64 MiB on the clipboard, use **+** or drag
  the original file. The text prompt has a 150,000-character limit.
  Models can impose lower limits or accept text only.
- Return sends, Shift-Return starts a new line and Stop cancels a response.
  You can draft a follow-up while a reply is arriving.
- To copy part of a reply, drag from the text or either margin across
  paragraphs, lists and code, then press ⌘C. Hold the pointer at the top
  or bottom edge to scroll as you select. Click in a reply and press ⌘A
  to select all its text.
- Use the copy icon beside **You** or the assistant to copy a message.
  Click the pencil to edit a sent message. Cancel restores your draft.
  Sending the edit starts a new conversation and keeps the original.
  The fresh CLI session gets up to 20 earlier messages and 50,000 characters
  of context. In Temporary Chat an edit replaces the later turns in place.
- Ask for sources when searching. The provider decides when to use search.
  Availability of search and image generation depends on the CLI, model
  and account. A CLI connection does not include website-specific tools.
- Ask for a downloadable TXT, Markdown, CSV, JSON, HTML or SVG document.
  Explicitly marked document blocks and supported image events appear as
  files in the reply. Click for Quick Look, choose **Save a Copy** or use
  the context menu to reveal a file in Finder.
- Click the eye or press ⇧⌘N to start a **Temporary Chat**. The entire
  composer turns white in dark mode and black in light mode. Thinspace
  skips its own chat history. The CLI or provider can still retain records.
  Save copies of temporary outputs before ending the chat.

### Usage limits

In Default view, the main window’s usage summary shows the
percentage **left** for the periods shown. Click it to see all reported
limits, check reset times or refresh the figures. If the CLI reports no
limits, usage appears as unavailable. After a reset, refresh to see the
new balance.

### Reply status

On macOS 27.3 and later, Default view replaces the persistent menu bar icon
with a [Live Activity](https://developer.apple.com/documentation/WidgetKit/Developing-a-WidgetKit-strategy).
While Thinspace has focus or the Chat Bar is open, you can follow the reply
in the chat itself. Switch to another app, minimize the window or dismiss
the Chat Bar during a reply to see its status in the menu bar. An open Chat
Bar keeps the activity hidden even when another app has focus.

Return to Thinspace or open the Chat Bar to clear the activity. If you leave
again while the reply is still in progress, the activity resumes. Replies
that finish while you’re watching stay in the chat.

The Thinspace mark and a two-thirds ring use the active provider’s color.
The arc stays the same length while a reply is pending. On some Macs the
ring stays still while the reply is in progress. Expand the activity
to see **Responding…**, then **Reply ready**, **Reply stopped** or
**Reply failed**. Click the card to return to the chat. Updates are silent,
with no notification banner even in the background. The final status
clears after 12 seconds.

The activity contains the agent, a random turn identifier and the status.
Chat text, file names and CLI session IDs stay out of it. macOS controls
visibility and can decline an activity, including when no window is visible.
In **Settings → General**, use **Show Live Activities** to enable or disable
the feature. Choose **Test Live Activity** and switch apps within five seconds
to preview both states without sending a message. If macOS rejects a request,
the reason appears beside the button.
The Dock icon stays visible in Default view on macOS 27.3 and later.
Web [Legacy] and earlier versions of macOS keep the usual menu bar and Dock settings.

### Reading replies

The main window and Chat Bar start at 17 pt. Press ⌘+ or ⌘− to adjust
the text, or ⌘0 to reset it. **Settings → Appearance → Chat Text
Size** offers 13–22 pt. Website zoom stays separate.

Replies support Markdown headings, lists, tables, quotations, links and
code. Use the wrap button on a code block to fit long lines. **Copy** on
that block copies the code. The copy icon next to the assistant name
copies the whole reply with its original Markdown. Equations support
`$…$` and `\(…\)` inline, and `$$…$$` and `\[…\]` for display. Unsupported
equations stay readable as LaTeX.

### Interactive demos

Ask for a self-contained HTML demo with all scripts and styles in one
file. For example, try “Show how a prism splits white light and add a
slider to rotate it.”

You can also [download a working example](media/Prism.html) and open it
in a browser. Use the slider, arrow keys or play button. The example runs
offline and exaggerates color separation for visibility.

In a reply, **View Source** lets you read or copy the HTML before running
any scripts. **Run Demo** opens the page in an
isolated WebKit view inside the reply. Switch between **Preview** and
**Source** or expand the demo to a larger window without losing its state.
Close the preview to stop it. Starting a second demo closes the first.

Inline previews accept UTF-8 HTML up to 8 MiB. They run offline, so demos
that depend on external libraries or network data may be incomplete.
Use **Save a Copy** for the original file. Opening that copy in a browser
uses the browser’s own settings.

## Web [Legacy]

Web [Legacy] uses the provider’s full website in both the main window and Chat Bar.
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

Both views communicate directly with their respective providers.
Thinspace does not run a chat relay or add analytics. Reset Website Data
clears WebKit sessions and leaves CLI sign-ins and Default view history alone.

Default view starts each CLI in `~/Thinspace`, separate from the source checkout.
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

Regular conversations in Default view, attachment references and CLI session IDs are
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
the current selection with its app and document name. In Default view, click the
quote chip to edit or remove it. In Web [Legacy], supported website editors receive
the quotation directly. Review it before sending, as it becomes part of
the message and may appear in chat history.

## Web [Legacy] in version 1.3

![Thinspace main window with Claude selected](desktop.png)

![Thinspace settings showing Claude, Gemini, and ChatGPT](provider_settings.png)

![Thinspace floating Chat Bar with Claude selected](chat_bar.png)
