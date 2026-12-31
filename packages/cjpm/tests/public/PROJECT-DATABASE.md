# Compilation database tests

Run these scripts from this directory with the SDK environment loaded. Use a fresh work directory and an analysis prefix containing the core and leaf packages.

```sh
node compilation-database.mjs "$CJPM" "$WORK/build" "$ANALYSIS_PREFIX"
node project-refresh.mjs "$CJPM" "$WORK/build/project" "$WORK/refresh"
node project-configuration.mjs "$CJPM" "$WORK/refresh/project" "$WORK/config"
```

The first test compares the compilation database from an initial build with an incremental build. The second checks that a failed build removes the stale database and that a successful rebuild restores it. The third produces two configurations for the LSP project tests.
