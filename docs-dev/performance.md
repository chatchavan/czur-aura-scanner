# Processing time and memory

Measured 2026-12-07 on an M1 Max (10 cores, 64 GB), release build, on the saved runs (no scanner needed).

## One scan (`aura process`, `/usr/bin/time -l`)

| Mode | Time per scan | Peak memory |
|---|---|---|
| Book (laser flattening, split, fingers) | 1.5-3.7 s | 230-350 MB |
| Flat sheet | 0.55-0.9 s | 165-190 MB |

Scanning one page at a time therefore keeps the app well under 0.5 GB, and a scan is ready a few seconds after the shot.

## Many scans at once (the app)

The app processes many scans at once when it opens a run whose page files are missing, and when Paste Adjustments
changes the processing options of many scans. Measured with a run built from the saved captures, all pages missing
(`--snapshot --sample` with a temporary hook that waited for `processing` to empty):

| Scans | Pages | No limit: time, peak | Limit 4: time, peak |
|---|---|---|---|
| 8 | 14 | 5.0 s, 1.6 GB | 6.9 s, 1.0 GB |
| 24 | 39 | 11.3 s, 2.3 GB | - |
| 48 | 75 | 20.6 s, 2.7 GB | 29.0 s, 1.0 GB |

- Without a limit, Swift's thread pool ran about one job per core and the peak grew with the run, because finished
  results waited for the main actor, which writes the page PNGs one after another.
- Decision (2026-12-07): at most `AppModel.maxParallelJobs` = 4 scans at once (a FIFO slot queue in `process`). The
  peak stays at 1.0 GB whatever the run size, for about 40 % more time on bulk reprocessing. A request superseded
  while it waits is dropped.
- Nothing leaks: memory goes back to about 100 MB (thumbnails) when processing ends.

## How to measure again
- One scan: `/usr/bin/time -l .build/release/aura process --mode book --still capture-001.png --laser laser-001.jpg --clean clean-001.jpg --out /tmp/x`
  (`swift build -c release --product aura` first).
- Many scans: copy captures into a folder with a `captures.json` that lists pages whose files don't exist, then open it.
