# Contributing to ExtFit

## Setup

### Local repository

```sh
# use your own fork 
$ git clone git@github.com:arathunku/ext_fit.git
$ cd ext_fit
$ mix deps.get
# ensure everything works
$ mix test 
# also run the slow tests (every fixture at every chunk size of a chunked stream)
$ mix test --include slow
# do your changes
$ mix check
```

### Updating to new SDK

Requires [`Nix` package manager](https://nixos.org/).

Garmin [stopped publishing the SDK `.zip`](https://forums.garmin.com/developer/fit-sdk/b/news-announcements/posts/the-fit-sdk-zip-file-is-being-deprecated-and-will-go-away-in-1q26)
with 21.194. `Profile.xlsx` and `FitCSVTool.jar` are now release assets of
[garmin/fit-sdk-tools](https://github.com/garmin/fit-sdk-tools/releases).

The scripts read the SDK version from `sdks/VERSION` (`scripts/profile-xlsx-as-csv` also takes it as an
optional argument). Run them from the repository root.

1. Find the latest release tag on the
   [releases page](https://github.com/garmin/fit-sdk-tools/releases) and write it to `sdks/VERSION`
   padded to two patch digits (tag `21.222.0` is `21.222.00`)
1. Run `scripts/download-sdk`. It downloads `Profile.xlsx` to `sdks/fit-sdk-{{version}}` and
   `FitCSVTool.jar` to `sdks/fit-sdk-{{version}}/java` (both git ignored)
1. Run `scripts/profile-xlsx-as-csv`. This uses LibreOffice to convert `xlsx` to `csv` in
   `sdks/profile-{{version}}`
1. Generate new profile files with `scripts/gen-profile`. `test/ext_fit/profile_test.exs` fails when the
   generated profile drifts from the Profile CSVs
1. Delete `test/support/files/*.csv` and run `scripts/generate-dumps-for-test-files` so tests compare
   against the new FitCSVTool. `strava-android-app-201.10-b1218918` reports `FAILED`: FitCSVTool can't
   convert it, and the CSV compare test skips it
1. Delete the previous `sdks/profile-{{old version}}` directory, run `mix check`, and add a CHANGELOG
   entry. Check the `lib/ext_fit/profile/types.ex` diff for changed enum values and the
   `lib/ext_fit/profile/messages.ex` diff for new subfields or fields on existing messages. They change
   decoded output and belong under "Backwards incompatible changes"

### Add new test FIT files

Requires [`Nix` package manager](https://nixos.org/).

1. Add new file to `test/support/files`
1. Please use name {{YYYY}}-{{MM}}-{{DD}}-{{company}}-{{device}}-{{context}}.fit where date
  should _mostly_ match date when the activity was recorded
1. Optional:
    - install [fitdecode](https://github.com/polyvertex/fitdecode) for `fitjson` command
    - install [fitdump](https://github.com/dtcooper/python-fitparse) for `fitdump` command

1. Run `scripts/generate-dumps-for-test-files`, this will use official fit2csv tool to dump `.csv` file,

Tests pick up every top-level `.fit` file automatically: `test/ext_fit/decode_test.exs` decodes it with
each option set and checks the chunk layout, and `test/ext_fit/decode_csv_compare_test.exs` compares it
with its FitCSVTool `.csv`. A file FitCSVTool can't convert needs a `@csv_skipped` entry with the
reason instead of a CSV. A file that can't decode cleanly needs an `@invariants_skipped` entry with a
reason in `decode_test.exs` (and is still pinned by its own test). A file in `test/support/files/invalid`
needs an `@invalid_outcomes` entry in `decode_test.exs` pinning what decoding it does.

`test/support/encode_manifest.exs` pins, per fixture and reason, the payloads `ExtFit.Encode.encode/2` with
`field_bytes: :ignore` can't reproduce; `test/ext_fit/encode_strict_test.exs` fails on any new, changed or
vanished entry (a new fixture, an SDK bump or a decoder fix). Regenerate it with
`EXT_FIT_REGEN_MANIFEST=1 mix test test/ext_fit/encode_strict_test.exs` (the run fails on purpose) and review the diff.

`test/support/decode_perf_baseline.exs` pins what decoding five representative fixtures costs: allocated
words, peak heap words and reductions. `test/ext_fit/decode_perf_test.exs` fails when allocated words grow
more than 10% or peak heap more than 15% over the baseline (differences under 4,000 words never fail: the
smallest fixture's heap moves in block-size steps), and when a metric drops more than 20% under it, so a
gain gets locked in. Allocation moves by up to about 4% between runs of the same code; off-heap binaries
are not counted. Reductions are recorded and printed but not gated: they move by up to 9% between runs
of the same code. Regenerate with `EXT_FIT_REGEN_PERF_BASELINE=1 mix test test/ext_fit/decode_perf_test.exs`
(the run fails on purpose) and review the diff. Numbers are only compared on the OTP release and Elixir
major.minor they were recorded on; elsewhere the test prints a note and passes. CI runs OTP 28 and Elixir
1.20 (`.github/workflows/elixir-quality-checks.yml`), so record the baseline on those.

### Performance

`test/perf` holds repo-local scripts (not published) to check that a performance change leaves decoded
output identical and to measure the speedup. Run them from the repository root with `mix run`
(without `MIX_ENV` or with `MIX_ENV=test`). Every script takes `--only GLOB` to restrict the fixtures in
`test/support/files`, for example `--only 'Activity*'`.

1. Before the change, snapshot the output of `ExtFit.Decode.decode/2` for every fixture and a few option
   sets (default, `expand_components: false`, `processors: []`), and the timings. `decode/1` and
   `decode!/2` call `decode/2`, so these sets cover them:

   ```sh
   mix run test/perf/golden.exs -- record            # writes tmp/golden/*.etf, or pass a DIR
   mix run test/perf/bench.exs -- --save tmp/bench.benchee --tag before
   ```

   The snapshots cover the `invalid/` fixtures too (a decode that raises is recorded as the exception
   and its message). `tmp/golden` takes about 860MB and is gitignored.

1. After the change, check that nothing changed. Terms are compared with `===`, so `1.0` and `1` differ, and
   on OTP 27+ so do `-0.0` and `0.0`. A mismatch prints the first differing record, then either its first
   differing field or its differing keys, showing only the keys that differ. A difference in the result
   itself (`:ok` against `:error`, the error message or the undecoded rest) prints both result heads. `check` exits non-zero on any
   mismatch or missing snapshot:

   ```sh
   mix run test/perf/golden.exs -- check
   mix run test/perf/bench.exs -- --compare tmp/bench.benchee
   ```

   `bench` runs [Benchee](https://hexdocs.pm/benchee) and prints, per fixture, run time, memory and
   reduction count. `--compare` loads the saved run and prints it next to the new one as `decode (before)`
   against `decode`, with the relative difference. Memory and reductions vary by a few percent between runs
   of identical code (the first run is the coldest), run time more, so treat small differences as noise and
   compare run time only when the machine is otherwise idle. `--time` and `--warmup` set the
   seconds spent per fixture (default 3 and 1). Run `--save` and `--compare` with the same `MIX_ENV`, as
   timings differ between environments.

   To compare two revisions, save from the older checkout and run the newer script there, as the script
   benchmarks the `ext_fit` of the directory it runs in. The older checkout needs the `benchee`
   dependency from `mix.exs` too (copy that line in and run `mix deps.get`):

   ```sh
   cd /path/to/old && mix run /path/to/new/test/perf/bench.exs -- --save tmp/bench.benchee --tag old
   cd /path/to/new && mix run test/perf/bench.exs -- --compare /path/to/old/tmp/bench.benchee --save tmp/bench.benchee --tag new
   ```

   To see which decoded values a change altered, `mix run test/perf/golden.exs -- diff tmp/golden` lists
   each differing field (compared by position) as `file.set  record_index  message.field  old -> new`,
   plus differences in the records themselves, with a count per file and label (`--group` prints only
   the counts). A second directory compares two recordings instead of decoding now.
