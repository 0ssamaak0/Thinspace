# Testing Thinspace 2.0

## Automated checks

Run the app tests on an Apple silicon Mac with the macOS 27.3 SDK or later.

```sh
xcodebuild test \
  -project Thinspace.xcodeproj \
  -scheme Thinspace \
  -destination 'platform=macOS,arch=arm64' \
  -only-testing:ThinspaceTests \
  -parallel-testing-enabled NO \
  CODE_SIGNING_ALLOWED=NO
```

The tests exercise the production message parsers with local protocol
transcripts, sample files, a local test process and WebKit pages containing
synthetic inputs. They send no prompts to provider accounts. Opening the
app can still run the usual CLI availability checks.

| Suite | Coverage |
| --- | --- |
| AgentCatalogTests | Setup, model discovery formats, effort variants and preserving custom instructions |
| AgentProtocolTests | Requests, resuming, replay filtering, errors, images, PDFs and permission replies |
| AgentAttachmentTests | Document size, Unicode boundaries, manifest privacy, expiry and temporary chat scope |
| SplitComposerTests | Launch choice, per-provider preferences, AppKit drops, cancellation, cross-agent history, editing, exports and Temporary Chat |
| NativeReplyActivityTests | Host and widget identity, foreground suppression, focus changes, reply links, preview preferences, request errors, privacy, expiry, turn replacement and switching to Web [Legacy] |
| NativeTextSizeTests | Independent zoom settings, bounds, reset and shortcut focus |
| NativeUsageTests | Provider quota windows, missing limits, model matching and reset times |
| NativeRenderingTests | Markdown structure, streaming, math, literal text, local demos and preview state |
| ReplySelectionTests | Dragging from margins, wrapped lines, selection across rows, autoscroll, links and copied text |
| NativeHTMLPreviewTests | Real WebKit interaction, embedded images, blocked local and network reads, cancellation and retry |
| NativePolishTests | Welcome, icon geometry, view names, website drafts, focus, private indicators and toolbar behavior |
| ProviderArchitectureTests and DownloadTests | Website integrations, shortcuts, navigation policy and download handling |

## Welcome and first launch

1. With fresh preferences, bring the main window forward. The original line
   should open into an I-beam while the glass bar stays still. Check that
   the cursor widens only inside the pill and both ends stay neutral.
   Click the icon to replay. Light mode should show a sunrise and dark
   mode a crescent moon.
   On a short display, scroll to the last feature and check that the title
   and Continue button stay visible. A narrow display uses a compact icon.
2. Use Return to proceed. Quit and reopen. Check that the welcome sheet
   stays closed. Open it again with **Help → What’s New in Thinspace 2.0**
   or **Settings → About → What’s New…**, then press Escape.
3. Enable Reduce Motion. The tour should show the I-beam icon and text immediately.
   On a configured profile with **Show Main Window at Launch** turned off,
   the tour should wait until the first time the main window comes forward.

## Setup and handoff

1. After the tour, check that setup offers **Default view** and **Web [Legacy]**,
   shows the installed CLI versions and separates missing or signed-out
   clients from ready clients. You can choose Web [Legacy] without a CLI.
2. Select Default view and a ready provider. Use the model control to choose a
   model and effort. Quit and reopen the same build. Check the choice
   survives. Switch providers, then return to the first one.
3. Start an unsent draft in Web [Legacy]. Change to Default view and start a different draft.
   Switch back and forth. Each editor should retain only its own text.
4. Press ⌥Space in a new chat in Default view. At the default 488-point width, type
   a draft and attach a file. Open the model popover and close it with Esc.
   The panel and draft should stay in place. Check that the effort slider
   steps through only the selected model’s levels and disappears for models
   with fewer than two choices.
5. Drag the model name to move the bar. The picker should stay closed
   until you click it. Drag beside the model pill, then double-click that
   space. The main window should show the draft and file chips in one
   composer. Check that the floating bar has no expand button for a new
   draft. Once it contains a conversation, click the expand button in the
   upper right. The main window should retain the draft and conversation.
   In Web [Legacy], verify both windows keep the website’s original editor.
6. Check both appearances at 400 points wide and with the sidebar open.
   Verify white for ChatGPT, blue for Antigravity and orange for Claude.
   Toggle Temporary Chat in the launcher and the main window. The draft,
   attachment button and model selector should turn white in dark mode
   and black in light mode. Check the caret, selection, text and controls
   against each background. Toggle back and check the previous draft and
   provider colors. Repeat with Increase Contrast, Reduce Transparency
   and Reduce Motion. Check that the open model and selection popovers
   stay readable where they extend past the composer.
   Reopen the launcher while it is dismissing. The editor must remain reachable.
7. At 400 × 300, edit an earlier prompt, enter several lines, attach a file
   and trigger a warning by dropping a folder. The extra rows should scroll
   when needed. Check Cancel, the cursor and the Send button at this size.

## Lens animation

1. In Default view, start a new chat. Use ⌥Space to open the floating bar.
   A bead should spread from the center, then release the attachment button
   and model selector. Close with Esc or ⌥Space. The glass should retrace
   its path without the text shrinking or sliding.
2. Reopen during dismissal, then dismiss partway through opening. Repeat
   quickly. The bar should reverse immediately from its current shape. An
   earlier dismissal must never hide a reopened bar.
3. Try a four-line unsent draft and an attachment at the minimum and maximum
   widths. Reopen after the panel has been released. Check that the first
   reveal uses the full draft height, the caret and selection stay put, and
   the first keystroke during the animation appears exactly once.
4. Repeat in Temporary Chat, with right-to-left input, and with Reduce
   Transparency enabled. Reduce Motion should give the panel a short fade
   with no morph. Check that existing conversations, the main window and
   Web [Legacy] retain their usual presentation.

## Usage limits in Default view

1. With a ready CLI, check the footer in the main window in Default view. Verify
   that the Chat Bar and Web [Legacy] have no usage footer. Compare the percentages
   **left** and reset times with the CLI. Switch providers during a refresh
   and verify that the previous provider’s limits never appear under the new one.
2. Check missing limits and missing reset times separately. Unknown values
   should appear as unavailable. A reported 0% should remain visible.
   After a reset, the expired percentage should disappear. Open the details
   and refresh while the chat is idle to check for updated figures.

## Settings

1. Open Settings (⌘,) and resize it. Visit General, Appearance, Chat Bar,
   Privacy and About. Use the sidebar menu to switch views on each page.
   Only Web [Legacy] should offer to reset website data. Cancel the alert.
2. In Appearance, change the text size. Verify the preview and an open
   conversation update at each step. Reset to 17 pt. Change Website Zoom
   in Web [Legacy] and confirm the two values remain independent.
3. In Chat Bar, try each position, then adjust the width slider. Check the
   next summon preserves that anchor and the current conversation. Reset
   width in each view and confirm 488 pt in Default view and 620 pt in Web
   [Legacy]. Check shortcut recording and restore Option–Space with Reset.
4. In Privacy, check that text capture stays off without an explicit opt-in.
   In About, verify the version, What’s New and third-party notices.

## Main window and reply status

1. Switch views with Settings open. Verify the Chat View picker and common
   shortcuts remain, while text size, privacy, Dock and menu bar controls
   match the current view. Both main toolbars start with the sidebar
   button beside the window controls and show no title. In each view,
   double-click the empty toolbar space. Check that the window follows
   the title bar action in System Settings → Desktop & Dock. Drag that
   space to move the window, then check the provider menu still opens.
2. Open saved chats for each agent. Filter by agent name, clear the search
   and check that all providers appear together, newest first. The mark,
   row color, toolbar, draft and model should follow the selected chat.
3. Start a draft, copy an earlier user message, edit that message and cancel.
   The draft, selection and attachments should return. Send a revision
   and check that the original conversation remains in history. Try a
   second reply in both the panel and main window. Both answers should
   stay visible. Exit a temporary chat and verify the prior sidebar state.
4. On macOS 27.3 or later, keep v1.3 installed and run the
   [locally signed preview](../build_instructions.md#run-a-preview-alongside-an-installed-release).
   With the Chat Bar closed, choose **Settings → General → Test Live Activity**.
   Confirm the menu bar stays quiet in Settings. Switch to another app
   within five seconds. Confirm that the
   menu bar shows the Thinspace mark and a two-thirds ring. The mark keeps
   the same shape when changing providers. A stationary ring has been
   observed on macOS 27.3. Check the status change independently of motion.
   Expand the activity to
   check **Responding…**, a checkmark after five seconds and dismissal
   after another 12 seconds. Test again,
   expand the activity and click **Reply ready**. The preview should open
   and dismiss the activity. An active ActivityKit record alone does not
   confirm that macOS rendered the widget.
5. In Default view, send a prompt from the main window. The activity should
   appear when you switch apps, minimize, hide or close the window mid-reply.
   It should clear when you return, then resume if you leave again before
   completion. Repeat from the Chat Bar. Leave the bar open over another
   app and verify that no activity appears. Dismiss and reopen the bar
   during the same reply. Switch between the main window and the bar
   without a flash in the menu bar. Let a reply finish in the foreground
   and confirm that leaving afterwards shows nothing. Check white for ChatGPT, orange
   for Claude and blue for Antigravity. Verify the update makes no sound
   and shows no banner. The activity must contain no chat or file text.
   Open it and verify the correct conversation.
6. Check Stop, a CLI failure, quitting during loading and a second send
   before the first result expires. Verify the final state clears after
   12 seconds and old links cannot reopen a discarded chat. Turn off
   **Show Live Activities**. Chat should keep working. Web [Legacy] and macOS
   27.0–27.2 should retain the conventional menu bar settings.

## Reading and interacting with answers

1. Ask for the ratio `$F_n/F_{n-1}$`, a display equation for the golden
   ratio, a Markdown table and a Swift implementation with a long line.
   Check the output while streaming, after completion and after reopening
   the chat. The literal price `\$10` and math inside code should stay text.
2. Select some prose, wrap and copy the code, then copy the entire reply.
   Verify the original code indentation and Markdown. Scroll up during a
   long reply and check that **Jump to Latest** resumes following it.
   In the main window and Chat Bar, drag from the left margin across
   several paragraphs, a heading and a code block. Hold the pointer at the
   lower edge to scroll, then release mid-line. Paste with ⌘C and ⌘V and
   check both endpoints. Repeat backward from the right margin while the
   answer is streaming. The view should stay where you stopped scrolling.
   Drag across a link, then click it separately. Only the click should open it.
3. Try ⌘+, ⌘− and ⌘0 in the main window and Chat Bar with the editor
   focused. Change the size in Appearance and reopen the conversation.
   Verify that Web [Legacy] still has its original zoom.
4. Ask for a self-contained HTML demo with a slider. Open **View Source**
   first. Run the demo, move the slider, switch to **Source** and back,
   then expand and collapse it. The slider position should survive.
   Check the saved file contents and repeat in the compact Chat Bar.
5. Verify closing the demo and switching chats release its WebKit view.
   Scroll through a long history of code and unopened demos while watching
   Time Profiler and Allocations. Check that completed messages stay stable
   during a new reply. No WebKit view should be created for ordinary text
   or for source inspection alone.

## Repeatable CLI check

From the project directory in Terminal, build a small diagnostic using the
same clients as the app. Running it with no arguments checks installation,
sign-in and model discovery for each CLI. This can contact providers and
create missing instructions under `~/Thinspace`. It sends no chat prompts.

```sh
mkdir -p build
xcrun swiftc -parse-as-library Providers/LLMProvider.swift \
  Providers/Native/Agent*.swift Providers/Native/NativeHistory.swift \
  Providers/Native/NativeWorkspace.swift scripts/CheckNative.swift -o build/check-native
./build/check-native
```

For an optional live check, run `./build/check-native --live claude` or
substitute `codex` or `agy`. Each run targets one CLI using its default
image-capable model or the first available alternative. It sends up to two
synthetic prompts, which consume provider quota and may appear in CLI
history. The first turn must read a generated image, a note and page 35 of
a synthetic PDF, then return the colors and two random codes in a CSV
artifact. The second must recall the note’s code and use the reader again
to find a different code on page 1. The check changes effort when possible, prints
only the outcome and cleans up its temporary files. It leaves Thinspace’s
chat history untouched.

## Optional live UI checks

These requests use provider quotas. Use a signed-in test account and
synthetic data. A website sign-in does not necessarily sign in its CLI.

1. Prepare a two-color PNG and a short UTF-8 note with a unique lookup code.
   Drop both directly onto the floating field. Remove them and repeat over
   the surrounding area. Test image paste and **+**. Try a PDF longer than
   12 pages and a selection copied from Preview. Check that the original
   PDF takes precedence when a drag supplies both a path and preview bytes.
2. Ask for the left and right colors and the lookup code in a downloadable
   CSV. Check the saved file contents and compare the bytes after Save a Copy.
   Ask for the same code in a second turn after changing thinking effort.
   Request the last page, then the first, and a figure from a specific page.
   Replace the PDF at its original path and check that a new read requires
   reattaching it. A stopped turn should never grant access to new files
   on a follow-up.
3. Ask the agent to search for the official Swift homepage and return a link.
   Check the search status and the link target. For an image-capable agent,
   request a simple original shape. Verify the preview and Quick Look.
4. Stop a long reply. Check the editor stays responsive. Try a missing file,
   an unsupported binary file and a signed-out CLI. A failure before output
   should preserve the prompt and attachments for correction.
5. Open ⇧⌘N. Verify the monochrome Temporary indicator, send a sample message,
   then exit. Check the regular draft is back and the temporary message
   does not appear in Thinspace history. CLI and provider retention is separate.

CLIs in Default view run from `~/Thinspace`. Regular artifacts go in
`~/Thinspace/Artifacts`. Thinspace’s saved conversation files live under
`~/Library/Application Support/Thinspace/Chats`. Keep test data separate
from existing user conversations. See [the 1.3 baseline](testing-1.3.md)
for Web [Legacy] performance and signpost checks.
