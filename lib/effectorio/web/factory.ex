defmodule Effectorio.Web.Factory do
  @moduledoc false
  use GenServer

  alias Effectorio.Pi.Controller
  alias Effectorio.Web.PubSub

  @topic "factory"
  @inactive [:stopped, :complete, :blocked]

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  def subscribe, do: Phoenix.PubSub.subscribe(PubSub, @topic)
  def snapshot, do: GenServer.call(__MODULE__, :snapshot)

  def start(objective, rounds, bot \\ Effectorio.Bot.operator_default()),
    do: GenServer.call(__MODULE__, {:start, objective, rounds, bot})

  def control(run, action), do: GenServer.call(__MODULE__, {:control, run, action})
  def result(run, sequence), do: GenServer.call(__MODULE__, {:result, run, sequence})

  @impl true
  def init(opts) do
    Process.flag(:trap_exit, true)

    {:ok,
     %{
       controller: nil,
       options: Keyword.get(opts, :controller_options, []),
       run: 0,
       view: nil,
       objective: nil
     }}
  end

  @impl true
  def handle_call(:snapshot, _from, state) do
    {:reply, Map.take(state, [:run, :view, :objective]), state}
  end

  def handle_call({:start, objective, rounds, bot}, _from, state) do
    if is_nil(state.view) or state.view.state in @inactive do
      options = Keyword.merge(state.options, rounds: rounds, objective: objective, bot: bot)

      case Controller.start_link(options) do
        {:ok, pid} ->
          if state.controller, do: GenServer.stop(state.controller)
          :ok = Controller.subscribe(pid)

          state = %{
            state
            | controller: pid,
              run: state.run + 1,
              objective: objective,
              view: Controller.status(pid)
          }

          {:reply, :ok, notify(state)}

        error ->
          {:reply, error, state}
      end
    else
      {:reply, {:error, :already_running}, state}
    end
  end

  def handle_call({:control, run, action}, _from, %{run: run, controller: pid} = state)
      when is_pid(pid) and action in [:pause, :resume, :stop] do
    {:reply, controller_call(fn -> apply(Controller, action, [pid]) end), state}
  end

  def handle_call({:result, run, sequence}, _from, %{run: run, controller: pid} = state)
      when is_pid(pid) do
    {:reply, controller_call(fn -> Controller.tool_result(pid, sequence) end), state}
  end

  def handle_call({:result, _, _}, _from, state), do: {:reply, :error, state}
  def handle_call({:control, _, _}, _from, state), do: {:reply, {:error, :run_changed}, state}

  @impl true
  def handle_info({:factory_controller, pid, view}, %{controller: pid} = state) do
    {:noreply, notify(%{state | view: view})}
  end

  def handle_info({:EXIT, pid, _reason}, %{controller: pid, view: view} = state) do
    view = %{view | state: :blocked, reason: :controller_exit, current_tool: nil}
    {:noreply, notify(%{state | controller: nil, view: view})}
  end

  def handle_info(_message, state), do: {:noreply, state}

  defp notify(state) do
    Phoenix.PubSub.broadcast(PubSub, @topic, :factory_updated)
    state
  end

  defp controller_call(fun) do
    fun.()
  catch
    :exit, _ -> {:error, :controller_exit}
  end
end
