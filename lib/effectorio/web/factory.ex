defmodule Effectorio.Web.Factory do
  @moduledoc false
  use GenServer

  alias Effectorio.Pi.Controller
  alias Effectorio.Web.PubSub

  @topic "factory"
  @inactive [:stopped, :complete, :blocked]

  @launch_file "tmp/effectorio-dashboard/last-launch.json"
  @launch_keys ["objective", "rounds", "bot"]

  def start_link(opts),
    do: GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))

  def subscribe, do: Phoenix.PubSub.subscribe(PubSub, @topic)
  def snapshot(server \\ __MODULE__), do: GenServer.call(server, :snapshot)

  @doc "The launch form last submitted, kept across dashboard restarts."
  def last_launch(server \\ __MODULE__), do: GenServer.call(server, :last_launch)

  @doc "Remembers the submitted launch form as entered, so the next run can refine it."
  def remember_launch(server \\ __MODULE__, form),
    do: GenServer.call(server, {:remember_launch, form})

  def start(objective, rounds, bot \\ Effectorio.Bot.operator_default()),
    do: GenServer.call(__MODULE__, {:start, objective, rounds, bot})

  def control(run, action), do: GenServer.call(__MODULE__, {:control, run, action})
  def result(run, sequence), do: GenServer.call(__MODULE__, {:result, run, sequence})

  @impl true
  def init(opts) do
    Process.flag(:trap_exit, true)
    launch_file = opts |> Keyword.get(:launch_file, @launch_file) |> Path.expand()

    {:ok,
     %{
       controller: nil,
       options: Keyword.get(opts, :controller_options, []),
       run: 0,
       view: nil,
       objective: nil,
       launch_file: launch_file,
       launch: read_launch(launch_file)
     }}
  end

  @impl true
  def handle_call(:snapshot, _from, state) do
    {:reply, Map.take(state, [:run, :view, :objective]), state}
  end

  def handle_call(:last_launch, _from, state), do: {:reply, state.launch, state}

  def handle_call({:remember_launch, form}, _from, state) do
    launch = form |> Map.take(@launch_keys) |> Map.filter(fn {_, v} -> is_binary(v) end)
    launch = Map.merge(default_launch(), launch)

    case write_launch(state.launch_file, launch) do
      :ok -> {:reply, :ok, %{state | launch: launch}}
      error -> {:reply, error, %{state | launch: launch}}
    end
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

  defp default_launch,
    do: %{"objective" => "", "rounds" => "0", "bot" => Effectorio.Bot.operator_default()}

  defp read_launch(file) do
    with {:ok, contents} <- File.read(file),
         {:ok, %{} = saved} <- JSON.decode(contents) do
      saved = saved |> Map.take(@launch_keys) |> Map.filter(fn {_, v} -> is_binary(v) end)
      Map.merge(default_launch(), saved)
    else
      _ -> default_launch()
    end
  end

  defp write_launch(file, launch) do
    temporary = file <> ".tmp"

    with :ok <- File.mkdir_p(Path.dirname(file)),
         :ok <- File.write(temporary, JSON.encode!(launch)) do
      File.rename(temporary, file)
    end
  end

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
