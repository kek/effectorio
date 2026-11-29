defmodule Effectorio.Pi.ControllerTest do
  use ExUnit.Case, async: true
  alias Effectorio.Pi.Controller

  @tag :tmp_dir
  test "continues an unfinished round, then starts the next after verified completion", %{
    tmp_dir: dir
  } do
    pid =
      start_controller(
        dir,
        [
          step("Summary and next useful step"),
          step("ROUND_COMPLETE\nVerified throughput"),
          step("ROUND_COMPLETE\nVerified expansion")
        ],
        rounds: 2,
        bot: "miner"
      )

    assert_receive {:factory_controller, ^pid, %{state: :starting, bot: "miner"}}, 500
    assert_receive {:factory_controller, ^pid, %{round: 1, prompt_count: 1}}, 500
    assert_receive {:factory_controller, ^pid, %{round: 1, prompt_count: 2}}, 500

    assert_receive {:factory_controller, ^pid,
                    %{
                      round: 2,
                      completed_rounds: 1,
                      prompt_count: 3,
                      last_report: "Verified throughput"
                    }},
                   500

    assert_receive {:factory_controller, ^pid,
                    %{
                      state: :complete,
                      session_id: "test-pi-new",
                      completed_rounds: 2,
                      tool_count: 3,
                      tools: [%{sequence: 3, round: 2}, %{sequence: 2}, %{sequence: 1}],
                      last_tool: %{success: true, artifact_dir: "/artifacts/test"}
                    }},
                   500

    assert {:ok, %{program: "perform InspectBot({})", value: %{"iron" => 40}}} =
             Controller.tool_result(pid, 1)

    assert :error = Controller.tool_result(pid, 4)

    prompts = File.read!(Path.join(dir, "prompts.jsonl")) |> String.split("\n", trim: true)
    messages = Enum.map(prompts, &JSON.decode!(&1)["message"])

    assert [
             "/skill:factorio Start factory round 1." <> _,
             "/skill:factorio Continue factory round 1" <> _,
             "/skill:factorio Start factory round 2." <> _
           ] = messages

    assert List.last(messages) =~ "Verified throughput"
    assert Enum.all?(messages, &String.contains?(&1, "Your assigned bot is miner."))
    assert File.read!(Path.join(dir, "bot-id")) == "miner\n"
    assert rpc_types(dir) == ["prompt", "prompt", "new_session", "get_state", "prompt"]
  end

  @tag :tmp_dir
  test "a length limit rotates once and resumes the same round from verified evidence", %{
    tmp_dir: dir
  } do
    length = step("Truncated reply", settled(), "length")
    pid = start_controller(dir, [length, length])

    assert_receive {:factory_controller, ^pid,
                    %{
                      state: :blocked,
                      reason: :pi_context_exhausted,
                      round: 1,
                      completed_rounds: 0,
                      prompt_count: 2,
                      tool_count: 2
                    }},
                   500

    assert rpc_types(dir) == ["prompt", "new_session", "get_state", "prompt"]

    [_, resumed] =
      dir |> Path.join("prompts.jsonl") |> File.read!() |> String.split("\n", trim: true)

    message = JSON.decode!(resumed)["message"]
    assert message =~ "/skill:factorio Resume factory round 1"
    assert message =~ "Start with read-only EYG inspections"
    assert message =~ "/artifacts/test"
    assert message =~ "last_eyg_value_preview"
    refute message =~ "Truncated reply"
  end

  @tag :tmp_dir
  test "a length limit with uncertain effects retains receipts and stops", %{tmp_dir: dir} do
    uncertain =
      event(%{
        type: "tool_execution_end",
        toolName: "factorio_eyg",
        toolCallId: "uncertain",
        isError: true,
        result: %{details: %{recovery_required: true, artifact_dir: "/artifacts/check"}}
      }) <>
        report("", "length") <> settled()

    pid = start_controller(dir, [uncertain])

    assert_receive {:factory_controller, ^pid,
                    %{
                      state: :blocked,
                      reason: :pi_context_recovery_required,
                      last_tool: %{artifact_dir: "/artifacts/check", recovery_required: true}
                    }},
                   500

    assert rpc_types(dir) == ["prompt"]
  end

  @tag :tmp_dir
  test "waits for settlement and honors pause before submitting a follow-up", %{tmp_dir: dir} do
    gate = Path.join(dir, "settle")

    settle =
      "while [ ! -f settle ]; do sleep 0.02; done\n" <>
        event(%{type: "agent_settled", aborted: false})

    pid =
      start_controller(
        dir,
        [step("ROUND_CONTINUE\nKeep building", settle), step("ROUND_COMPLETE\nVerified")],
        rounds: 1
      )

    assert_receive {:factory_controller, ^pid, %{round: 1, last_tool: %{success: true}}}, 500
    assert :ok = Controller.pause(pid)
    assert %{state: :running, intent: :pause, prompt_count: 1} = Controller.status(pid)
    File.touch!(gate)

    assert_receive {:factory_controller, ^pid, %{state: :paused, prompt_count: 1}}, 500
    assert :ok = Controller.resume(pid)
    assert_receive {:factory_controller, ^pid, %{state: :complete, prompt_count: 2}}, 500
  end

  @tag :tmp_dir
  test "blocks on operator request and keeps the evidence available", %{tmp_dir: dir} do
    pid = start_controller(dir, [step("ROUND_BLOCKED\nMissing a capability")])

    assert_receive {:factory_controller, ^pid,
                    %{
                      state: :blocked,
                      reason: :operator_needed,
                      prompt_count: 1,
                      last_report: "Missing a capability",
                      last_tool: %{artifact_dir: "/artifacts/test"}
                    }},
                   500
  end

  @tag :tmp_dir
  test "stop lets the current prompt settle without sending another", %{tmp_dir: dir} do
    gate = Path.join(dir, "settle")

    settle =
      "while [ ! -f settle ]; do sleep 0.02; done\n" <>
        event(%{type: "agent_settled", aborted: false})

    pid = start_controller(dir, [step("ROUND_COMPLETE\nVerified", settle)])

    assert_receive {:factory_controller, ^pid, %{round: 1, last_tool: %{success: true}}}, 500
    assert :ok = Controller.stop(pid)
    assert %{state: :running, intent: :stop, prompt_count: 1} = Controller.status(pid)
    File.touch!(gate)

    assert_receive {:factory_controller, ^pid,
                    %{state: :stopped, prompt_count: 1, completed_rounds: 1}},
                   500
  end

  @tag :tmp_dir
  test "does not accept a round-complete claim without EYG evidence", %{tmp_dir: dir} do
    pid =
      start_controller(dir, [
        report("ROUND_COMPLETE\nNo proof") <> event(%{type: "agent_settled", aborted: false})
      ])

    assert_receive {:factory_controller, ^pid,
                    %{
                      state: :blocked,
                      reason: :no_eyg_activity,
                      completed_rounds: 0,
                      prompt_count: 1
                    }},
                   500
  end

  @tag :tmp_dir
  test "retains an interrupted tool receipt and stops after a Pi process failure", %{tmp_dir: dir} do
    failure =
      event(%{
        type: "tool_execution_end",
        toolName: "factorio_eyg",
        toolCallId: "tool-1",
        isError: true,
        result: %{
          details: %{
            success: false,
            recovery_required: true,
            artifact_dir: "/artifacts/uncertain"
          }
        }
      }) <>
        "exit 5\n"

    pid = start_controller(dir, [failure])

    assert_receive {:factory_controller, ^pid,
                    %{
                      state: :blocked,
                      reason: {:pi_exit, 5},
                      prompt_count: 1,
                      last_tool: %{recovery_required: true, artifact_dir: "/artifacts/uncertain"}
                    }},
                   500
  end

  defp start_controller(dir, steps, opts \\ []) do
    executable = Path.join(dir, "fake-pi")
    handshake = response("startup", "get_state", %{isStreaming: false, sessionId: "test-pi"})
    rotated = response("new_session", "new_session", %{cancelled: false})
    new_state = response("startup", "get_state", %{isStreaming: false, sessionId: "test-pi-new"})

    actions =
      steps
      |> Enum.with_index(1)
      |> Enum.map_join(fn {step, index} ->
        ack = response(to_string(index), "prompt", %{disposition: "started"})
        "#{index}) #{ack}#{step};;\n"
      end)

    File.write!(executable, """
    #!/bin/sh
    set -eu
    [ "$*" = '--rpc' ]
    printf '%s\n' "$FACTORIO_BOT" > bot-id
    IFS= read -r request
    case "$request" in *get_state*) ;; *) exit 2;; esac
    while [ ! -f observe ]; do sleep 0.02; done
    #{handshake}
    index=0
    while IFS= read -r request; do
      printf '%s\n' "$request" >> requests.jsonl
      case "$request" in
        *'"type":"new_session"'*) #{rotated};;
        *'"type":"get_state"'*) #{new_state};;
        *'"type":"prompt"'*)
          printf '%s\n' "$request" >> prompts.jsonl
          index=$((index+1))
          case "$index" in
            #{actions}
            *) exit 3 ;;
          esac ;;
        *) exit 4 ;;
      esac
    done
    """)

    File.chmod!(executable, 0o700)

    pid = start_supervised!({Controller, [directory: dir, executable: executable] ++ opts})
    :ok = Controller.subscribe(pid)
    File.touch!(Path.join(dir, "observe"))
    pid
  end

  defp rpc_types(dir) do
    dir
    |> Path.join("requests.jsonl")
    |> File.read!()
    |> String.split("\n", trim: true)
    |> Enum.map(&JSON.decode!(&1)["type"])
  end

  defp settled, do: event(%{type: "agent_settled", aborted: false})

  defp step(text, settle \\ settled(), stop_reason \\ "stop") do
    event(%{
      type: "tool_execution_start",
      toolName: "factorio_eyg",
      toolCallId: "tool-1",
      args: %{purpose: "Measure production", program: "perform InspectBot({})"}
    }) <>
      event(%{
        type: "tool_execution_end",
        toolName: "factorio_eyg",
        toolCallId: "tool-1",
        isError: false,
        result: %{details: %{success: true, artifact_dir: "/artifacts/test", value: %{iron: 40}}}
      }) <>
      report(text, stop_reason) <> event(%{type: "agent_end"}) <> settle
  end

  defp report(text, stop_reason \\ "stop"),
    do:
      event(%{
        type: "message_end",
        message: %{
          role: "assistant",
          stopReason: stop_reason,
          content: [%{type: "text", text: text}]
        }
      })

  defp response(id, command, data),
    do: event(%{type: "response", id: id, command: command, success: true, data: data})

  defp event(data), do: "printf '%s\\n' '#{JSON.encode!(data)}'\n"
end
