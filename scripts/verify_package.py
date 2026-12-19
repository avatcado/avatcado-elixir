"""Build a Hex package and rerun the suite from the exact unpacked artifact."""
import argparse
import hashlib
import io
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tarfile
import tempfile

ROOT = Path(__file__).resolve().parents[1]
APP = "avatcado"
VERSION = "0.1.0"
NAME = f"{APP}-{VERSION}.tar"
STATIC = {"README.md", "CHANGELOG.md", "LICENSE", "SECURITY.md", "mix.exs"}
CONSUMER = """defmodule Checkout.MixProject do
  use Mix.Project

  def project do
    [app: :checkout, version: "0.1.0", deps: [{:avatcado, "== 0.1.0", path: "deps/avatcado"}]]
  end
end
"""


def require(condition, message):
    if not condition:
        raise ValueError(message)


def contents(source):
    files = {}
    with tarfile.open(fileobj=source, mode="r:*") as archive:
        for entry in archive:
            require(entry.isfile() and entry.name not in files and entry.size < 2**20, "Unexpected archive member")
            files[entry.name] = archive.extractfile(entry).read()
    return files


def extract(path, destination):
    with path.open("rb") as stream:
        outer = contents(stream)
    require(set(outer) == {"VERSION", "CHECKSUM", "metadata.config", "contents.tar.gz"}, "Invalid Hex package")
    metadata = outer["metadata.config"]
    compressed = outer["contents.tar.gz"]
    digest = hashlib.sha256(outer["VERSION"] + metadata + compressed).hexdigest().upper()
    require(outer["VERSION"] == b"3" and outer["CHECKSUM"] == digest.encode(), "Invalid Hex checksum")
    for field, value in (("app", APP), ("name", APP), ("version", VERSION)):
        require(f'{{<<"{field}">>,<<"{value}">>}}.'.encode() in metadata.splitlines(), "Invalid Hex metadata")
    require(b'{<<"requirements">>,[]}.' in metadata.splitlines(), "Unexpected dependency")
    files = contents(io.BytesIO(compressed))
    expected = STATIC | {str(item.relative_to(ROOT)) for item in (ROOT / "lib").rglob("*.ex")}
    require(set(files) == expected, "Unexpected package contents")
    destination.mkdir(parents=True, exist_ok=False)
    for name in sorted(expected):
        require((ROOT / name).read_bytes() == files[name], "Package differs from source")
        target = destination / name
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(files[name])


def documented_examples(root):
    readme = (root / "README.md").read_text()
    for name in ("first_request.exs", "mock.exs"):
        require((root / "examples" / name).read_text().strip() in readme, "Example in README has drifted")


def validate_results(report):
    fixture = json.loads((ROOT / "tests/fixtures/contract-v1.json").read_text())
    cases = {item["id"] for item in fixture["cases"]}
    callbacks = {event["headers"]["x-avatcado-delivery-id"] for item in fixture["cases"]
                 for event in item.get("callbacks", [])}
    require(len(cases) == 53 and len(callbacks) == 5, "Invalid contract")
    summary = re.search(r"(?:Result: (\d+) passed|(\d+) tests, 0 failures)\s*\Z", report)
    require(summary and int(summary[1] or summary[2]) >= 99, "Incomplete suite")
    require(not re.search(r"\b(?:skipped|excluded|pending|invalidated)\b", report, re.I), "Skipped test")
    for name in (
        "cache evidence cannot contradict registration",
        "success envelopes reject conflicting outcomes and aliases",
        "direct and queued results account for each supplied entry",
        "webhook operations require usable confirmations and cursors",
        "unclear retry instructions cannot authorize a second exchange",
        "cancellation during transport completion wins the race",
        "a stopped caller leaves no active adapter",
        "signed deliveries require consistent identities and evidence",
        "retry budget includes observer time",
        "OTP never retries a refused write or follows an HTTP redirect",
        "a disconnected receiver cannot replay an ambiguous write",
        "cancelling an active HTTP request ends the wait",
        "OTP retains ambiguity in repeated retry headers",
        "an abandoned HTTP caller closes its outstanding socket",
        "OTP refuses oversized replies before reading an entire body",
    ):
        require(len(re.findall(rf"\* test {re.escape(name)} \([0-9.]+ms\)", report)) == 1, f"Missing test {name}")
    for group, expected in (("contract", cases), ("callback", callbacks)):
        observed = re.findall(rf"\* test {group} (\S+) \([0-9.]+ms\)", report)
        require(len(observed) == len(expected) and set(observed) == expected, f"Incomplete {group} suite")
    print(summary[0].strip())


def mix(root, *args, fail_closed=False):
    env = {k: v for k, v in os.environ.items() if not k.startswith(("AVATCADO_", "MIX_BUILD", "MIX_DEPS"))}
    env.update(MIX_ENV="test", HEX_OFFLINE="1", MIX_BUILD_PATH=str(root / "_build" / "test"))
    result = subprocess.run(["mix", *args], cwd=root, env=env, text=True, capture_output=True, timeout=180)
    if fail_closed:
        require(result.returncode == 1 and "Elixir gateway checks failed" in result.stderr, "Unsafe gateway")
    elif result.returncode:
        print(result.stdout, result.stderr)
        raise RuntimeError(f"Failed to run mix {args[0]}")
    return result.stdout


def exercise(root):
    mix(root, "compile", "--warnings-as-errors")
    validate_results(mix(root, "test", "--trace", "--no-color", "--warnings-as-errors"))
    for name, output in (
        ("checkout/app", "valid -> verified\ninvalid -> unregistered\nmalformed -> correct_format\n"
                         "outage -> retry_later\nstale -> review\ncallback -> recorded\ncallback -> duplicate"),
        ("batch", "registered\nunregistered\ndefer\nregistered"),
        ("mock", "Completed negative lookup"),
    ):
        result = mix(root, "run", "--no-compile", f"examples/{name}.exs")
        require(result.strip() == output, f"Unexpected example output for {name}")
    mix(root, "run", "--no-compile", "-r", "scripts/gateway.exs", "-e", "Avatcado.Gateway.run!()", fail_closed=True)


def verify(out):
    documented_examples(ROOT)
    mix(ROOT, "format", "--check-formatted")
    exercise(ROOT)
    with tempfile.TemporaryDirectory(prefix="avatcado-hex-") as directory:
        root = Path(directory).resolve()
        require(not root.is_relative_to(ROOT), "Consumer must be outside the source checkout")
        package = root / NAME
        mix(ROOT, "hex.build", "--output", str(package))
        again = root / "second.tar"
        mix(ROOT, "hex.build", "--output", str(again))
        require(package.read_bytes() == again.read_bytes(), "Package is not reproducible")
        extract(package, root / "deps" / APP)
        (root / "mix.exs").write_text(CONSUMER)
        for folder in ("test", "tests", "examples"):
            shutil.copytree(ROOT / folder, root / folder)
        (root / "scripts").mkdir()
        shutil.copyfile(ROOT / "scripts/gateway.exs", root / "scripts/gateway.exs")
        exercise(root)
        mix(root, "run", "--no-compile", "-e", f'"{VERSION}" = Avatcado.version()')
        digest = hashlib.sha256(package.read_bytes()).hexdigest()
        if out:
            out.mkdir(parents=True, exist_ok=False)
            shutil.copyfile(package, out / NAME)
        print(f"Verified {NAME} SHA-256 {digest}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, help="Export the verified package to a new directory")
    verify(parser.parse_args().out)
