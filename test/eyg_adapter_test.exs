defmodule Effectorio.Eyg.AdapterTest do
  use ExUnit.Case, async: true
  alias Effectorio.{Eyg, Eyg.Adapter}

  setup do
    root = Path.join(System.tmp_dir!(), "adapter-test-#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf!(root) end)

    {:ok,
     config: %{
       host: "localhost",
       port: 27015,
       password: "test-secret",
       bot: "default",
       artifact_root: root
     }}
  end

  test "rejects request options before any runner or filesystem effect", %{config: config} do
    runner = fn _, _, _ -> flunk("must not execute") end

    for request <- [
          %{"program" => "{}", "effects" => ["ConfirmLuaConsole"]},
          %{"program" => "{}", "host" => "elsewhere"},
          %{"program" => "{}", "bot" => "other"},
          %{"program" => "{}", "allow_respawn" => true},
          %{"program" => String.duplicate("a", 48_001)},
          %{},
          %{"program" => ""}
        ] do
      assert %{success: false, recovery_required: false} =
               Adapter.execute(request, config, runner)
    end

    refute File.exists?(config.artifact_root)
  end

  test "artifact setup failures are secret-free and never submit a program", %{config: config} do
    File.mkdir_p!(config.artifact_root)
    blocked = Path.join(config.artifact_root, "not-a-directory")
    File.write!(blocked, "occupied")

    result =
      Adapter.execute(
        %{"program" => "{}"},
        %{config | artifact_root: blocked},
        fn _, _, _ -> flunk("artifact failure must precede submission") end
      )

    refute result.success
    refute result.recovery_required
    assert result.artifact_dir == nil
    assert result.error =~ "no program effects dispatched"
    refute result.error =~ config.password
    refute result.error =~ blocked
    assert File.read!(blocked) == "occupied"
  end

  test "retains exclusive source and traces; grants are fixed and secret-free", %{config: config} do
    runner = fn code, actual_config, opts ->
      assert actual_config.bot == "default"
      assert opts[:effects] == Adapter.effects()
      refute "ConfirmLuaConsole" in opts[:effects]
      assert opts[:max_effects] == 100
      opts[:trace].(%{type: "fake_receipt"})
      Eyg.run(nil, code, opts)
    end

    first = Adapter.execute(%{"program" => "{success:True({})}"}, config, runner)
    second = Adapter.execute(%{"program" => "{success:True({})}"}, config, runner)
    assert first.success
    refute first.recovery_required
    refute first.artifact_dir == second.artifact_dir
    assert File.read!(Path.join(first.artifact_dir, "program.eyg")) == "{success:True({})}"
    trace = File.read!(Path.join(first.artifact_dir, "trace.jsonl"))
    refute trace =~ config.password
    assert trace =~ "fake_receipt"
    assert trace =~ "source_sha256"
    assert trace =~ "adapter_result"
  end

  test "ungranted effects and imports never reach game backend", %{config: config} do
    runner = fn code, _, opts ->
      Eyg.run(
        nil,
        code,
        Keyword.put(opts, :call, fn _, _ -> flunk("denied before game call") end)
      )
    end

    for code <- [
          "perform ConfirmLuaConsole({confirm:True({})})",
          "perform Bash({command:\"whoami\"})",
          "import \"file:///etc/passwd\""
        ] do
      assert %{success: false} = Adapter.execute(%{"program" => code}, config, runner)
    end
  end

  test "forwards typed game effects only and preserves receipts", %{config: config} do
    parent = self()

    runner = fn code, _, opts ->
      call = fn :inspect_simulation, %{} ->
        send(parent, :inspected)

        {:ok,
         %{
           "ok" => true,
           "tick" => 42,
           "data" => %{
             "speed" => 1,
             "tick_paused" => false,
             "connected_players" => 0,
             "version" => "2.1.24"
           }
         }}
      end

      Eyg.run(nil, code, Keyword.put(opts, :call, call))
    end

    result =
      Adapter.execute(
        %{
          "program" =>
            "match perform InspectSimulation({}) {Ok(s)->{{success:True({}),tick:s.tick}} Error(e)->{{success:False({}),tick:0}}}"
        },
        config,
        runner
      )

    assert result.success
    assert result.value["tick"] == 42
    assert_received :inspected
  end

  test "tool-only agent can discover schemas without a filesystem capability", %{config: config} do
    runner = fn code, _, opts ->
      Eyg.run(
        nil,
        code,
        Keyword.put(opts, :call, fn _, _ -> flunk("schema lookup is host-local") end)
      )
    end

    result =
      Adapter.execute(
        %{
          "program" =>
            "match perform DescribeEffect({name:\"Build\"}) {Ok(s)->{{schema:s.argument_json}} Error(e)->{{schema:e}}}"
        },
        config,
        runner
      )

    assert result.success

    assert JSON.decode!(result.value["schema"])["fields"]["position"]["fields"]["x2"] == %{
             "kind" => "integer"
           }
  end

  test "exact Pi tool examples typecheck and handle success and errors", %{config: config} do
    {json, 0} =
      System.cmd("node", [
        "--input-type=module",
        "-e",
        "import {programExamples} from './integrations/pi/core.js'; console.log(JSON.stringify(programExamples))"
      ])

    examples = JSON.decode!(json)
    config = Map.put(config, :memory_root, Path.join(config.artifact_root, "notes"))

    for {name, code} <- examples, fail_backend <- [false, true] do
      runner = fn source, _, opts ->
        call = fn :inspect, %{"radius" => 0} ->
          if fail_backend do
            {:ok, %{"ok" => false, "error" => "test unavailable"}}
          else
            {:ok,
             %{
               "ok" => true,
               "tick" => 42,
               "data" => %{
                 "position" => %{"x" => 1, "y" => 2},
                 "health" => 100,
                 "surface" => "nauvis",
                 "inventory" => [],
                 "active_action" => nil
               }
             }}
          end
        end

        Eyg.run(nil, source, Keyword.put(opts, :call, call))
      end

      result = Adapter.execute(%{"program" => code}, config, runner)
      assert result.error != "type check failed (invalid type or unapproved effects)"

      if name == "inspectBot" and fail_backend do
        assert result.value["success"] == false
        assert result.value["bot_id"] == ""
        assert result.value["inventory"] == []
        assert result.value["error"] != ""
      else
        assert result.success, inspect(result)
        assert result.value["success"] == true
        assert result.value["error"] == ""
        if name == "inspectBot", do: assert(result.value["bot_id"] == config.bot)
      end
    end
  end

  test "respawn is denied by default and granted only by operator boolean", %{config: config} do
    code =
      "match perform SpawnBot({position:{x2:80,y2:-66}}) {Ok(s)->{{success:True({}),existing:s.existing,x_milli:s.x_milli,error:\"\"}} Error(e)->{{success:False({}),existing:False({}),x_milli:0,error:e}}}"

    denied_runner = fn source, _, opts ->
      Eyg.run(nil, source, Keyword.put(opts, :call, fn _, _ -> flunk("no spawn grant") end))
    end

    for setting <- [nil, false, "true"] do
      refute "SpawnBot" in Adapter.effects(Map.put(config, :allow_respawn, setting))

      result =
        Adapter.execute(
          %{"program" => code},
          Map.put(config, :allow_respawn, setting),
          denied_runner
        )

      refute result.success
    end

    parent = self()

    for existing <- [false, true] do
      runner = fn source, _, opts ->
        assert opts[:bot] == "default"
        assert "SpawnBot" in opts[:effects]
        refute "ConfirmLuaConsole" in opts[:effects]

        call = fn :spawn, %{"position" => %{"x" => 40.0, "y" => -33.0}} ->
          send(parent, :spawn_called)

          {:ok,
           %{
             "ok" => true,
             "tick" => 42,
             "data" => %{"position" => %{"x" => 40, "y" => -33}, "existing" => existing}
           }}
        end

        Eyg.run(nil, source, Keyword.put(opts, :call, call))
      end

      result =
        Adapter.execute(%{"program" => code}, Map.put(config, :allow_respawn, true), runner)

      assert result.success, inspect(result)
      assert result.value["existing"] == existing
      assert result.value["x_milli"] == 40_000
      assert_received :spawn_called
      refute_received :spawn_called
      trace = File.read!(Path.join(result.artifact_dir, "trace.jsonl"))
      assert trace =~ "SpawnBot"
      assert trace =~ "game_receipt"
    end
  end

  test "uncertain respawn is never retried", %{config: config} do
    parent = self()

    runner = fn source, _, opts ->
      Eyg.run(
        nil,
        source,
        Keyword.put(opts, :call, fn :spawn, _ ->
          send(parent, :spawn_attempted)
          {:error, :lost_response}
        end)
      )
    end

    result =
      Adapter.execute(
        %{"program" => "perform SpawnBot({position:{x2:0,y2:0}})"},
        Map.put(config, :allow_respawn, true),
        runner
      )

    refute result.success
    assert result.recovery_required
    assert_received :spawn_attempted
    refute_received :spawn_attempted
  end

  test "authentication rejection is a pre-dispatch failure", %{config: config} do
    {:ok, listener} = :gen_tcp.listen(0, [:binary, active: false, ip: {127, 0, 0, 1}])
    {:ok, {_, port}} = :inet.sockname(listener)

    task =
      Task.async(fn ->
        {:ok, socket} = :gen_tcp.accept(listener, 2000)
        {:ok, _auth_request} = :gen_tcp.recv(socket, 0, 2000)

        :ok =
          :gen_tcp.send(
            socket,
            <<10::little-signed-32, -1::little-signed-32, 2::little-signed-32, 0, 0>>
          )

        :gen_tcp.close(socket)
      end)

    try do
      result =
        Adapter.execute(%{"program" => "perform InspectBot({})"}, %{
          config
          | host: "127.0.0.1",
            port: port
        })

      refute result.success
      refute result.recovery_required
      assert result.error =~ "authentication failed"
      trace = File.read!(Path.join(result.artifact_dir, "trace.jsonl"))
      assert trace =~ "adapter_result"
      refute trace =~ "effect-request"
      Task.await(task, 3000)
    after
      :gen_tcp.close(listener)
    end
  end

  test "connection refusal preserves terminal trace and does not claim mutation uncertainty", %{
    config: config
  } do
    {:ok, listener} = :gen_tcp.listen(0, [:binary, active: false, ip: {127, 0, 0, 1}])
    {:ok, {_, port}} = :inet.sockname(listener)
    :gen_tcp.close(listener)

    result =
      Adapter.execute(%{"program" => "perform InspectBot({})"}, %{
        config
        | host: "127.0.0.1",
          port: port
      })

    refute result.success
    refute result.recovery_required
    assert result.error =~ "connection refused"
    assert result.error =~ "no program effects dispatched"
    trace = File.read!(Path.join(result.artifact_dir, "trace.jsonl"))
    assert trace =~ "adapter_result"
    refute trace =~ "effect-request"
    refute trace =~ config.password
  end

  test "parse/type rejection before dispatch does not require world recovery", %{config: config} do
    runner = fn code, _, opts ->
      Eyg.run(nil, code, Keyword.put(opts, :call, fn _, _ -> flunk("no dispatch") end))
    end

    for code <- [
          "let a = 1; a",
          "match perform ReadNotes({kind:\"checkpoint\",limit:1}) {Ok(s)->{{notes:s}} Error(_)->{{notes:[]}}}"
        ] do
      result = Adapter.execute(%{"program" => code}, config, runner)
      refute result.success
      refute result.recovery_required
      trace = File.read!(Path.join(result.artifact_dir, "trace.jsonl"))
      refute trace =~ "effect-request"
      assert trace =~ "adapter_result"
    end
  end

  test "oversized read-only results explain the limit without requiring recovery", %{
    config: config
  } do
    runner = fn code, _, opts ->
      Eyg.run(
        nil,
        code,
        Keyword.put(opts, :call, fn _, _ -> flunk("schema lookup is host-local") end)
      )
    end

    program = """
    let schema = perform DescribeEffect({name:"Inspect"})
    #{inspect(String.duplicate("a", 13_000), printable_limit: :infinity)}
    """

    result = Adapter.execute(%{"program" => program}, config, runner)

    refute result.success
    refute result.recovery_required
    assert result.error =~ "result_too_large"
    assert result.error =~ "Return fewer fields or split read-only observations"
    assert result.error =~ ~r/the returned value is 13\d\d\d bytes; the limit is 12000/
    trace = File.read!(Path.join(result.artifact_dir, "trace.jsonl"))
    assert trace =~ "effect-response"
    assert trace =~ "result_too_large"
  end

  test "returning a raw result requires recovery only after a mutation attempt", %{
    config: config
  } do
    runner = fn code, _, opts ->
      call = fn :stop, %{} -> {:ok, %{"ok" => true, "tick" => 42, "data" => %{}}} end
      Eyg.run(nil, code, Keyword.put(opts, :call, call))
    end

    for {program, recovery} <- [
          {~s|let schema = perform DescribeEffect({name:"Inspect"})\n{schema:schema}|, false},
          {"let stopped = perform Stop({})\n{stopped:stopped}", true}
        ] do
      result = Adapter.execute(%{"program" => program}, config, runner)

      refute result.success
      assert result.error == "result is not JSON-compatible"
      assert result.recovery_required == recovery
    end
  end

  test "oversized results still require recovery after an immediate mutation", %{config: config} do
    parent = self()

    runner = fn code, _, opts ->
      call = fn :stop, %{} ->
        send(parent, :stopped)
        {:ok, %{"ok" => true, "tick" => 42, "data" => %{}}}
      end

      Eyg.run(nil, code, Keyword.put(opts, :call, call))
    end

    program = """
    let stopped = perform Stop({})
    #{inspect(String.duplicate("a", 13_000), printable_limit: :infinity)}
    """

    result = Adapter.execute(%{"program" => program}, config, runner)

    refute result.success
    assert result.recovery_required
    assert result.error =~ "result_too_large"
    assert_received :stopped
    refute_received :stopped
    trace = File.read!(Path.join(result.artifact_dir, "trace.jsonl"))
    assert trace =~ "effect-response"
  end

  test "failure never retries and demands recovery", %{config: config} do
    runner = fn _, _, opts ->
      opts[:trace].(%{type: "action_submission", method: "walk_to"})
      send(self(), :attempted)
      {:error, :unknown_outcome, []}
    end

    assert %{success: false, recovery_required: true} =
             Adapter.execute(%{"program" => "{}"}, config, runner)

    assert_received :attempted
    refute_received :attempted
  end
end
