defmodule Effectorio.Web.EndpointTest do
  use ExUnit.Case, async: false
  import Plug.Test

  alias Effectorio.Web.Endpoint

  setup do
    start_supervised!({Effectorio.Web, server: false, hosts: ["tomat.example.ts.net"]})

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
end
