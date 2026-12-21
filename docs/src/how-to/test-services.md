# Start a service for test runs

Some tests need a running service: a PostgreSQL database, Redis, a
mock server. Under `cargo test` it runs on your machine. In a test run
it must start inside the sandbox, before the test binary, and the
sandbox has no network: the service listens on a Unix socket or on
localhost.

A [`test.preRun`](../reference/options/packages.md#packagesnametestprerun)
entry starts it. It is a shell snippet that runs in the test run's
shell before the binary, and what it exports reaches the tests.
[`test.path`](../reference/options/packages.md#packagesnametestpath)
puts the service's programs on the run's `PATH`.

## PostgreSQL

For a package `app` whose integration test `tests/db.rs` connects to
PostgreSQL through the usual `PG*` variables:

```nix
{ pkgs, ... }:
{
  packages.app.test.binaries.db = {
    path = [ pkgs.postgresql ];
    preRun.postgres = ''
      export PGDATA=$TMPDIR/pgdata PGHOST=$TMPDIR PGDATABASE=postgres
      initdb --auth=trust >/dev/null
      pg_ctl -w -o "-k $PGHOST -c listen_addresses=" -l "$TMPDIR/postgres.log" start >/dev/null
    '';
  };
}
```

- `initdb` makes a new cluster in `$TMPDIR` for each run. The sandbox
  user is its superuser, and `--auth=trust` lets it connect without a
  password.
- `-k $PGHOST` puts the server's socket in `$TMPDIR`. The default
  directory, `/run/postgresql`, does not exist in the sandbox.
  `listen_addresses=` turns TCP off. Leave it out if the tests connect
  to `localhost:5432`.
- `PGHOST` is a directory, so clients that read the `PG*` variables
  (libpq, and so `psql`) connect to the socket in it. `PGDATABASE=postgres`
  names the database `initdb` makes. For a test that reads a URL
  (`DATABASE_URL`), the same server is
  `postgresql:///postgres?host=$TMPDIR` to libpq; export it in the same
  entry.
- `pg_ctl -w` waits until the server accepts connections.

[`test.binaries.db`](../reference/options/packages.md#packagesnametestbinariesname)
starts the server for the `db` test binary only. Set `test.preRun` and
`test.path` to start it for every test binary of the package.

## Redis

```nix
{ pkgs, ... }:
{
  packages.app.test.binaries.cache = {
    path = [ pkgs.redis ];
    preRun.redis = "redis-server --port 0 --unixsocket $TMPDIR/redis.sock --daemonize yes";
  };
}
```

`--port 0` turns TCP off; the tests connect to
`unix://$TMPDIR/redis.sock`.

## Stopping the service

A service does not have to be stopped. When the test run ends, Nix
stops every process the run started. To stop it cleanly after passing
tests, for example to copy its log into the output, use
[`test.postRun`](../reference/options/packages.md#packagesnametestpostrun),
which runs only when the tests pass:

```nix
postRun = ''
  pg_ctl -w -m fast stop >/dev/null
'';
```

## What it costs

The service starts on every run, so it adds its start-up time to each
test binary that has the entry. A changed `preRun` or `path` changes the
run's derivation, so the runs that have it run again; the test binaries
do not rebuild. Doctests and test apps do not run `preRun`: rustdoc runs
doctests itself, and a test app runs in your own environment, where you
start the service yourself.
