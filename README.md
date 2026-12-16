<img src="Docs/AppIcon.png" width="112" align="right" alt="A kangaroo peeking over a table">

# CSV Peek

**Open, filter and edit large delimited files on your Mac.** CSV Peek is a free, open-source app from [Mela Roo Inc.](https://melarooinc.com/tools/). It works locally, without an account or file uploads.

[**Download for Mac**](https://github.com/Mela-Roo-Inc/csv-peek/releases/latest) · [Try the sample CSV](Examples/Sample%20Orders.csv) · [Benchmarks](Performance.md) · [MIT license](LICENSE)

![CSV Peek showing five sample orders sorted by amount, with formatted dates, leading zeros and status labels](Docs/Sample.png)

## Install

Requires macOS 14 Sonoma or later on Apple silicon or Intel. The universal app is signed by Mela Roo Inc. and notarized by Apple.

**Download** the DMG from [Releases](https://github.com/Mela-Roo-Inc/csv-peek/releases/latest), open it and drag CSV Peek into Applications. A ZIP and SHA-256 checksums are also available.

**Homebrew** users can install from the official Mela Roo tap. The first command trusts only the CSV Peek cask. Skip it if your version of Homebrew has no `trust` command.

```sh
brew trust --cask mela-roo-inc/tap/csv-peek
brew install --cask mela-roo-inc/tap/csv-peek
```

<img src="Docs/Icons.png" width="282" align="right" alt="CSV Peek app, teal CSV file and purple TSV file">

Finder can show a teal **CSV** or purple **TSV** document icon when CSV Peek is your chosen app for that format. The labels distinguish the files even without color.

To make CSV Peek your default for CSV files, select a CSV in Finder, choose **Get Info → Open With → CSV Peek** and click **Change All**. You can keep your usual editor for plain text.

## First look

Open [Sample Orders](Examples/Sample%20Orders.csv) with ⌘O. Click **Amount** twice to put the largest orders first. Press ⌘F, type `Status=Complete sort:-Amount` and press Return. The two completed orders stay visible, with the larger one first. Click **Reset View** to see all five.

Double-click a cell to edit it. **Save** keeps every record in the original order. **Export Current View** writes the filtered and sorted rows to a new file.

In a [local benchmark](Performance.md) on an M4 Max, CSV Peek indexed a 916 MB tab-delimited file with 3.9 million rows in 1.48 seconds. Sorting the indexed Count column took a median of 24.87 ms across 12 runs through offscreen GPU completion. Results depend on the file, hardware and operation.

## Opening a large tab-separated text file

Press ⌘O and select the original `.txt` or `.tsv`, or drag it into a CSV Peek window. No conversion is needed. Check for **Tab** in the bottom-right menu. If detection chose another separator, choose **Separator → Tab**. Use **First Row → Show as Data** if the file has no column names and the first record was mistaken for a heading. Leading zeros are preserved in the source.

The first rows appear as indexing begins. You can press a heading during indexing. Once indexing finishes, the app sorts the whole file in the background. If you change direction while it sorts, the latest arrow wins. After the first ungrouped sort, the app can reuse both orders. A new column, a filter, a search, an edit or a reload can require a fresh scan. Grouped views calculate order within groups separately.

## Search by heading

Press ⌘F and start typing a column name. Select it with Tab or click a suggestion. The arrow keys move through the list and Escape dismisses it. A heading can contain spaces. If names are duplicated or contain operators, the suggestion includes a positional token such as `#3`.

| Type | Result |
| --- | --- |
| `R03` | Searches the full row as before. |
| `Region:R03` | Matches values containing R03 in Region only, including R030. |
| `Region=R03` | Matches the complete value in Region, ignoring case. |
| `Record ID=000000193` | Compares the original ID text, including its zeros. |
| `Count>100` | Matches numbers greater than 100. Use `<` for less than. |
| `Region=R03 sort:-Count` | Press Return to keep Region=R03 and sort the matches by Count, largest first. |
| `sort:Count` | Press Return to sort Count in ascending order. |

Choosing the colon or equals button inserts the operator. The two arrows sort directly. A trailing sort command moves to the column heading when applied. The search box holds one filter, which combines with the other column filters and pending edits. If the file has a column named Sort, its name takes precedence and the sort arrows remain available. Click Reset View to clear filters and ordering.

## Everyday use

| Task | How |
| --- | --- |
| Sort | Click a column heading to sort ascending. Click it again to reverse the order. Right-click and choose Clear Sort to restore source order within each group. |
| Show column filters | Click Filters beside the search field. Click a column’s filter icon to see its values and row counts. Clicking the heading still sorts. |
| Search and select values | Type to narrow the list. Click anywhere on a value row to check or uncheck it, then click Apply. Checked values remain selected across searches. Select Matches adds all visible matches. Use Apply Matches for a text search. |
| Clear a filter | Click its filled icon and choose Clear Filter. Hiding filter buttons keeps active filters visible and applied. |
| Group, format or set a condition | Right-click or Control-click a heading, or press ⌘K for the selected column. Click a group to toggle it. Space or Return toggles a selected group. |
| Search the file | Press ⌘F. Search uses the original text including pending edits. For example, search for 9801 to find a value displayed as $9,801.90. |
| Combine filters | A row can match any checked value within one column and must pass every filtered column. The list reflects other active filters, global search and edits. Right-click a heading for Filter by Condition, or a cell to filter to that value. Each new rule replaces the filter on its own column. |
| Restore file order and all rows | Click Reset View or press ⇧⌘R. |
| Jump to a source row | Press ⌘L. This resets sorting, grouping and filters. |
| Check the suggested format | Click Smart Format or press ⌘I. Choose a column to see the evidence, preview and override. ⇧⌘T switches between Smart and Original. |
| Fix an incorrect file interpretation | Use the bottom-right menu for the first row, separator and text encoding. Save or undo edits before changing these. |
| Read or copy | Select a cell and press Space to inspect the full text. ⌘C copies the original cell. ⇧⌘C copies a tab-delimited row. |
| Edit | Double-click a data cell or press Return. Apply Edit updates the working copy. Use ⌘Z or ⇧⌘Z to undo or redo before saving. |
| Save | ⌘S writes all rows in source order. ⇧⌘S saves and opens a separate copy. |
| Export | File → Export Current View writes matching rows in the displayed sort and group order, including collapsed rows. It excludes group headings and keeps original cell text plus edits. |

## How it works

CSV Peek reads a sample of up to 128 KiB and examines up to 128 data rows for column formatting. Suggestions use local rules, header hints and observed values. It keeps ambiguous dates as text, preserves leading zeros, and avoids rounding. Appearance, sorting and filters belong to the window. CSV files hold the data only.

One Metal surface draws the visible table body, including text, group rows, badges, separators and selection. Core Text shapes new strings at the display scale and Metal reuses them from a texture atlas. AppKit retains the table geometry, headers, accessibility, keyboard and pointer dispatch, value picker, menus, toolbar and editing sheets. If Metal is unavailable, the table can draw native cells. [Local measurements and scope](Performance.md) describe the tested paths.

The reader indexes record boundaries in the background. It reuses the decoded sample and keeps the current and previous display pages in view order. Each page holds previews for visible columns and nearby rows. On larger documents, it reads nearby rows on a background task. The raw data for edits and saving stays separate. Files up to 32 KiB keep their exact bytes for small queries. Larger queries run in the background, with a 60 ms typing delay only for nonempty search on files over 4 MiB. A plain view needs roughly eight bytes per row for offsets plus buffers, sample data and visible cells. Sorting and grouping use additional memory proportional to matching records and their keys. Each window caches up to eight ungrouped column orders, with a combined limit of 128 MiB of row indices for both directions. At 3.9 million rows, two full column orders fit. The limit excludes temporary sorting keys and the active result. Global search runs after indexing. The app reads regular files and reloads on ⌘R. It does not follow a live append stream.

For UTF-8 and Windows-1252 files of at least 1 MiB, indexing also prepares up to four predicted numeric columns within a 128 MiB budget for working keys. Dense ranges use a stable counting sort on demand. Wide ranges store compact ordered row numbers at open. The compact index handles blanks, signed numbers, up to 12 integer digits and six decimal places, simple dollar amounts and percentages. Unsupported values, edits in the sorted column, grouped views and unindexed columns use the general comparison path. Preparing keys and orders adds work during opening and uses memory in addition to the row offsets and sort cache.

Supported formats include comma, tab, semicolon and pipe separators, quoted newlines, doubled quotes, UTF-8, Windows-1252 and BOM-marked UTF-16. The file menu also opens TSV, TAB, TXT and PSV files. The app declares support for CSV and TSV in Finder. It leaves the default plain-text editor alone. Records over 32 MiB are rejected. Files with more than 1,024 columns show the first 1,024 and open read-only. An unclosed quoted field at the end of a file also disables edits. Editing is for data cells and preserves the existing row structure.

Saving writes a temporary file on the destination volume, copies unchanged bytes, replaces only edited cell spans, checks the source for changes and replaces the destination. A save that cannot represent an edited character in the source encoding fails. Avoid concurrent external edits. An external replacement blocks overwriting the source path.

## Build and test

Run from this directory using Xcode with Swift 6 and the Metal toolchain installed. The build compiles Resources/Grid.metal and embeds Grid.metallib. The build script emits a staged .app under .build and defaults to local ad hoc signing. Set SIGNING_IDENTITY to the desired Developer ID Application certificate name for a signed, timestamped build. Building alone does not install or change the default app.

```sh
swift test -c release
./build.zsh
python3 Tools/sample.py .build/benchmark.csv 1000000
python3 Tools/sample.py .build/orders-50.csv 50
PEEK_BENCH="$PWD/.build/benchmark.csv" PEEK_GRID_BENCH="$PWD/.build/orders-50.csv" swift test -c release
PEEK_MILLION_CSV="$PWD/.build/benchmark.csv" swift test -c release --filter millionCSV
# Optional 916 MB tab-separated fixture
python3 Tools/large_sample.py .build/large-synthetic.txt
PEEK_LARGE_TSV="$PWD/.build/large-synthetic.txt" swift test -c release --filter largeTSVSort
python3 Tools/large_sample.py .build/wide-numbers.tsv --sparse
PEEK_SPARSE_TSV="$PWD/.build/wide-numbers.tsv" swift test -c release --filter sparseNumericSort
```

The sample generator requires an unused path. Without PEEK_BENCH, the benchmark test skips its workload. The automated suite covers parsing, encodings, quoted records, header detection, search, display formats, sorting, full-row filter clicks, grouped filtered edits, save/export fidelity and external changes. The million-row benchmark measures the reader. PEEK_GRID_BENCH enables the separate 50-row layout and offscreen GPU benchmarks. PEEK_MILLION_CSV measures opening, sorting, reversing a sort and filtering one million orders through an offscreen frame. PEEK_LARGE_TSV measures indexing, first sorts, 300 repeated header presses through offscreen Metal completion, and a two-value filter. Set MTL_DEBUG_LAYER=1 for Metal validation.

For maintainers, [Contributing](CONTRIBUTING.md) covers testing and release packaging. To report a security issue, use [private reporting](SECURITY.md).

Copyright © 2026 Mela Roo Inc. Released under the [MIT License](LICENSE).
