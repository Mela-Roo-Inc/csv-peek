# CSV Peek performance checks

Measured December 16, 2026 on an Apple M4 Max, macOS 27.2 and 27.2.1, Swift 6.4, release builds. All benchmarks used synthetic files generated with Tools/sample.py and Tools/large_sample.py. Timings are local observations and vary with content, machine load, storage and display.

## One million rows in a CSV

CSV Peek opened a synthetic 90 MB orders file in a preexisting window on an Apple M4 Max running macOS 27.2.1. The file has 1,000,000 data rows, 9 columns and 90,017,985 bytes. Quoted fields include embedded line breaks.

| Operation | Median of 7 runs |
| --- | ---: |
| Open and index the CSV | 348 ms |
| Sort Units from smallest to largest | 13.7 ms |
| Reverse the cached sort | 7.9 ms |
| Filter to 250,000 orders with `Location=West Bank` | 189 ms |

Each run used a fresh test process after a separate warmup. All timings include layout, visible data preparation and one offscreen Metal frame at 2× resolution. App startup, pipeline setup, OS input dispatch and physical display refresh are excluded. The macOS file cache was uncontrolled. Opening is timed separately from the sort. Units has 57 distinct integer values. The filter starts from the original order with no sort active.

To repeat the test, [generate the million-row sample](README.md#build-and-test) with `Tools/sample.py`. Run `PEEK_MILLION_CSV="$PWD/.build/benchmark.csv" swift test -c release --filter millionCSV` once to warm up, then repeat seven times and take the median of each column. The test checks row counts, both sort directions and every filtered match.

## 1.2.0 — heading search and numeric sorting

The installed release uses a numeric index built alongside the row offsets. The 916,066,999-byte tab-delimited fixture has 3,900,000 data rows, 34 fields and 100,000 distinct integer counts. Open through indexing and window layout took **1.485 seconds** in the final release run. The system file cache was uncontrolled.

| Operation on this fixture | Time |
| --- | ---: |
| First press on Count through offscreen GPU completion | 25.23 ms |
| Median of 12 uncached Count sorts through offscreen GPU completion | 24.87 ms |
| Slowest of those 12 sorts | 26.27 ms |
| Named exact filter `Region=R03` through page readiness, 60,938 matches | 482 ms |
| Numeric sort of those matches through offscreen GPU completion | 16.82 ms |

Each of the 12 trials clears the previous row orders and display pages, then sends a mouse-down event directly to the header. The test retains the open file, numeric keys in source order, and Metal renderer. It waits for the sort, display page, layout and a 2× offscreen Metal frame. Screen refresh and operating-system event dispatch are excluded. A separate two-press test through page readiness took 23.61 ms, compared with 682 ms for the corresponding 1.1.1 measurement.

A separate two-column fixture contained 3.9 million distinct integer quantities. Its wider range used the sparse index, which builds both compact orders during opening. Open through index and layout took 489 ms. The first press took 16.13 ms through page readiness, before drawing. This shifts work into indexing for wide ranges.

The 50 ms target applies to tested sorts after indexing. A fresh filter, text, mixed data, unindexed columns, edits in the sort column and grouping can take longer. The numeric builder examines up to four predicted numeric columns within a working-key budget of 128 MiB. It uses exact integer keys for supported decimal scales and the standard comparison path for unsupported formats. See [repeatable benchmarks](README.md#build-and-test).

All 20 reader tests and 7 app tests passed both normally and with Metal validation enabled. Manual checks in a five-row test window covered heading suggestions, Tab, operator selection, and `Region=R03 sort:-Count`. The resulting three counts were 109, 42 and 2. The contains search also included R030 and excluded an unrelated R03 in Notes.

## 1.1.1 — rapid column sorting

Two instrumented release builds opened the same 50-row CSV. The test pressed Units in batches of one, two and three with Filters off, then three, two and one with Filters on. All 12 presses in each build changed direction or initiated the sort. Times are medians measured from entry to the header mouse-down handler. The order measurement ends after the app has applied the rows and requested a redraw.

| Interval on 50 rows | 1.1.0 | 1.1.1 |
| --- | ---: | ---: |
| Until sorting began | 52.37 ms | 0.11 ms |
| Until the new order was applied | 54.13 ms | 0.41 ms |
| Until the canvas began drawing | 65.72 ms | 3.85 ms |

The earlier AppKit handler tracked the mouse until release. The revised handler starts on press and leaves dividers, filter buttons and context menus to their own handlers. This removes dependence on press duration. Input dispatch before the handler and actual display refresh are excluded. Presentation timestamps were unavailable for the revised run.

### 3.9 million records in a raw .txt file

The fixture contains 3,900,000 rows below a header, 34 tab-separated fields, CRLF endings and 916,066,999 bytes. A 1,160 × 720 point test window detected the header and tabs and completed indexing and layout in **1.56 seconds**. A two-value Region filter returned the expected 121,876 rows in **475 ms** through visible page readiness. AppKit previously measured each row because the delegate provided group styling. Group captions now use the fixed-height drawing path.

| Column | First sort through page readiness | Cached reversal through layout, median | Through offscreen GPU completion, median | Through GPU, 95th percentile |
| --- | ---: | ---: | ---: | ---: |
| Record ID, unique padded text | 1.54 s | 0.048 ms | 0.315 ms | 0.483 ms |
| Count, integers with ties | 0.68 s | 0.046 ms | 0.394 ms | 0.638 ms |
| Status, last column | 1.37 s | 0.045 ms | 0.269 ms | 0.499 ms |

For each column, the test pressed twice before the background scan completed, checked the latest direction, then displayed the other end. It sent another 100 mouse-down events directly to the header, checking the first row after each. All 300 reversals had the necessary display rows resident. The GPU timing includes event creation, sorting, layout, page checks, frame preparation and synchronous completion on a 2× offscreen texture. It excludes the OS input queue and screen presentation. The app itself does not wait synchronously for the GPU.

These measurements cover ungrouped sorting on the local fixture with an uncontrolled OS file cache. Width, text, encoding, grouping, filter complexity and disk speed can change first-sort costs. All 17 reader tests and 6 app tests passed in release mode and again with Metal API validation enabled.

## 1.1.0 — 50 orders, 9 data columns, 4,548 bytes

The same Swift test opened the file in a 1,160 × 720 point test window. It alternated 14 searches between “e” and “Complete”, waited for the filter task if one was running and forced window and grid layout. Each pass also measured a separate reload through layout. The table shows medians in milliseconds across those 14 searches for each paired run.

| Search through layout | 1.0.3 | 1.1.0 |
| --- | ---: | ---: |
| Run 1 | 228.32 | 0.308 |
| Run 2 | 229.01 | 0.299 |
| Run 3 | 226.73 | 0.302 |

The original search slept for 140 ms before scanning. The new small-file path uses resident bytes and the same comparison, grouping and sorting code. The data table went from 755 descendant views to zero in this test. A single sibling view holds the Metal surface. This comparison includes query scheduling and layout. It excludes drawing, the OS event queue, display refresh and time to see a result. It does not isolate the contribution of Metal or measure a general increase in file throughput.

### Rendering and file access

The release test on a 2,320 × 1,314 pixel offscreen Metal texture took 6.24 ms for the first frame with a fresh text atlas and an existing pipeline. After 32 warmup frames, 96 frames scrolling the same 50 rows measured 0.215 ms median and 0.366 ms at the 95th percentile from CPU preparation through GPU completion. The test waits for each command to finish. The app allows three frames in flight. These measurements exclude drawable presentation and disk access.

A separate 90,017,985-byte file with one million rows took 168 ms to index. Its first batch arrived after 2.8 ms. Searching for “West Bank” took 55 ms and returned 250,000 matches. Collecting four distinct location values and counts took 438 ms. These are reader timings on a local file with an uncontrolled OS cache. File opening, UI rendering and input delays are excluded.

All 16 reader tests and four app tests passed in release mode and with Metal API validation enabled. The rendering test compares 1× and 2× pixels, cache reuse and one-cell invalidation. It exercises paging past the initial sample, reordering and cancellation. Manual checks on synthetic files covered scrolling, focused cell placement, opening the editor, sorting, grouping, search, accessibility values and multiselect filtering. The app indexes a file snapshot and does not follow a growing file.

See [build and test instructions](README.md#build-and-test) to repeat the current build's tests.
