# Testing Thinspace 1.3

Quit other copies of Thinspace so only one app registers the global shortcut.
Open the Release build and check **Settings → About** for version 1.3.
Use a harmless draft and a sample file. No check requires sending a message.

## Checks for each provider

| Try this | Expected behavior |
| --- | --- |
| Use ⌘1, ⌘2, and ⌘3, then the toolbar picker and menu bar | Claude, Gemini, and ChatGPT open their own home pages with separate sign-ins. |
| Type a draft, switch providers, then cancel | The original provider stays selected and the draft remains intact. Repeat with an attachment. |
| Open a conversation and press ⌥Space | The same conversation moves to the floating panel. The composer accepts typing as soon as the website makes it available. |
| Press Escape and summon the panel again quickly | One panel appears. Focus stays where you put it, even while the page loads. |
| Use ⌘N, ⇧⌘N, and the website’s own private-mode control | Each command runs once. Compare the native indicator with the website. Check that leaving private mode clears it, including with Back. |
| Press ⌘F and search for a word that appears twice | ⌘G and ⇧⌘G move between matches. A missing word shows “No matches”. Escape closes Find. |
| Attach a file and cancel the sheet in each window | The sheet stays with its window and the Chat Bar remains usable. |
| Download two files with the same name | Progress appears in Downloads. The files have distinct names. Finder opens only when you choose Show in Finder. Try cancellation during a longer transfer. |
| Reload offline, then reconnect and choose Retry | An error appears in the current window. Retry reloads the provider. |

## Mac-specific checks

- Control-click the toolbar and choose **Customize Toolbar**. Existing customizations persist separately for each provider. Drag the default set back to preview the compact layout.
- Enable Text Capture, select sample text in Preview, and press ⌥Space. Try typing immediately, moving the caret, or reloading. A late capture should never displace active editing or appear in another chat.
- Repeat with Text Capture off and Reduce Motion on. Test the narrowest window, a second display, and both light and dark appearances.
- Hide all Thinspace windows for 15 minutes. Open the Chat Bar and check that the previous URL loads. Active downloads defer suspension. Check the first summon separately from later ones.

## Performance

Use the Release build in Instruments. Record Points of Interest and Animation Hitches.
Compare at least ten warm summons with Text Capture off, then on. Separate cold
starts and returns after suspension. Record the display refresh rate and provider.

- **Summon to reveal** runs from the Chat Bar request until the reveal animation starts. Check the actual first displayed frame in the animation trace.
- **Summon to focus** ends when the page confirms the composer has focus. Exclude intervals marked Cancelled.
- Target under 50 ms to reveal and under 100 ms to focus on a warm summon. Check for dropped frames at the display’s native refresh rate and near-zero idle CPU after the page settles. These are targets for testing.

Compare timings with the same provider and conversation. Include the WebKit
content process when inspecting CPU and memory. Repeat after switching providers
and check that inactive pages do not accumulate.
