# Third-party notices

Dicey-specific code is distributed under the Apache License 2.0 in `LICENSE`.
This does not replace the following upstream notice.

## Omarchy — MIT

`Bar.qml`, `BarModel.js`, and components under `widgets/`, `indicators/`, and
`notifications/` include or adapt Omarchy bar/plugin source (including
`shell/plugins/notifications/`, whose engine originated in Omapager, MIT,
Copyright (c) 2026 Neil Jagdish Patel, https://github.com/omacom/omapager).
Preserve this notice when redistributing those portions. Local modifications
include the island layout, monitor-scale-safe surface remapping, and the
temporary headless notification service.

- Upstream: https://github.com/omacom/omarchy
- Runtime/source reference: Omarchy 4.0.6; upstream `quattro` reference inspected
  at `5eb922f137422ff32a90869a9ba47525a428792d` (not a claim that every imported
  file originated at that exact revision).
- Upstream license: https://github.com/omacom/omarchy/blob/quattro/LICENSE

Copyright (c) David Heinemeier Hansson

Permission is hereby granted, free of charge, to any person obtaining
a copy of this software and associated documentation files (the
"Software"), to deal in the Software without restriction, including
without limitation the rights to use, copy, modify, merge, publish,
distribute, sublicense, and/or sell copies of the Software, and to
permit persons to whom the Software is furnished to do so, subject to
the following conditions:

The above copyright notice and this permission notice shall be
included in all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND,
EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF
MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND
NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE
LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION
OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION
WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.

Qt, Quickshell, Omarchy and system tools are separately installed runtime
dependencies, not bundled binaries. Theme fonts/icons are referenced from the
host installation; no font files, third-party app icons or private screenshots
are distributed here. `preview.png` and `docs/screenshots/` are captures of this
bar rendered on an Omarchy desktop: they show glyphs drawn from the host's
icon font and a thin slice (blurred in the preview) of the stock Omarchy Starship theme
background behind the islands.
