# Contributing to Avatcado for Elixir

Use Elixir 1.19 or later, Erlang/OTP 28.4 or later and Python 3.10 or later for packaging. Write a failing test before implementing a change. Include rejection paths, malformed replies, privacy checks and examples for public API changes. Update typespecs, the changelog and [compatibility policy](README.md#compatibility) when necessary.

## Development

```sh
mix local.hex 2.8.0 --force
mix format --check-formatted
mix test --warnings-as-errors
python3 scripts/test_gates.py
python3 scripts/verify_package.py --out .build/candidate
```

Tests use isolated transports and a local loopback socket. They require no credentials or external service. Do not contact live services in public tests. The [contract fixture](tests/fixtures/contract-v1.json) contains 53 synthetic requests for 14 operations and five signed callbacks. Update the reviewed source contract before synchronizing this file.

The package verifier runs the source suite and examples, builds two matching Hex archives and verifies the checksum, metadata and source files. It installs the exact contents in a new Mix application outside the checkout and runs the same tests and examples. Use a fresh output directory for each run. Omit `--out` to verify without retaining the archive.

For local app development with a verified candidate, extract its source and add the resulting directory as a Mix dependency.

```sh
mkdir -p .build/unpacked
tar -xOf .build/candidate/avatcado-0.1.0.tar contents.tar.gz | tar -xzf - -C .build/unpacked
```

Use `{:avatcado, path: "/absolute/path/to/.build/unpacked"}` until the public package is verified. For the protected gateway check, provide the reviewed contract as `contract.json` in the consumer and copy `scripts/gateway.exs` into its `scripts` folder. A restricted gateway supplies `AVATCADO_BASE_URL` with an explicit HTTP port on `127.0.0.1`. The runner uses a synthetic credential and fails when the gateway is missing.

```sh
mix run --no-deps-check -r scripts/gateway.exs -e 'Avatcado.Gateway.run!()'
```

## Pull requests and releases

Describe the user impact, tests and compatibility implications. Keep credentials, identifiers, delivery evidence and customer data out of reports and attachments. Use the [security policy](SECURITY.md) for private vulnerability reports.

Public CI verifies artifacts without release credentials. Release maintainers must verify the exact package digest, source revision, protected integration results and compatibility against the previous public release. Never overwrite an existing version. Install the released package from Hex independently and pause promotion if verification fails.
