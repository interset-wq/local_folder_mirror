# Third-Party Notices

`local_folder_mirror` itself is released under the MIT License (see
[`LICENSE`](LICENSE)). It depends on the following third-party packages.
Licenses were verified from the published package archives resolved at
release time; consumers should also review the `NOTICES` asset that Flutter
collects for the full dependency graph of their application.

## Runtime dependencies

| Package | Version constraint | License | Purpose |
| --- | --- | --- | --- |
| [`saf`](https://pub.dev/packages/saf) | ^2.1.2 | MIT | Android Storage Access Framework folder picker and document I/O |
| [`file_selector`](https://pub.dev/packages/file_selector) | ^1.1.0 | BSD-3-Clause | Desktop directory picker |

### Transitive runtime dependencies

| Package | Resolved at 0.3.0 release | License |
| --- | --- | --- |
| `file_selector_android` | 0.5.2+13 | BSD-3-Clause |
| `file_selector_ios` | 0.5.3+7 | BSD-3-Clause |
| `file_selector_linux` | 0.9.4+1 | BSD-3-Clause |
| `file_selector_macos` | 0.9.5+2 | BSD-3-Clause |
| `file_selector_platform_interface` | 2.7.0 | BSD-3-Clause |
| `file_selector_web` | 0.9.5 | BSD-3-Clause |
| `file_selector_windows` | 0.9.3+6 | BSD-3-Clause |
| `cross_file` | 0.3.5+5 | BSD-3-Clause |
| `http` | 1.7.0 | BSD-3-Clause |
| `http_parser` | 4.1.3 | BSD-3-Clause |
| `plugin_platform_interface` | 2.1.8 | BSD-3-Clause |
| `web` | 1.1.2 | BSD-3-Clause |
| Flutter SDK packages | Flutter 3.22+ | BSD-3-Clause |

Development-only and test dependencies (`flutter_test`, `flutter_lints`, and
their transitive test packages) are not required at runtime and are governed
by their own BSD-3-Clause/Apache-2.0 licenses.

## License texts

### `saf` — MIT License

```text
MIT License

Copyright (c) 2022 Vehement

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

### `file_selector` and Flutter packages — BSD-3-Clause

```text
Copyright 2013 The Flutter Authors

Redistribution and use in source and binary forms, with or without modification,
are permitted provided that the following conditions are met:

    * Redistributions of source code must retain the above copyright
      notice, this list of conditions and the following disclaimer.
    * Redistributions in binary form must reproduce the above
      copyright notice, this list of conditions and the following
      disclaimer in the documentation and/or other materials provided
      with the distribution.
    * Neither the name of Google Inc. nor the names of its
      contributors may be used to endorse or promote products derived
      from this software without specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS" AND
ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED
WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE FOR
ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES
(INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES;
LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON
ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
(INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS
SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
```
