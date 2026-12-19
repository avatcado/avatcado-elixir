defmodule Avatcado.Webhooks do
  @moduledoc "Configure an HTTPS receiver and inspect or replay its delivery history."
  alias Avatcado.{
    Client,
    Decoder,
    Executor,
    RequestInfo,
    WebhookConfig,
    Deletion,
    DeliveryOutcome,
    DeliveryPage,
    DeliveryDetail
  }

  @config "/v1/webhooks/config"
  @deliveries "/v1/webhooks/deliveries"

  @doc "Fetch the receiver and its sensitive signing secret."
  @spec get_config(Client.t(), keyword()) :: Avatcado.result(WebhookConfig.t(), RequestInfo.t())
  def get_config(client, opts \\ []),
    do: Executor.call(client, :get, @config, opts, WebhookConfig, RequestInfo)

  @doc "Create or update a receiver. Omitting enabled turns delivery on."
  @spec set_config(Client.t(), String.t(), keyword()) ::
          Avatcado.result(WebhookConfig.t(), RequestInfo.t())
  def set_config(client, url, opts \\ []) do
    with true <- Executor.valid?(opts, [:enabled]) and Executor.flag?(opts[:enabled]),
         true <- Executor.text?(url),
         {:ok, %URI{scheme: "https", host: host, userinfo: nil, fragment: nil}}
         when host not in [nil, ""] <- URI.new(url) do
      Executor.call(client, :put, @config, opts, WebhookConfig, RequestInfo,
        url: url,
        enabled: opts[:enabled]
      )
    else
      _ -> Executor.invalid()
    end
  end

  @doc "Remove the configured receiver."
  @spec delete_config(Client.t(), keyword()) :: Avatcado.result(Deletion.t(), RequestInfo.t())
  def delete_config(client, opts \\ []),
    do: Executor.call(client, :delete, @config, opts, Deletion, RequestInfo)

  @doc "Send a synthetic event. Check the receiver's success field separately."
  @spec test(Client.t(), keyword()) :: Avatcado.result(DeliveryOutcome.t(), RequestInfo.t())
  def test(client, opts \\ []),
    do: Executor.call(client, :post, "/v1/webhooks/test", opts, DeliveryOutcome, RequestInfo)

  @doc "List attempts by limit, cursor and status. Continue using Avatcado.DeliveryPage.next_cursor/1."
  @spec list_deliveries(Client.t(), keyword()) ::
          Avatcado.result(DeliveryPage.t(), RequestInfo.t())
  def list_deliveries(client, opts \\ []) do
    if Executor.valid?(opts, [:limit, :cursor, :status]) and
         (is_nil(opts[:limit]) or opts[:limit] in 1..50) and
         (is_nil(opts[:cursor]) or Decoder.uuid?(opts[:cursor])) and
         opts[:status] in [nil, :failed, :success, "failed", "success"] do
      Executor.call(client, :get, @deliveries, opts, DeliveryPage, RequestInfo,
        limit: opts[:limit],
        cursor: opts[:cursor],
        status: opts[:status]
      )
    else
      Executor.invalid()
    end
  end

  @doc "Fetch sensitive request headers, payload and receiver text for one attempt."
  @spec get_delivery(Client.t(), String.t(), keyword()) ::
          Avatcado.result(DeliveryDetail.t(), RequestInfo.t())
  def get_delivery(client, id, opts \\ []) do
    if Decoder.uuid?(id) do
      Executor.call(client, :get, @deliveries <> "/" <> id, opts, DeliveryDetail, RequestInfo, [],
        template: @deliveries <> "/{id}"
      )
    else
      Executor.invalid()
    end
  end

  @doc "Send a recorded payload to the current receiver. Inspect the returned success flag."
  @spec replay_delivery(Client.t(), String.t(), keyword()) ::
          Avatcado.result(DeliveryOutcome.t(), RequestInfo.t())
  def replay_delivery(client, id, opts \\ []) do
    if Decoder.uuid?(id) do
      Executor.call(
        client,
        :post,
        @deliveries <> "/" <> id <> "/replay",
        opts,
        DeliveryOutcome,
        RequestInfo,
        [],
        template: @deliveries <> "/{id}/replay"
      )
    else
      Executor.invalid()
    end
  end
end
