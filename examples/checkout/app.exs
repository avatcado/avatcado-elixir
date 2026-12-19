Code.require_file("checkout.exs", __DIR__)

alias Avatcado.Testing

scenarios = [
  {"valid", "DE111111111", :valid},
  {"invalid", "DE000000000", :invalid},
  {"malformed", "DE123", :malformed},
  {"outage", "DE999999999", :unavailable},
  {"stale", "DE555555555", :stale}
]

args = System.argv()

if Enum.any?(args, &(not List.keymember?(scenarios, &1, 0))) do
  IO.puts(:stderr, "Choose valid, invalid, malformed, outage or stale")
  System.halt(1)
end

Testing.with_mock(fn mock ->
  for {name, number, outcome} <- scenarios, args == [] or name in args do
    client = mock |> Testing.vat(number, outcome) |> Testing.client()
    IO.puts("#{name} -> #{Checkout.check(client, number)}")
  end
end)

# Replay one signed synthetic completion to show deduplication.
fixture =
  File.read!(Path.expand("../../tests/fixtures/contract-v1.json", __DIR__)) |> JSON.decode!()

callback =
  fixture["cases"]
  |> Enum.flat_map(&Map.get(&1, "callbacks", []))
  |> Enum.find(&(&1["headers"]["x-avatcado-event"] == "validation.completed"))

raw = callback["body"]
secret = "offline-only"
headers = Testing.sign_webhook(raw, secret)
{:ok, store} = Checkout.start_link()

for _ <- 1..2 do
  result = Checkout.receive_event(store, :example, raw, headers, secret)
  IO.puts("callback -> #{result}")
end

Agent.stop(store)
