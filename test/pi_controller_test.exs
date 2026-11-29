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
        rounds: 2
      )

    assert_receive {:factory_controller, ^pid, %{state: :starting}}, 500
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
                      session_id: "test-pi",
                      completed_rounds: 2,
                      last_tool: %{success: true, artifact_dir: "/artifacts/test"}
                    }},
                   500

    prompts = File.read!(Path.join(dir, "prompts.jsonl")) |> String.split("\n", trim: true)
    messages = Enum.map(prompts, &JSON.decode!(&1)["message"])

    assert [
             "/skill:factorio Start factory round 1." <> _,
             "/skill:factorio Continue factory round 1" <> _,
             "/skill:factorio Start factory round 2." <> _
           ] = messages
  end

  @tag :tmp_dir
  test "waits for settlement and honors pause before submitting a follow-up", %{tmp_dir: dir} do
    gate = Path.join(dir, "settle")

    settle =
      "while [ ! -f \"$FACTORIO_EYG_PROJECT/settle\" ]; do sleep 0.02; done\n" <>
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
      "while [ ! -f \"$FACTORIO_EYG_PROJECT/settle\" ]; do sleep 0.02; done\n" <>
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
    [ "$*" = '--mode rpc --no-extensions --no-mcp --tools factorio_eyg --skill ./skills/factorio -e ./integrations/pi/index.js' ]
    [ "$PWD" = "$FACTORIO_EYG_PROJECT" ]
    IFS= read -r request
    case "$request" in *get_state*) ;; *) exit 2;; esac
    while [ ! -f "$FACTORIO_EYG_PROJECT/observe" ]; do sleep 0.02; done
    #{handshake}
    index=0
    while IFS= read -r request; do
      printf '%s\n' "$request" >> prompts.jsonl
      index=$((index+1))
      case "$index" in
        #{actions}
        *) exit 3 ;;
      esac
    done
    """)

    File.chmod!(executable, 0o700)

    pid = start_supervised!({Controller, [directory: dir, executable: executable] ++ opts})
    :ok = Controller.subscribe(pid)
    File.touch!(Path.join(dir, "observe"))
    pid
  end

  defp step(text, settle \\ event(%{type: "agent_settled", aborted: false})) do
    event(%{
      type: "tool_execution_start",
      toolName: "factorio_eyg",
      toolCallId: "tool-1",
      args: %{purpose: "Measure production"}
    }) <>
      event(%{
        type: "tool_execution_end",
        toolName: "factorio_eyg",
        toolCallId: "tool-1",
        isError: false,
        result: %{details: %{success: true, artifact_dir: "/artifacts/test"}}
      }) <>
      report(text) <> event(%{type: "agent_end"}) <> settle
  end

  defp report(text),
    do:
      event(%{
        type: "message_end",
        message: %{role: "assistant", stopReason: "stop", content: [%{type: "text", text: text}]}
      })

  defp response(id, command, data),
    do: event(%{type: "response", id: id, command: command, success: true, data: data})

  defp event(data), do: "printf '%s\\n' '#{JSON.encode!(data)}'\n"
end
