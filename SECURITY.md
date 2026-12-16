# Security and privacy

For a vulnerability in the current release, [open a private security advisory](https://github.com/Mela-Roo-Inc/csv-peek/security/advisories/new). Include the CSV Peek version, macOS version, steps to reproduce, expected behavior and a small file with invented values. Remove real records, identifying file paths and credentials from reports.

CSV Peek reads files on your Mac. The app has no account system, telemetry or upload service. If you open or save in a synced folder, the storage provider may sync that file. Clipboard contents can also be available to other apps.

Keep a backup before editing important data. **Save** writes edits to the original file in source order. **Export Current View** writes matching records in view order, including rows inside collapsed groups. Filters and display formats do not redact data. CSV Peek treats cell contents as text. An external spreadsheet may evaluate imported cells beginning with characters such as `=` as formulas. Inspect untrusted data before opening it in another program.

Get macOS builds from [GitHub Releases](https://github.com/Mela-Roo-Inc/csv-peek/releases) or Mela Roo's [Homebrew tap](https://github.com/Mela-Roo-Inc/homebrew-tap). The official release is signed by Mela Roo Inc. and notarized by Apple.
