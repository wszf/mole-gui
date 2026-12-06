# Third-Party Notices

## Mole (bundled, GPL-3.0)

MoleGUI bundles an unmodified copy of [Mole](https://github.com/tw93/Mole) **1.75.0** (tag [`V1.75.0`](https://github.com/tw93/Mole/tree/V1.75.0), licensed under the GNU General Public License v3.0) inside the application bundle at `MoleGUI.app/Contents/Resources/mole/`.

- **What is shipped:** Mole's unmodified shell scripts (`mo`, `mole`, `bin/*.sh`, `lib/**`) and the official prebuilt macOS `arm64` Go helper binaries (`bin/analyze-go` and `bin/status-go`, built from `./cmd/analyze` and `./cmd/status` in the upstream tag).
- **Pinned version / tag:** `1.75.0` (`V1.75.0`)
- **Verified archive SHA-256 checksums** (pinned in `Scripts/mole-runtime.env`):
  - Source archive (`https://github.com/tw93/Mole/archive/refs/tags/V1.75.0.tar.gz`):
    `120a3ebaf9102a64c1ae12ee1fd3bac34db2b6380ac58993dafb2c18c5862594`
  - Official `arm64` Go helper binaries (`https://github.com/tw93/Mole/releases/download/V1.75.0/binaries-darwin-arm64.tar.gz`):
    `d1f1dc554a6e525cecf1eb0f7d41be7559a4b827b7bd698eb4dc758c9d356b39`
- **In-app license & source offer:** The full GPL-3.0 license text and source attribution ship inside the app bundle at `Contents/Resources/mole/LICENSE` and `Contents/Resources/mole/SOURCE.txt`.
- **Separation / aggregation:** MoleGUI itself is licensed under the MIT License (`LICENSE`). MoleGUI does not link against Mole's code; it merely aggregates the unmodified Mole CLI inside the app bundle and invokes it as a separate external process via `posix_spawn`, parsing its CLI output. Mole remains solely under the GPL-3.0 license.
- **Corresponding source & affiliation:** The corresponding source code for the bundled Mole runtime is publicly available at [https://github.com/tw93/Mole/tree/V1.75.0](https://github.com/tw93/Mole/tree/V1.75.0) (with archive hashes above). MoleGUI is an unofficial third-party GUI and is not affiliated with or endorsed by the Mole project or its authors.

## AppCleaner

The uninstaller's interaction model (drag an app in, list its related files, move them to the Trash) is inspired by [AppCleaner](https://freemacsoft.net/appcleaner/). No AppCleaner code is used.


MoleGUI is implemented natively in Swift/SwiftUI. Certain Disk Analysis UX workflows and macOS bulk directory scanning / on-disk SQLite index approaches (marking items with Space, parent-subsumes-child marking, Review workflow, Trash-first removal feedback, middle-collapsing breadcrumbs, 80-item directory paging, path-based disk category classification inspired by `src/disk.ts`, `getattrlistbulk` directory traversal with `fstatat` mount-point verification and `SF_DATALESS` handling, and bounded-memory SQLite node indexing with `mmap_size=0` and bottom-up rollup inspired by `index.rs`) are inspired by:

## DiskTree (design inspiration; MIT)

- Repository: https://github.com/huacnlee/disktree (and upstream `tobi/disktree` macOS bulk scanner)
- License: MIT License

```text
MIT License

Copyright (c) 2026 Jason Lee
Copyright (c) 2026 Tobi Lütke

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
