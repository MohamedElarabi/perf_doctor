# Using perf_doctor as a performance budget in CI

A performance budget that nobody enforces is a wish. This is the loop that fails a build
when the app gets worse.

## 1. Write the baseline once, on the branch you consider healthy

```bash
dart run perf_doctor baseline
# perf_doctor: baseline written to .perf_doctor/baseline.json (20 issue(s) over 3 file(s)).
```

Commit `.perf_doctor/baseline.json`. It holds the per-rule counts, so a diff of that file
in a pull request is a readable record of a performance change.

## 2. Fail the build when a rule gets worse

```bash
dart run perf_doctor compare --fail-on-regression
```

Exit code 1 when any rule count went up, 0 when nothing got worse.

## 3. GitHub Actions

```yaml
name: performance budget
on: [pull_request]
jobs:
  perf:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - uses: dart-lang/setup-dart@v1
      - run: dart pub get
      - run: dart run perf_doctor compare --fail-on-regression
```

No Flutter SDK is needed for the static half: `perf_doctor` is pure Dart, so the job takes
seconds instead of minutes.

## What a caught regression looks like

Baseline on the example_app app, then one new screen with a controller that is never disposed
and a `setState` in `build`:

```
Regressions:
- MEM001: 1 -> 2
- PERF001: 1 -> 2
perf_doctor: 2 rule(s) regressed against the baseline - failing the performance budget.
```

Exit code 1. Delete the screen and the same command prints `No rule got worse since the
baseline.` and exits 0. Both runs are in `doc/VERIFIED.md`.

## Failing on absolute severity instead

If you do not want a baseline, `scan` can gate on severity:

```bash
dart run perf_doctor scan --fail-on high
```

## App size in the same pipeline

`size` reads a built artifact, so it needs the build step first:

```yaml
      - run: flutter build apk --release
      - run: dart run perf_doctor size --artifact build/app/outputs/flutter-apk/app-release.apk --json > size.json
```

Store `size.json` next to the baseline and compare `totalBytes` between builds.

## The action in this repository

`.github/actions/perf-doctor/action.yml` is a composite action; `.github/workflows/perf-doctor.yml`
is a workflow that uses it. Nothing else is required on the repository: no baseline, no
artifacts, no secrets beyond the default `GITHUB_TOKEN` with `pull-requests: write`.

```yaml
permissions:
  contents: read
  pull-requests: write

jobs:
  performance:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - uses: subosito/flutter-action@v2
        with: { channel: stable }
      - uses: ./.github/actions/perf-doctor
        with:
          base-artifact: ../base/build/app/outputs/flutter-apk/app-release.apk
          head-artifact: build/app/outputs/flutter-apk/app-release.apk
```

The two artifacts are optional. Without them the comment says install size was not measured,
with the command that would measure it, rather than printing a zero.

### What the comment contains

- new findings, and how many there are by severity
- the rule counts that got worse against `.perf_doctor/baseline.json`, or "not measured" with
  the reason when the branch has no baseline
- the install-size delta with the families that own it
- each budget row, with "not measured" and "unknown" for anything this run did not measure
- the fix command, when something is auto-fixable
- a footer listing everything the run did not measure

One comment per pull request: the job finds its previous comment by an HTML marker and updates
it, so a push does not stack comments.

### Reproduce the comment locally

```bash
perf_doctor scan . --json > scan.json
perf_doctor size --compare old.apk:new.apk --json --out size/
perf_doctor pr-comment . --scan scan.json --size-compare size/size-compare.json --out comment.md
```

### What is not proven

The steps have been run here as shell commands and produced the comment above, but the action
has not executed on a GitHub runner. `dart pub global activate perf_doctor` also assumes the
package is published; until then pass `source:` with a local checkout.
