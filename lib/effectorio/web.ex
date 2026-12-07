defmodule Effectorio.Web do
  @moduledoc "Supervision tree for the opt-in local factory dashboard."
  use Supervisor

  alias Effectorio.Web.{Endpoint, Factory, Overview, PubSub}

  def start_link(opts \\ []), do: Supervisor.start_link(__MODULE__, opts)

  @impl true
  def init(opts) do
    port = Keyword.get(opts, :port, 4000)
    hosts = ["127.0.0.1", "localhost" | Keyword.get(opts, :hosts, [])]

    endpoint = [
      server: Keyword.get(opts, :server, true),
      http: [ip: {127, 0, 0, 1}, port: port],
      url: [port: port],
      hosts: hosts,
      check_origin: Enum.map(hosts, &("//" <> &1)),
      secret_key_base: Base.encode64(:crypto.strong_rand_bytes(64))
    ]

    Supervisor.init(
      [
        {Phoenix.PubSub, name: PubSub},
        {Factory, opts},
        {Endpoint, endpoint},
        {Task.Supervisor, name: Effectorio.Web.Tasks},
        {Overview, Keyword.get(opts, :overview, [])}
      ],
      strategy: :rest_for_one
    )
  end
end
