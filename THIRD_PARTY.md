# Third-party material

ICHOR's original source is distributed under the [Apache License 2.0](LICENSE).
The following materials have their own terms.

| Material | Where it enters the project | Terms |
| --- | --- | --- |
| [Unicode 17.0](https://www.unicode.org/Public/17.0.0/ucd/) | Character width and emoji tables in [width.blood](width.blood) and [unicode.blood](unicode.blood) | [Unicode License v3](notices/blood/UNICODE-LICENSE.txt) |
| [Blood 0.0.23](https://github.com/anomalyco/blood/releases/tag/v0.0.23) | Runtime and standard library used by compiled ICHOR programs | [MIT](notices/blood/LICENSE) and [upstream notices](notices/blood/THIRD-PARTY-NOTICES.md) |
| [Aion](brand/aion/README.md#use-of-the-artwork) | App icon and project artwork by Neky | Separate artwork terms |

The files under [notices/blood](notices/blood) are verbatim copies from Blood 0.0.23.
Its Unicode notice also covers the Unicode data used here. The complete upstream list
is included for reference. Which components a particular build links depends on the
compiler and target.

`make app` places these notices under `Contents/Resources/Licenses`. For a standalone
executable or static library distribution, carry over the applicable notices to the
product's legal materials. Review them again when changing the toolchain.

The optional comparison adapters for [Alacritty](benchmarks/alacritty),
[Ghostty](benchmarks/ghostty), [kitty](benchmarks/kitty) and [vt100](benchmarks/vt100)
use separately built tools. The default ICHOR terminal does not link them.
Their upstream code and dependencies retain their own licenses.
