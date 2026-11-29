defmodule Effectorio.Pi.Controller do
  @moduledoc """
  Owns a Pi RPC session and gives it one factory prompt at a time. Pi's existing
  extension executes gameplay through EYG and retains the execution artifacts.

  Subscribers receive `{:factory_controller, controller_pid, snapshot}` whenever
  the public state changes. A pause or stop waits for the current prompt to settle
  before taking effect. Start under a supervisor with one controller per bot.
  """

  use GenServer, restart: :temporary

  @pi_args ~w(--mode rpc --no-extensions --no-mcp --tools factorio_eyg
              --skill ./skills/factorio -e ./integrations/pi/index.js)
  @line_size 65_536
  @max_record 32 * 1024 * 1024
  @default_objective """
  Improve factory production and defenses. Choose a bottleneck after measuring
  a fresh baseline, then make and verify a material throughput or production
  capacity improvement using comparable in-game intervals. Protect the factory
  and any expansion with armed coverage and verify ammunition supply. Prioritize
  immediate threats. Verify sustained output without further bot deliveries.
  """
  @report_instructions """
  Keep working through useful and safe steps within the current round. After an
  uncertain effect, inspect receipts and world state before further mutations.
  In your final reply, put one of these labels alone on the first line, followed
  by a brief report:

  ROUND_COMPLETE
  Use only when all round criteria are verified. Give observations and artifact references.

  ROUND_CONTINUE
  Use when more useful work remains. Describe the next step and any recovery needed.

  ROUND_BLOCKED
  Use when you need operator help and no independent work can advance the round.
  Name the blocker and what would resolve it.
  """

  @doc """
  Launch Pi from the checkout. Options include `:directory`, `:rounds` (zero
  means continuous), `:objective`, and `:name` for process registration.
  The child inherits the operator environment, including the bot, password,
  respawn and memory settings.
  """
  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, Keyword.take(opts, [:name]))
  end

  def status(controller), do: GenServer.call(controller, :status)
  def subscribe(controller, pid \\ self()), do: GenServer.call(controller, {:subscribe, pid})
  def pause(controller), do: GenServer.call(controller, :pause)
  def resume(controller), do: GenServer.call(controller, :resume)
  def stop(controller), do: GenServer.call(controller, :stop)

  @impl true
  def init(opts) do
    project = opts |> Keyword.get(:directory, File.cwd!()) |> Path.expand()
    executable = Keyword.get_lazy(opts, :executable, fn -> System.find_executable("pi") end)
    objective = opts |> Keyword.get(:objective, @default_objective) |> String.trim()
    rounds = Keyword.get(opts, :rounds, 0)

    cond do
      objective == "" ->
        {:stop, :empty_objective}

      not is_integer(rounds) or rounds < 0 ->
        {:stop, :invalid_round_count}

      is_nil(executable) ->
        {:stop, :pi_not_found}

      true ->
        options = [
          :binary,
          :exit_status,
          {:line, @line_size},
          {:args, Enum.map(@pi_args, &String.to_charlist/1)},
          {:cd, String.to_charlist(project)},
          {:env, [{~c"FACTORIO_EYG_PROJECT", String.to_charlist(project)}]}
        ]

        port = Port.open({:spawn_executable, String.to_charlist(executable)}, options)
        startup_timer = Process.send_after(self(), :startup_timeout, 30_000)

        state = %{
          port: port,
          pending: nil,
          startup_timer: startup_timer,
          record: [],
          record_size: 0,
          subscribers: %{},
          objective: objective,
          rounds: rounds,
          tool_progress: false,
          round_evidence: false,
          assistant: nil,
          view: %{
            state: :starting,
            intent: :run,
            session_id: nil,
            round: 0,
            completed_rounds: 0,
            prompt_count: 0,
            current_tool: nil,
            last_tool: nil,
            last_report: nil,
            reason: nil
          }
        }

        {:ok, request(state, "get_state", %{})}
    end
  rescue
    error in ErlangError -> {:stop, {:pi_launch_failed, error.original}}
  end

  @impl true
  def handle_call(:status, _from, state), do: {:reply, state.view, state}

  def handle_call({:subscribe, pid}, _from, state) do
    subscribers = Map.put_new_lazy(state.subscribers, pid, fn -> Process.monitor(pid) end)
    send(pid, {:factory_controller, self(), state.view})
    {:reply, :ok, %{state | subscribers: subscribers}}
  end

  def handle_call(:pause, _from, %{view: %{state: status, intent: intent}} = state)
      when status in [:starting, :running, :paused] and intent != :stop do
    {:reply, :ok, publish(state, intent: :pause)}
  end

  def handle_call(:resume, _from, %{view: %{state: :paused}} = state) do
    {:reply, :ok, state |> publish(intent: :run) |> advance()}
  end

  def handle_call(:stop, _from, %{view: %{state: status}} = state)
      when status in [:starting, :running] do
    {:reply, :ok, publish(state, intent: :stop)}
  end

  def handle_call(:stop, _from, state), do: {:reply, :ok, close(state, :stopped)}

  def handle_call(operation, _from, state),
    do: {:reply, {:error, {operation, state.view.state}}, state}

  @impl true
  def handle_info({port, {:data, {ending, chunk}}}, %{port: port} = state) do
    size = state.record_size + byte_size(chunk)

    state =
      cond do
        size > @max_record ->
          close(state, :blocked, :pi_record_too_large)

        ending == :noeol ->
          %{state | record: [chunk | state.record], record_size: size}

        ending == :eol ->
          line = [chunk | state.record] |> Enum.reverse() |> IO.iodata_to_binary()
          state = %{state | record: [], record_size: 0}

          case JSON.decode(line) do
            {:ok, %{"type" => _} = event} -> handle_event(event, state)
            _ -> close(state, :blocked, :invalid_pi_rpc_record)
          end
      end

    {:noreply, state}
  end

  def handle_info({port, {:exit_status, code}}, %{port: port} = state) do
    {:noreply, close(%{state | port: nil}, :blocked, {:pi_exit, code})}
  end

  def handle_info(:startup_timeout, %{view: %{state: :starting}} = state) do
    {:noreply, close(state, :blocked, :pi_startup_timeout)}
  end

  def handle_info({:DOWN, ref, :process, pid, _reason}, state) do
    subscribers =
      case state.subscribers do
        %{^pid => ^ref} -> Map.delete(state.subscribers, pid)
        _ -> state.subscribers
      end

    {:noreply, %{state | subscribers: subscribers}}
  end

  def handle_info(_message, state), do: {:noreply, state}

  defp handle_event(
         %{"type" => "response", "id" => id, "success" => false} = event,
         %{pending: id} = state
       ) do
    close(state, :blocked, {:pi_rpc, event["command"], brief(event["error"])})
  end

  defp handle_event(
         %{
           "type" => "response",
           "id" => id,
           "success" => true,
           "command" => "get_state",
           "data" => %{"isStreaming" => false, "sessionId" => session_id}
         },
         %{pending: id, view: %{state: :starting}} = state
       ) do
    Process.cancel_timer(state.startup_timer)
    state = %{state | pending: nil}
    state |> publish(session_id: session_id) |> advance()
  end

  defp handle_event(
         %{
           "type" => "response",
           "id" => id,
           "success" => true,
           "command" => "prompt",
           "data" => %{"disposition" => "started"}
         },
         %{pending: id} = state
       ),
       do: %{state | pending: nil}

  defp handle_event(%{"type" => "response", "id" => id}, %{pending: id} = state),
    do: close(state, :blocked, :unexpected_pi_response)

  defp handle_event(
         %{"type" => "message_end", "message" => %{"role" => "assistant"} = message},
         %{view: %{state: :running}} = state
       ),
       do: %{state | assistant: message}

  defp handle_event(
         %{"type" => "tool_execution_start", "toolName" => "factorio_eyg", "toolCallId" => id} =
           event,
         state
       ) do
    publish(state, current_tool: %{id: id, purpose: brief(get_in(event, ["args", "purpose"]))})
  end

  defp handle_event(
         %{"type" => "tool_execution_end", "toolName" => "factorio_eyg", "toolCallId" => id} =
           event,
         state
       ) do
    details = get_in(event, ["result", "details"])
    details = if is_map(details), do: details, else: %{}

    tool = %{
      id: id,
      purpose: state.view.current_tool && state.view.current_tool.purpose,
      success: details["success"] == true and event["isError"] == false,
      artifact_dir: details["artifact_dir"],
      recovery_required: details["recovery_required"] == true,
      error: brief(details["error"]),
      duration_ms: event["durationMs"]
    }

    state = %{state | tool_progress: true, round_evidence: state.round_evidence or tool.success}
    publish(state, current_tool: nil, last_tool: tool)
  end

  defp handle_event(%{"type" => "agent_settled"} = event, %{view: %{state: :running}} = state),
    do: settle(state, event["aborted"])

  defp handle_event(_event, state), do: state

  defp settle(state, aborted) do
    {marker, report} = report(state.assistant)
    state = publish(state, last_report: report, current_tool: nil)

    cond do
      aborted == true or marker == :failed ->
        close(state, :blocked, :pi_prompt_failed)

      marker == "ROUND_BLOCKED" ->
        close(state, :blocked, :operator_needed)

      marker == "ROUND_COMPLETE" and state.round_evidence and report != nil ->
        state
        |> publish(completed_rounds: state.view.round)
        |> advance()

      state.tool_progress ->
        advance(state)

      true ->
        close(state, :blocked, :no_eyg_activity)
    end
  end

  defp advance(%{view: %{intent: :stop}} = state), do: close(state, :stopped)

  defp advance(%{rounds: rounds, view: %{completed_rounds: rounds}} = state) when rounds > 0,
    do: close(state, :complete)

  defp advance(%{view: %{intent: :pause}} = state), do: publish(state, state: :paused)

  defp advance(%{view: view} = state) do
    new_round = view.round == view.completed_rounds
    round = if new_round, do: view.round + 1, else: view.round

    instruction =
      if new_round do
        "Start factory round #{round}. Read the checkpoint if available and inspect the live world before choosing a build."
      else
        "Continue factory round #{round} from the last confirmed result. Reinspect after uncertain outcomes and do not replay mutations."
      end

    prompt = "/skill:factorio #{instruction}\n\n#{state.objective}\n\n#{@report_instructions}"
    id = Integer.to_string(view.prompt_count + 1)

    state = %{
      state
      | assistant: nil,
        tool_progress: false,
        round_evidence: !new_round and state.round_evidence
    }

    state = publish(state, state: :running, round: round, prompt_count: view.prompt_count + 1)
    request(state, "prompt", %{"id" => id, "message" => prompt})
  end

  defp report(%{"stopReason" => "stop", "content" => content}) when is_list(content) do
    text =
      content
      |> Enum.flat_map(fn
        %{"type" => "text", "text" => text} when is_binary(text) -> [text]
        _ -> []
      end)
      |> Enum.join("\n")
      |> String.trim()

    case String.split(text, "\n", parts: 2) do
      [marker, body] when marker in ["ROUND_COMPLETE", "ROUND_CONTINUE", "ROUND_BLOCKED"] ->
        {marker, brief(body)}

      _ ->
        {nil, brief(text)}
    end
  end

  defp report(message), do: {:failed, brief(message && message["errorMessage"])}

  defp brief(text) when is_binary(text) do
    case String.trim(text) do
      "" -> nil
      trimmed -> String.slice(trimmed, 0, 2_000)
    end
  end

  defp brief(_), do: nil

  defp request(state, type, params) do
    id = Map.get(params, "id", "startup")
    data = params |> Map.merge(%{"id" => id, "type" => type}) |> JSON.encode!()

    if Port.command(state.port, [data, "\n"]) do
      %{state | pending: id}
    else
      close(state, :blocked, :pi_port_unavailable)
    end
  rescue
    ArgumentError -> close(state, :blocked, :pi_port_unavailable)
  end

  defp close(state, status, reason \\ nil) do
    if state.port && Port.info(state.port), do: Port.close(state.port)
    Process.cancel_timer(state.startup_timer)

    state = %{state | port: nil, pending: nil, assistant: nil, record: [], record_size: 0}
    publish(state, state: status, reason: reason, current_tool: nil)
  end

  defp publish(state, attributes) do
    view = Enum.into(attributes, state.view)

    if view != state.view do
      Enum.each(state.subscribers, fn {pid, _} ->
        send(pid, {:factory_controller, self(), view})
      end)
    end

    %{state | view: view}
  end
end
