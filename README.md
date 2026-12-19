# Avatcado for Elixir

<img src="https://www.avatcado.com/logo-512.png" width="64" height="64" alt="" />

[![CI](https://github.com/avatcado/avatcado-elixir/actions/workflows/ci.yml/badge.svg)](https://github.com/avatcado/avatcado-elixir/actions/workflows/ci.yml)
[![Elixir](https://img.shields.io/badge/Elixir-1.19%2B-674A8E)](https://elixir-lang.org/)
[![License](https://img.shields.io/badge/license-MIT-green)](LICENSE)

Check VAT, GST and EORI registrations, look up tax rates and process signed callbacks. This client uses Elixir and Erlang/OTP standard libraries. Each immutable client carries its own settings, including credentials, retry policy and transport.

## Try it offline

With Elixir 1.19 or later and Erlang/OTP 28.4 or later, run the [checkout example](examples/checkout/app.exs) from the repository. No API key or service is required.

```sh
mix run examples/checkout/app.exs
mix run examples/checkout/app.exs invalid outage
mix run examples/batch.exs
```

| Checkout input | Decision |
| --- | --- |
| Valid | `:verified` |
| Completed negative answer | `:unregistered` |
| Invalid format | `:correct_format` |
| Registry outage | `:retry_later` |
| Stale cache | `:review` |

The example also processes one signed event twice. Its [receiver](examples/checkout/checkout.exs) records the first result and reports the second as a duplicate.

## Install

The first Hex release is still a candidate. Use the [local packaging instructions](CONTRIBUTING.md) until the public package has been verified. After release, add `{:avatcado, "~> 0.1.0"}` to the dependencies in `mix.exs` and run `mix deps.get`.

## Make your first test request

[Create a free test key](https://www.avatcado.com/sign-up) and supply `AVATCADO_TEST_KEY` through your server environment. Save the [tested example](examples/first_request.exs) as `examples/first_request.exs`.

```elixir
defmodule FirstRequest do
  alias Avatcado.{Error, VAT}

  def run(key, transport \\ Avatcado.HTTP)

  def run("avat_test_" <> suffix = key, transport) when byte_size(suffix) > 0 do
    client = Avatcado.new!(api_key: key, transport: transport, timeout: 5000)

    case VAT.validate(client, "DE111111111") do
      {:ok, %{data: %{valid: valid}, meta: %{mode: "test"}}} -> {:ok, valid}
      {:error, %Error{kind: kind}} when kind in [:network, :unavailable, :timeout] -> :retry_later
      _ -> :review
    end
  end

  def run(_, _), do: :invalid_key
end
```

```sh
mix run -r examples/first_request.exs -e 'IO.inspect(FirstRequest.run(System.fetch_env!("AVATCADO_TEST_KEY")))'
```

Expect `{:ok, true}`. Test keys return synthetic answers. Store these separately from customer records. The package itself reads no credentials from application configuration or the environment. Pass the server-side credential to `Avatcado.new(api_key: key)` and reuse the resulting client across tasks. `Avatcado.new!/1` raises `ArgumentError` on invalid options.

## Pick an operation

The modules below are under `Avatcado`. Every operation takes a client first and optional keywords last, including `request_id:` for private correlation and `cancellation:` for early termination. A successful response is `{:ok, %Avatcado.Response{data: data, meta: meta, status: status, rate_limit: limits}}`. The [model definitions](lib/avatcado/models.ex) include field types and nullability.

| Call | How to use the result |
| --- | --- |
| `VAT.validate(client, number)` | Inspect `data.valid`. Company information and the consultation number may be absent. |
| `VAT.validate_batch(client, numbers)` | Up to 50 entries. Results preserve order, duplicates and per-number errors. |
| `VAT.submit(client, number)` | Save `data.request_id` for the signed callback. |
| `VAT.submit_batch(client, numbers)` | Up to 200 on Pro or 1,000 on Business. Inspect `data.rejected` immediately. |
| `EORI.validate(client, number)` | EU or UK customs lookup. Use `cache: false` to request a fresh check. |
| `Rates.list(client)` | Standard and additional rates by country in percentage points. |
| `Rates.get(client, "NL")` | Rates for one country. |
| `Webhooks.get_config(client)` | Sensitive receiver settings including its signing secret. |
| `Webhooks.set_config(client, url, enabled: true)` | Configure an HTTPS URL. Omitting `enabled:` turns delivery on. |
| `Webhooks.delete_config(client)` | Remove the receiver. |
| `Webhooks.test(client)` | Send a test event. Confirm `data.success`. |
| `Webhooks.list_deliveries(client, limit: 25, status: :failed)` | Filter by `:failed` or `:success`. Pass the next `cursor:` from `DeliveryPage.next_cursor(data)` if available. Maximum page size is 50. |
| `Webhooks.get_delivery(client, id)` | Sensitive headers, payload and receiver response. |
| `Webhooks.replay_delivery(client, id)` | Resend to the current receiver. Inspect `data.success`. |

### Interpret a validation

VAT methods accept `requester_vat_number:`, `cache:` and `fallback:`. An omitted or nil flag leaves the server default intact. A requester normally disables both cache and fallback. Pass `true` or `false` to override either independently.

Check `meta.source`, `meta.source_status`, `meta.cached` and `meta.stale` before relying on an answer. National register fallback and stale cache both deserve an explicit policy. A fresh VIES consultation needs a live VIES answer with no stale or cached flag. Use the returned `data.consultation_number` only when present.

For local screening, `Format.vat(number)` and `Format.eori(number)` return `:recognized`, `:malformed` or `:unsupported` without network access. Recognition establishes syntax only. The VAT helper includes Swiss, Norwegian and Australian check digits.

In a [mixed batch](examples/batch.exs), match on `item.data` or `item.error`. A completed negative registration counts toward `summary.succeeded`. Queued validation requires a paid live account with an enabled HTTPS receiver. A fully rejected batch has a nil `batch_id` and sends no event. The HTTP correlation ID in `meta.request_id` is separate from signed job identifiers.

The SDK checks cache timestamps, source status, batch totals including duplicate entries and signed job identifiers. A contradictory result returns `:invalid_response`. Keep the decision pending and retain unfamiliar source statuses for review. Historical batch callbacks can lack source details.

### Handle failures

Pattern match on `{:error, %Avatcado.Error{kind: kind}}`. A completed negative result uses the success tuple. See [the checkout implementation](examples/checkout/checkout.exs) for an example.

| Error kind | Handling |
| --- | --- |
| `:invalid_request` | For `invalid_vat_format` or `invalid_eori_format`, request corrected input. |
| `:unavailable` | Defer the decision or retry a safe lookup. |
| `:rate_limited` | Check `code`, `rate_limit.retry_after` and `problem.resets_at`. |
| `:authentication`, `:permission`, `:not_found` | Check server credentials, plan and resource ownership. |
| `:cancelled`, `:timeout`, `:network`, `:invalid_response`, `:api` | Preserve an unresolved outcome. |
| `:configuration`, `:invalid_argument` | Fix the client or call options before dispatch. |
| `:invalid_webhook` | Reject the event without processing its contents. |

HTTP failures expose `status`, `code`, `request_id`, `validation_id`, `retryable`, `problem` and `rate_limit`. Missing headers yield nil fields. Quota reset timestamps are `DateTime` values. Retry delays in response headers are seconds. Default inspection redacts sensitive structs. Never log inputs, keys, IDs, response messages, company details or webhook evidence. A custom logger or generic map conversion can bypass redaction.

### Configure reliability

| Client keyword | Default and behavior |
| --- | --- |
| `timeout:` | 10,000 ms per exchange |
| `total_timeout:` | 30,000 ms across attempts and waiting |
| `retries:` | 0 additional attempts. Choose 0 to 10. |
| `max_retry_delay:` | 5,000 ms. Longer waits return the original failure. |
| `transport:` | Supervised OTP HTTP profile. Inject a trusted `Avatcado.Transport` module or unary function. |
| `base_url:` | `https://api.avatcado.com`. The only other accepted origin is an explicit HTTP port on `127.0.0.1` for local testing. |
| `on_attempt:` | Optional unary callback receiving a redacted `Avatcado.Attempt` with a route template, status, elapsed milliseconds and attempt number. Keep this callback fast. |

When enabled, retries use exponential backoff with jitter. GET requests can retry network failures, timeouts and HTTP 502, 503 or 504. A write is eligible only after an explicit pre-dispatch `429 burst_limit_exceeded` refusal. Ambiguous writes, including submissions, deliveries and replays, are never retried. A request ID does not guarantee idempotency.

The built-in OTP client exposes one `Retry-After` value even when the response contained conflicting values. The SDK returns such a response to your application whenever that header is present. Inspect `error.rate_limit.retry_after` in seconds before deciding when to try again. A trusted injected transport that preserves duplicate headers can honor a single valid delay automatically. Represent conflicting values with an empty header value to prevent a retry.

Pass a fresh `Avatcado.Cancellation.new()` token as `cancellation: token` to the request. Call `Avatcado.Cancellation.cancel(token)` from another process to stop waiting. Cancellation cannot recall work the server already accepted. If the calling process exits, the client stops the outstanding adapter or cancels the HTTP request. OTP rejects declared response sizes above 16 MiB. The same limit applies to decoded bodies and signed deliveries.

The [transport contract](lib/avatcado/transport.ex) receives a private `Avatcado.Request`, including the authorization header. Return `{:ok, %Avatcado.HTTPResponse{}}` or an error such as `{:error, :network}`. Custom adapters run in monitored workers. Respect the remaining request timeout, validate HTTPS, refuse redirects and perform one attempt.

## Verify signed callbacks

Use `Avatcado.Webhook.verify(raw_body, headers, secret)` before JSON parsing. Supply the original bytes, all request header pairs and the server-side signing secret. Matching current and historical header families are accepted. Conflicting or duplicate header values are rejected. The maximum clock tolerance is 300 seconds in either direction. A narrower `tolerance:` is supported. Use `now:` in Unix seconds only with a trusted clock, for example in tests.

Match the result on `{:ok, event}` or `{:error, %Avatcado.Error{kind: :invalid_webhook}}`. A `ValidationCompletedEvent` carries a registry answer, a `ValidationFailedEvent` carries a failure and a `BatchCompletedEvent` carries accepted entries. A `TestEvent` has no business effect.

[The receiver example](examples/checkout/checkout.exs) uses `Webhook.event_key(event)` for deduplication. Use the signed validation or batch identifier scoped to your account, since an unsigned delivery ID can change. Replace the demo Agent with a durable unique constraint and apply the business update in the same transaction before acknowledging delivery.

## Test without a network

```elixir
alias Avatcado.{Testing, VAT}

Testing.with_mock(fn mock ->
  client = mock |> Testing.vat("DE000000000", :invalid) |> Testing.client()
  {:ok, %{data: %{valid: false}}} = VAT.validate(client, "DE000000000")
  IO.puts("Completed negative lookup")
end)
```

Run `mix run examples/mock.exs`. Each `Testing.with_mock/1` creates its own response queue, checks for missed and unexpected calls and stops the Agent. Pass the client to other tasks explicitly. Use `Testing.vat/3` or `Testing.eori/3` with `:valid`, `:invalid`, `:malformed`, `:unavailable` or `:stale`. For custom exchanges, use `Testing.respond/5` and `Testing.fail/4`. Use `Testing.sign_webhook/3` only with a disposable secret.

## Compatibility

Support starts at Elixir 1.19 and OTP 28.4. The OTP requirement lets the client disable native retries on writes. CI checks the 1.19 and 1.20 Elixir lines on OTP 28, plus Elixir 1.20 on OTP 29.

Releases use semantic versioning. During 0.x, patches preserve the public API and breaking changes require a minor release. From 1.0, breaking changes require a major release. Deprecations include migration instructions and remain available for at least one minor release before removal in an eligible breaking release. Match the fields you need so additional response fields remain compatible.

Read the [API documentation](https://docs.avatcado.com), [changelog](CHANGELOG.md), [contribution guide](CONTRIBUTING.md) and [security policy](SECURITY.md). Licensed under [MIT](LICENSE).
