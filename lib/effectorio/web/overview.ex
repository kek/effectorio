defmodule Effectorio.Web.Overview do
  @moduledoc """
  Polls read-only factory statistics for the dashboard through typed EYG:
  `InspectProduction` for each window and `InspectMap` around the operator's bot.
  """
  use GenServer

  alias Effectorio.{Bot, Eyg, Rcon}
  alias Effectorio.Web.PubSub

  @topic "overview"
  @interval 15_000
  @windows ["1m", "10m", "1h"]
  @map_radius 96

  def start_link(opts),
    do: GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))

  def subscribe, do: Phoenix.PubSub.subscribe(PubSub, @topic)
  def snapshot(server \\ __MODULE__), do: GenServer.call(server, :snapshot)
  def windows, do: @windows

  @impl true
  def init(opts) do
    state = %{
      fetch: Keyword.get(opts, :fetch, &fetch/0),
      tasks: Keyword.get(opts, :tasks, Effectorio.Web.Tasks),
      interval: Keyword.get(opts, :interval, @interval),
      task: nil,
      production: %{},
      map: nil,
      error: nil,
      updated_at: nil
    }

    if Keyword.get(opts, :poll, true), do: send(self(), :poll)
    {:ok, state}
  end

  @impl true
  def handle_call(:snapshot, _from, state),
    do: {:reply, Map.take(state, [:production, :map, :error, :updated_at]), state}

  @impl true
  def handle_info(:poll, %{task: nil} = state) do
    # Unlinked, so a failed poll (e.g. Factorio still starting) cannot take the
    # dashboard down; the :DOWN handler records it and schedules the next poll.
    {:noreply, %{state | task: Task.Supervisor.async_nolink(state.tasks, state.fetch)}}
  end

  def handle_info(:poll, state), do: {:noreply, state}

  def handle_info({ref, result}, %{task: %Task{ref: ref}} = state) do
    Process.demonitor(ref, [:flush])
    Process.send_after(self(), :poll, state.interval)

    state =
      case result do
        {:ok, production, map} ->
          %{
            state
            | production: production,
              map: map,
              error: nil,
              updated_at: DateTime.utc_now()
          }

        {:error, error} ->
          %{state | error: error}
      end

    Phoenix.PubSub.broadcast(PubSub, @topic, :overview_updated)
    {:noreply, %{state | task: nil}}
  end

  def handle_info({:DOWN, ref, :process, _, reason}, %{task: %Task{ref: ref}} = state) do
    Process.send_after(self(), :poll, state.interval)
    Phoenix.PubSub.broadcast(PubSub, @topic, :overview_updated)
    {:noreply, %{state | task: nil, error: "Statistics poll failed: #{inspect(reason)}"}}
  end

  def handle_info(_message, state), do: {:noreply, state}

  @doc false
  def fetch do
    case System.get_env("FACTORIO_RCON_PASSWORD") do
      nil ->
        {:error, "Set FACTORIO_RCON_PASSWORD to show factory statistics."}

      password ->
        # Rcon.start_link links even when the connection fails; trap that exit
        # so the poll reports an error instead of crashing.
        Process.flag(:trap_exit, true)

        case Rcon.start_link(password: password) do
          {:ok, client} ->
            try do
              collect(fn code, effects ->
                Eyg.run(client, code, effects: effects, bot: Bot.operator_default())
              end)
            after
              GenServer.stop(client)
            end

          {:error, reason} ->
            {:error, "Factorio is not reachable over RCON (#{inspect(reason)})."}
        end
    end
  catch
    :exit, reason -> {:error, "Factorio is not reachable over RCON (#{inspect(reason)})."}
  end

  @doc false
  # Each window is its own program so a full item list stays within the result limit.
  def collect(run) do
    with {:ok, production} <- production(run),
         {:ok, map} <- run_effect(run, "InspectMap", "{radius: #{@map_radius}}") do
      {:ok, production, map}
    end
  end

  defp production(run) do
    Enum.reduce_while(@windows, {:ok, %{}}, fn window, {:ok, acc} ->
      case run_effect(run, "InspectProduction", ~s({window: "#{window}"})) do
        {:ok, value} -> {:cont, {:ok, Map.put(acc, window, value)}}
        error -> {:halt, error}
      end
    end)
  end

  # EYG match branches share one type, so failures return a same-shaped record
  # with a zero sentinel and the error text in a string field.
  defp run_effect(run, "InspectProduction" = effect, argument),
    do:
      run_effect(
        run,
        effect,
        argument,
        "{tick: 0, window: e, ticks: 0, items: [], truncated: True({})}",
        "ticks",
        "window"
      )

  defp run_effect(run, "InspectMap" = effect, argument),
    do:
      run_effect(
        run,
        effect,
        argument,
        "{tick: 0, x: 0, y: 0, cell: 0, rows: [e], truncated: True({})}",
        "cell",
        "rows"
      )

  defp run_effect(run, effect, argument, failure, sentinel, message) do
    code = "match perform #{effect}(#{argument}) { Ok(s) -> {s} Error(e) -> {#{failure}} }"

    case run.(code, [effect]) do
      {:ok, %{"ok" => true, "value" => %{^sentinel => 0} = value}, _} ->
        {:error, "#{effect}: #{value |> Map.get(message) |> List.wrap() |> Enum.join()}"}

      {:ok, %{"ok" => true, "value" => value}, _} ->
        {:ok, value}

      {:ok, result, _} ->
        {:error, "#{effect} failed: #{inspect(result)}"}

      {:error, reason, _} ->
        {:error, "#{effect} failed: #{inspect(reason)}"}
    end
  end
end
