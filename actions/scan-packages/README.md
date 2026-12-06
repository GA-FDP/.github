# scan-packages

Fails the job if a built conda package contains a JWT or the literal value of a secret.
Run it after the build and before any upload. Every `.conda` is unzipped and all of its inner
`info-*` and `pkg-*` archives are scanned, as is each legacy `.tar.bz2`. The log names the
package and file, never the matched text. If a package extracts to nothing or has no
`info/index.json`, the scan fails rather than reporting clean.

```yaml
      - name: Scan packages for tokens
        uses: GA-FDP/.github/actions/scan-packages@scan-packages-v1
        with:
          packages: ${{ env.HOME }}/outdir   # files or directories, one per line
          forbidden-values: ${{ secrets.BEARER_TOKEN }}
          # allow-jwt: etc/conda/test-files/fdp/*/tests/test_auth.py
```

- `forbidden-values`: literal values, one per line. Pass every secret the build can see.
  Empty values are ignored, so fork PRs without secrets still scan for JWTs.
- `allow-jwt`: path globs, relative to the package root, whose JWT-shaped strings are known
  test fixtures. It never exempts a `forbidden-values` match.

Why: `env:` entries in a rattler-build recipe test are rendered into
`info/recipe/rendered_recipe.yaml` and `info/tests/tests.yaml`, even when they come from
`env.get(...)`. That published the CI bearer token twice in 2026-12. Use test `secrets:` for
tokens, and keep this scan as the backstop.

Test locally with `bash actions/scan-packages/test.sh` (needs `zip`, `unzip`, `zstd`).
