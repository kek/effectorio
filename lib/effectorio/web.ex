defmodule Effectorio.Web do
  @moduledoc "Supervision tree for the opt-in local factory dashboard."
  use Supervisor

  alias Effectorio.Web.{Endpoint, Factory, PubSub}

  def start_link(opts \\ []), do: Supervisor.start_link(__MODULE__, opts)

  @impl true
  def init(opts) do
    port = Keyword.get(opts, :port, 4000)

    endpoint = [
      server: Keyword.get(opts, :server, true),
      http: [ip: {127, 0, 0, 1}, port: port],
      url: [port: port],
      secret_key_base: Base.encode64(:crypto.strong_rand_bytes(64))
    ]

    Supervisor.init(
      [{Phoenix.PubSub, name: PubSub}, {Factory, opts}, {Endpoint, endpoint}],
      strategy: :rest_for_one
    )
  end
end
