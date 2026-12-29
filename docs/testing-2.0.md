# Testing Web and Native in Thinspace 2.0

## Automated checks

Run the app tests on an Apple silicon Mac with the macOS 27 SDK.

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
| SplitComposerTests | Launch choice, per-provider preferences, AppKit drop destinations, cancellation, history, exports and Temporary Chat |
| NativePolishTests | Website draft detection and retention, focus, private indicators and toolbar behavior |
| ProviderArchitectureTests and DownloadTests | Website integrations, shortcuts, navigation policy and download handling |

## Setup and handoff

1. Use a fresh test profile. Check that the first screen offers Web and
   Native, shows the installed CLI versions and separates missing or
   signed-out clients from ready clients. You can choose Web without a CLI.
2. Select Native and a ready provider. Use the model control to choose a
   model and effort. Quit and reopen the same build. Check the choice
   survives. Switch providers, then return to the first one.
3. Start an unsent draft in Web. Change to Native and start a different draft.
   Switch back and forth. Each editor should retain only its own text.
4. Open ⌥Space on a new Native chat. Check the resting positions of the
   model pill, attachment button and field. Expand to the main window.
   The text and file chips should appear in one integrated composer.
   In Web, both windows should use the provider’s full page and original editor.
5. Check the interface at 400 points wide, with the sidebar open, in both
   appearances and with Reduce Motion enabled. Reopen the launcher while
   it is dismissing. The editor must remain reachable.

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
5. Open ⇧⌘N. Verify the purple Temporary indicator, send a sample message,
   then exit. Check the regular draft is back and the temporary message
   does not appear in Thinspace history. CLI and provider retention is separate.

Native commands run from `~/Thinspace`. Regular artifacts go in
`~/Thinspace/Artifacts`. Thinspace’s saved conversation files live under
`~/Library/Application Support/Thinspace/Chats`. Keep test data separate
from existing user conversations. See [the 1.3 baseline](testing-1.3.md)
for Web performance and signpost checks.
