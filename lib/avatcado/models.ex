defmodule Avatcado.Model do
  @moduledoc false

  # Keep the public typespec and wire-field presence rules in one declaration.
  defmacro fields(spec) do
    schema = Macro.expand_literals(spec, __CALLER__)
    keys = Keyword.keys(schema)
    required = for {key, type} <- schema, not match?({:optional, _}, type), do: key
    types = Enum.map(schema, fn {key, type} -> {key, typespec(type)} end)

    quote do
      @derive {Inspect, only: []}
      @enforce_keys unquote(required)
      defstruct unquote(keys)
      @type t :: %__MODULE__{unquote_splicing(types)}
      @doc false
      def __fields__, do: unquote(Macro.escape(schema))
    end
  end

  defp typespec({kind, inner}) when kind in [:optional, :nullable],
    do: quote(do: unquote(typespec(inner)) | nil)

  defp typespec({:array, inner}), do: quote(do: [unquote(typespec(inner))])
  defp typespec(:text), do: quote(do: String.t())
  defp typespec(:boolean), do: quote(do: boolean())
  defp typespec(:count), do: quote(do: non_neg_integer())
  defp typespec(:amount), do: quote(do: number())
  defp typespec(:time), do: quote(do: DateTime.t())
  defp typespec(:json), do: quote(do: %{optional(String.t()) => term()})
  defp typespec(:headers), do: quote(do: %{optional(String.t()) => String.t()})
  defp typespec(mod), do: quote(do: unquote(mod).t())
end

defmodule Avatcado.Company do
  @moduledoc "Registry company details. An address can be unavailable."
  require Avatcado.Model
  Avatcado.Model.fields(name: :text, address: {:optional, :text})
end

defmodule Avatcado.VATResult do
  @moduledoc "Completed VAT or GST check. Company and consultation number can be absent even for a valid answer."
  require Avatcado.Model

  Avatcado.Model.fields(
    valid: :boolean,
    vat_number: :text,
    country_code: :text,
    company: {:nullable, Avatcado.Company},
    requested_at: :time,
    consultation_number: {:optional, :text}
  )
end

defmodule Avatcado.EORIResult do
  @moduledoc "Completed customs registration check."
  require Avatcado.Model

  Avatcado.Model.fields(
    valid: :boolean,
    eori_number: :text,
    country_code: :text,
    company: {:nullable, Avatcado.Company},
    requested_at: :time
  )
end

defmodule Avatcado.RequestInfo do
  @moduledoc "Metadata for submissions and webhook management requests."
  require Avatcado.Model
  Avatcado.Model.fields(request_id: :text)
end

defmodule Avatcado.RatesMeta do
  @moduledoc "Metadata for tax rate queries. Only list responses supply the count."
  require Avatcado.Model
  Avatcado.Model.fields(request_id: :text, count: {:optional, :count})
end

defmodule Avatcado.BatchMeta do
  @moduledoc "Metadata for a direct batch request. Each entry has its own registry provenance."
  require Avatcado.Model

  Avatcado.Model.fields(
    request_id: :text,
    request_duration_ms: {:optional, :count},
    mode: {:optional, :text}
  )
end

defmodule Avatcado.ItemMeta do
  @moduledoc "Per-item metadata. Historical callbacks can omit provenance. Older errors repeat the VAT number."
  require Avatcado.Model

  Avatcado.Model.fields(
    vat_number: {:optional, :text},
    source: {:optional, :text},
    source_status: {:optional, :text},
    cached: {:optional, :boolean},
    stale: {:optional, :boolean},
    cached_at: {:optional, :time}
  )
end

defmodule Avatcado.WebhookMeta do
  @moduledoc "Signed validation job metadata. Failures supply only a job request ID."
  require Avatcado.Model

  Avatcado.Model.fields(
    request_id: :text,
    source: {:optional, :text},
    source_status: {:optional, :text},
    cached: {:optional, :boolean},
    stale: {:optional, :boolean},
    cached_at: {:optional, :time}
  )
end

defmodule Avatcado.BatchItem do
  @moduledoc "One completed check or one error. A negative validity flag is still a completed check."
  require Avatcado.Model

  Avatcado.Model.fields(
    data: {:optional, Avatcado.VATResult},
    error: {:optional, Avatcado.ValidationError},
    meta: Avatcado.ItemMeta
  )
end

defmodule Avatcado.BatchSummary do
  @moduledoc "Counts for direct or completed batches. Succeeded includes completed negative checks."
  require Avatcado.Model
  Avatcado.Model.fields(total: :count, succeeded: :count, failed: :count)
end

defmodule Avatcado.BatchResult do
  @moduledoc "Ordered results, including duplicates and per-number errors."
  require Avatcado.Model
  Avatcado.Model.fields(results: {:array, Avatcado.BatchItem}, summary: Avatcado.BatchSummary)
end

defmodule Avatcado.ValidationError do
  @moduledoc "Per-item failure. Treat the message and number as sensitive."
  require Avatcado.Model
  Avatcado.Model.fields(code: :text, message: :text, vat_number: {:optional, :text})
end

defmodule Avatcado.Submission do
  @moduledoc "Acceptance of an asynchronous job. Its request ID matches the signed callback."
  require Avatcado.Model
  Avatcado.Model.fields(request_id: :text, status: :text, vat_number: :text)
end

defmodule Avatcado.Rejection do
  @moduledoc "One entry rejected before dispatch."
  require Avatcado.Model
  Avatcado.Model.fields(vat_number: :text, error: Avatcado.ValidationError)
end

defmodule Avatcado.BatchSubmission do
  @moduledoc "Acknowledgment of an asynchronous batch. A fully rejected batch has a nil batch ID."
  require Avatcado.Model

  Avatcado.Model.fields(
    batch_id: {:nullable, :text},
    status: :text,
    total: :count,
    accepted: :count,
    rejected: {:array, Avatcado.Rejection}
  )
end

defmodule Avatcado.VATRate do
  @moduledoc "Tax rates in percentage points."
  require Avatcado.Model

  Avatcado.Model.fields(
    country_code: :text,
    country_name: :text,
    currency: :text,
    standard_rate: :amount,
    other_rates: {:array, Avatcado.OtherRate},
    updated_at: :time
  )
end

defmodule Avatcado.OtherRate do
  @moduledoc "Additional tax percentage and service-provided classification."
  require Avatcado.Model
  Avatcado.Model.fields(rate: :amount, type: :text)
end

defmodule Avatcado.WebhookConfig do
  @moduledoc "HTTPS receiver configuration. The signing secret must remain server side."
  require Avatcado.Model
  Avatcado.Model.fields(url: :text, signing_secret: :text, enabled: :boolean, created_at: :time)
end

defmodule Avatcado.Deletion do
  @moduledoc "Confirmation that webhook configuration was removed."
  require Avatcado.Model
  Avatcado.Model.fields(deleted: :boolean)
end

defmodule Avatcado.DeliveryOutcome do
  @moduledoc "Receiver outcome. HTTP success from the API can accompany a failed delivery."
  require Avatcado.Model
  Avatcado.Model.fields(success: :boolean, status_code: {:nullable, :count}, duration_ms: :count)
end

defmodule Avatcado.Delivery do
  @moduledoc "One recorded receiver attempt."
  require Avatcado.Model

  Avatcado.Model.fields(
    id: :text,
    event_type: :text,
    url: :text,
    success: :boolean,
    response_status: {:nullable, :count},
    duration_ms: {:nullable, :count},
    attempt_number: :count,
    created_at: :time
  )
end

defmodule Avatcado.DeliveryPage do
  @moduledoc "A page of recorded deliveries."
  require Avatcado.Model
  Avatcado.Model.fields(deliveries: {:array, Avatcado.Delivery}, has_more: :boolean)

  @doc "Returns the last delivery ID when another page is available."
  @spec next_cursor(t()) :: String.t() | nil
  def next_cursor(%__MODULE__{has_more: true, deliveries: [_ | _] = rows}), do: List.last(rows).id
  def next_cursor(%__MODULE__{}), do: nil
end

defmodule Avatcado.DeliveryDetail do
  @moduledoc "Full evidence for one attempt. Treat payload, headers and receiver text as sensitive."
  require Avatcado.Model

  Avatcado.Model.fields(
    id: :text,
    event_type: :text,
    url: :text,
    success: :boolean,
    response_status: {:nullable, :count},
    duration_ms: {:nullable, :count},
    attempt_number: :count,
    created_at: :time,
    request_payload: :json,
    request_headers: :headers,
    response_body: {:nullable, :text}
  )
end

defmodule Avatcado.TestMessage do
  @moduledoc "Synthetic receiver test data."
  require Avatcado.Model
  Avatcado.Model.fields(message: :text)
end

defmodule Avatcado.FailedValidation do
  @moduledoc "The submitted number and optional requester for a failed job."
  require Avatcado.Model
  Avatcado.Model.fields(vat_number: :text, requester_vat_number: {:optional, :text})
end

defmodule Avatcado.BatchCompletion do
  @moduledoc "All accepted entries of an asynchronous batch, excluding inline rejections."
  require Avatcado.Model

  Avatcado.Model.fields(
    batch_id: :text,
    results: {:array, Avatcado.BatchItem},
    summary: Avatcado.BatchSummary
  )
end

defmodule Avatcado.TestEvent do
  @moduledoc "A signed receiver test with no validation job."
  require Avatcado.Model
  Avatcado.Model.fields(event: :text, data: Avatcado.TestMessage, created_at: :time)
end

defmodule Avatcado.ValidationCompletedEvent do
  @moduledoc "A signed completed validation. Check `data.valid` for the registry answer."
  require Avatcado.Model

  Avatcado.Model.fields(
    event: :text,
    data: Avatcado.VATResult,
    meta: Avatcado.WebhookMeta,
    created_at: :time
  )
end

defmodule Avatcado.ValidationFailedEvent do
  @moduledoc "A signed failure to obtain an answer."
  require Avatcado.Model

  Avatcado.Model.fields(
    event: :text,
    data: Avatcado.FailedValidation,
    error: Avatcado.ValidationError,
    meta: Avatcado.WebhookMeta,
    created_at: :time
  )
end

defmodule Avatcado.BatchCompletedEvent do
  @moduledoc "Signed results of an accepted batch."
  require Avatcado.Model
  Avatcado.Model.fields(event: :text, data: Avatcado.BatchCompletion, created_at: :time)
end

defmodule Avatcado.FieldError do
  @moduledoc "A field that failed API validation. Its message may repeat input."
  require Avatcado.Model
  Avatcado.Model.fields(field: :text, message: :text)
end

defmodule Avatcado.VATMeta do
  @moduledoc "Registry provenance for one VAT request. Mode is test for synthetic answers."
  require Avatcado.Model

  Avatcado.Model.fields(
    request_id: :text,
    request_duration_ms: {:optional, :count},
    mode: {:optional, :text},
    source: :text,
    source_status: :text,
    cached: :boolean,
    stale: :boolean,
    cached_at: {:optional, :time}
  )
end

defmodule Avatcado.EORIMeta do
  @moduledoc "Registry provenance for one EORI request. Mode is test for synthetic answers."
  require Avatcado.Model

  Avatcado.Model.fields(
    request_id: :text,
    request_duration_ms: {:optional, :count},
    mode: {:optional, :text},
    source: :text,
    source_status: :text,
    cached: :boolean,
    stale: :boolean,
    cached_at: {:optional, :time}
  )
end

defmodule Avatcado.Problem do
  @moduledoc "Structured API error details. Treat the message and supplied numbers as private."
  require Avatcado.Model

  Avatcado.Model.fields(
    code: :text,
    message: {:optional, :text},
    docs_url: {:optional, :text},
    vat_number: {:optional, :text},
    requester_vat_number: {:optional, :text},
    eori_number: {:optional, :text},
    plan: {:optional, :text},
    limit: {:optional, :count},
    resets_at: {:optional, :time},
    upgrade_url: {:optional, :text},
    details: {:optional, {:array, Avatcado.FieldError}}
  )
end

defmodule Avatcado.RateLimit do
  @moduledoc "Parsed quota, burst and waiting headers. Missing values are nil."
  require Avatcado.Model

  Avatcado.Model.fields(
    limit: {:optional, :count},
    remaining: {:optional, :count},
    reset: {:optional, :time},
    burst_limit: {:optional, :count},
    burst_remaining: {:optional, :count},
    retry_after: {:optional, :count}
  )
end

defmodule Avatcado.Attempt do
  @moduledoc "Redacted operation timing. Request IDs are for private correlation."
  require Avatcado.Model

  Avatcado.Model.fields(
    method: :text,
    path: :text,
    request_id: :text,
    number: :count,
    status: {:optional, :count},
    elapsed: :amount,
    code: {:optional, :text},
    will_retry: :boolean
  )
end

defmodule Avatcado.Response do
  @moduledoc "Typed data and metadata alongside HTTP status and parsed quota headers."
  @derive {Inspect, only: [:status]}
  @enforce_keys [:data, :meta, :status, :rate_limit]
  defstruct @enforce_keys

  @type t(data, meta) :: %__MODULE__{
          data: data,
          meta: meta,
          status: pos_integer(),
          rate_limit: Avatcado.RateLimit.t()
        }
end

defmodule Avatcado.Error do
  @moduledoc "Structured errors for pattern matching. Treat problem messages and IDs as sensitive."
  @derive {Inspect, only: [:kind, :status, :retryable]}
  @enforce_keys [:kind]
  defstruct [
    :kind,
    :status,
    :code,
    :problem,
    :request_id,
    :validation_id,
    :rate_limit,
    retryable: false
  ]

  @type kind ::
          :configuration
          | :invalid_argument
          | :authentication
          | :permission
          | :invalid_request
          | :not_found
          | :rate_limited
          | :unavailable
          | :api
          | :network
          | :timeout
          | :cancelled
          | :invalid_response
          | :invalid_webhook
  @type t :: %__MODULE__{
          kind: kind(),
          status: non_neg_integer() | nil,
          code: String.t() | nil,
          problem: Avatcado.Problem.t() | nil,
          request_id: String.t() | nil,
          validation_id: String.t() | nil,
          rate_limit: Avatcado.RateLimit.t() | nil,
          retryable: boolean()
        }
end

defmodule Avatcado.Request do
  @moduledoc "One authenticated exchange for a trusted transport. Keep request data private."
  @derive {Inspect, only: [:method, :timeout]}
  @enforce_keys [:method, :url, :headers, :timeout]
  defstruct [:method, :url, :headers, :body, :timeout, :cancellation]

  @type t :: %__MODULE__{
          method: :get | :post | :put | :delete,
          url: String.t(),
          headers: %{String.t() => String.t()},
          body: binary() | nil,
          timeout: pos_integer(),
          cancellation: Avatcado.Cancellation.t() | nil
        }
end

defmodule Avatcado.HTTPResponse do
  @moduledoc "Raw response returned by a trusted HTTP transport. Header names are case insensitive."
  @derive {Inspect, only: [:status]}
  @enforce_keys [:status, :body]
  defstruct [:status, :body, headers: %{}]

  @type t :: %__MODULE__{
          status: pos_integer(),
          body: binary(),
          headers: %{String.t() => String.t()}
        }
end

defmodule Avatcado.Client do
  @moduledoc "An immutable API client. Construct with `Avatcado.new/1` or `Avatcado.new!/1`."
  @derive {Inspect, only: [:timeout, :total_timeout, :retries, :max_retry_delay]}
  @enforce_keys [
    :api_key,
    :base_url,
    :timeout,
    :total_timeout,
    :max_retry_delay,
    :retries,
    :transport,
    :on_attempt
  ]
  defstruct @enforce_keys

  @type t :: %__MODULE__{
          api_key: String.t(),
          base_url: String.t(),
          timeout: pos_integer(),
          total_timeout: pos_integer(),
          max_retry_delay: pos_integer(),
          retries: non_neg_integer(),
          transport: Avatcado.Transport.t(),
          on_attempt: (Avatcado.Attempt.t() -> term()) | nil
        }
end
