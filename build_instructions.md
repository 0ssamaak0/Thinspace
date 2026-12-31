# Build Thinspace

Thinspace targets macOS 27.0 and Apple silicon. Build with the macOS 27.3 SDK
or newer so Xcode can compile the embedded Live Activity extension. The
project does not specify a development team or release provisioning profile.

## Open the project

```bash
git clone https://github.com/0ssamaak0/Thinspace.git
cd Thinspace
open Thinspace.xcodeproj
```

Select the **Thinspace** scheme, choose **My Mac** and run.
Xcode resolves [KeyboardShortcuts](https://github.com/sindresorhus/KeyboardShortcuts),
[Textual](https://github.com/gonzalezreal/textual) and
[SwiftUIMath](https://github.com/gonzalezreal/swiftui-math) using the versions
in [Package.resolved](Thinspace.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved).
See the [third-party notices](Resources/ThirdPartyNotices.txt) for these
libraries, Swift Concurrency Extras and Prism.

[Testing both views](docs/testing-2.0.md#automated-checks) includes the
command-line test suite and hands-on checks. Use the
[1.3 performance baseline](docs/testing-1.3.md) when comparing Web [Legacy].

## Run a preview alongside an installed release

Use the default Debug configuration in Xcode, or build a locally signed,
optimized preview from the repository root. Quit a running preview before
rebuilding it.

```bash
xcodebuild \
  -project Thinspace.xcodeproj \
  -scheme Thinspace \
  -configuration Release \
  -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath ./build/LivePreview \
  THINSPACE_VARIANT_SUFFIX=.preview \
  CODE_SIGN_IDENTITY=- \
  build
app=./build/LivePreview/Build/Products/Release/Thinspace.app
codesign --verify --deep --strict --verbose=2 "$app"
open "$app"
```

The app and widget share the variant suffix. Debug uses `.debug`, the
preview uses `.preview`, and the default Release build keeps the public
bundle ID and `thinspace://` links. With a shared ID, macOS can resolve
Live Activity requests against an older installed app that lacks the
capability. Renaming a copy in Finder leaves that ID unchanged.

When the installed release uses Default view, the preview copies its view,
provider, selected models and efforts, text size, theme and Live Activity
preference on first launch. CLI history and the Thinspace workspace are shared. Quit other copies
before using the global shortcut. To check the signed build without using
a CLI, choose **Settings → General → Test Live Activity** in Default view,
then switch to another app within five seconds with the Chat Bar closed.

For a separate 2.0 candidate, substitute `./build/ReleaseCandidate` for
`./build/LivePreview` in both paths and use `THINSPACE_VARIANT_SUFFIX=.candidate`.
On first launch the candidate uses the preview’s Default view preferences, if
available. Its URL scheme is `thinspace.candidate://`. The app and widget
need matching suffixes even for local tests.

To use the earlier Prism preview’s settings with a separate identity, set
`THINSPACE_VARIANT_SUFFIX=.prism` and use `./build/PrismRelease` for both
paths. On first launch this build inherits the candidate’s last view and
provider choices. Website sign-ins stay separate. The welcome sheet opens
once per profile and is available again in **Help → What’s New in Thinspace 2.0**.

To try the redesigned Settings and Chat Bar, use
`THINSPACE_VARIANT_SUFFIX=.studio` and `./build/StudioRelease` instead.
Use `CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO` for the local Release ZIP
so the app and widget keep only their declared entitlements. This preview
inherits Prism’s view, providers, model choices, theme, text size,
Live Activity preference, panel layout and website zoom on first launch.
Text capture permission and website sign-ins stay separate. Quit other
Thinspace builds before testing ⌥Space.

## Build a release

From the repository root, build the app and widget together.

```bash
xcodebuild \
  -project Thinspace.xcodeproj \
  -scheme Thinspace \
  -configuration Release \
  -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath ./build/DerivedData \
  ARCHS=arm64 \
  CODE_SIGNING_ALLOWED=NO \
  build
```

For local testing, sign the widget first and then sign the containing app.
These ad hoc signatures are for this Mac. Distribution needs a separate
signing and notarization process.

```bash
app=./build/DerivedData/Build/Products/Release/Thinspace.app
widget="$app/Contents/PlugIns/ThinspaceLiveActivity.appex"
codesign --force --sign - --timestamp=none --generate-entitlement-der \
  --entitlements Activity/ThinspaceLiveActivity.entitlements "$widget"
codesign --force --sign - --timestamp=none --generate-entitlement-der \
  --entitlements Resources/Thinspace.entitlements "$app"
codesign --verify --deep --strict --verbose=2 "$app"
```

Create the local disk image with the signed build. Install [uv](https://docs.astral.sh/uv/)
or put `dmgbuild` 2.0.0 on your PATH. With uv, the first run fetches the pinned
packager. These tools run only on the packaging Mac.

```bash
./scripts/create-dmg.sh \
  "./build/DerivedData/Build/Products/Release/Thinspace.app" \
  ./build
```

The script renders the Finder artwork at 1× and 2×, positions the signed app
and the Applications link, then verifies the disk image before replacing
`./build/Thinspace.dmg`. It can run without Finder automation.

Before distributing a build, open the disk image and check the app signature
from the mounted volume. Use the actual mount path if another copy is open.

```bash
codesign --verify --deep --strict --verbose=2 /Volumes/Thinspace/Thinspace.app
readlink /Volumes/Thinspace/Applications
```

The link should point to `/Applications`. In Finder, check that the arrow
connects the two icons and both names sit above the glass ridges, including
with the path and status bars visible.

<img src="docs/media/Install.webp" width="640" alt="The mounted Thinspace disk image in Finder. A curved arrow points from Thinspace to Applications above a blue glass landscape.">
