# Native provider marks

Thinspace is an unofficial app. It has no affiliation with Anthropic, Google or OpenAI, and none of these companies sponsors or endorses it. Claude is a trademark of Anthropic PBC. Gemini and Google are trademarks of Google LLC. ChatGPT and OpenAI are trademarks of OpenAI. All provider names, marks, website content and services belong to their respective owners.

Thinspace bundles these marks in `Resources/Assets.xcassets` to identify the corresponding services. The marks belong to their respective owners.

- **Claude** uses Anthropic’s [Claude site icon](https://claude.com/icon.svg) unchanged in both appearances.
- **Antigravity** uses Google’s [full-color icon](https://antigravity.google/assets/brand/logos/antigravity-symbol-full-color.svg) from its [press kit](https://antigravity.google/press/) in both appearances. To preserve the SVG masks and blur filters, render the source directly with `rsvg-convert -w 128` and `rsvg-convert -w 256` for the 1× and 2× PNGs.
- **ChatGPT** uses OpenAI’s [ChatGPT site icon](https://chatgpt.com/cdn/assets/startup-v2/optimized/assets/favicon.6a33781f61.svg). The two SVGs preserve the original path and view box. Asset catalog appearances select the original black and white fills in place of the SVG’s CSS media query. See [OpenAI’s brand guidelines](https://openai.com/brand/).
