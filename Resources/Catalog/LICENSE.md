# Star catalog license

`stars.bin` and `names.json` are derived from the
[HYG Database](https://github.com/astronexus/HYG-Database) v4.1 by David Nash
(astronexus), which combines the Hipparcos, Yale Bright Star, and Gliese catalogs.

They were produced by `scripts/make-catalog.py`. It keeps stars with known
distances under 1,000 parsecs and stores each star's position, absolute
magnitude, color index, and (for named stars) its proper name.

Like the HYG Database, these files are licensed under the
[Creative Commons Attribution-ShareAlike 4.0 International License](https://creativecommons.org/licenses/by-sa/4.0/).
The rest of Starfield is MIT-licensed (see the `LICENSE` file at the root of the repository).
