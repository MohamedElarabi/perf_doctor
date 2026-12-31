## 0.1.0

First release.

- `PerfDoctor.start()` registers `ext.perf_doctor.snapshot` on the VM service, so the
  `perf_doctor` CLI can read frame timings, image cache size, per-screen numbers and disk
  categories from a running profile build.
- Rebuild counting per widget (debug only), a screen tracker that names routes, and an optional
  on-device overlay.
- Startup time measured from process launch where the platform reports it, and from `start()`
  otherwise; the snapshot says which.
- Flutter errors are recorded with the screen and timestamp they happened on, so a session
  report can place them in a journey.
- Throws if it is ever started in a release build.
