# Third-party notices

What is linked into the reader of DWG files, `Bridge/dwgbridge`. For OpenCascade and OCCTSwift, which read STEP files,
see the [README](README.md#opencascade).

## acadrust

Version 0.6.9, commit `d43ddeb272ca0288d3b9e12fae8da65a1c47722e`, used without changes. Mozilla Public License 2.0, see
<https://mozilla.org/MPL/2.0/>. The source is available at
<https://github.com/hakanaktt/acadrust/tree/d43ddeb272ca0288d3b9e12fae8da65a1c47722e>.

If you distribute a built copy of PlastiLook, tell its users where that source is. If you change files of acadrust, the
changed files stay under the same license, and their source has to be available too.

## ACadSharp

The DWG code of acadrust is ported and adapted from [ACadSharp](https://github.com/DomCR/ACadSharp).

Copyright (c) 2021 Albert Domenech

MIT License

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

## Other Rust libraries

The versions are those of `Bridge/dwgbridge/Cargo.lock`, the licenses those that each library names in its `Cargo.toml`.
All are permissive. Where there is a choice, PlastiLook takes MIT, and Apache-2.0 for ryu.

| Library | Version | License |
|---|---|---|
| adler2 | 2.0.1 | 0BSD OR MIT OR Apache-2.0 |
| anyhow | 1.0.105 | MIT OR Apache-2.0 |
| bitflags | 2.13.2 | MIT OR Apache-2.0 |
| byteorder | 1.5.1 | Unlicense OR MIT |
| cfg-if | 1.0.5 | MIT OR Apache-2.0 |
| crc32fast | 1.5.6 | MIT OR Apache-2.0 |
| crossbeam-deque | 0.8.8 | MIT OR Apache-2.0 |
| crossbeam-epoch | 0.9.21 | MIT OR Apache-2.0 |
| crossbeam-utils | 0.8.23 | MIT OR Apache-2.0 |
| either | 1.19.0 | MIT OR Apache-2.0 |
| encoding_rs | 0.8.44 | (Apache-2.0 OR MIT) AND BSD-3-Clause |
| equivalent | 1.0.3 | Apache-2.0 OR MIT |
| flate2 | 1.1.11 | MIT OR Apache-2.0 |
| foldhash | 0.2.0 | Zlib |
| hashbrown | 0.17.2 | MIT OR Apache-2.0 |
| indexmap | 2.15.0 | Apache-2.0 OR MIT |
| itoa | 1.0.19 | MIT OR Apache-2.0 |
| libc | 0.2.192 | MIT OR Apache-2.0 |
| memchr | 2.8.4 | Unlicense OR MIT |
| memmap2 | 0.9.12 | MIT OR Apache-2.0 |
| minimal-lexical | 0.2.1 | MIT/Apache-2.0 |
| miniz_oxide | 0.9.1 | MIT OR Zlib OR Apache-2.0 |
| nom | 7.1.3 | MIT |
| oem_cp | 2.1.2 | MIT |
| once_cell | 1.21.4 | MIT OR Apache-2.0 |
| phf | 0.11.3 | MIT |
| phf_shared | 0.11.3 | MIT |
| rayon | 1.12.0 | MIT OR Apache-2.0 |
| rayon-core | 1.13.0 | MIT OR Apache-2.0 |
| ryu | 1.0.23 | Apache-2.0 OR BSL-1.0 |
| scopeguard | 1.2.0 | MIT OR Apache-2.0 |
| simd-adler32 | 0.3.10 | MIT |
| simdutf8 | 0.1.5 | MIT OR Apache-2.0 |
| siphasher | 1.0.6 | MIT OR Apache-2.0 |
| thiserror | 2.0.24 | MIT OR Apache-2.0 |
| web-time | 1.1.0 | MIT OR Apache-2.0 |
| whichever | 0.7.3 | MIT OR Apache-2.0 |

- encoding_rs has data of the WHATWG Encoding Standard under the BSD 3-Clause license.
- foldhash has only the Zlib license: its source must not be passed off as one's own, and changed versions
  must be marked.
- The texts of the licenses are in the package of each library on [crates.io](https://crates.io). If you distribute a
  built copy of PlastiLook, the notices of the MIT, Apache and BSD licenses have to come with it.
- The standard library of Rust 1.101.0 is linked too, with the libraries that come with it. They are covered by Rust's
  own [copyright notice](https://github.com/rust-lang/rust/blob/1.101.0/COPYRIGHT), mostly MIT OR Apache-2.0.

Used only while building, no part of the app:

| Library | Version | License |
|---|---|---|
| multiversion_no_op | 1.0.0 | Apache-2.0 OR MIT |
| proc-macro2 | 1.0.107 | MIT OR Apache-2.0 |
| quote | 1.0.47 | MIT OR Apache-2.0 |
| rustversion | 1.0.23 | MIT OR Apache-2.0 |
| syn | 3.0.10 | MIT OR Apache-2.0 |
| thiserror-impl | 2.0.24 | MIT OR Apache-2.0 |
| unicode-ident | 1.0.27 | (MIT OR Apache-2.0) AND Unicode-3.0 |
| whichever-macros | 0.7.3 | MIT OR Apache-2.0 |
