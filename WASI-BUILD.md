# WASI build

This branch builds `xmllint` from libxml2 2.15.4 as a WebAssembly component for
WASI Preview 2 (`wasm32-wasip2`), for the Lodebear sandbox. It is upstream
libxml2 plus a few guarded lines in six source files.

## Toolchain

Set `WASI_SDK_PATH` to wasi-sdk 35. Check out `lodebear/wasi-libc` alongside
this repository and build its Preview 2 sysroot:

```sh
../wasi-libc/build-wasi-libc.sh
```

The sysroot defaults to `../wasi-libc/sysroot-wasip2`. Export an absolute
`WASI_SYSROOT` to use a different one.

A git checkout has no `configure` script. The first build runs
`autoreconf -fi`, which needs autoconf, automake, libtool and pkg-config.
Delete `configure` to run this step again.

## Build

```sh
WASI_SDK_PATH=/path/to/wasi-sdk ./build-libxml2-wasi.sh
```

The result is `build-wasip2/xmllint`. The static library is
`build-wasip2/.libs/libxml2.a`. Other settings:

| Variable | Default | Meaning |
| --- | --- | --- |
| `WASI_SYSROOT` | `../wasi-libc/sysroot-wasip2` | Preview 2 sysroot |
| `LIBXML2_BUILD_DIR` | `build-wasip2` | Out-of-tree build directory |
| `JOBS` | `8` | Parallel make jobs |
| `CFLAGS` | `-O2` | Compiler flags |

The build uses autotools and not CMake, as the other ports do. `configure`
needs no toolchain file and no prepared answers. The configure step runs once
per build directory. Delete the directory after changing the toolchain, the
compiler flags or the configure options.

The build has no third-party library: zlib, ICU and readline are off, as they
are upstream by default. Python, modules and threads are off as well. Only
`xmllint` is built, not `xmlcatalog` or the test programs.

## What is changed

Each change applies only when the compiler defines `__wasi__`.

- `xmllint.c`: `--c14n`, `--c14n11` and `--exc-c14n` write the complete
  result. Upstream calls `write()` once, and a WASI stream takes at most
  64 KiB in one call.
- `encoding.c`: a character that the output encoding does not have becomes a
  character reference such as `&#8364;`. The `iconv()` of wasi-libc writes `*`
  for it and reports no error.
- `xpath.c`, `c14n.c`, `relaxng.c`: limits for nested calls. A host stops a
  guest whose call stack is full, and the user sees a trace and no message.
  Wasmtime gives a guest 512 KiB by default.
- `parserInternals.c`: the message for a URL says "Network access is not
  supported" and not "No such file or directory".

The linker reserves 1 MiB for the stack in linear memory. The default of
64 KiB is too small for canonical XML of a deeply nested document.

## Runtime contract

The component imports only standard WASI 0.2 interfaces: `wasi:cli`,
`wasi:io`, `wasi:clocks`, `wasi:filesystem` and `wasi:random`. It needs a host
that supports `wasi:cli/exit.exit-with-code` for the exit statuses:

| Status | Meaning |
| --- | --- |
| 0 | Success |
| 1 | Wrong use of an option, no file, a failed `--xinclude`, or a document that is not well-formed with `--stream` |
| 2 | The DTD of `--dtdvalid` cannot be read |
| 3 | The document is not valid |
| 4 | The document cannot be read, or it is not well-formed |
| 5 | The schema cannot be read |
| 6 | The output cannot be written |
| 7 | The `--pattern` expression is wrong |
| 9 | Not enough memory |
| 10 | The XPath expression is wrong |
| 11 | The XPath result is empty |

Older releases return 1 for a document that is not well-formed and 10 for an
empty XPath result. `--valid` returns 0 with a message when the document has no
DTD, or when its DTD cannot be read. `--postvalid` and `--dtdvalid` do not.

`--format` indents with two spaces. The environment variable `XMLLINT_INDENT`
changes the text for one level.

The build has no network access. It imports no socket interface, and libxml2
2.15 has no HTTP client. A document, DTD, schema or entity with an `http://`,
`https://` or `ftp://` address fails at once with a message. `--nonet` is
accepted and changes nothing. `--path DIRECTORY` finds the last part of such an
address in a local directory.

External files on disk are read when an option asks for them: `--noent` for
entities, `--valid`, `--loaddtd` and `--dtdvalid` for a DTD, `--xinclude` for
included files. A relative name starts at the directory of the document.

Encodings in the XML declaration: libxml2 converts UTF-8, UTF-16 (with a byte
order mark), ISO-8859-1, windows-1252 and US-ASCII itself. The `iconv()` of
wasi-libc adds ISO-8859-2 to -16, windows-1250 to -1258, KOI8-R, KOI8-U, the
code pages 437, 850 and 866, TIS-620, Shift_JIS, EUC-JP, ISO-2022-JP, GB2312,
GBK, GB18030, Big5 and EUC-KR. All of them work for `--encode` too, except the
last five, which fail with status 6 and write nothing.

Limits against hostile input:

| Input | Limit |
| --- | --- |
| Nested elements | 256, or 2048 with `--huge` |
| Entity expansion | Maximum amplification factor, see `--max-ampl` |
| Nested parentheses or predicates in XPath | about 100 |
| Terms in one XPath expression | about 1000 |
| Canonical XML with `--huge` | 1000 nested elements |
| `--relaxng` | about 260 nested elements, about 95 when the grammar uses `interleave` |

Input above a limit gets an error message and a status that is not 0. `--huge`
does not turn off the limit for entities. For `--relaxng` the last line then says "validation generated an
internal error": the document can still be valid. `--stream --relaxng` has no
such limit.

Not available in this build:

- `--schematron`, which upstream turned off by default in 2.15, and
  `--compress` and compressed input, which need zlib;
- options of older releases that 2.15 does not have: `--htmlout`, `--nowrap`,
  `--chkregister`, `--testIO`, `--debugent` and `--pushsmall`. `--noerr` has
  never existed. An unknown option prints the usage text and returns 1;
- an option that hides parser errors. `--nowarning` hides warnings only. HTML
  with many errors gives at most 100 of them, about 20 KB on standard error.
  Redirect standard error to a file;
- `--output` together with `--c14n`, `--c14n11` or `--exc-c14n`: upstream
  ignores the file name and writes to standard output;
- a line editor for `--shell`. It reads commands from standard input, one per
  line, and prints its prompt between the results;
- a system catalog. `XML_CATALOG_FILES` can name one;
- schemas in which more than about 1000 RELAX NG definitions or 2000 XSD types
  form one chain of references: the runtime stops the program. The large
  schemas of DocBook, OpenDocument and TEI need less than half of the stack.

## Test

`wasi/test-libxml2-wasi.sh` runs the component under the wasmtime CLI in a
temporary directory. It checks formatting, canonical XML, XPath, HTML, the
shell, validation, external entities, encodings, 5 MB of output, entity
expansion, deep nesting, messages and exit statuses.

```sh
WASMTIME=/path/to/wasmtime ./wasi/test-libxml2-wasi.sh
```

The upstream test suite can run as a guest as well. Build it with
`make runtest` in the build directory, with the environment of the build
script, and start it under wasmtime in a directory that has copies of `test`
and `result`. All of its 3386 tests pass. The native program has 24 more, which
upstream limits to Linux.
