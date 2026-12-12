# Third-party notices

BrowserKit includes no third-party libraries. Since BH-7.3 the root package builds the automated Chrome targets merged from FrolothBrowser (BH-7 in [docs/MIGRATION_PLAN.md](docs/MIGRATION_PLAN.md#bh-7-frolothbrowser-통합)), so `browserctl` (which carries their commands since BH-7.4b) links the Apple packages listed under "Apple Swift package dependencies". BrowserHub contains design and code moved from the projects below.

## mac-pilot

- Source: the `mac-computer-use` package of [Froloth/mac-pilot](https://github.com/Froloth/mac-pilot): the `browser` MCP tool (`apple_events`, `extension` and `devtools` engines), the Chrome extension and its native messaging host, and the US key tables and input event posting of `Accessibility.swift` that the `apple_events` engine uses.
- Copyright (c) 2026 oozoofrog.
- Moved so far: `Sources/BrowserKit` (page scripts, CDP engine, devtools engine, daemon socket layout), `Sources/BrowserKit/Extension.swift` and `ExtensionHost.swift` (from `ChromeExtension`, `runNativeHost`, `validateChromeSocketPath`), `chrome-extension/background.js` and `manifest.json` (new key and name), `scripts/install-extension.sh` (from `setup.py` `install_chrome_extension`).
- mac-pilot releases up to 2.3.0 were published under the MIT License; later mac-pilot code is licensed under the GNU General Public License v3.0. The code moved into BrowserHub is distributed under GPL-3.0.

## FrolothBrowser

- Source: [Froloth/FrolothBrowser](https://github.com/Froloth/FrolothBrowser) (`froloth-browser`, `froloth-browserd`, the terminal browser), imported with its Git history (BH-7); its targets sit in the root `Sources/` and `Tests/` and its documents in `docs/automated-chrome/`.
- Copyright (c) 2026 oozoofrog.
- FrolothBrowser had no license file. The imported code is distributed under GPL-3.0 (owner decision, 2026-12-12).
- It uses [TerminalUI](https://github.com/Froloth/TerminalUI), a Froloth-owned package by the same author, as a package dependency. TerminalUI stays a separate repository.

## Apple Swift package dependencies

The root `Package.swift` depends on these SwiftPM packages for the merged engine targets, `HubDaemon` and the executables; BrowserKit does not. SwiftPM fetches them at build time; their code is not copied into this repository. The owner allows Apple Swift packages (2026-12-12); other third-party packages are not used.

| Package | Version (`Package.resolved`) | License |
| --- | --- | --- |
| [apple/swift-nio](https://github.com/apple/swift-nio) | 2.106.0 | Apache-2.0 |
| [apple/swift-argument-parser](https://github.com/apple/swift-argument-parser) | 1.8.2 | Apache-2.0 with Runtime Library Exception |
| [apple/swift-atomics](https://github.com/apple/swift-atomics) (through swift-nio) | 1.3.1 | Apache-2.0 with Runtime Library Exception |
| [apple/swift-collections](https://github.com/apple/swift-collections) (through swift-nio) | 1.7.7 | Apache-2.0 with Runtime Library Exception |
| [apple/swift-system](https://github.com/apple/swift-system) (through swift-nio) | 1.9.1 | Apache-2.0 with Runtime Library Exception |

Copyright for each package belongs to Apple Inc. and the respective project authors. The Apache License 2.0 is at https://www.apache.org/licenses/LICENSE-2.0.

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
