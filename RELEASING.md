# Releasing chdb

## A release

1. If the engine changes, set `Config/chdb/engine` in `DESCRIPTION` to the chdb-core release the
   package was tested with. Use a stable release, not a release candidate.
2. Set `Version` in `DESCRIPTION` to `X.Y.Z`, and rename the development section of `NEWS.md` to
   `# chdb X.Y.Z`. Between releases, `main` carries a development version, `X.Y.Z.9000`
   (`0.0.0.9000` before the first release), so that a build of `main` is never taken for a release
   and installing the release upgrades it.
3. Merge to `main` with CI green, then tag the merge commit:

   ```sh
   git tag vX.Y.Z && git push origin vX.Y.Z
   ```

   `.github/workflows/release.yaml` checks the tag against `DESCRIPTION`, builds `chdb_X.Y.Z.tar.gz`
   and attaches it to a GitHub release, with the version's `NEWS.md` section as the notes. Tags
   cannot be moved or deleted, so if that run fails, fix the workflow on `main` and run it by hand
   for the tag (`gh workflow run release.yaml -f tag=vX.Y.Z`). Anyone can then install that version
   with:

   ```r
   remotes::install_url("https://github.com/chdb-io/chdb-r/releases/download/vX.Y.Z/chdb_X.Y.Z.tar.gz")
   ```

4. Set `Version` on `main` to `X.Y.Z.9000` and start a `# chdb X.Y.Z.9000` section in `NEWS.md`.
5. At the first release only, switch R-universe to releases (see below).

## R-universe

https://chdb-io.r-universe.dev builds the package from GitHub and serves it as a CRAN-like
repository, with binaries for macOS and Linux (chdb declares `OS_type: unix`, so it gets no Windows
build). The registry is [chdb-io/chdb-io.r-universe.dev](https://github.com/chdb-io/chdb-io.r-universe.dev),
whose `packages.json` lists the package, and the builds run in
[r-universe/chdb-io](https://github.com/r-universe/chdb-io). The
[r-universe GitHub app](https://github.com/apps/r-universe) is installed on the registry and on this
repository; it asks for no organization permissions, so a repository admin can install it.

Until the first release, R-universe builds `main`. At the first release, set `"branch": "*release"`
for chdb in `packages.json`, so that it builds GitHub releases only and serves the same versions as
CRAN.

Users install with:

```r
install.packages("chdb", repos = c("https://chdb-io.r-universe.dev", "https://cloud.r-project.org"))
```

The package does not contain the engine, so the binaries are small; the engine is downloaded on first
use as usual.

## CRAN (not yet)

CRAN's policy allows a package to download pre-compiled software only "as a last resort and with the
agreement of the CRAN team". chdb downloads its engine at first use, as the torch package does, so a
submission would have to ask for that agreement in `cran-comments.md`. CRAN also builds and checks on
Windows, where chDB has no engine yet; until it does, the package can only declare `OS_type: unix`.
When those are settled:

1. `R CMD check --as-cran` locally and on R-hub, with no NOTE other than "New submission".
2. Submit with `devtools::submit_cran()` and confirm the email CRAN sends to the maintainer in
   `DESCRIPTION`.
