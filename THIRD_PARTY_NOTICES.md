# Third-party notices

BrowserHub includes no third-party libraries. It contains design and code moved from the projects below.

## mac-pilot

- Source: the `mac-computer-use` package of [Froloth/mac-pilot](https://github.com/Froloth/mac-pilot): the `browser` MCP tool (`apple_events`, `extension` and `devtools` engines), the Chrome extension and its native messaging host.
- Copyright (c) 2026 oozoofrog.
- Moved so far: `Sources/BrowserKit` (page scripts, CDP engine, devtools engine, daemon socket layout), `Sources/BrowserKit/Extension.swift` and `ExtensionHost.swift` (from `ChromeExtension`, `runNativeHost`, `validateChromeSocketPath`), `chrome-extension/background.js` and `manifest.json` (new key and name), `scripts/install-extension.sh` (from `setup.py` `install_chrome_extension`).
- mac-pilot releases up to 2.3.0 were published under the MIT License; later mac-pilot code is licensed under the GNU General Public License v3.0. The code moved into BrowserHub is distributed under GPL-3.0.

## mac-computer-use upstream

- Parts of the mac-computer-use skill came from an upstream project with the MIT License, Copyright (c) 2026 BrickleRex. The MIT license text and attribution are kept in mac-pilot at `mac-computer-use/skills/mac-computer-use/LICENSE`. Any of that code moved into BrowserHub keeps this notice:

```
MIT License

Copyright (c) 2026 BrickleRex

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```
