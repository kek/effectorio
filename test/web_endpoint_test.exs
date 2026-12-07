defmodule Effectorio.Web.EndpointTest do
  use ExUnit.Case, async: false
  import Plug.Test

  alias Effectorio.Web.{Endpoint, Overview}

  @production %{
    "ticks" => 36_000,
    "truncated" => false,
    "items" => [
      %{"name" => "iron-plate", "produced" => 1200, "consumed" => 1500},
      %{"name" => "iron-gear-wheel", "produced" => 30, "consumed" => 0}
    ]
  }
  @map %{"x" => -2, "y" => -2, "cell" => 1, "rows" => ["mm..", "..b@", "rrww", "e..."]}

  setup do
    parent = self()

    fetch = fn ->
      send(parent, :fetched)
      {:ok, Map.new(Overview.windows(), &{&1, @production}), @map}
    end

    start_supervised!(
      {Effectorio.Web,
       server: false, hosts: ["tomat.example.ts.net"], overview: [fetch: fetch, interval: 60_000]}
    )

    assert_receive :fetched
    :ok
  end

  test "accepts localhost and named hosts and rejects others" do
    assert Endpoint.call(conn(:get, "http://localhost/"), []).status == 200
    assert Endpoint.call(conn(:get, "http://tomat.example.ts.net/"), []).status == 200

    assert %{status: 400, resp_body: "Open the dashboard from localhost."} =
             Endpoint.call(conn(:get, "http://elsewhere.example/"), [])

    assert Endpoint.config(:check_origin) ==
             ["//127.0.0.1", "//localhost", "//tomat.example.ts.net"]
  end

  test "shows per-minute production and a schematic map" do
    wait_for(fn -> Overview.snapshot().updated_at end)
    body = Endpoint.call(conn(:get, "http://localhost/"), []).resp_body

    # 1200 plates over 10 minutes is 120 per minute; consumption exceeds it.
    assert body =~ "Iron plate"

    assert body =~
             ~r/<span>120<\/span>\s*<span>150<\/span>\s*<span class="error-text">-30<\/span>/

    assert body =~ ~r/<span class="good-text">\+3.0<\/span>/
    assert body =~ ~s(viewBox="0 0 4 4")
    assert body =~ ~s(<rect x="0" y="0" width="2" height="1" fill="#8ee3c1")
    assert body =~ ~s(<rect x="3" y="1" width="1" height="1" fill="#ffffff")
  end

  test "an unreachable server is reported without crashing the dashboard" do
    tasks = start_supervised!({Task.Supervisor, name: __MODULE__.Tasks}, id: :tasks)
    overview = :"overview_#{System.unique_integer([:positive])}"

    # The real fetch against a closed port, as when Factorio is still starting.
    fetch = fn ->
      Process.flag(:trap_exit, true)
      {:error, _} = Effectorio.Rcon.start_link(password: "x", port: 1)
      exit(:connection_failed)
    end

    pid =
      start_supervised!(
        {Overview, name: overview, tasks: tasks, fetch: fetch, interval: 60_000},
        id: :overview
      )

    wait_for(fn -> Overview.snapshot(overview).error end)
    assert Process.alive?(pid)
    assert Overview.snapshot(overview).error =~ "connection_failed"
  end

  defp wait_for(fun, attempts \\ 50) do
    cond do
      fun.() -> :ok
      attempts == 0 -> flunk("condition not met")
      true -> Process.sleep(10) && wait_for(fun, attempts - 1)
    end
  end
end
