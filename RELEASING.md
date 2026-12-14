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
   and attaches it to a GitHub release, with the version's `NEWS.md` section as the notes. Anyone can
   then install that version with:

   ```r
   remotes::install_url("https://github.com/chdb-io/chdb-r/releases/download/vX.Y.Z/chdb_X.Y.Z.tar.gz")
   ```

4. Set `Version` on `main` to `X.Y.Z.9000` and start a `# chdb X.Y.Z.9000` section in `NEWS.md`.

## r-universe (not set up yet)

[r-universe](https://r-universe.dev) builds packages from GitHub and serves them as a CRAN-like
repository, as https://duckdb.r-universe.dev does for duckdb (chdb declares `OS_type: unix`, so it gets
no Windows build). One-time setup, which needs a chdb-io organization owner:

1. Create the repository `chdb-io/chdb-io.r-universe.dev` with a `packages.json`:

   ```json
   [{"package": "chdb", "url": "https://github.com/chdb-io/chdb-r"}]
   ```

2. Install the [r-universe GitHub app](https://github.com/apps/r-universe/installations/new) on the
   chdb-io organization.

After that, every push to `main` is built, and users install with:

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
   `DESCRIPTION`, which should then be a person.
