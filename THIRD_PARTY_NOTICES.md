# Third-Party Notices

## Mole (not bundled)

MoleGUI does **not** contain, link to, or redistribute any Mole source code or binaries. It only launches the separately installed [Mole](https://github.com/tw93/mole) command-line tool (`mo`, GPL-3.0) as an external process and parses its output. Mole remains under its own license and is installed by the user (`brew install mole`).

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
