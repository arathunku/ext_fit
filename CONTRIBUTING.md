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
1. Generate new profile files with `scripts/gen-profile`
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
