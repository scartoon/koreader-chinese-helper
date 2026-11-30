# Data

The plugin's database, `chinesehelper.koplugin/data/chinesehelper.sqlite`, is built by
`tools/build_db.py` and shipped in the release zip, not committed (see the main README). This
folder holds the hand-made and learned inputs it is built from, which are small and are
committed so that a rebuild needs no dataset downloads beyond CC-CEDICT:

| File | Made by | |
|---|---|---|
| `overrides.tsv` | hand | Checked readings that win over every source: a character's default reading (or a default and the runner-up shown when nothing decides, `得 de/děi`), or a word's reading (or `-` to remove a word). Each line says why. A word with a repeated character (撇撇 *piě piě*, #77) is also given a segmentation frequency just above its best split, so it is taken over its halves. |
| `neutral_tone_overrides.tsv` | hand | Words CC-CEDICT gives full tones that Standard Mandarin reads with a neutral syllable: simplified word, numbered pinyin with 5 for the neutral one (`喷嚏 pen1 ti5`), note. Put into CC-CEDICT's matching line as the build reads it, so the drawn pinyin and the popup's word line both show it. |
| `special_curated.tsv` | hand | Unusual readings of common characters in names and historical terms (单于 *chán yú*), with a short note. Always included. |
| `rules.tsv` | `tools/learn_from_cpp.py` | Context rules: char, L or R, the neighbouring character, the reading, the number of training examples (each: at least 5, at least 95% agreeing). |
| `rules_exclude.tsv` | hand | Learned rules `learn_from_cpp.py` must leave out (char, L or R, the neighbour, why): it generates `rules.tsv`, so a bad rule is excluded here rather than deleted there. |
| `uncertain.tsv` | `tools/learn_from_cpp.py` | Characters whose default reading is unreliable when no word or rule decides: char, confidence in the default, the two most likely readings. Below 75% confidence, plus the hand-checked pairs from `overrides.tsv`. |
| `classical.tsv.gz` | `tools/build_classical.py` | The Classical dictionary (#55): 21,292 characters' classical senses (at most five each, as JSON with reading and sources, plus the collated source lines) and 184 variant forms pointing to an entry. Condensed once by Claude Haiku; `build_db.py` (or `build_classical.py --into DB`) writes it into the `classical` and `classical_variant` tables. CC BY-SA 4.0. |

Everything else is generated into `build/` (git-ignored) by `tools/build_data.py` and packed
into the database with CC-CEDICT by `tools/build_db.py`:

- `chars`: every character with its frequency rank and default reading (the most frequent
  reading, weighted by how often the words using each reading occur). A reader's own ranks
  (`tools/build_user_ranks.py`, a file on their device) replace this rank for display only:
  which characters get pinyin, 字频 and crowding. Everything built from the rank here
  (annotatable characters, the `rare` words held in memory) stays as built.
- `words`: 2–4 character words containing a character with more than one reading, or with
  several dictionary readings themselves (东西), or where CC-CEDICT gives a rare character a
  neutral tone that is not its default reading (鼓捣 *gǔ dao*; for a common character, only
  words with a frequency or in pypinyin's list, drawn in learner mode: 时候 *shí hou*, #83), from
  CC-CEDICT and pypinyin's phrase list, with each word's frequency.
- `word_marks`: the reading the popup marks for a word, for the few words where it is not the
  one in `words`: words CC-CEDICT lists both with and without a neutral tone (大爷: *dà yé* is
  drawn above the rare 爷, the popup marks *dà ye* "uncle").
- `special`, `special_guard`: the unusual-readings list (from `special_curated.tsv`, plus words
  found automatically) and the overlap guards that keep it from matching by accident.
- `entries`: CC-CEDICT itself, one row per entry, with numbered pinyin converted to tone marks
  and cross-references made readable: `defs` keeps both forms as CC-CEDICT gives them
  (`variant of 夠|够[gou4]` → `variant of 夠|够 gòu`), `defs_simp` the simplified form for the
  popup's Dictionary text: Simplified (`variant of 够 gòu`, `鮮卑|鲜卑` → `鲜卑`, `95後|95后` →
  `95后`), NULL where nothing changes.
- `fallback`: entries from English Wiktionary and Chinese Wikipedia titles for words CC-CEDICT
  does not have (`tools/fallback_sources.py`). Same columns as `entries` plus `source` ("wikt" or
  "wp"); `syllables` is empty (fallback entries take no part in reading markers); `defs` is the
  source's own text and `defs_simp` the simplified one (NULL when the same).

## Sources and licences

The data is derived from, and distributed under,
[CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/):

- **CC-CEDICT**, © MDBG and contributors, CC BY-SA 4.0 —
  https://www.mdbg.net/chinese/dictionary?page=cc-cedict
- **wordfreq** data by Robyn Speer, CC BY-SA 4.0 — https://github.com/rspeer/wordfreq
- **pypinyin** by mozillazg (character readings and its phrase list, `phrases_dict`), MIT
  License — https://github.com/mozillazg/python-pinyin
- the **CPP polyphone dataset** by Kyubyong Park and Seanie Lee (train split only, for
  `rules.tsv` and `uncertain.tsv`), https://github.com/kakaobrain/g2pM — repository Apache-2.0
  with no separate licence for the sentences, which come from Chinese Wikipedia (CC BY-SA); the
  sentences themselves are not included, only rules and statistics learned from them.
- **Wiktionary** (English Wiktionary's Chinese entries), by Wiktionary contributors, CC BY-SA
  4.0 — https://en.wiktionary.org/ — via kaikki.org's wiktextract extraction,
  https://kaikki.org/dictionary/Chinese/ (Tatu Ylonen, "Wiktextract: Wiktionary as
  Machine-Readable Structured Data", LREC 2022), for the `fallback` table.
- **Chinese Wikipedia** article titles and the titles of the English Wikipedia articles they
  link to, by Wikipedia contributors, CC BY-SA 4.0 — https://zh.wikipedia.org/ — from the
  Wikimedia SQL dumps (`page`, `langlinks`, `page_props`, `categorylinks`, `linktarget`),
  https://dumps.wikimedia.org/zhwiki/, for the `fallback` table; licence
  https://creativecommons.org/licenses/by-sa/4.0/.
- **Wiktionary** again, for the `components` and `component_notes` tables: single-character
  entries' `Han compound`, `liushu` and `Han simp` templates and their etymology text.

Not CC BY-SA, in the `components` table only:

- **Make Me a Hanzi** `dictionary.txt` by Shaunak Kishore, GNU LGPL v3 or later (licence text:
  `chinesehelper.koplugin/LGPL-3.0.txt`) — https://github.com/skishore/makemeahanzi — rows
  whose source is `mmah`. Changes: `hint` dropped; for a simplified character whose
  simplification hid a part, roles dropped; an "ideographic" entry whose hint says "X also
  provides the pronunciation" gets X as its sound part; parts' readings and glosses from
  CC-CEDICT.
- **yi-bai/ids** `ids_lv2.txt` by Yi Bai, MIT License — https://github.com/yi-bai/ids — rows
  whose source is `ids` (structure only).

Rows (and origin texts) containing a character outside the Basic Multilingual Plane are left
out: the device fonts lack most of them.

Changes made to the Wiktionary data: only entries with a Mandarin pinyin reading (mainland
reading first); senses marked only for a non-Mandarin variety (Cantonese, Hokkien, Wu...) dropped;
simplified-form redirect pages and "alternative form of" entries resolved to the entry they point
to; entries whose senses only name places dropped; headwords that are not 1–8 Han characters
dropped; headwords CC-CEDICT has (in either script) dropped; everyday combinations dropped (a
numeral, demonstrative, pronoun, adverb, measure word or particle before a word CC-CEDICT has, or
a locative or particle after one, e.g. 很多, 这次, 一天, 脸上; entries Wiktionary marks historical or
classical are kept) and numerals dropped; senses kept with their qualifiers ("(historical)"), one
"/" between senses, a "/" inside a sense written "／"; the senses kept as written, and a copy
with their Chinese converted to simplified characters (`tools/simplify.py`, OpenCC `t2s`): a
"traditional／simplified" pair is
shortened to its simplified side (`original form of 廩／廪` → `original form of 廪`), a single
character named as a form (`variant of 乾`) and Japanese are left as written, and so is a
character whose simplified form is outside the BMP.

Changes made to the Wikipedia data: articles only (no redirects), titles of 3–8 Han characters
with an English article; disambiguation pages, lists and people dropped; kept only with a
technology, engineering, military or history category; dropped when a category marks the article
as a town, county, district, river, peak, island, station, airport, street, road, railway, school,
university, company, sports team, film, TV drama, album, song, novel, game, anime or manga
(`wikipedia_dump.WP_PLACE`), or as a living thing, mineral or chemical compound
(`wikipedia_dump.WP_NATURE`); other places, organisations and works are kept (glaciers,
observatories, museums, associations, parties, TV series, books); headwords CC-CEDICT has and everyday combinations
dropped; each title under its OpenCC `t2s` and `s2t` forms; the English title as the gloss
(underscores as spaces, Greek letters spelt out, characters KOReader's fonts may not draw taken
out); a reading generated with pypinyin, shown as such.

**MOE's dictionaries** (`chinesehelper.koplugin/data/moe/`, in the release zip, not in git),
built by `tools/build_moe.py`. Not under CC BY-SA: distributed unmodified under CC BY-ND 3.0 TW,
https://creativecommons.org/licenses/by-nd/3.0/tw/, with MOE's usage notes (使用說明).

- 中華民國教育部（Ministry of Education, R.O.C.）。《重編國語辭典修訂本》（版本編號：2026-09-29）網址：http://dict.revised.moe.edu.tw/
- 中華民國教育部（Ministry of Education, R.O.C.）。《成語典》（版本編號：2026-09-29）網址：http://dict.idioms.moe.edu.tw/

Source: MOE's open-data downloads (教育部國語辭典公眾授權網),
https://language.moe.gov.tw/001/Upload/Files/site_content/M0001/respub/index.html. The build
takes the newest dated dictionary zip from each download page (the text, not the 字圖 images)
and the usage notes `reviseddict_10312.pdf`/`.odt` and `idiomsdict_10409.pdf`/`.odt`.

What `moe.sqlite` holds:

- `revised` and `idioms`: MOE's sheets, one row per record, every field, MOE's column names and
  order, rowid = the sheet's row. The only conversions are the format's: the .xlsx's OOXML
  escapes are decoded (`_x000D_` is a carriage return), a cell is stored as the text the sheet
  shows (a formula cell such as 字詞號 `="00083"` as `00083`, numbers as written), an empty cell
  as NULL. Characters MOE could not encode stay as MOE codes them: private-use characters (for
  MOE's 造字 font) and image references such as `&98ab._104_0.gif;`. Nothing is simplified,
  dropped or rewritten; errors are reported to MOE, not fixed here.
- The plugin's own tables, never MOE's text: `revised_keys` and `idioms_keys` (the headword and
  its OpenCC `tw2s` form, pointing to a MOE row, and whether CC-CEDICT has the word; for a
  related idiom its main entry's row, and whether its explanation only names the idiom it
  equals), `revised_hidden` (records with no key: everyday combinations, numerals, headwords
  that are not 1–8 Han characters), `meta` (file names, dates, SHA-256, attribution, counts).

The popup's text is chosen and laid out from MOE's fields in `ch_moe.lua` at display time (a
part-of-speech line joined to the sense after it; the 成語典's short line and Origin & Usage
view, its editorial marks left out); `tests/test_moe_data.py` checks the stored fields against
MOE's files with an independent reader.

**CBDB** (`chinesehelper.koplugin/data/cbdb/`: `chinesehelper-cbdb.sqlite` and `LICENSE.txt`,
in the release zip since 2.30.0, not in git), built by `tools/build_cbdb.py`. Not under
CC BY-SA: CC BY-NC-SA 4.0, https://creativecommons.org/licenses/by-nc-sa/4.0/, with
`LICENSE.txt` (credit, licence, release, checksum, changes) next to the file.

- The China Biographical Database (Harvard University, Academia Sinica, Peking University) —
  https://cbdb.hsites.harvard.edu/ — its standalone release CBDB_20250520 as SQLite,
  https://huggingface.co/datasets/cbdb/cbdb-sqlite/tree/main/history/CBDB_20250520, within the
  current standalone release CBDB BJ 20260602 (649,533 people; the build checks the count),
  which section 1 of the CBDB Data Licensing Terms,
  https://cbdb.hsites.harvard.edu/cbdb-data-licensing-terms, puts under CC BY-NC-SA 4.0. CBDB's
  newer snapshots are not used. CBDB confirmed non-commercial use on 2026-11-29 (#91).
- Used (#87, #89, #92): well-known people (`BIOG_MAIN` names of 3+ characters that another
  dictionary has, 10+ records), `OFFICE_CODES` names of 3+ characters of every dynasty (modern
  titles left out, glosses cut at 50 characters) and `TEXT_CODES` titles of 2–8 characters,
  condensed into one entry per name; tones added to CBDB's pinyin from CC-CEDICT; simplified
  headwords (OpenCC `t2s`) and simplified text for simplified display.
- Tables: `fallback` (people and offices; `covered` = 1 for headwords CC-CEDICT has),
  `cbdb_books` and `meta` (release, file, SHA-256, counts, licence, changes).

Not part of this data, never committed or released: two optional dictionaries that
`tools/build_xinhua.py` and `tools/build_moegirl.py` build into separate files for the user's
own device.

- **Xinhua idioms**, `data/idiom.json` of chinese-xinhua — https://github.com/pwxcoo/chinese-xinhua
  (the repository's MIT licence covers its code; the text is scraped from a published
  dictionary). Used: idioms of 4–8 Han characters with their explanation, derivation and
  example; punctuation lost in scraping put back where that is reliable (`tools/chengyu.py`),
  symbols standing for lost text shown as …. Headwords also indexed under OpenCC `s2t`.
  Idioms CC-CEDICT has get no fallback row.
- **Moegirlpedia**, 萌娘百科 — https://zh.moegirl.org.cn — by its contributors, CC BY-NC-SA 3.0 CN —
  https://creativecommons.org/licenses/by-nc-sa/3.0/cn/ — read from a third party's offline
  snapshot, zhmoegirl-20230507-alpha.slob,
  https://github.com/aisuneko/dicts_for_aard2/releases/tag/moegirl-alpha (listed on
  https://github.com/itkach/slob/wiki/Other-projects). Used: pages (not redirects) whose title
  is 2–8 Han characters and whose opening sentence describes a term and names internet, forum or
  danmaku usage (`tools/moegirl_slob.py`), less a hand-checked exclusion list of characters,
  people, works, companies and plain words (`fallback_sources.MOEGIRL_EXCLUDE`); the opening
  sentence, and the next when the first is short, with 黑幕 (hidden text), struck-through text and
  characters KOReader's fonts may not draw taken out; a reading generated with pypinyin, shown
  as such. Titles CC-CEDICT has dropped.

Changes made: characters ranked by summed word frequency; default readings chosen by the
frequency of the words using each reading (neutral readings CC-CEDICT lists as entries of their
own, such as the particles 啦 *la* and 得 *de*, are candidates too, and the default where
`overrides.tsv` says so); numbered pinyin converted to tone marks; pypinyin
phrases merged in (first reading of each syllable; where both sources have a word and disagree,
CC-CEDICT is kept unless it differs only by a neutral tone on a rare character); 一 and 不 kept at
their dictionary tones (pypinyin writes the spoken tone changes); a rare character's neutral tone
after a word's first syllable kept, over pypinyin's full tone, where CC-CEDICT gives the word only
that way (刺猬 *cì wei*), and words added for it where the neutral tone is not the character's
default (鼓捣 *gǔ dao*); other neutral tones on rare characters (CC-CEDICT lists the word both
ways, 大爷 *dà yé* / *dà ye*, or pypinyin's phrase list has one) replaced by the character's toned
reading with the same letters (the tone the word's other CC-CEDICT reading gives it first, then
the character's default); erhua *r* left as it is; for words with several
CC-CEDICT readings, proper names included, the one pypinyin's phrase list gives when it gives
one of them, else an ordinary reading before a proper name and, for words of common characters
only, the neutral-tone one, else the first, with hand-checked readings in `overrides.tsv` over
all of these; where the reading drawn above a rare character is another of the word's readings,
the one the popup marks kept separately (`word_marks`); each word's frequency added; CC-CEDICT
cross-references reformatted; everything stored in SQLite.

## Versions used

The release database was built on 2026-11-13 from:

| Source | Version |
|---|---|
| CC-CEDICT | release dated **2026-11-09T04:23:50Z**, 125,397 entries (`cedict_1_0_ts_utf-8_mdbg.txt.gz`, SHA-256 `2e8921a90b9abdca2ce78b8a6af104368f848681b7afe8020043f500fbe0238a`) |
| wordfreq | 3.1.1 |
| pypinyin | 0.55.0 |
| CPP dataset | train split, as fetched by `tools/learn_from_cpp.py` |
| Wiktionary | English Wiktionary dump of **2026-10-01**, kaikki.org extraction of 2026-10-30 (wiktextract 19f9a30), `kaikki.org-dictionary-Chinese.jsonl.gz`, SHA-256 `9663c01322014cea417fbe4812cc073ca2d6a6998946edb244bf4f26853819c9`; 60,950 fallback rows |
| Chinese Wikipedia | zhwiki dump of **2026-11-01** (`zhwiki-latest-*.sql.gz`, fetched 2026-11-11); 39,122 fallback rows |
| Make Me a Hanzi | commit `618dbab` (2018-10-16), `dictionary.txt`, SHA-256 `744bb05d5b0742e9ee35c37791f94d56a173349b3367569e7ca11e510364d203` |
| yi-bai/ids | commit `2597437` (2026-10-31), `ids_lv2.txt`, SHA-256 `b728e92679a9cb18a8f67f55f654f03875791dc34f6bab41ed1d4b4116bea7d6` |
| Components | 13,362 characters, 6,591 origin texts (from the Wiktionary file above and these two) |

`tools/build_db.py` prints the CC-CEDICT date, entry count and checksum, the Wiktionary dump
date, extraction date and checksum and the Wikipedia dump date, and records them with the
wordfreq and pypinyin versions in the database's `meta` table; update this table whenever
the release database is rebuilt. mdbg.net, kaikki.org and dumps.wikimedia.org/zhwiki/latest/
only serve the current files, so keep copies of them if an exact rebuild matters.

MOE's dictionaries and CBDB (`data/moe/` and `data/cbdb/`, bundled; `tools/build_moe.py` and `tools/build_cbdb.py` print these):

| Dictionary | Built | Source | Records | Keys |
|---|---|---|---|---|
| 重編國語辭典修訂本 | 2026-11-26 | `dict_revised_2015_20260929.zip`, SHA-256 `65a24fff76d0fbfa078541f39761bb9f302bdf7ad6bb48be4ce1052d1b49f609` | 163,909 | 153,140 (90,519 not in CC-CEDICT) |
| 成語典 | 2026-11-26 | `dict_idioms_2020_20260929.zip`, SHA-256 `33dc230ceb126cccfe3dc6e17e3b38b99618b8d6c6ff85ee911493065dc2850e` | 5,489 | 5,474 (3,705 not in CC-CEDICT) |

| CBDB | 2026-11-29 | `CBDB_20250520.db` (standalone release CBDB_20250520), SHA-256 `58f2668e6a1b0b170d74be7b2ad6790eaac905763b0b0d4f0f360bea3d0e9aca` | 398 people, 25,667 office titles, 33,323 book titles | 209 for words CC-CEDICT has |

For reference, the user files built here (not distributed):

| File | Built | Source | Rows |
|---|---|---|---|
| Xinhua idioms | 2026-11-13 | chinese-xinhua commit 8de1001 (2018-12-16), `idiom.json` SHA-256 `1d4b4f454ce1c416d6a1ab2369d6e66c0ff99e04390172eef70790499e21ce19` | 30,212 idioms (23,485 fallback rows) |
| Moegirlpedia | 2026-11-12 | `zhmoegirl-20230507-alpha.slob` (snapshot 2023-05-07), SHA-256 `75e246cf8e601e389ff72edfe0ced2ded5095347f103316b282883c707af36f8` | 352 |
